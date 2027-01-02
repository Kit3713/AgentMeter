import Foundation
import XCTest
@testable import AgentMeterEngine

final class PlanForecastTests:XCTestCase {
  private let now = 1_807_012_800
  private func series(_ observations:[Double?]) throws -> QuotaDays.Series {
    var calendar = Calendar(identifier:.gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT:0)!
    var sample = try XCTUnwrap(QuotaDays.Series(minutes:10080,through:now,pace:nil,calendar:calendar))
    sample.lastObservation = now
    let base = sample.count-observations.count-1
    for (i,level) in observations.enumerated() where level != nil {
      sample.coveredSeconds[base+i] = 3600
      sample.points[base+i] = level
      sample.pairs[base+i] = 2
    }
    XCTAssertTrue(sample.valid(at:now))
    return sample
  }
  private func rows(_ map:ObjectMap,_ key:String) throws -> [ObjectMap] {
    try XCTUnwrap(map[key] as? [ObjectMap])
  }
  private func next(_ history:[Double?]) throws -> Double {
    let result = try PlanForecast.display(series(history))
    return try XCTUnwrap(rows(result,"days").first?["points"] as? Double)
  }
  func testMeasuredZeroUnknownAndIncompleteHistory() throws {
    var partial = try series([5,nil,nil,nil])
    XCTAssertTrue(try rows(PlanForecast.display(partial),"days").isEmpty)
    XCTAssertEqual(try next([0,nil,0]),0)
    XCTAssertEqual(try next([7,nil,7]),7,accuracy:1e-9)
    partial = try series([1,2,3,4])
    partial.limited = true
    XCTAssertTrue(try rows(PlanForecast.display(partial),"days").isEmpty)
    XCTAssertTrue(try rows(PlanForecast.display(series([1,2]+Array(repeating:nil,count:15))),"days").isEmpty)
  }
  func testSevenDatesAndOneStepErrorsAreSeparateFromCurrentDay() throws {
    var known = try series(Array(repeating:4.0,count:50))
    let before = PlanForecast.display(known)
    let values = try rows(before,"days")
    XCTAssertEqual(values.count,7)
    XCTAssertEqual(try rows(before,"checks").count,14)
    let stats = try XCTUnwrap(before["metrics"] as? ObjectMap)
    XCTAssertEqual(stats["checkCount"] as? Int,28)
    XCTAssertEqual(try XCTUnwrap(stats["maePoints"] as? Double),0,accuracy:1e-9)
    for row in values {
      XCTAssertEqual(try XCTUnwrap(row["points"] as? Double),4,accuracy:1e-9)
      XCTAssertNotNil(row["high"] as? Double)
      XCTAssertNotNil(row["low"] as? Double)
    }
    known.points[known.count-1] = 88
    known.pairs[known.count-1] = 2
    known.coveredSeconds[known.count-1] = 3600
    XCTAssertEqual(try JSONSerialization.data(withJSONObject:before,options:.sortedKeys),
                   try JSONSerialization.data(withJSONObject:PlanForecast.display(known),options:.sortedKeys))
  }
  func testReplayDoesNotTrainOnItsTargetOrLaterMeasurements() throws {
    let history = (0..<48).map { Double(1+$0%7) as Double? }
    var changed = history
    changed[47] = 91
    let a = try rows(PlanForecast.display(series(history)),"checks")
    let b = try rows(PlanForecast.display(series(changed)),"checks")
    XCTAssertNotEqual(a[0]["actual"] as? Double,b[0]["actual"] as? Double)
    XCTAssertEqual(a.compactMap { $0["points"] as? Double },b.compactMap { $0["points"] as? Double })
    let model = try PlanForecast.display(series(history))
    let metrics = try XCTUnwrap(model["metrics"] as? ObjectMap)
    XCTAssertLessThan(try XCTUnwrap(metrics["maePoints"] as? Double),try XCTUnwrap(metrics["baselineMAE"] as? Double))
  }
  func testBothDirectionsOfBehaviorChangeAndSingleOutlier() throws {
    let low:[Double?] = Array(repeating:3,count:42), high:[Double?] = Array(repeating:12,count:42)
    let increasing = try next(low + high.prefix(14))
    let decreasing = try next(high + low.prefix(14))
    XCTAssertGreaterThan(increasing,6)
    XCTAssertLessThan(decreasing,9)
    XCTAssertLessThan(try next(low + [40]),increasing)
    // A date 21 days old has one half of a current observation's weight.
    XCTAssertEqual(ForecastWeight.age(21,halfLife:21),0.5,accuracy:1e-12)
  }
  func testColdStartDoesNotAdvertiseAnInventedBurnRate() throws {
    try FleetFixtures.isolated {
      func reading(_ spent:Double,_ age:Int) -> Sample {
        Sample(provider:0,minutes:300,used:spent,reset:now+3600,time:now-age,profileKey:keys[0])
      }
      let last = reading(90,0)
      let single = try XCTUnwrap(QuotaPace.estimate([],through:last,at:now))
      XCTAssertNil(single.earlySeconds)
      let standalone = GlanceWindow(host:"fixture",kind:0,ordinal:1,link:nil,minutes:300,used:90,
        observed:now,reset:now+3600,now:now)
      XCTAssertEqual(standalone?.forecast?.text,"Budget 10 pp/h")
      XCTAssertEqual(GlanceForecast.window(single,at:now)?.text,"Budget 10 pp/h")
      let early = try XCTUnwrap(QuotaPace.estimate([reading(88,120)],through:last,at:now))
      XCTAssertEqual(early.state,"insufficient")
      XCTAssertEqual(early.earlySeconds,600)
      XCTAssertEqual(GlanceForecast.window(early,at:now)?.text,"Early ≈10m left")
      XCTAssertNil(early.remainingSeconds)
      XCTAssertNil(GlanceForecast.window(early,at:early.validUntil))
      let mature = try XCTUnwrap(QuotaPace.estimate([reading(80,900)],through:last,at:now))
      XCTAssertEqual(GlanceForecast.window(mature,at:now)?.text,"≈15m left")
      let refill = try XCTUnwrap(QuotaPace.estimate([last],through:reading(12,-1),at:now+1))
      XCTAssertNil(refill.earlySeconds)
      XCTAssertFalse(try XCTUnwrap(GlanceForecast.window(refill,at:now+1)).warning)
      let sameTimeNewBalance = GlanceWindow(host:"@local",kind:0,ordinal:1,link:nil,minutes:300,used:8,
        observed:last.time,reset:last.reset,now:now,pace:mature)
      XCTAssertNil(sameTimeNewBalance?.forecast)
    }
  }
}
