// Synthetic held-out weeks. No stored schedule or provider connection is used.
import Foundation
import XCTest
@testable import AgentMeterEngine

final class ForecastScheduleTests:XCTestCase {
  private let hour = 3600, week = 604800
  private enum Mode:String, CaseIterable { case variable, missingNights, burst, shift, unrelated }

  private struct Draw {
    var state:UInt64
    mutating func next() -> Double {
      state = state &* 6364136223846793005 &+ 1442695040888963407
      return Double(state >> 12) / 4503599627370496.0
    }
    mutating func integer(_ count:Int) -> Int { Int(next()*Double(count)) }
  }

  // Start between 08:00 and 11:00. Keep Tuesdays quiet, vary the weekend,
  // and randomly skip work hours. Use independent seeds for the unseen week.
  private func rates(_ mode:Mode,_ seed:Int,heldOut:Bool) -> [Double] {
    var draw = Draw(state:UInt64(seed + (heldOut ? 1872343 : 1)))
    var values = [Double](repeating:0,count:168)
    for day in 0..<7 {
      var start = 8 + draw.integer(4)
      var length = 7 + draw.integer(6)
      if day == 1 || (day >= 5 && draw.next() < 0.65) { length = 0 }
      if mode == .unrelated {
        start = draw.integer(17)
        length = 4 + draw.integer(5)
      }
      if mode == .shift && heldOut {
        start = 1 + draw.integer(4)
        length = 14 + draw.integer(5)
      }
      let factor = 0.65 + draw.next()*0.7
      for h in 0..<24 {
        let burst = mode == .burst && draw.next() < 0.12
        guard (start..<(start+length)).contains(h), draw.next() >= 0.1 else { continue }
        values[day*24+h] = factor * (0.60 + 0.55*draw.next()) * (burst ? 3 : 1)
      }
    }
    return values
  }

  private func sample(_ time:Int,_ used:Double,_ reset:Int) -> Sample {
    Sample(provider:0,minutes:10080,used:used,reset:reset,time:time,profileKey:"CX")
  }

  private func training(_ mode:Mode,_ seed:Int,_ anchor:Int) -> [Sample] {
    var history = [Sample]()
    for w in 0..<8 {
      let t = anchor - (8-w)*week
      var used = 0.0
      for (h,amount) in rates(mode,seed*100+w,heldOut:false).enumerated() {
        if mode != .missingNights || (8...22).contains(h%24) {
          history.append(sample(t+h*hour,min(100,used),t+week))
        }
        used += amount
      }
    }
    return history
  }

  // Cap all three times at the scheduled weekly reset. No consumption past
  // that reset can exhaust the allowance under test.
  private func actual(_ rates:[Double],_ start:Int,_ balance:Double) -> Double {
    var left = balance
    for h in start..<168 {
      if rates[h] > 0 && rates[h] >= left { return Double(h-start) + left/rates[h] }
      left -= rates[h]
    }
    return Double(168-start)
  }

  private struct Summary {
    var eligible = 0, supported = 0, earlier = 0, late = 0, warned = 0
    var personalError = 0.0, recentError = 0.0
    mutating func record(_ outcome:Double,_ recent:Double,_ personal:Double,_ warning:Bool) {
      supported += 1
      personalError += abs(personal-outcome)
      recentError += abs(recent-outcome)
      if warning { earlier += 1 }
      if personal > outcome + 8 {
        late += 1
        if warning && recent <= outcome + 8 { warned += 1 }
      }
    }
  }

  func testScheduleChangesKeepAnEarlierRecentLimitVisible() throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:root) }
    let context = EngineContext(home:root,support:root.appendingPathComponent("data"),
                                sources:Source.defaults,quotasOnly:true)
    try EngineContext.$active.withValue(context) {
      try ensureSupport()
      var utc = Calendar(identifier:.gregorian)
      utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT:0))
      let anchor = stamp(try XCTUnwrap(utc.date(from:DateComponents(year:2026,month:8,day:17))))
      for (family,mode) in Mode.allCases.enumerated() {
        try evaluate(mode,family,anchor,utc)
      }
    }
  }

  private func evaluate(_ mode:Mode,_ family:Int,_ anchor:Int,_ calendar:Calendar) throws {
    let reset = anchor + week
    var stats = Summary()
    for seed in 1...12 {
      let history = training(mode,seed,anchor)
      let revision = UInt64(11_000_000+family*1000+seed)
      let unseen = rates(mode,seed,heldOut:true)
      for day in [0,2,3,4] {
        for h in [12,15,18,20] {
          let index = day*24+h, t = anchor+index*hour
          // Only the preceding three hours enter the estimate. Vary the
          // available balance independently to test several starting points.
          let recent = unseen[(index-3)..<index].reduce(0,+)
          for balance in [2.0,5.0,9.0,14.0,19.0] {
            let latest = sample(t,100-balance,reset)
            let first = sample(t-3*hour,latest.used-recent,reset)
            guard let pace = QuotaPace.estimate([first],through:latest,at:t),
                  let measured = pace.remainingSeconds else { continue }
            stats.eligible += 1
            guard let model = QuotaPattern.estimate(history,through:latest,pace:pace,calendar:calendar,
                                                    revision:revision) else { continue }
            let enriched = try XCTUnwrap(pace.withPattern(model))
            let row:ObjectMap = ["minutes":10080,"observed":t,"reset":reset,"usedPct":latest.used,"pace":enriched.json]
            let plan = try XCTUnwrap(QuotaGuidance.plan([row],at:t))
            let warning = plan["recentWarning"] != nil
            let typical = model.remainingSeconds ?? (reset-t)
            let current = min(measured,reset-t)
            let distinct = model.remainingSeconds == nil || duration(current) != duration(typical)
            XCTAssertEqual(warning,current < typical && distinct)
            stats.record(actual(unseen,index,balance),Double(current)/3600,Double(typical)/3600,warning)
          }
        }
      }
    }
    XCTAssertGreaterThan(stats.supported,0)
    if mode == .shift { XCTAssertGreaterThan(stats.warned,0) }
    if mode == .missingNights { XCTAssertLessThan(stats.supported,stats.eligible) }
    print("WEEK_TRIAL",mode.rawValue,"eligible",stats.eligible,"personal",stats.supported,"earlier",stats.earlier,
          "lateByOver8h",stats.late,"earlierNotOver8hLate",stats.warned,
          "personalMAEh",stats.personalError/Double(max(1,stats.supported)),
          "recentMAEh",stats.recentError/Double(max(1,stats.supported)))
  }
}
