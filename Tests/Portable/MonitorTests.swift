import Foundation
import XCTest
@testable import AgentMeterEngine

final class MonitorTests: IndexFixture {
  func testLiveAndScannedHistoryAcrossMidnightIncludingBackfill() throws {
    try isolated { _ in
      let clock = midnight(now) + 178
      let db = try Archive(write:true)
      let day = midnight(clock)
      let before = day-30
      try db.save([("past",event(midnight(clock,-6)+60,count:200)),
                   ("previous",event(before,count:20)),
                   ("already",event(day+4,count:30)),
                   ("last",event(day+110,count:10)),
                   ("next",event(clock+1,count:7))],changes:[:],samples:[])
      let session = DesktopSession()
      func project(_ at:Int) throws -> ObjectMap {
        try session.project(["now":at,"from":day,"until":at+1,"live":true,"collect":true,
                             "unlimited":true,"cores":8],owner:nil,visitor:{ _,_ in })
      }
      let first = try project(clock)
      let m = try XCTUnwrap(first["meter"] as? ObjectMap)
      let week = try XCTUnwrap(m["week"] as? [ObjectMap])
      XCTAssertEqual(week[0]["fresh"] as? Int,260)
      XCTAssertEqual(m["projectedHour"] as? Int,60)
      let summary = try EngineRouter.query(["summary","--compact","--json"],now:clock)
      XCTAssertEqual(summary["totalToday"] as? Int,40)
      let minutes = try EngineRouter.query(["history","1m","--json"],now:clock)
      let rows = try XCTUnwrap(minutes["rows"] as? [ObjectMap])
      XCTAssertEqual(rows.compactMap { $0["total"] as? Int }.reduce(0,+),60)
      XCTAssertEqual(rows.first?["start"] as? Int,clock-clock%60)
      let live = try EngineRouter.query(["tokens","--json"],now:clock)
      let scanned = try EngineRouter.query(["tokens","--scan","--json"],now:clock)
      for value in [live,scanned] {
        XCTAssertEqual((value["week"] as? ObjectMap)?["total"] as? Int,260)
        XCTAssertEqual((value["today"] as? ObjectMap)?["total"] as? Int,40)
        XCTAssertEqual(value["projectedHour"] as? Int,60)
      }
      for args in [["tokens"],["summary"]] {
        let output = try EngineRouter.output(args,result:EngineRouter.query(args,now:clock))
        XCTAssertTrue(output.contains("previous hour 60"))
        XCTAssertFalse(output.contains("next hour"))
      }
      let arrived = try project(clock+1)
      let changed = try XCTUnwrap(arrived["meter"] as? ObjectMap)
      XCTAssertEqual((changed["today"] as? [ObjectMap])?.first?["fresh"] as? Int,47)
      try db.save([("late",event(before-60,count:3))],changes:[:],samples:[])
      let backfill = try project(clock+18)
      let updated = try XCTUnwrap(backfill["meter"] as? ObjectMap)
      XCTAssertEqual((updated["week"] as? [ObjectMap])?.first?["fresh"] as? Int,270)
      XCTAssertEqual((updated["today"] as? [ObjectMap])?.first?["fresh"] as? Int,47)
      XCTAssertEqual(updated["projectedHour"] as? Int,70)
      let latest = try EngineRouter.query(["history","1d","--json"],now:clock+18)
      XCTAssertEqual((latest["rows"] as? [ObjectMap])?.compactMap { $0["total"] as? Int },[47,23,0,0,0,0,200])
    }
  }

  func testCrossingMidnightCannotRelabelTodaysCountsWhileSnapshotStillFresh() throws {
    try isolated { _ in
      let end = midnight(now)
      let h = History()
      h.tick(end-1)
      h.record("fixture",0,"model","CX-session",end-1,Counts(fresh:105))
      try JSONEncoder().encode(h.snapshot().meter).write(to:cache)
      for verb in ["summary","-q"] {
        let result = try EngineRouter.query([verb,"--json"],now:end+1)
        XCTAssertTrue(result["totalToday"] is NSNull)
        XCTAssertTrue(result["busy"] is NSNull)
        XCTAssertEqual(result["stale"] as? Bool,true)
      }
      for verb in ["tokens","agents","brief","history","claude"] {
        XCTAssertThrowsError(try EngineRouter.query([verb,"--json"],now:end+1))
      }
    }
  }

