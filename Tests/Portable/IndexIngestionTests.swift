import Foundation
import XCTest
@testable import AgentMeterEngine

final class IndexIngestionTests: IndexFixture {
  private func record(_ id:String, at:Int? = nil) throws -> Data {
    let usage:[String:Any] = ["input_tokens":15, "cached_input_tokens":4, "output_tokens":6]
    let payload:[String:Any] = ["response_id":id, "turn_id":"turn-"+id, "model":"demo", "usage":usage]
    return try codex("token_usage_record",payload,at:at)
  }
  private func codex(_ type:String, _ payload:[String:Any], at:Int? = nil) throws -> Data {
    let time = ISO8601DateFormatter().string(from:dateAt(at ?? now-10))
    return try line(["type":type,"timestamp":time,"payload":payload])
  }
  private func line(_ row:[String:Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject:row) + Data([10])
  }
  private func log(_ profile:Int, _ path:String) throws -> URL {
    let url = sources[profile].url.appendingPathComponent(path)
    try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
    return url
  }
  private func append(_ bytes:Data, to url:URL) throws {
    let file = try FileHandle(forWritingTo:url)
    defer { try? file.close() }
    _ = try file.seekToEnd()
    try file.write(contentsOf:bytes)
  }
  private func reindex(_ budget:Int = 0) throws -> IndexResult {
    try UsageIndex.update(now:now,budgetMS:budget)
  }

  func testReplayRestartAndOfflineTotalsAcrossProviders() throws {
    try isolated { root in
      let codexFile = try log(0,"2026/12/session.jsonl")
      let claudeFile = try log(1,"room/subagents/agent-0000000009.jsonl")
      let localFile = try log(5,"runtime.jsonl")
      let grokFile = try log(4,"sample/updates.jsonl")
      let quota = try codex("event_msg",["type":"token_count",
        "rate_limits":["primary":["window_minutes":300,"used_percent":10,"resets_at":now+1800]]])
      let claude = try line(["timestamp":ISO8601DateFormatter().string(from:dateAt(now-9)),
        "type":"assistant","message":["id":"same","model":"demo","usage":["input_tokens":3,"output_tokens":9],
        "content":[["type":"tool_use","id":"tool-one","input":"not stored"]]]])
      let local = try line(["id":"same","model":"sample","created":now-8,"input":12,"cached":1,"output":3,
                            "agentmeter":["runtime":"ollama"]])
      let grok = try line(["timestamp":now-7,"params":["update":["sessionUpdate":"turn_completed",
        "usage":["inputTokens":7,"cachedReadTokens":3,"outputTokens":2]]]])
      let cx = try record("same") + quota
      for (path,data) in [(codexFile,cx),(claudeFile,claude),(localFile,local),(grokFile,grok)] {
        try (data+data).write(to:path)
      }
      let first = try reindex()
      XCTAssertEqual(first.events,4)
      XCTAssertFalse(first.partial)
      XCTAssertEqual(first.bytes,2*(cx.count+claude.count+local.count+grok.count))
      let replay = try reindex()
      XCTAssertEqual(replay.events,0)
      XCTAssertEqual(replay.bytes,0)
      XCTAssertEqual(replay.generation,first.generation)
      XCTAssertEqual(try invoke("watch","--count","1","--interval","1","--json")["bytes"] as? Int,0)
      for source in [0,1,4,5] { try fm.removeItem(at:sources[source].url) }
      let missing = try reindex()
      XCTAssertEqual(missing.events,0)
      XCTAssertEqual(missing.bytes,0)
      let db = try Archive()
      let rows = try facts(db)
      XCTAssertEqual(rows.map(\.counts.total),[21,12,16,9])
      XCTAssertEqual(rows.map(\.time),[now-10,now-9,now-8,now-7])
      XCTAssertEqual(rows.first?.counts.fresh,11)
      XCTAssertEqual(rows[1].helper,"0000000009")
      XCTAssertEqual(rows[1].counts.telemetry?["tool-calls"],1)
      XCTAssertEqual(rows[2].counts.lab?.runtime,"ollama")
      XCTAssertEqual(try db.quotaSamples(now-60,now).map(\.used),[10])
      let json = try JSONSerialization.data(withJSONObject:first.json)
      XCTAssertFalse(String(decoding:json,as:UTF8.self).contains(root.path))
      XCTAssertFalse(String(decoding:json,as:UTF8.self).contains("room"))
    }
  }

