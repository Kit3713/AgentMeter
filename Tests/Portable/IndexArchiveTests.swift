import Foundation
import XCTest
@testable import AgentMeterEngine

/// Every index path, including default CLI paths, belongs to the fixture.
class IndexFixture: XCTestCase {
  let now = 1_798_050_000
  func isolated(_ test:(URL) throws -> Void) throws {
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    try fm.createDirectory(at:dir,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:dir) }
    let local = dir.appendingPathComponent("Local Models",isDirectory:true)
    let list = Source.defaults + [
      Source(label:"Inference",key:"P01",kind:6,path:local.path,enabled:true)
    ]
    let context = EngineContext(home:dir,support:dir.appendingPathComponent("storage"),sources:list)
    try EngineContext.$active.withValue(context) {
      try ensureSupport()
      try test(dir)
    }
  }

  func event(_ t:Int, source:Int=0, session:String="CX-sample", count:Int=10) -> Fact {
    Fact(time:t,source:source,model:"demo",session:session,counts:Counts(fresh:count))
  }
  func facts(_ db:Archive, helpers:Bool = true, lab:Bool = true) throws -> [Fact] {
    var rows = [Fact]()
    try db.visit(0,now+1,helpers:helpers,lab:lab) { _,f in rows.append(f) }
    return rows
  }
  func invoke(_ args:String...) throws -> [String:Any] { try IndexCommand.run(args,now:now) }
}

final class IndexArchiveTests: IndexFixture {
  func testWALSnapshotAndExclusiveEnd() throws {
    try isolated { _ in
      let writer = try Archive(write:true)
      try writer.save([("a",event(now-1))],changes:["x":10],samples:[])
      let reader = try Archive()
      try reader.withSnapshot {
        let before = try reader.generation()
        XCTAssertEqual(try reader.eventCount(now-1,now,limit:3),1)
        try writer.save([("b",event(now))],changes:["x":20],samples:[])
        try reader.withSnapshot {
          XCTAssertEqual(try reader.eventCount(now-1,now+1,limit:10),1)
          XCTAssertEqual(try reader.positions()["x"],10)
          XCTAssertEqual(try reader.generation(),before)
        }
      }
      XCTAssertEqual(try reader.positions()["x"],20)
      XCTAssertEqual(try reader.eventCount(0,now+1,limit:10),2)
      XCTAssertEqual(try reader.eventCount(0,now+1,limit:1),1)
      XCTAssertEqual(try reader.eventCount(0,now+1,limit:0),0)
      XCTAssertEqual(try reader.eventCount(now-1,now,limit:10),1)
      XCTAssertEqual(try reader.coverage()["firstEvent"] as? Int,now-1)
      XCTAssertEqual(try reader.coverage()["lastEvent"] as? Int,now)
    }
  }

  func testCursorCommitFailsAtomicallyThenRetries() throws {
    try isolated { _ in
      let writer = try Archive(write:true)
      try writer.save([("original",event(now-2))],changes:["file":1],samples:[])
      let generation = try writer.generation()
      try writer.run("""
        CREATE TEMP TRIGGER simulate_interrupted_write BEFORE INSERT ON cursors
        BEGIN SELECT raise(ABORT,'fixture'); END;
        """)
      let new = event(now)
      XCTAssertThrowsError(try writer.save([("new",new)],changes:["file":2],samples:[]))
      let reader = try Archive()
      XCTAssertEqual(try reader.positions()["file"],1)
      XCTAssertEqual(try reader.generation(),generation)
      XCTAssertEqual(try facts(reader).count,1)
      try writer.run("DROP TRIGGER simulate_interrupted_write")
      try writer.save([("new",new),("new",new)],changes:["file":2],samples:[])
      XCTAssertEqual(try reader.positions()["file"],2)
      XCTAssertEqual(try facts(reader).count,2)
    }
  }

  func testWriterContentionKeepsCachedReads() throws {
    try isolated { _ in
      let db = try Archive(write:true)
      try db.save([("existing",event(now))],changes:[:],samples:[])
      try IndexLease.withWriter(Archive.file) {
        let update = try UsageIndex.update(now:now)
        XCTAssertTrue(update.busy && update.partial)
        XCTAssertEqual(update.generation,try db.generation())
        XCTAssertEqual(try facts(Archive()).count,1)
        XCTAssertThrowsError(try invoke("update")) { XCTAssertEqual(($0 as? EngineFailure)?.code,2) }
        XCTAssertThrowsError(try invoke("retention","--days","1","--apply"))
      }
      XCTAssertFalse(try UsageIndex.update(now:now).busy)
    }
  }

