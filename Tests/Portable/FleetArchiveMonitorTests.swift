import Foundation
import XCTest
@testable import AgentMeterEngine

/// Exercise the reporter and the controller's strict projection without
/// starting a real watcher, provider, network connection or dashboard.
final class FleetArchiveMonitorTests: IndexFixture {
  private func inspect(_ arguments:[String], at clock:Int) throws -> ObjectMap {
    let options = try FleetControlCommand.Options(["inspect","studio"] + arguments)
    let query = try FleetToolQuery(options,now:clock)
    let raw = try FleetToolReports.export(query,now:clock,key:[UInt8](repeating:0x45,count:32))
    let wire = try JSONSerialization.data(withJSONObject:raw)
    let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with:wire) as? ObjectMap)
    let verified = try FleetToolReports.checked(query,decoded,at:clock)
    var display = FleetToolDisplay(query:query,result:verified)
    let page = display.render(stale:verified["stale"] as? Bool == true,platform:"Linux")
    let text = String(decoding:try JSONSerialization.data(withJSONObject:[page,verified]),as:UTF8.self)
    XCTAssertFalse(text.contains("private-"))
    XCTAssertFalse(text.contains(home.path))
    if verified["sampleSource"] as? String == "archive" {
      let notes = try XCTUnwrap(page["notes"] as? [String])
      XCTAssertTrue(notes.contains { $0.contains("Recorded usage") })
    }
    return verified
  }

  func testWatcherWithoutDashboardServesUsageWithoutScanning() throws {
    try isolated { _ in
      let clock = midnight(now) + 6*3600+5
      let file = sources[0].url.appendingPathComponent("private-session.jsonl")
      try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
      func line(_ t:Int,_ input:Int) throws -> Data {
        let usage = ["input_tokens":input,"cached_input_tokens":0,"output_tokens":5]
        let payload:ObjectMap = ["response_id":"private-\(t)","model":"private-model","usage":usage]
        let row:ObjectMap = ["type":"token_usage_record","payload":payload,
                             "timestamp":ISO8601DateFormatter().string(from:dateAt(t))]
        return try JSONSerialization.data(withJSONObject:row) + Data([10])
      }
      let records = try line(clock-65,70) + line(clock-2,10)
      try records.write(to:file)
      XCTAssertThrowsError(try inspect(["history"],at:clock))
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
      for t in [clock,clock+120] {
        let reply = FleetSync.observe(FleetFixtures.impact(t).load,now:t)
        XCTAssertEqual(reply["state"] as? String,"recorded")
        XCTAssertEqual(reply["partial"] as? Bool,false)
      }
      let at = clock+123
      let db = try Archive(resolveSessions:false)
      XCTAssertEqual(try db.settings()["lastIndexed"],clock)
      XCTAssertEqual(try db.settings()["lastSampledIndex"],clock+120)
      let generation = try db.generation(), cursors = try db.positions()
      try (records + line(at-1,999)).write(to:file)
      let history = try inspect(["history","--by","1m","--details"],at:at)
      XCTAssertEqual(history["sampleSource"] as? String,"archive")
      XCTAssertEqual(history["asOf"] as? Int,clock+120)
      XCTAssertEqual(history["stale"] as? Bool,false)
      XCTAssertEqual(history["until"] as? Int,at+1)
      let buckets = try XCTUnwrap(history["rows"] as? [ObjectMap])
      XCTAssertEqual(buckets.compactMap { $0["total"] as? Int },[15,75])
      XCTAssertEqual(buckets.compactMap { $0["counts"] as? [Int] },[[15],[75]])
      let coverage = try XCTUnwrap(history["coverage"] as? ObjectMap)
      XCTAssertEqual(coverage["buckets"] as? Int,60)
      XCTAssertEqual(coverage["emptyBuckets"] as? Int,58)
      XCTAssertEqual(coverage["lastEvent"] as? Int,clock-2)
      XCTAssertEqual(coverage["lastSampledIndex"] as? Int,clock+120)
      let columns = try XCTUnwrap(history["keys"] as? [String])
      XCTAssertEqual(columns.count,1)
      XCTAssertTrue(columns.allSatisfy(FleetID.valid))
      let tokens = try inspect(["tokens"],at:at)
      let today = try XCTUnwrap(tokens["today"] as? ObjectMap)
      XCTAssertEqual(today["total"] as? Int,90)
      XCTAssertEqual(today["cacheKnown"] as? Int,2)
      XCTAssertEqual(today["cachePct"] as? Double,0)
      XCTAssertEqual(tokens["projectedHour"] as? Int,90)
      XCTAssertEqual((tokens["rows"] as? [ObjectMap])?.first?["key"] as? String,columns.first)
      let summary = try inspect(["summary"],at:at)
      XCTAssertEqual(summary["totalToday"] as? Int,90)
      XCTAssertEqual(summary["perMinute"] as? Int,6)
      XCTAssertEqual(summary["partial"] as? Bool,true)
      for field in ["estimatedAgents","busy","recentCount"] { XCTAssertTrue(summary[field] is NSNull) }
      XCTAssertEqual((summary["validLimits"] as? [ObjectMap])?.count,0)
      for name in ["agents","brief","claude","resets","alerts"] {
        XCTAssertThrowsError(try inspect([name],at:at))
      }
      XCTAssertThrowsError(try MonitorCommand.run("summary",["--compact","--json"],now:at))
      XCTAssertEqual(try db.generation(),generation)
      XCTAssertEqual(try db.positions(),cursors)
      XCTAssertFalse(fm.fileExists(atPath:cache.path))
      XCTAssertFalse(fm.fileExists(atPath:Timeline.file.path))
      XCTAssertFalse(fm.fileExists(atPath:Impact.file.path))
    }
  }

  func testStalePriorDayOrSkewedMetersNeverMoveTheArchiveWindow() throws {
    try isolated { _ in
      let clock = midnight(now)+8
      let db = try Archive(write:true)
      try db.save([("past",event(clock-60,count:15)),("today",event(clock-2,count:33)),
                   ("later",event(clock+1,count:999))],changes:[:],samples:[],index:IndexResult(now:clock))
      func meter(_ stamp:Int) throws {
        let h = History()
        h.tick(stamp)
        h.record("private-response",0,"private-model","CX-private-session",stamp,Counts(fresh:111))
        h.turn("CX-private-session",0,stamp,true)
        h.observe(Sample(provider:0,minutes:300,used:50,reset:clock+720,time:stamp))
        try JSONEncoder().encode(h.snapshot().meter).write(to:cache)
      }
      for stamp in [clock-600,clock-10,clock+6] {
        try meter(stamp)
        let original = try Data(contentsOf:cache)
        let history = try inspect(["history","--by","1d"],at:clock)
        XCTAssertEqual((history["rows"] as? [ObjectMap])?.compactMap { $0["total"] as? Int },[33,15])
        let tokens = try inspect(["tokens"],at:clock)
        XCTAssertEqual((tokens["today"] as? ObjectMap)?["total"] as? Int,33)
        XCTAssertEqual((tokens["week"] as? ObjectMap)?["total"] as? Int,48)
        XCTAssertEqual(tokens["projectedHour"] as? Int,15)
        let summary = try inspect(["summary"],at:clock)
        XCTAssertEqual(summary["sampleSource"] as? String,"archive")
        XCTAssertEqual(summary["asOf"] as? Int,clock)
        XCTAssertTrue(summary["busy"] is NSNull)
        XCTAssertEqual((summary["validLimits"] as? [ObjectMap])?.count,0)
        XCTAssertEqual(try Data(contentsOf:cache),original)
      }
      try meter(clock)
      let current = try inspect(["summary"],at:clock)
      XCTAssertEqual(current["sampleSource"] as? String,"dashboard")
      XCTAssertEqual(current["totalToday"] as? Int,111)
      XCTAssertEqual(current["busy"] as? Int,1)
    }
  }

  func testLegacyStaleIncompleteAndEmptyIndexesNeverInventFreshness() throws {
    try isolated { _ in
      let clock = midnight(now)+3600
      let db = try Archive(write:true)
      try db.save([("old",event(clock-300,count:20))],changes:[:],samples:[FleetFixtures.impact(clock).load])
      let old = try inspect(["tokens"],at:clock)
      XCTAssertEqual(old["asOf"] as? Int,clock-300)
      XCTAssertEqual(old["stale"] as? Bool,true)
      XCTAssertEqual((old["today"] as? ObjectMap)?["total"] as? Int,20)
      XCTAssertTrue(old["projectedHour"] is NSNull)
      try db.saveCoverage(IndexResult(now:clock-180),changed:true)
      let stale = try inspect(["summary"],at:clock)
      XCTAssertEqual(stale["asOf"] as? Int,clock-180)
      XCTAssertTrue(stale["perMinute"] is NSNull)
      // A Qt hub has already imported usage at this exact capture.
      let paired = FleetFixtures.impact(clock+60).load
      XCTAssertEqual(FleetSync.observe(paired,now:clock+60,indexedPartial:false)["state"] as? String,"recorded")
      XCTAssertEqual(try inspect(["tokens"],at:clock+60)["asOf"] as? Int,clock+60)
      try db.save([],changes:[:],samples:[FleetFixtures.impact(clock+120).load],
                  index:IndexResult(now:clock+120,localOnly:true))
      XCTAssertEqual(try db.settings()["lastSampledIndex"],clock+60)
      var partial = IndexResult(now:clock+180)
      partial.unfinished = 1
      try db.save([],changes:[:],samples:[FleetFixtures.impact(clock+180).load],index:partial)
      let incomplete = try inspect(["tokens"],at:clock+180)
      XCTAssertEqual(incomplete["partial"] as? Bool,true)
      XCTAssertTrue(incomplete["projectedHour"] is NSNull)
      let next = try inspect(["tokens"],at:clock+86400)
      XCTAssertTrue((next["today"] as? ObjectMap)?["total"] is NSNull)
      XCTAssertEqual((next["week"] as? ObjectMap)?["total"] as? Int,20)
      let absent = try inspect(["history","--by","1m"],at:clock+86400)
      XCTAssertEqual((absent["rows"] as? [ObjectMap])?.count,0)
      XCTAssertEqual(absent["partial"] as? Bool,true)
    }
  }
}