  func testPartialWriteTruncationAndSameSizeRotation() throws {
    try isolated { _ in
      let f = try log(0,"sample.jsonl")
      let a = try record("aaa"), b = try record("bbb"), c = try record("ccc")
      try (a + b.dropLast()).write(to:f)
      let first = try reindex()
      XCTAssertEqual(first.unfinished,1)
      XCTAssertTrue(first.partial)
      XCTAssertEqual(first.events,1)
      XCTAssertEqual(first.bytes,a.count)
      let idle = try reindex()
      XCTAssertEqual(idle.unfinished,1)
      XCTAssertEqual(idle.bytes,0)
      XCTAssertEqual(idle.generation,first.generation)
      try append(Data([10]),to:f)
      let finish = try reindex()
      XCTAssertFalse(finish.partial)
      XCTAssertEqual(finish.events,1)
      XCTAssertEqual(finish.bytes,b.count)
      try c.write(to:f)
      XCTAssertEqual(try reindex().events,1)
      try record("ddd").write(to:f,options:.atomic)
      XCTAssertEqual(try reindex().events,1)
      let file = try FileHandle(forWritingTo:f)
      try file.write(contentsOf:record("eee"))
      try file.close()
      try fm.setAttributes([.modificationDate:dateAt(now-600)],ofItemAtPath:f.path)
      XCTAssertEqual(try reindex().events,1)
      XCTAssertEqual(try facts(Archive()).count,5)
    }
  }

  func testOversizedTailNeverBecomesARecord() throws {
    try isolated { _ in
      let f = try log(0,"large.jsonl")
      let start = Data(repeating:32,count:17*1024*1024)
      try start.write(to:f)
      let partial = try reindex()
      XCTAssertEqual(partial.oversized,1)
      XCTAssertEqual(partial.unfinished,1)
      XCTAssertEqual(partial.events,0)
      try append(record("suffix")+record("actual"),to:f)
      let finish = try reindex()
      XCTAssertEqual(finish.events,1)
      XCTAssertEqual(finish.oversized,1)
      XCTAssertEqual(finish.unfinished,0)
      let reader = try Archive()
      var ids = [String]()
      try reader.visit(0,now) { id,_ in ids.append(id) }
      XCTAssertEqual(ids,["actual"])
      try record("new").write(to:f,options:.atomic)
      let rotated = try reindex()
      XCTAssertEqual(rotated.events,1)
      XCTAssertEqual(rotated.oversized,0)
    }
  }

  func testTurnTimingSurvivesRestartAndRejectsRotatedSuffix() throws {
    try isolated { _ in
      let f = try log(0,"room.jsonl")
      let start = try codex("event_msg",["type":"task_started","turn_id":"turn-one"],at:now-14)
      try (start + record("one")).write(to:f)
      XCTAssertEqual(try reindex().events,1)
      let stop = try codex("event_msg",["type":"task_complete","turn_id":"turn-one","duration_ms":900,
                                         "time_to_first_token_ms":19],at:now-9)
      try append(stop,to:f)
      XCTAssertEqual(try reindex().events,0)
      XCTAssertEqual(try facts(Archive()).first?.counts.telemetry?["ttft-ms"],19)
      try append(record("two",at:now-8),to:f)
      _ = try reindex()
      try codex("event_msg",["type":"task_complete","turn_id":"turn-two","duration_ms":1],at:now-1)
        .write(to:f,options:.atomic)
      _ = try reindex()
      let rows = try facts(Archive())
      XCTAssertEqual(rows.count,2)
      XCTAssertNil(rows.last?.counts.telemetry?["turn-ms"])
    }
  }

  func testScopedUpdateAndBoundedBackfillAcrossRestarts() throws {
    try isolated { _ in
      let f = try log(5,"local.jsonl")
      try line(["id":"local","model":"demo","created":now,"input":5,"output":6]).write(to:f)
      let count = 80
      for n in 0..<count {
        let bytes = try record("f\(n)")
        try bytes.write(to:log(0,"group\(n%4)/\(n).jsonl"))
      }
      let local = try UsageIndex.update(now:now,localOnly:true)
      XCTAssertEqual(local.events,1)
      XCTAssertTrue(try Archive().coverage()["partial"] is NSNull)
      var advanced = 0, updates = 0, full = false
      repeat {
        let batch = try reindex(1)
        updates += 1
        advanced += batch.events
        full = !batch.exhausted
      } while !full && updates <= count + 2
      XCTAssertTrue(full)
      XCTAssertEqual(advanced,count)
      XCTAssertEqual(try facts(Archive()).count,count+1)
      XCTAssertEqual(try reindex().bytes,0)
      XCTAssertEqual(try Archive().coverage()["partial"] as? Bool,false)
    }
  }

