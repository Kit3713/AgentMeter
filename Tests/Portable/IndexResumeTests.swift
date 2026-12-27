import Foundation
import XCTest
@testable import AgentMeterEngine

final class IndexResumeTests: IndexFixture {
  private func file(_ name:String, profile:Int = 0) throws -> URL {
    let path = sources[profile].url.appendingPathComponent(name)
    try fm.createDirectory(at:path.deletingLastPathComponent(),withIntermediateDirectories:true)
    return path
  }

  private func record(_ id:String) throws -> Data {
    let payload:ObjectMap = ["response_id":id,"model":"test","usage":["input_tokens":13,"output_tokens":3]]
    let row:ObjectMap = ["type":"token_usage_record","payload":payload,
                         "timestamp":ISO8601DateFormatter().string(from:dateAt(now-5))]
    return try JSONSerialization.data(withJSONObject:row,options:.sortedKeys) + Data([10])
  }

  // The first unit of work must be allowed even when the worker is heavily
  // descheduled. A new cache simulates a process restart between polls.
  private func oneStep(at time:Int? = nil) throws -> IndexResult {
    var clock = 0.0
    let cache = UsageIndex.Cache { clock += 1; return clock }
    return try UsageIndex.update(now:time ?? now,budgetMS:1,cache:cache)
  }

  private func logChunk() -> Data {
    let page = Data(repeating:32,count:524287) + Data([10])
    return (0..<8).reduce(into:Data()) { result,_ in result.append(page) }
  }

  func testGrowingFileCannotStarveALaterProfileAcrossRestarts() throws {
    try isolated { _ in
      let active = try file("z/active.jsonl")
      let later = try file("model.jsonl",profile:5)
      let item = try JSONSerialization.data(withJSONObject:["id":"secondary","model":"test",
            "created":now-8,"input":5,"output":2]) + Data([10])
      try item.write(to:later)
      let chunk = logChunk(), page = Data(chunk.prefix(524288))
      try (chunk + page).write(to:active)
      let first = try oneStep()
      XCTAssertEqual(first.bytes,chunk.count)
      XCTAssertTrue(first.exhausted)
      XCTAssertEqual(first.events,0)
      let log = try FileHandle(forWritingTo:active)
      _ = try log.seekToEnd()
      try log.write(contentsOf:chunk)
      try log.close()
      let next = try oneStep()
      XCTAssertEqual(next.events,1,"A busy first profile must yield to the next profile")
      XCTAssertEqual(next.bytes,item.count)
      XCTAssertTrue(next.exhausted)
      XCTAssertEqual(try Archive().coverage()["partial"] as? Bool,true)
      var total = first.bytes + next.bytes
      var completed = false
      for _ in 0..<8 {
        let pass = try oneStep()
        total += pass.bytes
        if !pass.exhausted { completed = true; break }
      }
      XCTAssertTrue(completed)
      XCTAssertEqual(total,2*chunk.count + page.count + item.count)
      XCTAssertEqual(try facts(Archive()).map(\.counts.total),[7])
      XCTAssertEqual(try Archive().coverage()["partial"] as? Bool,false)
      XCTAssertEqual(try UsageIndex.update(now:now,budgetMS:0).bytes,0)
    }
  }

  func testDeferredSweepWrapsForEarlierAppendsAfterTheRefreshInterval() throws {
    try isolated { _ in
      let early = try file("a.jsonl")
      try record("first").write(to:early)
      let chunk = logChunk()
      try (chunk+chunk).write(to:file("b.jsonl"))
      try record("last").write(to:file("c.jsonl"))
      XCTAssertEqual(try oneStep().events,1)
      XCTAssertEqual(try oneStep().bytes,chunk.count)
      let handle = try FileHandle(forWritingTo:early)
      _ = try handle.seekToEnd()
      try handle.write(contentsOf:record("appended"))
      try handle.close()
      let end = try oneStep(at:now+61)
      XCTAssertTrue(end.exhausted)
      XCTAssertEqual(end.events,1)
      let front = try oneStep(at:now+62)
      XCTAssertEqual(front.events,1)
      XCTAssertEqual(try facts(Archive()).count,3)
      let finish = try UsageIndex.update(now:now+63,budgetMS:0)
      XCTAssertFalse(finish.partial)
      XCTAssertEqual(finish.bytes,chunk.count)
    }
  }

  func testUnlimitedCallCompletesDeferredFileAndSuffixWithWarningCounts() throws {
    try isolated { _ in
      try Data("unfinished".utf8).write(to:file("a.jsonl"))
      let chunk = logChunk()
      try (chunk+chunk).write(to:file("b.jsonl"))
      let final = try record("last")
      try final.write(to:file("c.jsonl"))
      XCTAssertEqual(try oneStep().unfinished,1)
      XCTAssertEqual(try oneStep().bytes,chunk.count)
      let finish = try UsageIndex.update(now:now,budgetMS:0)
      XCTAssertFalse(finish.exhausted)
      XCTAssertEqual(finish.unfinished,1)
      XCTAssertEqual(finish.bytes,chunk.count+final.count)
      XCTAssertEqual(finish.events,1)
      XCTAssertNil(try Archive().scalar("SELECT 1 FROM index_scan WHERE scope=0"))
    }
  }

