import Foundation
import XCTest
@testable import AgentMeterEngine

/// Score the actual seven dates shown at each origin. Replay must not
/// gain an extra day of evidence over a forecast issued yesterday.
final class ForecastEvaluationTests:XCTestCase {
  // Day zero is Monday 5 January 2026. Only completed days enter the input.
  private func series(_ days:[Double?],seconds:Int = 3600) throws -> QuotaDays.Series {
    var calendar = Calendar(identifier:.gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT:0)!
    let noon = 1_767_571_200 + days.count*86400 + 43200
    var data = try XCTUnwrap(QuotaDays.Series(minutes:300,through:noon,pace:nil,calendar:calendar))
    data.lastObservation = noon
    let first = data.count-1-days.count
    for (offset,points) in days.enumerated() {
      guard let points else { continue }
      data.pairs[first+offset] = max(1,Int(ceil(points/100)))
      data.coveredSeconds[first+offset] = seconds
      data.points[first+offset] = points
    }
    XCTAssertTrue(data.valid(at:noon))
    return data
  }

  private func get<T>(_ raw:ObjectMap,_ key:String) throws -> T {
    try XCTUnwrap(raw[key] as? T,key)
  }

  private func mean(_ values:[Double]) -> Double { values.reduce(0,+)/Double(values.count) }

  func testFractionalConstantHasExactlyZeroMissAtEveryOffset() throws {
    for value in [0.1,0.29,1.0/3,7.2] {
      let dates = (0..<42).map { (day:$0,value:value) }
      XCTAssertEqual(ForecastWeight.average(dates,on:42,halfLife:21),value)
      XCTAssertEqual(ForecastWeight.robust(dates,on:42,halfLife:7),value)
      let forecast = try PlanForecast.display(series(Array(repeating:value,count:42)))
      let stats:ObjectMap = try get(forecast,"metrics")
      for key in ["maePoints","baselineMAE","historicalMiss75"] {
        XCTAssertEqual(stats[key] as? Double,0)
      }
      let rows:[ObjectMap] = try get(forecast,"days")
      XCTAssertEqual(rows.count,7)
      for row in rows {
        for key in ["low","points","high"] { XCTAssertEqual(row[key] as? Double,value) }
      }
    }
  }

  /// The displayed error and range can be verified from the public rows
  /// without duplicating the model. Each prefix reveals one more actual.
  func testHistoricalChecksUseEarlierMeanAndNearestRankMiss() throws {
    let values = (0..<37).map { Double(($0*13+5)%19) }
    var issued = [[Double]]()
    for i in 0...values.count {
      let data = try series(Array(values.prefix(i)))
      let report = PlanForecast.display(data)
      let rows:[ObjectMap] = try get(report,"checks")
      let stats:ObjectMap = try get(report,"metrics")
      let forecasts:[ObjectMap] = try get(report,"days")
      issued.append(try forecasts.map { try get($0,"points") as Double })
      XCTAssertEqual(forecasts.count,i < 2 ? 0:7)
      for row in forecasts {
        let offset:Int = try get(row,"offset")
        let origins = (2..<max(2,i-offset)).suffix(28)
        let n = origins.count
        let errors = origins.map { abs(issued[$0][offset-1]-values[$0+offset]) }
        XCTAssertEqual(try get(row,"checkCount"),n)
        if offset == 1 {
          XCTAssertEqual(try get(stats,"checkCount"),n)
          XCTAssertEqual(rows.count,min(14,n))
          if let first = rows.first {
            // Verify the most recent replay against an actual earlier issue.
            XCTAssertEqual(try get(first,"actual"),values[i-1])
            XCTAssertEqual(try get(first,"points"),issued[i-2][0],accuracy:1e-9)
            let baseline = origins.map { abs(mean(Array(values.prefix($0)))-values[$0+1]) }
            XCTAssertEqual(try get(stats,"maePoints"),mean(errors),accuracy:1e-9)
            XCTAssertEqual(try get(stats,"baselineMAE"),mean(baseline),accuracy:1e-9)
          }
        }
        guard n >= 7 else {
          XCTAssertNil(row["historicalMiss75"])
          XCTAssertNil(row["low"])
          XCTAssertNil(row["high"])
          continue
        }
        let miss = errors.sorted()[Int(ceil(0.75*Double(n)))-1]
        if offset == 1 { XCTAssertEqual(try get(stats,"historicalMiss75"),miss,accuracy:1e-9) }
        XCTAssertEqual(try get(row,"historicalMiss75"),miss,accuracy:1e-9)
        let center:Double = try get(row,"points")
        XCTAssertEqual(try get(row,"low"),max(0,center-miss),accuracy:1e-9)
        XCTAssertEqual(try get(row,"high"),center+miss,accuracy:1e-9)
      }
    }
  }