  func testInvalidWatchOptionsDoNotStartACollector() throws {
    try isolated { _ in
      for options in [["watch"], ["watch","--count","2"],["watch","--interval","1","--interval","1"],
                     ["watch","--count","0","--interval","1"], ["watch","--count","2","--interval","0"],
                     ["watch","--count","2","--interval","1801"], ["watch","--count","2","--interval","bad"]] {
        XCTAssertThrowsError(try IndexCommand.run(options,now:now))
      }
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
    }
  }

  func testAntigravityDatabaseCursorAndMalformedRows() throws {
    try isolated { _ in
      let file = try log(2,UUID().uuidString+".db")
      do {
        let conn = try IndexDatabase(url:file,write:true,create:true)
        try conn.run("""
          CREATE TABLE gen_metadata(idx INTEGER PRIMARY KEY, data BLOB);
          CREATE TABLE steps(idx INTEGER,metadata BLOB);
          INSERT INTO steps VALUES(1,X'0A060880C3BBC206');
          WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<260)
            INSERT INTO gen_metadata SELECT i,X'00' FROM n;
          INSERT INTO gen_metadata VALUES(261,X'0A0F2204100A18059A0106436C61756465120101');
          """)
      }
      let initial = try reindex()
      XCTAssertFalse(initial.partial)
      XCTAssertEqual(initial.events,1)
      XCTAssertEqual(try facts(Archive()).first?.counts.total,15)
      XCTAssertEqual(try reindex().events,0)
    }
  }
}

extension IndexIngestionTests {
  func testCachedReaderTracksAppendsNewFilesRotationAndOfflineRoots() throws {
    try isolated { _ in
      let cache = UsageIndex.Cache()
      func scan() throws -> IndexResult { try UsageIndex.update(now:now,budgetMS:0,cache:cache) }
      let one = try log(0,"group/first.jsonl")
      try record("a").write(to:one)
      let first = try scan()
      XCTAssertEqual(first.events,1)
      let warm = try scan()
      XCTAssertEqual(warm.bytes,0)
      XCTAssertEqual(warm.generation,first.generation)
      try append(record("b").dropLast(),to:one)
      XCTAssertEqual(try scan().unfinished,1)
      XCTAssertEqual(try scan().unfinished,1)
      try append(Data([10]),to:one)
      let finished = try scan()
      XCTAssertEqual(finished.events,1)
      XCTAssertFalse(finished.partial)
      let new = try log(0,"group/second.jsonl")
      try record("c").write(to:new)
      try fm.setAttributes([.modificationDate:dateAt(now-300)],ofItemAtPath:new.deletingLastPathComponent().path)
      XCTAssertEqual(try scan().events,1)
      try record("d").write(to:one,options:.atomic)
      XCTAssertEqual(try scan().events,1)
      let source = sources[0].url
      let backup = source.appendingPathExtension("offline")
      try fm.moveItem(at:source,to:backup)
      let missing = try scan()
      XCTAssertTrue(missing.partial)
      XCTAssertEqual(missing.offline,1)
      XCTAssertEqual(try Archive().coverage()["offline"] as? Int,1)
      XCTAssertEqual(try facts(Archive()).count,4)
      try fm.moveItem(at:backup,to:source)
      let back = try scan()
      XCTAssertFalse(back.partial)
      XCTAssertEqual(back.events,0)
      XCTAssertEqual(try facts(Archive()).count,4)
    }
  }

  func testCacheCannotConcealRestoredCursorsOrChangeOfProfile() throws {
    try isolated { _ in
      let cache = UsageIndex.Cache()
      let one = try log(0,"first.jsonl")
      try record("a").write(to:one)
      _ = try UsageIndex.update(now:now,budgetMS:0,cache:cache)
      let backup = try XCTUnwrap(try invoke("backup")["backup"] as? String)
      try append(record("b"),to:one)
      XCTAssertEqual(try UsageIndex.update(now:now,budgetMS:0,cache:cache).events,1)
      _ = try invoke("restore","--backup",backup,"--apply")
      XCTAssertEqual(try UsageIndex.update(now:now,budgetMS:0,cache:cache).events,1)
      try isolated { _ in
        let other = try log(0,"first.jsonl")
        try record("c").write(to:other)
        XCTAssertEqual(try UsageIndex.update(now:now,budgetMS:0,cache:cache).events,1)
        XCTAssertEqual(try facts(Archive()).count,1)
      }
      XCTAssertEqual(try UsageIndex.update(now:now,budgetMS:0,cache:cache).events,0)
      XCTAssertEqual(try facts(Archive()).count,2)
    }
  }