  func testLegacyBookmarkAndBinarySeekAtMatchingAncestorsOnly() throws {
    let data = Data(#"{"root":2,"roots":11,"path":["year","group","005000.jsonl"],"unfinished":0,"unreadable":0,"oversized":0}"#.utf8)
    let saved = try JSONDecoder().decode(IndexBookmark.self,from:data)
    XCTAssertNil(saved.deferred)
    XCTAssertNil(saved.started)
    let names = (0..<10_000).map { String(format:"%06d.jsonl",$0) }
    XCTAssertEqual(saved.firstIndex(in:names,root:2,under:["year","group"]),5_000)
    XCTAssertEqual(saved.firstIndex(in:names,root:2,under:["year","other"]),0)
    XCTAssertEqual(saved.firstIndex(in:names,root:3,under:["year","group"]),0)
    XCTAssertEqual(saved.firstIndex(in:["a","group","last"],root:2,under:["year"]),1)
    XCTAssertEqual(saved.firstIndex(in:["a","last"],root:2,under:["year"]),1)
    XCTAssertEqual(saved.firstIndex(in:["a","b"],root:2,under:["year"]),2)
    XCTAssertEqual(saved.firstIndex(in:[],root:2,under:["year"]),0)
  }

  func testRemovedResumePointSkipsEarlierNamesAndContinuesAtNextSibling() throws {
    try isolated { _ in
      let first = try file("a/10.jsonl"), next = try file("a/20.jsonl")
      let last = try file("b/10.jsonl")
      try record("first").write(to:first)
      try record("next").write(to:next)
      try record("later").write(to:last)
      let initial = try oneStep()
      XCTAssertEqual(initial.events,1)
      XCTAssertTrue(initial.exhausted)
      try fm.removeItem(at:next)
      try record("early").write(to:file("a/05.jsonl"))
      let resumed = try oneStep()
      XCTAssertEqual(resumed.events,1)
      XCTAssertFalse(resumed.exhausted)
      var ids = Set<String>()
      try Archive().visit(0,now+1) { id,_ in ids.insert(id) }
      XCTAssertEqual(ids,["first","later"])
      XCTAssertEqual(try UsageIndex.update(now:now,budgetMS:0).events,1)
    }
  }

  func testMetadataOnlyWorkCountsAgainstTheDeadline() throws {
    try isolated { _ in
      try Data().write(to:file("profile/a.txt"))
      try Data().write(to:file("profile/b.txt"))
      try record("last").write(to:file("profile/c.jsonl"))
      for expected in ["b.txt","c.jsonl"] {
        let step = try oneStep()
        XCTAssertTrue(step.exhausted)
        XCTAssertEqual(step.files,0)
        XCTAssertEqual(step.resume?.path,["profile",expected])
      }
      let finish = try oneStep()
      XCTAssertFalse(finish.exhausted)
      XCTAssertEqual(finish.events,1)
    }
  }

  func testEmptyProfileAcceptsFirstNestedLogWithCoarseDirectoryTime() throws {
    try isolated { _ in
      let root = sources[4].url
      try fm.createDirectory(at:root,withIntermediateDirectories:true)
      let stamp = dateAt(now-600)
      try fm.setAttributes([.modificationDate:stamp],ofItemAtPath:root.path)
      let cache = UsageIndex.Cache()
      XCTAssertEqual(try UsageIndex.update(now:now,budgetMS:0,cache:cache).events,0)
      let row:ObjectMap = ["timestamp":now-1,"params":["update":["sessionUpdate":"turn_completed",
          "usage":["inputTokens":5,"cachedReadTokens":2,"outputTokens":4]]]]
      let bytes = try JSONSerialization.data(withJSONObject:row) + Data([10])
      try bytes.write(to:file("room/updates.jsonl",profile:4))
      try fm.setAttributes([.modificationDate:stamp],ofItemAtPath:root.path)
      XCTAssertEqual(try UsageIndex.update(now:now,budgetMS:0,cache:cache).events,1)
    }
  }

  func testActivelyRevalidatedEntriesSurviveDirectoryRefreshAndExpireWhenIdle() throws {
    try isolated { _ in
      let path = try file("room.jsonl")
      try record("first").write(to:path)
      var clock = 0.0
      let cache = UsageIndex.Cache { clock }
      func update() throws -> IndexResult { try UsageIndex.update(now:now,budgetMS:0,cache:cache) }
      let initial = try update()
      for sample in [59.0,61.0,90.0] {
        clock = sample
        let warm = try update()
        XCTAssertEqual(warm.bytes,0)
        XCTAssertEqual(warm.generation,initial.generation)
        XCTAssertEqual(cache.hits,1)
      }
      clock = 160
      XCTAssertEqual(try update().bytes,0)
      XCTAssertEqual(cache.hits,0)
      try record("second").write(to:path,options:.atomic)
      XCTAssertEqual(try update().events,1)
    }
  }

  func testPartialWriteEvictsOlderMatchingMetadata() throws {
    try isolated { _ in
      let path = try file("same.jsonl")
      let a = try record("a"), b = try record("b")
      XCTAssertEqual(a.count,b.count)
      let stamp = dateAt(now-600)
      try a.write(to:path)
      try fm.setAttributes([.modificationDate:stamp],ofItemAtPath:path.path)
      let cache = UsageIndex.Cache()
      func update() throws -> IndexResult { try UsageIndex.update(now:now,budgetMS:0,cache:cache) }
      XCTAssertEqual(try update().events,1)
      let handle = try FileHandle(forWritingTo:path)
      try handle.truncate(atOffset:0)
      try handle.write(contentsOf:b.dropLast())
      try handle.close()
      XCTAssertEqual(try update().unfinished,1)
      let finish = try FileHandle(forWritingTo:path)
      _ = try finish.seekToEnd()
      try finish.write(contentsOf:Data([10]))
      try finish.close()
      try fm.setAttributes([.modificationDate:stamp],ofItemAtPath:path.path)
      let restored = try update()
      XCTAssertEqual(restored.events,1)
      XCTAssertFalse(restored.partial)
      XCTAssertEqual(try facts(Archive()).count,2)
    }
  }
}
