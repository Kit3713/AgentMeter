import Foundation
import XCTest
@testable import AgentMeterEngine

final class CacheObservationTests: IndexFixture {
  func testUnknownZeroAndMixedCoverageAcrossQueriesAndDashboard() throws {
    try isolated { _ in
      let t = midnight(now) + 12 * 3600
      let history = History()
      history.tick(t)
      let missing = Counts(fresh:100,output:1)
      let zero = Counts(fresh:100,output:1,telemetry:["cache-observed":1])
      let read = Counts(fresh:10,cached:90,output:1)
      history.record("unknown",0,"unknown","CX-missing",t-2,missing)
      XCTAssertEqual(history.snapshot().meter.cacheHitLabel(),"—")
      history.record("zero",1,"zero","CC-zero",t-1,zero)
      XCTAssertEqual(history.snapshot().meter.cacheHitLabel(1),"0.0%")
      history.record("known",0,"known","CX-known",t,read)
      let meter = history.snapshot().meter
      XCTAssertEqual(meter.cacheHitLabel(),"30.0%*")
      XCTAssertEqual(meter.cacheHitLabel(0),"45.0%*")
      XCTAssertEqual(meter.cacheKnownToday?.prefix(2),[1,1])
      let copy = try JSONDecoder().decode(Meter.self,from:JSONEncoder().encode(meter))
      XCTAssertEqual(copy.cacheHitLabel(),"30.0%*")
      history.tick(midnight(t,1))
      XCTAssertEqual(history.snapshot().meter.cacheHitLabel(),"—")

      let db = try Archive(write:true)
      try db.save(history.pending,changes:[:],samples:[])
      let command = ["query","--metric","cache-rate","--by","model","--json"]
      let query = try EngineRouter.query(command,now:t)
      let rows = try XCTUnwrap(query["rows"] as? [ObjectMap])
      let unknown = try XCTUnwrap(rows.first { $0["key"] as? String == "unknown" })
      XCTAssertTrue(unknown["value"] is NSNull)
      XCTAssertEqual(unknown["known"] as? Int,0)
      let observed = try XCTUnwrap(rows.first { $0["key"] as? String == "zero" })
      XCTAssertEqual(observed["value"] as? Int,0)
      XCTAssertEqual(observed["known"] as? Int,1)
      let details = try EngineRouter.query(command + ["--details"],now:t)
      let overall = try XCTUnwrap(details["overall"] as? ObjectMap)
      XCTAssertEqual(overall["cachePct"] as? Double,30)
      XCTAssertEqual(overall["cacheKnown"] as? Int,2)
      XCTAssertEqual(overall["records"] as? Int,3)
      let analytics = try EngineRouter.query(["analytics","--metric","cache-rate","--since","today"],now:t)
      let summary = try XCTUnwrap(analytics["overall"] as? ObjectMap)
      XCTAssertEqual(summary["state"] as? String,"partial")
      XCTAssertEqual(summary["known"] as? Int,2)
      XCTAssertEqual(summary["value"] as? Int,30)
      var first = Report.Values(), second = Report.Values()
      first.add(missing)
      second.add(missing)
      second.add(read)
      let pair = try XCTUnwrap(first.comparison(with:second).first { $0.key == "cachePct" })
      XCTAssertNil(pair.left)
      XCTAssertEqual(pair.leftSamples,0)
      XCTAssertEqual(pair.right,45)
      XCTAssertEqual(pair.rightSamples,1)
    }
  }

  func testCacheDropRequiresCompleteMeasurementsInBothWindows() throws {
    try isolated { _ in
      let h = History(), t = midnight(now) + 12 * 3600
      h.tick(t)
      for id in ["missing","partial-before","partial-after","zero"] {
        h.record("prior-"+id,0,"model",id,t-1_000,Counts(fresh:1_000,cached:19_000))
        let reported = id == "missing" ? nil : ["cache-observed":1]
        h.record("recent-"+id,0,"model",id,t-30,Counts(fresh:20_000,telemetry:reported))
      }
      h.record("early",0,"model","partial-before",t-1_100,Counts(fresh:1))
      h.record("late",0,"model","partial-after",t-9,Counts(fresh:1))
      for fast in [false,true] {
        let alerts = h.snapshot(activityOnly:fast).meter.recent.filter { $0.review?.flagged == true }
        XCTAssertEqual(alerts.map(\.id),["zero"])
        XCTAssertEqual(alerts.first?.review?.cacheBeforePct,95)
        XCTAssertEqual(alerts.first?.review?.cacheAfterPct,0)
      }
    }
  }

  func testFleetSnapshotDoesNotTurnAMissingCacheSampleIntoZero() throws {
    try isolated { _ in
      let h = History(), t = midnight(now) + 12 * 3600
      h.tick(t)
      h.record("unknown",0,"unknown","CX-missing",t,Counts(fresh:100))
      h.record("zero",1,"zero","CC-zero",t,Counts(fresh:100,telemetry:["cache-observed":1]))
      let load = Load(t:t,seconds:5,cores:8,physical:1234,systemCPU:40,swap:nil,thermal:"Unknown",
                      diskRead:nil,diskWrite:nil,direct:nil,children:nil,other:nil,visible:1,sampled:0)
      let sample = Impact(load:load,rows:[],notes:[])
      var report = MachineReport(name:"fixture",platform:"Linux",sample:sample)
      report.capture(sample,h.snapshot().meter,true)
      let providers = try XCTUnwrap(report.readings?["usage"])
      XCTAssertEqual(providers.count,2)
      XCTAssertNil(providers.first { $0.tool == "Codex" }?.values["cachePct"])
      XCTAssertEqual(providers.first { $0.tool == "Claude" }?.values["cachePct"],0)
      let models = try XCTUnwrap(report.readings?["models"])
      XCTAssertNil(models.first { $0.model == "unknown" }?.values["cachePct"])
    }
  }
}