  private func evaluate(_ name:String,_ points:(Int) -> Double) throws {
    var errors = [Double](), earlier = [Double](), recent = [Double](), weekday = [Double]()
    var covered = 0
    // Six Monday origins. Score Tuesday through the following Monday only
    // once each. Do not use the open Monday, even as a weekday baseline.
    for origin in stride(from:42,through:77,by:7) {
      let observed = (0..<origin).map(points)
      let data = try series(observed)
      let report = PlanForecast.display(data)
      let rows:[ObjectMap] = try get(report,"days")
      XCTAssertEqual(rows.count,7)
      for (index,row) in rows.enumerated() {
        let offset:Int = try get(row,"offset")
        XCTAssertEqual(offset,index+1)
        let target = origin+offset
        let expected:Double = try get(row,"points")
        let low:Double = try get(row,"low"), high:Double = try get(row,"high")
        // Reveal the outcome after recording the estimate and its bounds.
        let actual = points(target)
        if actual >= low-1e-9 && actual <= high+1e-9 { covered += 1 }
        errors.append(expected-actual)
        earlier.append(abs(mean(observed)-actual))
        recent.append(abs(mean(Array(observed.suffix(7)))-actual))
        weekday.append(abs(observed[target-(offset == 7 ? 14:7)]-actual))
      }
    }
    XCTAssertEqual(errors.count,42)
    let mae = mean(errors.map(abs))
    let result:ObjectMap = ["scenario":name,"targets":errors.count,"inBand":covered,
      "bias":mean(errors),"mae":mae,"rmse":sqrt(mean(errors.map { $0*$0 })),
      "allMeanMAE":mean(earlier),"recentMeanMAE":mean(recent),"priorWeekdayMAE":mean(weekday)]
    let json = try JSONSerialization.data(withJSONObject:result,options:.sortedKeys)
    print("FORECAST_EVAL",String(decoding:json,as:UTF8.self))
    switch name {
    case "constant":
      XCTAssertEqual(mae,0,accuracy:1e-9)
      XCTAssertEqual(covered,42)
    case "weekly":
      XCTAssertLessThan(mae,mean(earlier))
      XCTAssertEqual(mean(weekday),0)
    case "step":
      // All seven predictions made before seeing the change miss by 9 pp.
      for miss in errors.prefix(7) { XCTAssertEqual(miss,-9,accuracy:1e-9) }
      XCTAssertLessThanOrEqual(covered,35)
    default: break
    }
  }

  func testWeeklyOriginsAgainstThreeObservableBaselines() throws {
    try evaluate("constant") { _ in 4 }
    try evaluate("weekly") { $0%7 < 5 ? 12:0 }
    try evaluate("step") { $0 < 42 ? 3:12 }
    try evaluate("drift") { 1+Double($0)/4 }
    try evaluate("bursts") { $0%11 == 0 ? 40:4 }
  }

