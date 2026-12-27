import Foundation
import XCTest
@testable import AgentMeterEngine

final class ImportBatchTests: IndexFixture {
  /// A failed chunk must roll back any events and cursors it has not yet
  /// published. A fresh reader can resume at the last durable boundary.
  func testRollbackDuringImportAndIdempotentRestart() throws {
    try isolated { _ in
      let folder = sources[5].url
      try fm.createDirectory(at:folder,withIntermediateDirectories:true)
      let db = try Archive(write:true)
      let cache = UsageIndex.Cache()
      try db.run("PRAGMA cache_size=-1234")
      let stamp = now-15
      func row(_ id:Int) -> Data {
        Data("{\"id\":\"sample-\(id)\",\"created\":\(stamp),\"input\":1,\"output\":2,\"model\":\"m\"}\n".utf8)
      }
      // Two separate files guarantee a parser checkpoint before the failing record.
      var first = Data()
      for i in 0..<2100 { first.append(row(i)) }
      try first.write(to:folder.appendingPathComponent("a.jsonl"))
      try row(2100).write(to:folder.appendingPathComponent("b.jsonl"))
      try db.run("""
        CREATE TEMP TRIGGER fail_tail BEFORE INSERT ON events
        WHEN NEW.eid='sample-2100'
        BEGIN SELECT RAISE(ABORT,'interruption'); END;
        """)
      XCTAssertThrowsError(try UsageIndex.update(db,now:now,budgetMS:0,cache:cache))
      let preserved = try Archive()
      let durable = try preserved.eventCount(0,now,limit:2200)
      XCTAssertTrue(durable == 0 || durable == 2100)
      if durable == 0 { XCTAssertTrue(try preserved.positions().isEmpty) }
      else { XCTAssertEqual(try preserved.coverage()["partial"] as? Bool,true) }
      XCTAssertEqual(try db.scalar("PRAGMA cache_size"),-1234)
      try db.run("DROP TRIGGER fail_tail")
      let resumed = try UsageIndex.update(db,now:now,budgetMS:0,cache:cache)
      XCTAssertEqual(resumed.events,2101-durable)
      XCTAssertFalse(resumed.partial)
      XCTAssertEqual(try db.eventCount(0,now,limit:2200),2101)
      XCTAssertEqual(try UsageIndex.update(db,now:now,budgetMS:0,cache:cache).bytes,0)
      let after = try db.minuteTotals(stamp,now)
      XCTAssertEqual(after[stamp-stamp%60]?[5]?.total,6303)
    }
  }

  func testJoinedBatchRequiresTransactionAndResetsSoftCacheSize() throws {
    try isolated { _ in
      let db = try Archive(write:true)
      XCTAssertThrowsError(try db.save([("a",event(now))],changes:[:],samples:[],joiningImport:true))
      XCTAssertEqual(try db.eventCount(0,now+1,limit:2),0)
      try db.run("PRAGMA cache_size=-5000")
      let folder = sources[5].url
      try fm.createDirectory(at:folder,withIntermediateDirectories:true)
      let block = Data(repeating:32,count:4*1024*1024-1) + Data([10])
      try (block + block).write(to:folder.appendingPathComponent("large.jsonl"))
      let status = try UsageIndex.update(db,now:now,budgetMS:0)
      XCTAssertEqual(status.bytes,block.count*2)
      XCTAssertEqual(status.events,0)
      XCTAssertFalse(status.partial)
      XCTAssertEqual(try db.scalar("PRAGMA cache_size"),-5000)
    }
  }
}
