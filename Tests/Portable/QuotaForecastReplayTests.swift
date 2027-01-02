import Foundation
import XCTest
@testable import AgentMeterEngine

/// Each test account is synthetic. At most one forecast per held-out cycle.
/// No provider, live meter, receipt file or archive is used by this replay.
final class QuotaForecastReplayTests:XCTestCase {
  private typealias Score = QuotaForecastScore
  private let hour = 3600
  private var utc:Calendar {
    var calendar = Calendar(identifier:.gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT:0)!
    return calendar
  }
  private enum Regime:String,CaseIterable {
    case steady, breaks, weekdayOff, bursts, longerShift, suddenPause, missing, idle, corrected, surpriseReset
  }
  private struct Draw {
    var state:UInt64
    mutating func take(_ bound:Int) -> Int {
      state = state &* 6364136223846793005 &+ 1442695040888963407
      return Int((state >> 32) % UInt64(bound))
    }
  }

  private func sample(_ when:Int,_ value:Double,_ reset:Int,_ short:Bool) -> Sample {
    Sample(provider:0,minutes:short ? 300:10080,used:value,reset:reset,time:when,profileKey:"CX")
  }

  /// Rates in hundredths of a percentage point/hour. One slot is a
  /// quarter-hour in the short window and an hour in the weekly window.
  private func rates(_ regime:Regime,short:Bool,weekDay:Int,seed:Int,cycle:Int,cut:Int) -> [Int] {
    let unseen = cycle == 0
    var draw = Draw(state:UInt64(seed*7919+37*(50+cycle)))
    let normal = short ? 2800+200*(seed%5) : 160+20*(seed%5)
    return (0..<(short ? 20:168)).map { i -> Int in
      let h = short ? i/4:i%24, day = short ? weekDay:i/24
      if regime == .steady { return short ? [1500,2000,2500][seed%3]:[40,55,70][seed%3] }
      if unseen {
        if regime == .suddenPause && i >= cut { return 0 }
        if regime == .idle && i >= cut-(short ? 2:3) { return 0 }
        if regime == .longerShift { return short || (6..<22).contains(h) ? normal:0 }
      }
      if regime == .bursts {
        let active = short || (7..<21).contains(h)
        return active && draw.take(5) != 0 ? normal*(1+draw.take(3))/2:0
      }
      if short {
        if regime == .weekdayOff { return day == 1 && h >= 2 ? 0:normal }
        return h < 2 || h == 4 ? normal:0
      }
      if regime == .weekdayOff { return day != 1 && (8..<18).contains(h) ? normal:0 }
      return day < 5 && (8..<18).contains(h) ? normal:0
    }
  }

  private func trial(_ regime:Regime,short:Bool,seed:Int) -> (Score.Prediction?,Score.Outcome?) {
    // Tuesday morning for 5h or Monday for 7d. Six complete weeks precede
    // the first test date. No part of the test cycle is a training date.
    let start = 1_791_158_400 + (short ? 33*hour:0)
    let slot = short ? 900:hour
    let length = (short ? 5:168)*hour
    let cut = (short ? 4:14)+seed%4
    var history = [Sample]()
    var latest = sample(start,0,start+length,short)
    var future = [Int]()
    for cycle in (short ? -42:-6)...0 {
      let t = start+cycle*(short ? 86_400:604_800)
      let rate = rates(regime,short:short,weekDay:(43+cycle)%7,seed:seed,cycle:cycle,cut:cut)
      var spent = 0
      let end = cycle == 0 ? cut:rate.count
      for i in 0..<end {
        let show = cycle == 0 || regime != .missing || (short ? i <= 8:(8...18).contains(i%24))
        if show {
          history.append(sample(t+i*slot,min(100,Double(spent)/360_000),t+length,short))
        }
        spent += rate[i]*slot
      }
      if cycle == 0 {
        latest = sample(t+cut*slot,Double(spent)/360_000,t+length,short)
        if regime == .corrected { latest.beginsPaceInterval = true }
        future = Array(rate.dropFirst(cut))
      } else if regime != .missing {
        history.append(sample(t+length-1,min(100,Double(spent-rate.last!)/360_000),t+length,short))
      }
    }
    let estimate = Score.issue(history,at:latest,calendar:utc,training:history.filter { $0.time < start })
    // A changed deadline invalidates this target. It must not be counted
    // as a successful forecast that the old balance lasted to reset.
    if regime == .surpriseReset {
      let replacement = sample(latest.time+slot,0,latest.time+slot+length,short)
      return (estimate,Score.observation([replacement],after:latest)?.outcome)
    }
    // Only now consume the withheld rate sequence. Use integer units
    // through the first crossing, then interpolate within that one slot.
    var left = Int(((100-latest.used)*360_000).rounded())
    for (i,rate) in future.enumerated() {
      if rate > 0 && rate*slot >= left {
        let seconds = Double(i*slot)+Double(left)/Double(rate)
        return (estimate,Score.Outcome(seconds:seconds,exhausts:seconds < Double(future.count*slot),left:0))
      }
      left -= rate*slot
    }
    return (estimate,Score.Outcome(seconds:Double(future.count*slot),exhausts:false,left:Double(left)/360_000))
  }