  func testTrendRequiresComparableConsecutiveCoverageAndTwoAlignedChanges() throws {
    let up = (0..<21).map { 100+Double($0) }
    func outlook(_ data:QuotaDays.Series) throws -> [ObjectMap] {
      XCTAssertTrue(data.valid(at:data.asOf))
      return try get(PlanForecast.display(data),"days")
    }
    func noTrend(_ data:QuotaDays.Series) throws {
      let rows = try outlook(data)
      XCTAssertEqual(rows.count,7)
      XCTAssertTrue(rows.allSatisfy { $0["basis"] as? String == "weighted" })
    }
    let dates = try series(up)
    let rows = try outlook(dates)
    XCTAssertEqual(rows.count,7)
    for (index,row) in rows.enumerated() {
      XCTAssertEqual(try get(row,"basis"),"trend")
      // The +7 weekday was last fully observed two weeks earlier.
      XCTAssertEqual(try get(row,"points"),122+Double(index),accuracy:1e-9)
    }
    var sparse = dates
    sparse.coveredSeconds[sparse.count-5] = 3599
    try noTrend(sparse)
    sparse.coveredSeconds[sparse.count-5] = 5401
    try noTrend(sparse)
    sparse.coveredSeconds[sparse.count-5] = 5400
    XCTAssertEqual(try outlook(sparse).first?["basis"] as? String,"trend")
    try noTrend(series(Array(up.dropLast())))
    try noTrend(series([99]+Array(up.prefix(12))+[nil]+Array(up.suffix(8))))
    try noTrend(series(up+[nil]))
    // More minutes recorded at an unchanged rate do not establish growth.
    var longer = try series((0..<21).map { 10+Double($0/7) })
    for i in 0..<21 {
      let index = longer.count-22+i
      longer.coveredSeconds[index] = 3600+(i/7)*360
      longer.pairs[index] = 2
    }
    try noTrend(longer)
    var spike = up
    spike[15] = 190
    XCTAssertEqual(try outlook(series(spike)).first?["points"] as? Double,122)
    // One comparison moving the opposite way, or two dissenting weekdays.
    try noTrend(series(Array(up.prefix(14))+Array(up.prefix(7))))
    var dissent = up
    dissent[14] = 107
    XCTAssertEqual(try outlook(series(dissent)).first?["basis"] as? String,"trend")
    dissent[15] = 108
    try noTrend(series(dissent))
    let down = try outlook(series((0..<21).map { 21-Double($0) }))
    XCTAssertTrue(down.allSatisfy { $0["points"] as? Double == 0 })
  }

  /// One new forecast origin per artificial account, with the same seeded
  /// noise across scenarios. A surprise stop can make even a previously
  /// reliable trend point in the wrong direction.
  func testIndependentSchedulesWithUnevenObservationAndSurpriseStops() throws {
    enum Scenario:String,CaseIterable {
      case growth, reversal, stop, singleSpike, quietWeekends, gaps
    }
    for scenario in Scenario.allCases {
      var errors = [Double](), control = [Double](), covered = 0, usedTrend = 0
      for run in 0..<16 {
        let origin = 42+13*run%42
        var state = UInt64(1733+run*7919)
        let slope = 0.2+Double(run%4)/20
        func observe(_ day:Int) -> Double? {
          state = state &* 6364136223846793005 &+ 1442695040888963407
          let noise = Double(Int((state >> 32)%31)-15)/20
          if scenario == .gaps && (day+run)%9 == 0 { return nil }
          if scenario == .quietWeekends && day%7 >= 5 { return 0 }
          if scenario == .stop && day >= origin { return 0 }
          let age = scenario == .reversal ? min(day,2*origin-day):day
          let spike = scenario == .singleSpike && day == origin-3 ? 42.0:0
          return 8+Double((day%7+run)%5)+slope*Double(age)+noise+spike
        }
        let input = (0..<origin).map(observe)
        let normal = try PlanForecast.display(series(input))
        let weighted = try PlanForecast.display(series(input,seconds:1800))
        let rows:[ObjectMap] = try get(normal,"days")
        let reference:[ObjectMap] = try get(weighted,"days")
        XCTAssertEqual(rows.count,7)
        XCTAssertEqual(reference.count,7)
        _ = observe(origin) // The open day was unavailable at issue.
        for (row,baseline) in zip(rows,reference) {
          let offset:Int = try get(row,"offset")
          let estimate:Double = try get(row,"points")
          let low:Double = try get(row,"low"), high:Double = try get(row,"high")
          let comparison:Double = try get(baseline,"points")
          guard let actual = observe(origin+offset) else { continue }
          if row["basis"] as? String == "trend" { usedTrend += 1 }
          if low <= actual && actual <= high { covered += 1 }
          errors.append(estimate-actual)
          control.append(abs(comparison-actual))
        }
      }
      if scenario == .gaps || scenario == .quietWeekends { XCTAssertEqual(usedTrend,0) }
      if scenario == .gaps { XCTAssertLessThan(errors.count,112) }
      else { XCTAssertEqual(errors.count,112) }
      if scenario == .growth || scenario == .singleSpike {
        XCTAssertLessThan(mean(errors.map(abs)),mean(control))
      }
      if scenario == .stop { XCTAssertEqual(covered,0) }
      let result:ObjectMap = ["scenario":scenario.rawValue,"issued":112,"scored":errors.count,
        "trend":usedTrend,"bias":mean(errors),"mae":mean(errors.map(abs)),"weightedMAE":mean(control),
        "rmse":sqrt(mean(errors.map { $0*$0 })),"inBand":covered]
      let json = try JSONSerialization.data(withJSONObject:result,options:.sortedKeys)
      print("FORECAST_HOLDOUT",String(decoding:json,as:UTF8.self))
    }
  }