  func testStaleAndSkewedSnapshotsNeverSignalLiveActivityOrQuota() throws {
    try isolated { _ in
      let h = History()
      h.tick(now)
      h.observe(Sample(provider:0,minutes:300,used:98,reset:now+600,time:now))
      h.turn("CX-run",0,now,true)
      try JSONEncoder().encode(h.snapshot().meter).write(to:cache)
      let valid = try EngineRouter.query(["-q","--json"],now:now+90)
      XCTAssertEqual(valid["busy"] as? Int,1)
      XCTAssertEqual((valid["validLimits"] as? [ObjectMap])?.count,1)
      for at in [now-6,now+91] {
        let response = try EngineRouter.command(["-q","--json"],now:at)
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(response.0.utf8)) as? ObjectMap)
        XCTAssertEqual(response.1,2)
        XCTAssertTrue(decoded["busy"] is NSNull)
        XCTAssertTrue(decoded["estimatedAgents"] is NSNull)
        XCTAssertEqual(decoded["stale"] as? Bool,true)
        XCTAssertEqual((decoded["validLimits"] as? [ObjectMap])?.count,0)
        for verb in ["agents","brief","resets","claude"] {
          XCTAssertThrowsError(try EngineRouter.command([verb,"--json"],now:at)) { e in
            XCTAssertEqual((e as? EngineFailure)?.code,2)
          }
        }
      }
    }
  }

  func testCompactFilteringAndNoLocalRuntimeAsAgent() throws {
    try isolated { _ in
      let h = History()
      h.tick(now)
      h.record("usage",5,"local runtime","P01-runtime",now,Counts(fresh:99))
      h.record("response",0,"fast","CX-b",now,Counts(fresh:10))
      h.record("second",0,"fast","CX-a",now,Counts(fresh:6))
      var meter = h.snapshot().meter
      meter.waiting = [Agent(signal:"Waiting for permission",processID:801,id:"CC-wait",provider:1,model:"opus",last:now)]
      try JSONEncoder().encode(meter).write(to:cache)
      let args = ["agents","--json","--compact","--limit","1","--filter","fast"]
      let result = try EngineRouter.query(args,now:now)
      let sessions = try XCTUnwrap(result["sessions"] as? [ObjectMap])
      XCTAssertEqual(result["matches"] as? Int,2)
      XCTAssertEqual(result["recentOnly"] as? Int,2)
      XCTAssertEqual(result["truncated"] as? Bool,true)
      XCTAssertEqual(sessions.count,1)
      XCTAssertEqual(sessions[0]["id"] as? String,"CX-a")
      XCTAssertNil(sessions[0]["processID"])
      let waiting = try EngineRouter.query(["agents","--json","--view","waiting","--compact"],now:now)
      let one = try XCTUnwrap((waiting["sessions"] as? [ObjectMap])?.first)
      XCTAssertEqual(one["state"] as? String,"waiting")
      XCTAssertNil(one["processID"])
      let tokens = try EngineRouter.query(["tokens","--json"],now:now)
      XCTAssertEqual((tokens["today"] as? ObjectMap)?["total"] as? Int,115)
      for extra in [["--limit","-1"],["--limit","5"],["--filter","x"],["--view","today"],["--json"]] {
        XCTAssertThrowsError(try EngineRouter.query(args+extra,now:now))
      }
    }
  }

  func testBadSnapshotDoesNotIndexUnknownProfiles() throws {
    try isolated { _ in
      var meter = History().snapshot().meter
      meter.waiting = [Agent(id:"bad",provider:sources.count,model:"m",last:now)]
      try JSONEncoder().encode(meter).write(to:cache)
      XCTAssertThrowsError(try EngineRouter.query(["agents","--json","--view","waiting"],now:now))
      meter.waiting = []
      meter.profileKeys = keys.reversed()
      try JSONEncoder().encode(meter).write(to:cache)
      XCTAssertThrowsError(try EngineRouter.query(["tokens"],now:now))
    }
  }

  func testTimelineRefreshOnSameMinuteAppendAndIdleMinuteChange() throws {
    try isolated { _ in
      let h = History()
      let t = now-now%60+1
      h.tick(t)
      _ = h.snapshot()
      h.record("sample",0,"m","CX-a",t,Counts(fresh:9))
      XCTAssertEqual(h.snapshot(reuseTimeline:true).time.rows("1m").first?.total,9)
      h.tick(t+60)
      let next = h.snapshot(reuseTimeline:true).time.rows("1m")
      XCTAssertEqual(next.first?.total,0)
      XCTAssertEqual(next[1].total,9)
    }
  }

  func testPriceCorrectionRebuildsWithoutDuplicateRecords() throws {
    try isolated { _ in
      let price = PriceBook.historyFile
      try fm.createDirectory(at:price.deletingLastPathComponent(),withIntermediateDirectories:true)
      func revise(_ amount:Int) throws -> PriceBook.Snapshot {
        try Data(#"{"schema":1,"revisions":[{"effective":1,"id":"test","rates":{"example":[\#(amount),2,2,2,2,-1,1,1]}}]}"#.utf8).write(to:price)
        return PriceBook.Snapshot(home:home)
      }
      let first = try revise(2)
      XCTAssertTrue(first.matches(try revise(2)))
      XCTAssertFalse(first.matches(try revise(4)))
      try Data("invalid".utf8).write(to:price)
      XCTAssertFalse(first.matches(PriceBook.Snapshot(home:home)))
    }
  }
}
