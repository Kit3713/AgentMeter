import Foundation
import XCTest
@testable import AgentMeterEngine

/// Disposable Windows-style rollouts. Exercise the Swift reader and the same
/// projection used by the Qt host without launching Codex or sampling the OS.
final class CodexTests: IndexFixture {
  private var clock: Int { midnight(now) + 12*3600 }
  private let turn = "private-turn-id-not-exported"

  private func file() throws -> URL {
    let folder = sources[0].url.appendingPathComponent("2026/12/24")
    try fm.createDirectory(at:folder, withIntermediateDirectories:true)
    return folder.appendingPathComponent("rollout-2026-12-24T11-58-50-fixture001.jsonl")
  }

  private func line(_ at:Int, _ payload:ObjectMap, kind:String = "event_msg") throws -> Data {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
    let stamp = formatter.string(from:Date(timeIntervalSince1970:Double(at)+0.123))
    let record:ObjectMap = ["timestamp":stamp,"type":kind,"payload":payload]
    return try JSONSerialization.data(withJSONObject:record,options:.sortedKeys) + Data([13,10])
  }

  private func response(_ id:String, at:Int, wrapped:Bool = false, turnID:String? = nil) throws -> Data {
    var payload:ObjectMap = ["turn_id":turnID ?? turn, "response_id":id, "model":"gpt-6.3-astra",
        "usage":["input_tokens":30,"cached_input_tokens":10,"output_tokens":5,"reasoning_output_tokens":2]]
    if wrapped { payload["type"] = "token_usage_record" }
    return try line(at,payload,kind:wrapped ? "event_msg" : "token_usage_record")
  }

  private func cumulative(_ at:Int) throws -> Data {
    let usage = ["input_tokens":50000,"cached_input_tokens":10000,"output_tokens":18000,"total_tokens":68000]
    return try line(at,["type":"token_count","info":["total_token_usage":usage,"last_token_usage":usage,
                   "model_context_window":120000] as ObjectMap])
  }

  private func append(_ data:Data, to file:URL) throws {
    let handle = try FileHandle(forWritingTo:file)
    defer { try? handle.close() }
    _ = try handle.seekToEnd()
    try handle.write(contentsOf:data)
  }

  private func desktop(_ at:Int, _ session:DesktopSession = DesktopSession()) throws -> Meter {
    let page = try session.project(["now":at,"from":midnight(at),"until":at+1,"cores":8,
                         "live":true,"collect":true,"unlimited":true,"impact":["processes":[]]],
                         owner:nil,visitor:{ _,_ in })
    let meter = try XCTUnwrap(page["meter"] as? ObjectMap)
    return try JSONDecoder().decode(Meter.self,from:JSONSerialization.data(withJSONObject:meter))
  }

  private func tree(_ at:Int) throws -> ObjectMap {
    try ExecutionCommand.run(["--since","1h","--details","--json"],now:at)
  }

  func testAnonymousTaskBoundarySurvivesRestartWithoutInventingUsage() throws {
    try isolated { _ in
      let path = try file()
      let start = try line(clock-55,["type":"task_started"])
      let totals = try cumulative(clock-30)
      try (start+totals+totals).write(to:path)
      let open = try desktop(clock)
      XCTAssertEqual(open.busyCount,1)
      XCTAssertEqual(open.estimatedAgents,1)
      XCTAssertEqual(open.totalToday,0)
      XCTAssertNil(open.recent.first?.turnKey)
      XCTAssertEqual(open.recent.first?.busySince,clock-55)
      let end = try line(clock+1,["type":"task_complete","duration_ms":56000,
                     "turn_token_usage":["input_tokens":50000],"last_agent_message":String(repeating:"x",count:9000)] as ObjectMap)
      try append(end.dropLast(),to:path)
      let partial = try desktop(clock+1)
      XCTAssertEqual(partial.busyCount,1)
      XCTAssertFalse(partial.problems.isEmpty)
      try append(Data([10]),to:path)
      let closed = try desktop(clock+2)
      XCTAssertEqual(closed.busyCount,0)
      XCTAssertEqual(closed.estimatedAgents,0)
      XCTAssertEqual(closed.recent.first?.signal,"Codex turn ended")
      XCTAssertEqual(closed.totalToday,0)
      XCTAssertTrue(try facts(Archive()).isEmpty)
      let document = try tree(clock+2)
      let rows = try XCTUnwrap(document["rows"] as? [ObjectMap])
      XCTAssertEqual(rows.count,1)
      XCTAssertEqual(rows.first?["kind"] as? String,"session")
      XCTAssertEqual(rows.first?["state"] as? String,"finished")
      XCTAssertNil((document["overall"] as? ObjectMap)?["total"])
      XCTAssertNil(rows.first?["elapsedSeconds"])
      try fm.removeItem(at:cache)
      let archived = try XCTUnwrap(tree(clock+2)["rows"] as? [ObjectMap])
      XCTAssertEqual(archived.first?["state"] as? String,"finished")
      try append(start+totals+end,to:path)
      XCTAssertEqual(try desktop(clock+3).estimatedAgents,0)
      var boundaries = [ExecutionTurn]()
      try Archive().visitTurns(clock-90,clock+4) { boundaries.append($0) }
      XCTAssertEqual(boundaries.count,2)
      XCTAssertTrue(boundaries.allSatisfy { $0.providerKey == nil })
    }
  }