  #if !os(Windows)
  func testSymlinkedFilesAndNestedDirectoriesAreIgnored() throws {
    try isolated { root in
      let source = try log(0,"real.jsonl")
      let external = root.appendingPathComponent("private",isDirectory:true)
      try fm.createDirectory(at:external,withIntermediateDirectories:true)
      let ignored = external.appendingPathComponent("secret.jsonl")
      try record("unrelated").write(to:ignored)
      try record("visible").write(to:source)
      try fm.createSymbolicLink(at:try log(0,"link.jsonl"),withDestinationURL:ignored)
      try fm.createSymbolicLink(at:try log(0,"link-dir"),withDestinationURL:external)
      let folder = try XCTUnwrap(IndexCatalog().folder(for:source))
      XCTAssertTrue(folder.acceptsChange(source))
      XCTAssertFalse(folder.acceptsChange(sources[0].url.appendingPathComponent("link-dir/secret.jsonl")))
      XCTAssertEqual(try reindex().events,1)
      XCTAssertEqual(try facts(Archive()).count,1)
    }
  }
  #endif
}

extension IndexIngestionTests {
  func testStagedFileReaderRetriesOneCompleteBatchAfterCommitFailure() throws {
    try isolated { _ in
      let db = try Archive(write:true)
      let h = History()
      h.tick(now)
      let reader = IndexFileReader(h)
      try reader.attach(db)
      let file = try log(0,"session.jsonl")
      let first = try record("one")
      try first.write(to:file)
      let info = try XCTUnwrap(IndexMetadata(file.path))
      XCTAssertTrue(try reader.readChunk(file,profile:0,info:info,inspectOnly:true).more)
      XCTAssertFalse(reader.pending)
      XCTAssertEqual(try reader.readChunk(file,profile:0,info:info).bytes,first.count)
      XCTAssertEqual(try reader.readChunk(file,profile:0,info:info).bytes,0)
      XCTAssertTrue(reader.pending)
      try db.run("""
        CREATE TEMP TRIGGER deny_cursor BEFORE INSERT ON cursors
        BEGIN SELECT raise(ABORT,'fixture'); END;
        """)
      XCTAssertThrowsError(try reader.commit())
      XCTAssertTrue(reader.pending)
      XCTAssertEqual(h.pending.count,1)
      XCTAssertTrue(try Archive().positions().isEmpty)
      XCTAssertEqual(try facts(Archive()).count,0)
      try db.run("DROP TRIGGER deny_cursor")
      XCTAssertEqual(try reader.commit(),1)
      XCTAssertFalse(reader.pending)
      XCTAssertEqual(h.snapshot().meter.week[0].total,21)
      XCTAssertEqual(try Archive().positions()["j0:"+file.path],first.count)
      let second = try record("two")
      try append(second,to:file)
      let resumed = try reindex()
      XCTAssertEqual(resumed.bytes,second.count)
      XCTAssertEqual(resumed.events,1)
      XCTAssertEqual(try facts(Archive()).count,2)
    }
  }

  func testLiveOnlyReaderKeepsItsCursorsWithoutCreatingAnArchive() throws {
    try isolated { _ in
      let h = History()
      h.tick(now)
      let reader = IndexFileReader(h)
      let file = try log(0,"session.jsonl")
      let a = try record("first"), b = try record("second")
      try (a + b.dropLast()).write(to:file)
      let info = try XCTUnwrap(IndexMetadata(file.path))
      XCTAssertTrue(try reader.readChunk(file,profile:0,info:info).unfinished)
      try reader.commit()
      XCTAssertTrue(h.pending.isEmpty)
      XCTAssertEqual(try reader.readChunk(file,profile:0,info:info).bytes,0)
      try append(Data([10]),to:file)
      let after = try XCTUnwrap(IndexMetadata(file.path))
      XCTAssertEqual(try reader.readChunk(file,profile:0,info:after).bytes,b.count)
      try reader.commit()
      XCTAssertEqual(h.snapshot().meter.week[0].total,42)
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
    }
  }

