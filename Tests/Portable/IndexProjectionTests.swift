import Foundation
import XCTest
@testable import AgentMeterEngine

final class IndexProjectionTests: IndexFixture {
  func testDashboardHistoryKeepsTheLiveWriterAndReadsItsCoverage() throws {
    try isolated { _ in
      let range:ObjectMap = ["now":now,"from":now-600,"until":now+1,"cores":2,"archiveOnly":true]
      func cached(_ options:ObjectMap) throws -> ObjectMap {
        let result = try DesktopSession().project(options,owner:nil,visitor:{ _,_ in })
        XCTAssertNil(result["meter"])
        return try XCTUnwrap(result["index"] as? ObjectMap)
      }
      // Reading a date selection cannot create an empty archive or ingest logs.
      XCTAssertThrowsError(try cached(range))
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
      let writer = try Archive(write:true)
      try writer.save([("committed",event(now-20))],changes:["pending":9],samples:[])
      let generation = try writer.generation()
      XCTAssertEqual(try cached(range)["partial"] as? Bool,true)
      var state = IndexResult(now:now-2)
      state.unfinished = 1
      try writer.saveCoverage(state,changed:true)
      try IndexLease.withWriter(Archive.file) {
        let view = try cached(range)
        XCTAssertEqual(view["archiveOnly"] as? Bool,true)
        XCTAssertEqual(view["generation"] as? Int,generation)
        XCTAssertEqual(view["unfinished"] as? Int,1)
        XCTAssertEqual(view["partial"] as? Bool,true)
        XCTAssertEqual(view["lastIndexed"] as? Int,now-2)
        XCTAssertEqual(view["lastEvent"] as? Int,now-20)
        XCTAssertNil(view["files"])
        XCTAssertNil(view["busy"])
      }
      XCTAssertEqual(try writer.positions()["pending"],9)
      XCTAssertEqual(try writer.generation(),generation)
      XCTAssertFalse(fm.fileExists(atPath:cache.path))
      for key in ["collect","live","localOnly"] {
        var incompatible = range
        incompatible[key] = true
        XCTAssertThrowsError(try cached(incompatible))
      }
    }
  }

  private func json<T:Encodable>(_ value:T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try encoder.encode(value)
  }

  func testActivityProjectionMatchesNativeTotalsAndPreservesQuietSessions() throws {
    try isolated { _ in
      let h = History()
      let clock = midnight(now) + 12*3600
      h.tick(clock)
      for n in 0..<2_000 {
        h.record("old\(n)",0,"model","CX-old\(n)",clock-7_200,Counts(fresh:1))
      }
      h.name("CX-old0","Quiet folder")
      h.record("latest",0,"model","CX-live",clock-3,Counts(fresh:17))
      h.record("child",1,"second","CC-parent",clock-4_000,Counts(fresh:2))
      h.child("CC-parent","helper",clock-6,"second")
      h.turn("CX-busy",0,clock-3_900,true,id:"long")
      h.turn("CX-done",0,clock-30,false,id:"done")
      h.record("edge",0,"model","CX-boundary",clock-1_800,Counts(fresh:11))
      h.record("review",1,"second","CC-review",clock-240,Counts(fresh:7,telemetry:["finish-code":5]))
      let all = h.snapshot()
      let fast = h.snapshot(reuseTimeline:true,activityOnly:true)
      let expected = all.agents.filter { $0.running || $0.last >= clock-1_800 || $0.review?.flagged == true }
      XCTAssertEqual(try json(fast.meter),try json(all.meter))
      XCTAssertEqual(try json(fast.agents),try json(expected))
      XCTAssertEqual(try json(fast.time),try json(all.time))
      XCTAssertTrue(fast.agents.contains { $0.id == "CC-parent" && $0.children?.first?.id == "helper" })
      XCTAssertTrue(fast.agents.contains { $0.id == "CX-busy" && $0.running })
      XCTAssertFalse(fast.agents.contains { $0.id == "CX-old0" })
      XCTAssertEqual(h.names["CX-old0"],"Quiet folder")
      XCTAssertEqual(try json(h.snapshot().agents),try json(all.agents))
      h.record("late",0,"model","CX-old0",clock-1,Counts(fresh:3))
      let returned = h.snapshot(activityOnly:true).agents.first { $0.id == "CX-old0" }
      XCTAssertEqual(returned?.counts.total,4)
    }
  }

  func testQuietTitlesDoNotChangeWaitingOrInterruptedSignals() throws {
    try isolated { _ in
      let clock = midnight(now) + 12*3600
      let db = try Archive(write:true)
      let turn = ExecutionTurn(source:0,session:"CX-stopped",key:try XCTUnwrap(ExecutionTurn.key("demo")),
                               started:clock-90,ended:clock-5,aborted:true)
      try db.save([("title",event(clock-6_000,session:"CX-title")),
                   ("missing",event(clock-5_000,session:"CX-missing")),
                   ("wait",event(clock-4_000,source:1,session:"CC-approve")),
                   ("done",event(clock-12,session:"CX-stopped"))],
                  changes:[:],samples:[],names:["CX-title":"Quiet folder"],turns:[turn])
      let session = DesktopSession()
      let process:ObjectMap = ["name":"claude","provider":"Claude","pid":101,"born":"12345"]
      let signal:ObjectMap = ["key":"CC","session":"approve","pid":101,"at":clock-10,
                              "verified":true,"status":"waiting_for_permission"]
      let reply = try session.project(["now":clock,"from":midnight(clock),"until":clock+1,
        "live":true,"unlimited":true,"cores":2,"signals":[signal],"impact":["processes":[process]]],
        owner:nil,visitor:{ _,_ in })
      let titles = try XCTUnwrap(reply["sessionNames"] as? [String:[String:String]])
      XCTAssertEqual(titles,["Codex":["title":"Quiet folder"]])
      let active = try XCTUnwrap(reply["active"] as? [ObjectMap])
      XCTAssertEqual(active.compactMap { $0["id"] as? String },["stopped"])
      XCTAssertEqual(active.first?["ended"] as? Bool,true)
      XCTAssertEqual(active.first?["busy"] as? Bool,false)
      let meter = try XCTUnwrap(reply["meter"] as? ObjectMap)
      let waiting = try XCTUnwrap(meter["waiting"] as? [ObjectMap])
      XCTAssertEqual(waiting.first?["id"] as? String,"CC-approve")
      XCTAssertEqual(waiting.first?["signal"] as? String,"Waiting for permission")
    }
  }

  func testLaterAppendCannotHideAnEarlierDeferredEvent() throws {
    try isolated { _ in
      let start = midnight(now)
      let clock = start + 12*3600 + 5
      let session = DesktopSession()
      let db = try Archive(write:true)
      func total(_ at:Int) throws -> Int {
        let result = try session.project(["now":at,"from":start,"until":at+1,
          "live":true,"unlimited":true,"cores":2],owner:nil,visitor:{ _,_ in })
        let meter = try XCTUnwrap(result["meter"] as? ObjectMap)
        return try XCTUnwrap((meter["today"] as? [ObjectMap])?.first?["fresh"] as? Int)
      }
      try db.save([("initial",event(clock-5,count:3)),("first",event(clock+12,count:5))],
                  changes:[:],samples:[])
      XCTAssertEqual(try total(clock),3)
      try db.save([("second",event(clock+75,count:7))],changes:[:],samples:[])
      XCTAssertEqual(try total(clock+4),3)
      XCTAssertEqual(try total(clock+12),8)
      XCTAssertEqual(try total(clock+75),15)
      XCTAssertEqual(try total(clock+76),15)
    }
  }
}