  func testSplitTurnsToolsAmbiguityAndUnknownFields() throws {
    try isolated { _ in
      let writer = try Archive(write:true)
      let turn = "0011223344556677"
      var response = event(now-5)
      response.turnKey = turn
      response.counts.telemetry = ["cache-observed":1]
      var helper = event(now-4,source:1,session:"CC-room")
      helper.counts.telemetry = ["tool-calls":1,"finish-code":3]
      let start = ExecutionTurn(source:0,session:"CX-sample",key:turn,started:now-10,ended:nil,aborted:false)
      let stop = ExecutionTurn(source:0,session:"CX-sample",key:turn,started:nil,ended:now-1,aborted:true)
      try writer.save([("r",response),("h",helper)],changes:[:],samples:[],
        toolCalls:[(1,"h",[1])],helperLinks:[(1,"h","CC-room","worker")],turns:[start])
      try writer.save([],changes:[:],samples:[],timings:[(0,"r",["turn-ms":90,"ttft-ms":0])],
        toolCalls:[(1,"h",[1,2])],helperLinks:[(1,"h","CC-room","different")],turns:[stop,start])
      let reader = try Archive()
      let rows = try facts(reader)
      XCTAssertEqual(rows.count,2)
      XCTAssertEqual(rows.first?.turnKey,turn)
      XCTAssertEqual(rows.first?.counts.telemetry,["cache-observed":1,"turn-ms":90,"ttft-ms":0])
      XCTAssertEqual(rows.last?.counts.telemetry,["tool-calls":2,"finish-code":3])
      XCTAssertNil(rows.last?.helper)
      XCTAssertEqual(rows.last?.helperAmbiguous,true)
      var turns = [ExecutionTurn]()
      try reader.visitTurns(now-15,now) { turns.append($0) }
      XCTAssertEqual(turns.count,1)
      XCTAssertEqual(turns.first?.started,now-10)
      XCTAssertEqual(turns.first?.ended,now-1)
      XCTAssertEqual(turns.first?.aborted,true)
      turns = []
      try reader.visitTurns(now-6,now-2) { turns.append($0) }
      XCTAssertEqual(turns.count,1)
      XCTAssertNil(turns.first?.ended)
      XCTAssertEqual(turns.first?.aborted,false)
    }
  }

  func testLabLifecycleOnlyAndReadCoverage() throws {
    try isolated { _ in
      let writer = try Archive(write:true)
      var usage = event(now-2,source:5,session:"P01-one")
      usage.counts.lab = LabEvidence(runtime:"ollama")
      let incident = LabEvent(source:5,id:"restart",time:now-1,model:"demo",
                              evidence:LabEvidence(runtime:"ollama",kind:.restart))
      let quota = Sample(provider:1,minutes:300,used:0,reset:now+3600,time:now-5,profileKey:"CC")
      try writer.save([("r",usage)],changes:[:],samples:[],labEvents:[incident],quotas:[quota])
      let reader = try Archive()
      XCTAssertEqual(try facts(reader).first?.counts.lab?.runtime,"ollama")
      XCTAssertNil(try facts(reader,lab:false).first?.counts.lab)
      var rows = [LabEvent]()
      try reader.visitLab(0,now) { rows.append($0) }
      XCTAssertEqual(rows.map(\.id),["r","restart"])
      XCTAssertEqual(rows.first?.counts?.fresh,10)
      XCTAssertNil(rows.last?.counts)
      rows = []
      try reader.visitLab(0,now,lifecycleOnly:true) { rows.append($0) }
      XCTAssertEqual(rows.map(\.id),["restart"])
      XCTAssertEqual(try reader.quotaSamples(0,now).first?.used,0)
      XCTAssertTrue(try reader.quotaSamples(0,now-5).isEmpty)
      let generation = try reader.generation()
      try writer.save([],changes:[:],samples:[],quotas:[quota])
      XCTAssertEqual(try reader.generation(),generation)
      var corrected = quota
      corrected.used = 12.5
      try writer.save([],changes:[:],samples:[],quotas:[corrected])
      XCTAssertGreaterThan(try reader.generation(),generation)
      XCTAssertEqual(try reader.quotaSamples(0,now).map(\.used),[12.5])
    }
  }

  func testTildeAndAbsolutePathProfilesShareOneIdentity() throws {
    try isolated { dir in
      let db = try Archive(write:true)
      try db.save([("event",event(now))],changes:[:],samples:[])
      var absolute = sources
      absolute[0].path = sources[0].url.path
      let alternate = EngineContext(home:dir,support:support,sources:absolute)
      try EngineContext.$active.withValue(alternate) {
        let second = try Archive(write:true)
        XCTAssertEqual(try facts(second).count,1)
        try second.save([("event",event(now))],changes:[:],samples:[])
        XCTAssertEqual(try second.scalar("SELECT COUNT(*) FROM profiles"),sources.count)
      }
      XCTAssertEqual(try facts(db).count,1)
    }
  }
}