  func testExplicitNestedRootOwnsEachFileOnceAcrossReaderAndSweep() throws {
    try isolated { root in
      let outer = try log(0,"outer.jsonl"), nested = try log(0,"private/inner.jsonl")
      let a = try record("same"), b = try record("same")
      try a.write(to:outer)
      try b.write(to:nested)
      let inner = Source(label:"Secondary",key:"P02",kind:0,path:nested.deletingLastPathComponent().path,enabled:true)
      let context = EngineContext(home:root,support:support,sources:sources + [inner])
      try EngineContext.$active.withValue(context) {
        let catalog = IndexCatalog()
        XCTAssertEqual(catalog.folder(for:outer)?.profile,0)
        XCTAssertEqual(catalog.folder(for:nested)?.profile,6)
        let first = try reindex()
        XCTAssertEqual(first.files,2)
        XCTAssertEqual(first.events,2)
        XCTAssertEqual(first.bytes,a.count + b.count)
        XCTAssertEqual(Set(try facts(Archive()).map(\.source)),[0,6])
        XCTAssertEqual(try reindex().bytes,0)
      }
      // Disable the inner account. Its cursor belongs to another source.
      let fallback = try reindex()
      XCTAssertEqual(fallback.bytes,b.count)
      XCTAssertEqual(fallback.events,0)
      XCTAssertEqual(try facts(Archive()).count,1)
    }
  }
}

extension IndexIngestionTests {
  func testHistoricalQuotasStayBoundedAndRetryUntilTheirCursorCommits() throws {
    try isolated { _ in
      let file = try log(0,"recent.jsonl")
      let count = 1050
      var bytes = Data()
      // Newest first, followed by an older week. The display only keeps the
      // most recent observation. The index must still preserve every row.
      for n in 0..<count {
        let time = n == count-1 ? now - 9*86400 : now - 60 - n
        let plan:[String:Any] = [
          "primary":["window_minutes":300,"used_percent":n%100,"resets_at":time+3600],
          "secondary":["window_minutes":10080,"used_percent":n%75,"resets_at":time+7200]]
        bytes += try codex("event_msg",["type":"token_count","rate_limits":plan],at:time)
      }
      let invalid:[String:Any] = ["primary":["window_minutes":300,"used_percent":50,"resets_at":now+900]]
      bytes += try codex("event_msg",["type":"token_count","rate_limits":invalid],at:now+91)
      try bytes.write(to:file)
      let db = try Archive(write:true)
      let h = History()
      h.tick(now)
      let reader = IndexFileReader(h)
      try reader.attach(db)
      let info = try XCTUnwrap(IndexMetadata(file.path))
      let part = try reader.readChunk(file,profile:0,info:info)
      XCTAssertTrue(part.more)
      XCTAssertTrue(reader.shouldCommit)
      XCTAssertEqual(reader.logs.stagedQuotas.count,2048)
      XCTAssertEqual(h.quotas["0-300"]?.count,1)
      try db.run("""
        CREATE TEMP TRIGGER deny_quota BEFORE INSERT ON quota_samples
        BEGIN SELECT raise(ABORT,'fixture'); END;
        """)
      for _ in 0..<3 {
        XCTAssertThrowsError(try reader.commit())
        XCTAssertThrowsError(try reader.readChunk(file,profile:0,info:info))
        XCTAssertEqual(reader.logs.stagedQuotas.count,2048)
      }
      XCTAssertTrue(try db.positions().isEmpty)
      XCTAssertTrue(try db.quotaSamples(0,now+120).isEmpty)
      try db.run("DROP TRIGGER deny_quota")
      XCTAssertEqual(try reader.commit(),0)
      XCTAssertTrue(reader.logs.stagedQuotas.isEmpty)
      let continued = try reindex()
      XCTAssertEqual(part.bytes + continued.bytes,bytes.count)
      XCTAssertFalse(continued.partial)
      let rows = try db.quotaSamples(0,now+120)
      XCTAssertEqual(rows.count,count*2)
      XCTAssertEqual(rows.first?.time,now-9*86400)
      XCTAssertEqual(rows.last?.time,now-60)
      XCTAssertEqual(try reindex().bytes,0)
      let generation = try db.generation()
      try bytes.write(to:file,options:.atomic)
      try fm.setAttributes([.modificationDate:dateAt(now-300)],ofItemAtPath:file.path)
      _ = try reindex()
      XCTAssertGreaterThan(try db.generation(),generation)
      XCTAssertEqual(try db.quotaSamples(0,now+120).count,count*2)
    }
  }
}
