import Foundation
import XCTest
@testable import AgentMeterEngine

final class CacheCoverageTests: IndexFixture {
  func testSessionModelAndTimeWindowsUseReportedCountsOnly() throws {
    try isolated { _ in
      let clock = midnight(now) + 12 * 3600
      let h = History()
      h.tick(clock)
      let unknown = Counts(fresh:30)
      let zero = Counts(fresh:30,telemetry:["cache-observed":1])
      let positive = Counts(fresh:30,cached:12)
      func add(_ id:String,_ ago:Int,_ c:Counts,_ model:String = "shared") {
        h.record(id,0,model,"CX-unit",clock-ago,c)
      }
      add("previous-day",86400,unknown)
      add("past-5h",18001,positive)
      add("old-complete",18000,zero)
      add("unknown",140,unknown)
      add("read",68,positive)
      add("read",68,positive)
      add("zero",62,zero,"other")
      add("current-minute",0,positive)
      XCTAssertTrue(h.pending.allSatisfy { $0.1.counts.cacheCoverage == nil })
      let view = h.snapshot()
      let meter = view.meter
      XCTAssertEqual(meter.week[0].cacheCoverage,CacheCoverage(known:5,records:7))
      XCTAssertEqual(meter.today[0].cacheCoverage,CacheCoverage(known:5,records:6))
      XCTAssertEqual(meter.fiveHourTokens?[0].cacheCoverage,CacheCoverage(known:3,records:4))
      XCTAssertEqual(meter.fiveHourTokens?[0].cacheReading.label,"12*")
      XCTAssertEqual(meter.models["CX shared"]?.cacheReading.label,"36*")
      XCTAssertEqual(meter.models["CX other"]?.cacheReading.label,"0")
      XCTAssertEqual(meter.cacheReads(0).label,"36*")
      XCTAssertEqual(meter.cacheReads().label,"36*")
      XCTAssertEqual(meter.cacheReads(1).label,"—")
      XCTAssertTrue(meter.providerPreview(0).contains("36* cache reads"))
      XCTAssertTrue(meter.providerPreview(1).contains("— cache reads"))
      let agent = try XCTUnwrap(meter.recent.first)
      XCTAssertEqual(agent.counts.cacheCoverage,meter.today[0].cacheCoverage)
      XCTAssertEqual(agent.last15m?.cacheCoverage,CacheCoverage(known:3,records:4))
      XCTAssertEqual(agent.models15m?["shared"]?.cacheCoverage,CacheCoverage(known:2,records:3))
      let activity = try XCTUnwrap(view.activity[agent.id])
      XCTAssertNil(activity.minutes[clock/60-3]?.cacheReading.value)
      XCTAssertEqual(activity.minutes[clock/60-2]?.cacheCoverage,CacheCoverage(known:2,records:2))
      XCTAssertEqual(activity.byModel["other"]?.cacheReading.label,"0")
      XCTAssertEqual(activity.byModel["shared"]?.cacheReading.label,"24*")
      let decoded = try JSONDecoder().decode(Meter.self,from:JSONEncoder().encode(meter))
      XCTAssertEqual(decoded.week[0].cacheCoverage,meter.week[0].cacheCoverage)
      h.tick(midnight(clock,1))
      let next = h.snapshot().meter
      XCTAssertNil(next.cacheReads().value)
      XCTAssertEqual(next.week[0].cacheCoverage,meter.week[0].cacheCoverage)
    }
  }

  func testLegacyAggregationDoesNotAssumeZerosOrInventDenominators() throws {
    let legacy = try JSONDecoder().decode(Counts.self,from:Data(#"{"fresh":40,"cached":0,"output":10}"#.utf8))
    XCTAssertNil(legacy.cacheCoverage)
    XCTAssertEqual(legacy.cacheReading.label,"—")
    XCTAssertFalse(String(decoding:try JSONEncoder().encode(legacy),as:UTF8.self).contains("cacheCoverage"))
    let subtotal = Counts(fresh:10,cached:42)
    XCTAssertEqual(subtotal.cacheReading.label,"42*")
    let observed = Counts(fresh:1,telemetry:["cache-observed":1]).withCacheObservation()
    for all in [[subtotal,observed],[observed,subtotal]] {
      let total = sum(all)
      XCTAssertEqual(total.cached,42)
      XCTAssertNil(total.cacheCoverage)
      XCTAssertEqual(total.cacheReading.label,"42*")
    }
    XCTAssertEqual(sum([Counts(),observed,Counts()]).cacheReading.label,"0")
    XCTAssertEqual(CacheReading(0,known:1,records:2).label,"0*")
    XCTAssertNil(CacheReading(0,known:0,records:3).value)
    XCTAssertNil(CacheReading(2,known:4,records:3).value)
    XCTAssertEqual(CacheReading(20_000,known:4,records:5).compactLabel,compact(20_000)+"*")
  }
}