  func testOnlyDistinctResponsesCountAndReplayCannotStealCompletionTiming() throws {
    try isolated { _ in
      let path = try file()
      let meta = try line(clock-111,["cwd":#"C:\Users\Fixture\Documents\Orchard"#],kind:"session_meta")
      let start = try line(clock-100,["type":"turn_started","turn_id":turn])
      let first = try response("alpha",at:clock-81)
      let second = try response("beta",at:clock-81,wrapped:true)
      let totals = try cumulative(clock-60)
      try (meta+start+first+first+second+totals+totals).write(to:path)
      let active = try desktop(clock)
      XCTAssertEqual(active.busyCount,1)
      XCTAssertEqual(active.recent.first?.busySince,clock-100)
      XCTAssertEqual(active.totalToday,70)
      XCTAssertEqual(active.today[0].fresh,40)
      XCTAssertEqual(active.today[0].cached,20)
      XCTAssertEqual(active.today[0].output,10)
      XCTAssertEqual(active.today[0].reasoning,4)
      XCTAssertEqual(try Archive().names()["CX-fixture001"],"Orchard")

      let complete = try line(clock+1,["type":"turn_complete","turn_id":turn,"duration_ms":101000,
                 "time_to_first_token_ms":0,"turn_token_usage":["input_tokens":60000],
                 "thread_token_usage":["input_tokens":600000]] as ObjectMap)
      let replay = try response("alpha",at:clock-1,wrapped:true)
      try append(replay+complete,to:path)
      for pass in 0..<2 {
        let ended = try desktop(clock+2+pass)
        XCTAssertEqual(ended.totalToday,70)
        XCTAssertEqual(ended.busyCount,0)
        XCTAssertEqual(ended.estimatedAgents,0)
        var timed = [String]()
        try Archive().visit(0,clock+4) { id,fact in
          if let value = fact.counts.telemetry?["turn-ms"] {
            XCTAssertEqual(value,101000)
            XCTAssertEqual(fact.counts.telemetry?["ttft-ms"],0)
            timed.append(id)
          }
        }
        XCTAssertEqual(timed,["beta"])
        if pass == 0 { try append(start+first+second+totals+complete,to:path) }
      }
      let doc = try tree(clock+3)
      let rows = try XCTUnwrap(doc["rows"] as? [ObjectMap])
      XCTAssertEqual(rows.count,2)
      XCTAssertEqual((doc["overall"] as? ObjectMap)?["total"] as? Int,70)
      XCTAssertEqual(rows.last?["elapsedSeconds"] as? Int,101)
      XCTAssertFalse(String(decoding:try JSONSerialization.data(withJSONObject:doc),as:UTF8.self).contains(turn))
    }
  }

  func testLateSameTurnUsageDoesNotWakeCompletedOrAbortedSession() throws {
    try isolated { _ in
      let path = try file()
      let start = try line(clock-40,["type":"task_started","turn_id":turn])
      let stop = try line(clock-14,["type":"turn_aborted","turn_id":turn])
      let other = try response("late",at:clock-5)
      try (start+stop+other).write(to:path)
      let memory = TokenCounter([0:sources[0].url])
      XCTAssertEqual(memory.update(clock).first?.output,5)
      for meter in [memory.meter,try desktop(clock)] {
        XCTAssertEqual(meter.busyCount,0)
        XCTAssertEqual(meter.estimatedAgents,0)
        XCTAssertEqual(meter.recent.first?.last,clock-5)
        XCTAssertEqual(meter.recent.first?.signal,"Codex turn ended")
      }
      let agents = try EngineRouter.query(["agents","--json","--scan"],now:clock)
      XCTAssertEqual(agents["estimatedAgents"] as? Int,0)
      let next = try response("unrelated",at:clock+1,turnID:"next")
      try append(next,to:path)
      let current = try desktop(clock+2)
      XCTAssertEqual(current.busyCount,0)
      XCTAssertEqual(current.estimatedAgents,1)
      XCTAssertEqual(current.totalToday,70)
    }
  }

  func testQuietStartExpiresAndCumulativeRecordsDoNotKeepItBusy() throws {
    try isolated { _ in
      let path = try file()
      let start = try line(clock-890,["type":"turn_started","turn_id":turn])
      try (start + cumulative(clock-2)).write(to:path)
      let session = DesktopSession()
      let memory = TokenCounter([0:sources[0].url])
      XCTAssertTrue(memory.update(clock).isEmpty)
      XCTAssertEqual(memory.meter.busyCount,1)
      XCTAssertEqual(try desktop(clock,session).busyCount,1)
      try append(cumulative(clock+12),to:path)
      XCTAssertTrue(memory.update(clock+13).isEmpty)
      for meter in [memory.meter,try desktop(clock+13,session)] {
        XCTAssertEqual(meter.busyCount,0)
        XCTAssertEqual(meter.estimatedAgents,0)
        XCTAssertEqual(meter.totalToday,0)
      }
    }
  }

  func testOldNamedTurnDoesNotBorrowAnotherTurnsFreshResponse() throws {
    try isolated { _ in
      let path = try file()
      let start = try line(clock-1800,["type":"task_started","turn_id":turn])
      let independent = try response("other",at:clock-3,turnID:"different-turn")
      try (start+independent).write(to:path)
      let memory = TokenCounter([0:sources[0].url])
      _ = memory.update(clock)
      for meter in [memory.meter,try desktop(clock)] {
        XCTAssertEqual(meter.busyCount,0)
        XCTAssertEqual(meter.recent.first?.last,clock-3)
        XCTAssertEqual(meter.totalToday,35)
      }
      let current = try response("current",at:clock+1)
      try append(current,to:path)
      let active = try desktop(clock+2)
      XCTAssertEqual(active.busyCount,1)
      XCTAssertEqual(active.recent.first?.busySince,clock-1800)
      XCTAssertEqual(active.totalToday,70)
    }
  }

  func testBoundedTailAndStreamingReaderAgreeOnTurnAliases() throws {
    try isolated { _ in
      let path = try file()
      let start = try line(clock-180,["type":"turn_started","turn_id":turn])
      let a = try response("first",at:clock-12)
      let b = try response("last",at:clock-11)
      let empty = try line(clock-10,["turn_id":turn,"response_id":"empty","usage":["output_tokens":0]] as ObjectMap,
                           kind:"token_usage_record")
      let stop = try line(clock-4,["type":"turn_completed","turn_id":turn,"duration_ms":176000,
                              "last_agent_message":String(repeating:"x",count:9000)] as ObjectMap)
      try (start+a+b+a+empty+stop.dropLast()).write(to:path)
      let h = History()
      h.tick(clock)
      let stream = LogReader(h)
      stream.read(path,false)
      XCTAssertEqual(h.snapshot().meter.busyCount,1)
      XCTAssertEqual(h.pending.count,2)
      let restored = History()
      restored.tick(clock)
      restored.record("latest",0,"demo","CX-fixture001",clock-11,Counts(fresh:1),turnKey:ExecutionTurn.key(turn))
      var budget = 65536
      let recovery = LogReader(restored)
      recovery.recoverTurn(path,0,budget:&budget)
      XCTAssertEqual(restored.lastSeen["CX-fixture001"]?.busySince,clock-180)
      try append(Data([10]),to:path)
      recovery.recoverTurn(path,0,budget:&budget)
      stream.read(path,false)
      XCTAssertEqual(restored.snapshot().meter.estimatedAgents,0)
      XCTAssertEqual(restored.pending.count,1)
      XCTAssertEqual(h.snapshot().meter.estimatedAgents,0)
      XCTAssertEqual(h.timings.count,1)
      XCTAssertEqual(h.timings.first?.1,"last")
      XCTAssertEqual(h.timings.first?.2["turn-ms"],176000)
    }
  }
}