  private func printScore(_ name:String,_ score:Score.Summary) throws {
    let json = try JSONSerialization.data(withJSONObject:score.report,options:.sortedKeys)
    print("FORECAST_REPLAY",name,String(decoding:json,as:UTF8.self))
  }
  func testChronologicalReplayOfIndependentCycles() throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    let context = EngineContext(home:root,support:root,sources:Source.defaults,quotasOnly:true)
    try EngineContext.$active.withValue(context) {
      for short in [true,false] {
        let name = short ? "5h":"7d"
        var total = Score.Summary()
        for regime in Regime.allCases {
          var summary = Score.Summary()
          for seed in 101...116 {
            let (forecast,outcome) = trial(regime,short:short,seed:seed)
            summary.record(forecast,outcome)
            total.record(forecast,outcome)
          }
          XCTAssertEqual(summary.origins,16)
          switch regime {
          case .steady:
            XCTAssertEqual(summary.eligible,16)
            XCTAssertEqual(summary.personal,16)
            // The final sample of a training cycle is capped at 100%.
            // Its time is an upper bound on the true crossing. A steady
            // trace can still err by part of that observation interval.
            XCTAssertLessThan(try XCTUnwrap(summary.displayed.hours.mae),short ? 0.5/3600:0.1)
            XCTAssertEqual(summary.displayed.hits,16)
          case .missing: XCTAssertLessThan(summary.personal,summary.eligible)
          case .idle,.corrected: XCTAssertEqual(summary.eligible,0)
          case .surpriseReset:
            XCTAssertEqual(summary.eligible,16)
            XCTAssertEqual(summary.displayed.hours.count,0)
          default: break
          }
          try printScore(name+"-"+regime.rawValue,summary)
        }
        XCTAssertEqual(total.origins,160)
        XCTAssertEqual(total.eligible,128)
        // The age-weighted model now places one burst crossing in an
        // unsupported hour. Keep the recent-rate fallback for that origin.
        XCTAssertEqual(total.personal,short ? 107:108)
        XCTAssertEqual(total.displayed.hours.count,112)
        XCTAssertEqual(total.matched.hours.count,short ? 91:92)
        XCTAssertEqual(total.displayed.hours.count,total.recent.hours.count)
        XCTAssertEqual(total.matched.hours.count,total.onMatched.hours.count)
        XCTAssertEqual(total.displayed.hits+total.displayed.falseAlarms+total.displayed.missedLimits,
                       total.displayed.hours.count)
        try printScore(name+"-total",total)
      }
    }
  }

  // Historical reference for the zero-rate special case. The 0.9.2
  // estimator held one midpoint weight constant for each 900 seconds.
  private func midpoint(_ balance:Double,rate:Double,tau:Double,span:Int) -> Double {
    var left = balance
    for start in stride(from:0,to:span,by:900) {
      let speed = rate*0.9*exp(-(Double(start)+450)/tau)
      if speed/4 >= left { return Double(start)+max(1,(left*3600/speed).rounded()) }
      left -= speed/4
    }
    return Double(span)
  }

  func testContinuousDecayAgainstAnIndependentClosedForm() throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    let context = EngineContext(home:root,support:root,sources:Source.defaults,quotasOnly:true)
    try EngineContext.$active.withValue(context) {
      let t = 1_791_158_400+10*hour, deadline = t+3*hour
      for short in [true,false] {
        let rate = short ? 40:4
        let tau = short ? 1800.0:5400.0
        var history = [Sample]()
        for day in -42..<0 {
          // Repeated activity before the origin, then three observed flat hours.
          let start = t+day*86_400
          for h in -1...3 {
            history.append(sample(start+h*hour,h < 0 ? 0:20,start+4*hour,short))
          }
        }
        var elapsed = Score.ErrorSum(), reserve = Score.ErrorSum(), earlier = Score.ErrorSum()
        var misses = 0,previousMisses = 0
        for i in (short ? 40:16)...105 {
          let milli = i*(short ? 180:54)
          let prior = sample(t-hour,Double(100000-milli-rate*1000)/1000,deadline,short)
          let now = sample(t,Double(100000-milli)/1000,deadline,short)
          let prediction = try XCTUnwrap(Score.issue(history+[prior],at:now,calendar:utc)?.personal)
          // Historical rate is zero. The integral to infinity equals
          // A = 0.9 × recent × tau / 3600. Left = i percent of A.
          let span = Double(deadline-t)
          let truth = i >= 100 ? span:min(span,-tau*log1p(-Double(i)/100))
          let balance = max(0,Double(milli)/1000-0.9*Double(rate)*tau*(1-exp(-span/tau))/3600)
          let legacy = midpoint(Double(milli)/1000,rate:Double(rate),tau:tau,span:deadline-t)
          earlier.record(legacy,truth)
          if (legacy < span) != (truth.rounded() < span) { previousMisses += 1 }
          if prediction.exhausts != (truth.rounded() < span) { misses += 1 }
          elapsed.record(prediction.seconds,truth)
          reserve.record(prediction.left,balance)
          XCTAssertEqual(prediction.seconds,truth.rounded(),accuracy:0.0)
          XCTAssertEqual(prediction.left,balance,accuracy:1e-10)
        }
        XCTAssertEqual(misses,0)
        XCTAssertEqual(previousMisses,short ? 1:0)
        XCTAssertLessThan(try XCTUnwrap(elapsed.mae),try XCTUnwrap(earlier.mae))
        let result:ObjectMap = ["seconds":elapsed.report,"points":reserve.report,"misses":misses,
                                "midpointSeconds":earlier.report,"midpointMisses":previousMisses]
        print("FORECAST_INTEGRAL",short ? "5h":"7d",
              String(decoding:try JSONSerialization.data(withJSONObject:result,options:.sortedKeys),as:UTF8.self))
      }
    }
  }

  func testActivityIncreasingAcrossMultipleHours() throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    let context = EngineContext(home:root,support:root,sources:Source.defaults,quotasOnly:true)
    try EngineContext.$active.withValue(context) {
      let t = 1_791_158_400+10*hour
      for short in [true,false] {
        var past = [Sample]()
        for day in -42..<0 {
          let start = t+day*86_400
          for h in 0...3 {
            past.append(sample(start+h*hour,Double(h*24),start+4*hour,short))
          }
        }
        // Choose crossing times first and derive the exact starting balance.
        // Recent use is 8 points/hour and every subsequent cell is 24.
        let tau = short ? 1800.0:5400.0
        for duration in [925.3,3599.75,3600.25,5400.8,8700.4] {
          let left = (24*duration-16*0.9*tau*(1-exp(-duration/tau)))/3600
          let point = sample(t,100-left,t+3*hour,short)
          let before = sample(t-hour,point.used-8,point.reset,short)
          let forecast = try XCTUnwrap(Score.issue([before],at:point,calendar:utc,training:past)?.personal)
          XCTAssertEqual(forecast.seconds,duration.rounded())
          XCTAssertTrue(forecast.exhausts)
        }
      }
    }
  }

  func testCrossingAfterAnHourRoundsOnceAndNeverExtendsFreshness() throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    let context = EngineContext(home:root,support:root,sources:Source.defaults,quotasOnly:true)
    try EngineContext.$active.withValue(context) {
      let t = 1_791_158_400+10*hour
      let rate = 28.125 // Exactly 1/128 percentage point per second.
      var past = [Sample]()
      for day in -42..<0 {
        let start = t+day*86_400
        for h in 0...2 {
          past.append(sample(start+h*hour,Double(h)*rate,start+3*hour,true))
        }
      }
      for (fraction,expected) in [(0.25,3600),(0.5,3601),(0.75,3601)] {
        let now = sample(t,100-rate-fraction/128,t+2*hour,true)
        let prior = sample(t-hour,now.used-rate,now.reset,true)
        let pace = try XCTUnwrap(QuotaPace.recent([prior],through:now,at:t))
        let forecast = try XCTUnwrap(QuotaPattern.estimate(past,through:now,pace:pace,calendar:utc))
        XCTAssertEqual(forecast.remainingSeconds,expected)
        XCTAssertEqual(forecast.matchedSeconds,expected)
        let enriched = try XCTUnwrap(pace.withPattern(forecast))
        XCTAssertEqual(enriched.validUntil,t+1800)
        XCTAssertNil(enriched.patternDisplay(at:t+1800))
      }
    }
  }

  func testObservedExhaustionBracketsAndMissingFollowUp() throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    let context = EngineContext(home:root,support:root,sources:Source.defaults,quotasOnly:true)
    try EngineContext.$active.withValue(context) {
      let t = 1_791_158_400,reset = t+3600
      let origin = sample(t,80,reset,true), nearly = sample(t+1800,95,reset,true)
      let high = sample(t+2400,100,reset,true)
      let hit = try XCTUnwrap(Score.observation([nearly,high],after:origin))
      XCTAssertEqual(hit.minimumError(1200),-600)
      XCTAssertEqual(hit.minimumError(2100),0)
      XCTAssertEqual(hit.minimumError(3300),900)
      let lower = try XCTUnwrap(Score.observation([nearly,sample(t+3500,99,reset,true)],after:origin))
      XCTAssertEqual(lower.minimumError(3000),-500)
      XCTAssertEqual(lower.minimumError(3550),0)
      XCTAssertNil(lower.outcome.left)
      let prior = sample(t-900,75,reset,true)
      let estimate = try XCTUnwrap(Score.issue([prior],at:origin,calendar:utc))
      var summary = Score.Summary()
      summary.record(estimate,lower.outcome)
      XCTAssertEqual(summary.eligible,1)
      XCTAssertEqual(summary.displayed.hours.count,0)
      XCTAssertNil(Score.issue([prior],at:origin,calendar:utc,training:[nearly]))
      XCTAssertNil(Score.observation([nearly],after:origin))
      XCTAssertNil(Score.observation([high],after:origin))
      var earlier = high
      earlier.reset -= 1
      XCTAssertNil(Score.observation([nearly,earlier],after:origin))
      var replaced = high
      replaced.beginsPaceInterval = true
      XCTAssertNil(Score.observation([nearly,replaced],after:origin))
      XCTAssertNil(Score.observation([nearly,sample(t+2100,40,reset,true)],after:origin))
      XCTAssertNil(Score.issue([nearly],at:origin,calendar:utc))
    }
  }
}