  func testTwoCyclesEachDayProduceTheSameLocalAndAuthorizedHistoryForecast() throws {
    try FleetFixtures.isolated {
      var calendar = Calendar(identifier:.gregorian)
      calendar.timeZone = TimeZone(secondsFromGMT:0)!
      let time = 1_800_000_000
      var data = try XCTUnwrap(QuotaDays.Series(minutes:300,through:time,pace:nil,calendar:calendar))
      var samples = [Sample]()
      for day in 0..<21 {
        let midnight = data.starts[data.count-22+day]
        // Both cycles have their own reset. Never count the intervening
        // drop as negative consumption or clamp a calendar date to 100.
        for (hour,spend) in [(7,60),(14,40+day)] {
          let start = midnight+3600*hour
          for (offset,used) in [(0,0),(1800,spend)] {
            samples.append(Sample(provider:0,minutes:300,used:Double(used),
                                  reset:start+14_400,time:start+offset,profileKey:"CX"))
          }
        }
      }
      data.observe(samples,through:try XCTUnwrap(samples.last),calendar:calendar)
      XCTAssertEqual(data.points[data.count-2],120)
      let local = try XCTUnwrap(QuotaDays.display(data.wire)?["forecast"] as? ObjectMap)
      let rows:[ObjectMap] = try get(local,"days")
      XCTAssertEqual(rows.first?["points"] as? Double,122)
      let account = String(repeating:"a",count:32)
      let args = ["inspect","studio","quotas","--by","5h","--account",account,"--explain"]
      let query = try FleetToolQuery(FleetControlCommand.Options(args),now:time)
      let window:ObjectMap = ["account":account,"minutes":300]
      var report:ObjectMap = ["days":data.wire,"windows":[window]]
      FleetQuotaPace.presentDays(&report,query:query,at:time,stale:true,freshUntil:time)
      let remote:ObjectMap = try get(report,"days")
      XCTAssertEqual(remote["historical"] as? Bool,true)
      XCTAssertNil(remote["reset"])
      let forecast:ObjectMap = try get(remote,"forecast")
      XCTAssertEqual(try JSONSerialization.data(withJSONObject:local,options:.sortedKeys),
                     try JSONSerialization.data(withJSONObject:forecast,options:.sortedKeys))
    }
  }