extension IndexArchiveTests {
  func testIncrementalDirtyRangeAndJournalBound() throws {
    try isolated { _ in
      let db = try Archive(write:true)
      try db.save([("recent",event(now-1))],changes:[:],samples:[])
      let first = try db.generation()
      XCTAssertNil(try db.dirtyStart(since:first))
      try db.save([("delayed",event(now-500)),("middle",event(now-90))],changes:[:],samples:[])
      XCTAssertEqual(try db.dirtyStart(since:first),now-500)
      let afterEvents = try db.generation()
      try db.save([],changes:["cursor":120],samples:[])
      XCTAssertNil(try db.dirtyStart(since:afterEvents))
      try db.save([],changes:[:],samples:[],timings:[(0,"middle",["turn-ms":12])])
      XCTAssertEqual(try db.dirtyStart(since:afterEvents),now-90)
      XCTAssertEqual(try db.dirtyStart(since:first),now-500)
      let beforeName = try db.generation()
      try db.save([],changes:[:],samples:[],names:["CX-sample":"Label"])
      XCTAssertEqual(try db.dirtyStart(since:beforeName),0)
      let old = try db.generation()
      for i in 1...70 { try db.save([("id\(i)",event(now))],changes:[:],samples:[]) }
      XCTAssertEqual(try db.scalar("SELECT count(*) FROM index_changes"),64)
      XCTAssertEqual(try db.dirtyStart(since:old),0)
      XCTAssertEqual(try db.dirtyStart(since:Int.max),0)
      XCTAssertNil(try db.dirtyStart(since:db.generation()))
    }
  }

  func testRestoreInvalidatesIncrementalReadersWithDesktopCatalog() throws {
    try isolated { root in
      var generation = 0
      var backup = ""
      do {
        let db = try Archive(write:true)
        try db.save([("first",event(now-3))],changes:[:],samples:[])
        backup = try XCTUnwrap(try invoke("backup")["backup"] as? String)
        try db.save([("second",event(now-2))],changes:[:],samples:[])
        generation = try db.generation()
      }
      let ctx = try EngineContext(desktop:["home":root.path, "storage":support.path,
                                           "accounts":[[String:Any]]()])
      try EngineContext.$active.withValue(ctx) {
        _ = try invoke("restore","--backup",backup,"--apply")
        let reader = try Archive()
        XCTAssertGreaterThan(try reader.generation(),generation)
        XCTAssertEqual(try reader.dirtyStart(since:generation),0)
        XCTAssertEqual(try facts(reader).count,1)
      }
    }
  }
}

extension IndexArchiveTests {
  func testMixedProfilesStreamTimeIndexWithoutTemporarySort() throws {
    try isolated { _ in
      let db = try Archive(write:true)
      try db.save([("earlier",event(now-10,source:1,session:"CC-early")),
                   ("later",event(now-1))],changes:[:],samples:[])
      let query = try XCTUnwrap(db.eventQuery(now-50,now,only:[0,1],helpers:true,lab:true))
      var plan = [String]()
      try db.rows("EXPLAIN QUERY PLAN " + query) { plan.append(db.string($0,3)) }
      XCTAssertTrue(plan.contains { $0.contains("eventTime") }, plan.joined(separator:"\n"))
      XCTAssertFalse(plan.contains { $0.uppercased().contains("TEMP B-TREE") }, plan.joined(separator:"\n"))
      XCTAssertEqual(try facts(db).map(\.time),[now-10,now-1])
      XCTAssertNil(db.eventQuery(0,now,only:[],helpers:false,lab:false))
    }
  }

  func testMachineSamplesStreamAndStopEarly() throws {
    enum End:Error { case requested }
    try isolated { _ in
      let db = try Archive(write:true)
      let samples = [now-1,now-2,now-3].map {
        Load(t:$0,seconds:1,cores:8,physical:1024,systemCPU:nil,swap:nil,thermal:"Unknown",
             diskRead:nil,diskWrite:nil,direct:nil,children:nil,other:nil,visible:3,sampled:2)
      }
      try db.save([],changes:[:],samples:samples)
      var times = [Int]()
      XCTAssertThrowsError(try db.visitLoads(now-5,now) { item in
        times.append(item.t)
        throw End.requested
      }) { XCTAssertTrue($0 is End) }
      XCTAssertEqual(times,[now-3])
      XCTAssertEqual(try db.loads(now-3,now-1).map(\.t),[now-3,now-2])
    }
  }
}

extension IndexArchiveTests {
  func testEmptyLeaseExcludesOtherOwnersAndKeepsHistoryWAL() throws {
    try isolated { _ in
      let url = Archive.file
      let db = try Archive(write:true)
      try IndexLease.withLock(url) {
        XCTAssertThrowsError(try IndexLease.withLock(url) { XCTFail("Second owner acquired the same lease") }) {
          guard case IndexDatabase.Failure.busy = $0 else { return XCTFail("Expected busy") }
        }
        XCTAssertThrowsError(try IndexLease.withLock(url,waitMilliseconds:30) {
          XCTFail("A bounded wait cannot displace another owner")
        }) {
          guard case IndexDatabase.Failure.busy = $0 else { return XCTFail("Expected busy") }
        }
        var mode = ""
        try db.rows("PRAGMA journal_mode") { mode = db.string($0,0) }
        XCTAssertEqual(mode.lowercased(),"wal")
      }
      var attempts = 0
      XCTAssertThrowsError(try IndexLease.withLock(url,waitMilliseconds:100) { () -> Void in
        attempts += 1
        throw IndexDatabase.Failure.busy
      })
      XCTAssertEqual(attempts,1,"Never retry an operation that already acquired the lock")
      XCTAssertNoThrow(try IndexLease.withLock(url) {})
    }
  }
}