  /// With 30 rather than 60 measured minutes the same daily totals still
  /// qualify for the regular weighted method but cannot activate the trend.
  /// Seven start weekdays and deterministic noise. Errors are dependent.
  func testSustainedTrendOnHeldOutWeeks() throws {
    enum Schedule:String,CaseIterable {
      case weekly, rising, falling, reversal, plateau, spike, alternating
      func observed(_ day:Int,phase:Int) -> Double {
        let week = [0,3,1,2,1,-2,-3]
        let jitter = (13*day+7*day*day+3*phase+day*phase)%9-4
        let trend:Int
        switch self {
        case .weekly: trend = 0
        case .rising: trend = day
        case .falling: trend = 90-day
        case .reversal: trend = min(day,90-day)
        case .plateau: trend = min(day,45)
        case .spike: trend = (42...48).contains(day) ? 60:0
        case .alternating: trend = min(day%28,28-day%28)
        }
        return 10+Double(week[day%7])+Double(jitter+trend)/4
      }
    }
    for schedule in Schedule.allCases {
      var base = [Double](), forecast = [Double](), priorWeekday = [Double]()
      var changed = 0
      for phase in 0..<7 {
        for origin in stride(from:42+phase,through:77+phase,by:7) {
          let known = (0..<origin).map { schedule.observed($0,phase:phase) }
          let report = try PlanForecast.display(series(known))
          let rows:[ObjectMap] = try get(report,"days")
          let control = try PlanForecast.display(series(known,seconds:1800))
          let comparison:[ObjectMap] = try get(control,"days")
          XCTAssertTrue(comparison.allSatisfy { $0["basis"] as? String == "weighted" })
          for (row,reference) in zip(rows,comparison) {
            let offset:Int = try get(row,"offset")
            let expected:Double = try get(row,"points")
            let weeks = offset == 7 ? 2:1
            let previous = known[origin+offset-7*weeks]
            let weighted:Double = try get(reference,"points")
            let actual = schedule.observed(origin+offset,phase:phase)
            if row["basis"] as? String == "trend" { changed += 1 }
            base.append(abs(weighted-actual))
            forecast.append(abs(expected-actual))
            priorWeekday.append(abs(previous-actual))
          }
        }
      }
      XCTAssertEqual(base.count,294)
      XCTAssertTrue(forecast.allSatisfy(\.isFinite))
      if changed == 0 { XCTAssertEqual(base,forecast) }
      if schedule == .rising || schedule == .falling {
        XCTAssertLessThan(mean(forecast),mean(base))
        XCTAssertLessThan(mean(forecast),mean(priorWeekday))
      }
      let result:ObjectMap = ["scenario":schedule.rawValue,"targets":base.count,"changed":changed,
        "weightedMAE":mean(base),"mae":mean(forecast),"priorWeekdayMAE":mean(priorWeekday)]
      let json = try JSONSerialization.data(withJSONObject:result,options:.sortedKeys)
      print("FORECAST_TREND_TRIAL",String(decoding:json,as:UTF8.self))
    }
  }

  func testGapsAndMissingHoursDoNotCreateZeroActivityOnManagedHistory() throws {
    var data = try series([8,8]+Array(repeating:nil,count:12)+[80])
    data.coveredSeconds[data.count-2] = 899
    // 14 days old at issue, 21 at the last forecast. Sub-threshold
    // coverage is neither a zero nor evidence that the gap has ended.
    let input = try XCTUnwrap(QuotaDays.project(data.wire,at:data.asOf))
    let display = try XCTUnwrap(QuotaDays.display(input))
    let forecast:ObjectMap = try get(display,"forecast")
    let rows:[ObjectMap] = try get(forecast,"days")
    XCTAssertEqual(rows.count,7)
    for row in rows { XCTAssertEqual(try get(row,"points"),8,accuracy:1e-9) }
    let hours:[ObjectMap] = try get(forecast,"hours")
    XCTAssertTrue(hours.isEmpty)
    data.coveredSeconds[data.count-2] = 900
    let qualified:[ObjectMap] = try get(PlanForecast.display(data),"days")
    let last = try XCTUnwrap(qualified.last)
    XCTAssertGreaterThan(try get(last,"points") as Double,8)
    let gap = try series([8,8]+Array(repeating:nil,count:14))
    let expired:[ObjectMap] = try get(PlanForecast.display(gap),"days")
    XCTAssertTrue(expired.isEmpty)
  }
}
