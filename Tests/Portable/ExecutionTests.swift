import Foundation
import XCTest
@testable import AgentMeterEngine

final class ExecutionTests: XCTestCase {
  typealias Row = [String: Any]
  private let now = 1_798_050_000

  private func fixture(_ body: (Archive) throws -> Void) throws {
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let context = EngineContext(home: dir, support: dir, sources: Source.defaults)
    try EngineContext.$active.withValue(context) {
      XCTAssertEqual(Archive.file.deletingLastPathComponent().path, dir.path)
      try body(Archive(write: true))
    }
  }

  private func measurements(_ at: Int? = nil) -> Impact {
    let load = Load(t: at ?? now, seconds: 2, cores: 8, physical: 1024, systemCPU: nil,
                    swap: nil, thermal: "Unknown", direct:nil, children:nil, other:nil, visible: 4, sampled: 4)
    let rows = [
      ImpactRow(born: 100, id: 10, parent: 1, root: 10, name: "claude", provider: "Claude", child: false,
                cpu: 100, memory: 10, read: 0, written: 5),
      ImpactRow(born: 110, id: 11, parent: 10, root: 10, name: "zsh", provider: "Claude", child: true,
                cpu: 50, memory: 20, read: 1, written: 0),
      ImpactRow(born: 120, id: 12, parent: 11, root: 12, name: "codex", provider: "Codex", child: false,
                cpu: 50, memory: 30, read: 2, written: 40),
      ImpactRow(born: 130, id: 13, parent: 12, root: 12, name: "swiftc", provider: "Codex", child: true,
                memory: 40, written: 10)
    ]
    return Impact(load: load, rows: rows, notes: [])
  }

  private func current() -> Meter {
    var meter = History().snapshot().meter
    let job = TerminalJob(id: "build", pid: 11, start: now - 70, tools: ["Codex"], processBorn: 110)
    meter.updated = now
    meter.recent = [
      Agent(jobs: [job], processBorn: 100, signal: "Claude busy status + live PID",
            busySince: now - 80, processID: 10, id: "CC-root", provider: 1, model: "m", last: now - 12, running: true),
      Agent(processBorn: 120, signal: "Codex turn started", busySince: now - 50, processID: 12,
            id: "CX-nested", provider: 0, model: "gpt", last: now - 5, running: true)
    ]
    return meter
  }

  private func query(_ options: [String] = []) throws -> Row {
    try ExecutionCommand.run(["--since", "1h", "--details", "--json"] + options, now: now)
  }

  private func object(_ row: Row, _ key: String) throws -> Row { try XCTUnwrap(row[key] as? Row) }
  private func nodes(_ row: Row) throws -> [Row] { try XCTUnwrap(row["rows"] as? [Row]) }
  private func find(_ rows: [Row], _ key: String) throws -> Row {
    try XCTUnwrap(rows.first { $0["id"] as? String == key })
  }

  func testMixedProviderReconciliationAndBranchSelection() throws {
    try fixture { db in
      let parent = Fact(time: now - 45, source: 1, model: "claude-opus-5-6", session: "CC-root",
        counts: Counts(fresh: 10, cached: 20, output: 30, write: 5, reasoning: 10,
                       telemetry: ["tool-calls": 2, "finish-code": 3]))
      let helper = Fact(time: now - 35, source: 1, model: "unpriced-model", session: "CC-root",
        counts: Counts(fresh: 7, output: 3, telemetry: ["finish-code": 4]))
      let nested = Fact(time: now - 10, source: 0, model: "gpt-6.3-astra", session: "CX-nested",
        counts: Counts(fresh: 7, cached: 4, output: 9, telemetry: ["finish-code": 5]))
      for _ in 0..<2 {
        try db.save([("a",parent),("b",helper),("c",nested)], changes: [:], samples: [],
                    helperLinks: [(1,"b","CC-root","worker")])
      }
      try JSONEncoder().encode(current()).write(to: cache)
      try JSONEncoder().encode(measurements()).write(to: Impact.file)
      let tree = try query()
      XCTAssertTrue(JSONSerialization.isValidJSONObject(tree))
      let rows = try nodes(tree)
      XCTAssertEqual(tree["roots"] as? Int, 1)
      XCTAssertEqual(rows.count, 8)
      let parentRow = try find(rows,"CC-root")
      XCTAssertEqual(try object(parentRow,"direct")["total"] as? Int, 60)
      XCTAssertEqual(try object(parentRow,"inclusive")["total"] as? Int, 90)
      XCTAssertEqual(try find(rows,"CC-root/helper-worker")["parent"] as? String, "CC-root")
      XCTAssertEqual(try find(rows,"pid-11@110")["parent"] as? String, "CC-root/job-build")
      XCTAssertEqual(try find(rows,"CX-nested")["parent"] as? String, "pid-11@110")
      XCTAssertEqual(try find(rows,"pid-12@120")["parent"] as? String, "CX-nested")
      let totals = try object(tree,"overall")
      XCTAssertEqual(totals["records"] as? Int, 3)
      XCTAssertEqual(totals["pricedRecords"] as? Int, 2)
      XCTAssertEqual(totals["estimatedUSD"] as? Double ?? -1, parent.cost.total + nested.cost.total, accuracy: 1e-9)
      XCTAssertEqual(totals["cpuKnown"] as? Int, 3)
      XCTAssertEqual(totals["cpuCores"] as? Double, 2)
      XCTAssertEqual(totals["cpuPercent"] as? Double, 25)
      XCTAssertEqual(totals["processes"] as? Int, 4)
      XCTAssertEqual(totals["writtenBytes"] as? Int, 55)
      XCTAssertEqual(totals["memoryBytes"] as? Int, 100)
      XCTAssertEqual(totals["failed"] as? Int, 1)
      XCTAssertEqual(totals["blocked"] as? Int, 1)
      XCTAssertEqual(totals["toolCalls"] as? Int, 2)
      XCTAssertEqual(totals["toolCallsKnown"] as? Int, 1)
      XCTAssertEqual(totals["write"] as? Int, 5)
      XCTAssertEqual(totals["thinking"] as? Int, 10)
      let direct = try rows.map { try object($0,"direct") }
      XCTAssertEqual(direct.compactMap { $0["total"] as? Int }.reduce(0,+), 90)
      XCTAssertEqual(direct.compactMap { $0["memoryBytes"] as? Int }.reduce(0,+), 100)
      let branch = try query(["--root","CX-nested","--limit","1"])
      XCTAssertEqual(try nodes(branch).count, 1)
      XCTAssertEqual(branch["matches"] as? Int, 3)
      XCTAssertEqual(branch["nextOffset"] as? Int, 1)
      XCTAssertEqual(try object(branch,"overall")["total"] as? Int, 20)
      XCTAssertEqual(try object(branch,"overall")["memoryBytes"] as? Int, 70)
      let page = try query(["--root","CX-nested","--offset","1"])
      XCTAssertEqual(try nodes(page).count, 2)
      XCTAssertEqual(page["truncated"] as? Bool, false)
      let account = try query(["--account","CC"])
      XCTAssertEqual(try object(account,"overall")["total"] as? Int, 70)
      XCTAssertEqual(try object(account,"overall")["processes"] as? Int, 2)
      XCTAssertEqual(try object(query(["--state","busy"]),"overall")["total"] as? Int, 90)
      XCTAssertEqual(try nodes(query(["--root","unknown"])).count, 0)
    }
  }

  func testTurnReplayAfterRestartAndAbortWithoutRawIDs() throws {
    try fixture { db in
      let history = History()
      history.tick(now)
      let reader = LogReader(history)
      let privateID = "private-full-turn-identifier"
      func line(_ delta: Int, _ type: String, _ payload: Row) throws {
        let iso = ISO8601DateFormatter().string(from: dateAt(now + delta))
        reader.parse(try JSONSerialization.data(withJSONObject: [
          "type": type, "timestamp": iso, "payload": payload
        ]), "CX-session", false)
      }
      try line(-80, "event_msg", ["type":"task_started","turn_id":privateID])
      let response: Row = ["response_id":"response-1","turn_id":privateID,"model":"m",
                           "usage":["input_tokens":5,"output_tokens":7]]
      try line(-78, "token_usage_record", response)
      try line(-77, "token_usage_record", response)
      XCTAssertEqual(history.turns.count, 1)
      try db.save(history.pending, changes: [:], samples: [], turns:history.turns)
      history.turns.removeAll()
      try line(-50, "event_msg", ["type":"turn_aborted","turn_id":privateID])
      for _ in 0..<2 { try db.save([], changes: [:], samples: [], turns:history.turns) }
      let result = try query()
      let rows = try nodes(result)
      XCTAssertEqual(rows.count, 2)
      let item = try XCTUnwrap(rows.first { $0["kind"] as? String == "turn" })
      XCTAssertEqual(item["state"] as? String, "finished")
      XCTAssertEqual(item["outcome"] as? String, "aborted")
      XCTAssertEqual(item["elapsedSeconds"] as? Int, 30)
      XCTAssertEqual(try object(item,"direct")["total"] as? Int, 12)
      let raw = String(decoding:try JSONSerialization.data(withJSONObject:result), as: UTF8.self)
      XCTAssertFalse(raw.contains(privateID))
      XCTAssertFalse(raw.contains("response-1"))
      // An end event after the exclusive cutoff must not leak into the past.
      let earlier = try query(["--until","1m"])
      let turn = try XCTUnwrap(nodes(earlier).first { $0["kind"] as? String == "turn" })
      XCTAssertEqual(turn["state"] as? String, "unknown")
      XCTAssertNil(turn["ended"])
      XCTAssertNil(turn["outcome"])
      XCTAssertNil(turn["elapsedSeconds"])
      XCTAssertNil(ExecutionTurn.key(String(repeating:"a", count:257)))
      XCTAssertNil(ExecutionTurn.key(""))
      XCTAssertEqual(ExecutionTurn.key("a")?.count, 16)
    }
  }

  func testStaleMissingReusedAndConflictingPIDs() throws {
    try fixture { _ in
      let meter = current()
      let original = measurements()
      let owner = meter.recent[0], job = try XCTUnwrap(owner.jobs?.first)
      let valid = ExecutionSnapshot(now: now, meter: meter, impact: original)
      XCTAssertEqual(valid.process(for:owner)?.id, 10)
      XCTAssertEqual(valid.process(for:job,owner:owner)?.id, 11)
      var changed = original
      changed.rows[0].born = 140
      let reused = ExecutionSnapshot(now:now,meter:meter,impact:changed)
      XCTAssertNil(reused.process(for:owner))
      XCTAssertNil(reused.process(for:job,owner:owner))
      let graph = try ExecutionTree(ExecutionOptions(["--since","1h"],now:now),
                                    archive:nil,snapshot:reused).report()
      let shell = try find(nodes(graph),"pid-11@110")
      XCTAssertNil(shell["parent"])
      XCTAssertEqual(shell["evidence"] as? String, "parent-identity-mismatch")
      let missing = ExecutionSnapshot(now: now, meter: meter, impact: nil)
      XCTAssertNil(missing.process(for:owner))
      XCTAssertEqual(missing.impactState,"missing")
      let skew = ExecutionSnapshot(now: now, meter: meter, impact: measurements(now + 6))
      XCTAssertEqual(skew.impactState,"clock-skew")
      XCTAssertNil(skew.impact)
      let stale = ExecutionSnapshot(now: now + 91, meter: meter, impact: original)
      XCTAssertEqual(stale.meterState,"stale")
      XCTAssertNil(stale.impact)
      XCTAssertNil(ExecutionSnapshot(now:now,meter:meter,impact:measurements(now - 1)).process(for:owner))
      var conflicting = meter
      var claim = owner
      claim.id = "CC-different"
      conflicting.recent.append(claim)
      XCTAssertNil(ExecutionSnapshot(now:now,meter:conflicting,impact:original).process(for:owner))
      var swapped = meter
      swapped.profileKeys = ["CX"]
      XCTAssertEqual(ExecutionSnapshot(now:now,meter:swapped,impact:original).meterState,"profile-mismatch")
      changed = original
      changed.rows.append(changed.rows[0])
      let duplicate = ExecutionSnapshot(now:now,meter:meter,impact:changed)
      XCTAssertNil(duplicate.process(for:owner))
      XCTAssertEqual(duplicate.duplicatedProcesses,[10])
    }
  }

  func testDetachedProcessesCyclesExplicitZeroAndWarmup() throws {
    try fixture { _ in
      var data = measurements()
      data.rows[0].parent = 11
      data.rows[0].born = 110
      data.rows[2].parent = 999
      data.rows[2].child = true
      data.rows[3].born = nil
      try JSONEncoder().encode(data).write(to: Impact.file)
      let result = try query(), rows = try nodes(result)
      XCTAssertEqual(result["roots"] as? Int, 4)
      XCTAssertEqual(try find(rows,"pid-10@110")["evidence"] as? String,"conflicting-ancestry")
      XCTAssertEqual(try find(rows,"pid-12@120")["evidence"] as? String,"parent-unavailable")
      XCTAssertEqual(try find(rows,"pid-13@unknown")["evidence"] as? String,"parent-identity-mismatch")
      XCTAssertTrue(rows.allSatisfy { ($0["state"] as? String) == "unknown" })
      XCTAssertEqual(try object(find(rows,"pid-11@110"),"direct")["writtenBytes"] as? Int,0)
      XCTAssertEqual(try object(result,"overall")["processes"] as? Int,4)
      XCTAssertNil(try object(result,"overall")["total"])
      data.load.seconds = 0
      try JSONEncoder().encode(data).write(to: Impact.file)
      let warm = try object(query(),"overall")
      XCTAssertTrue(warm["cpuPercent"] is NSNull)
      XCTAssertTrue(warm["writtenBytes"] is NSNull)
      XCTAssertEqual(warm["memoryBytes"] as? Int,100)
      let historical = try query(["--until","1m"])
      XCTAssertEqual(try nodes(historical).count,0)
      XCTAssertEqual(try object(historical,"coverage")["resources"] as? String,"historical")
    }
  }

  func testConflictingHelperAndWaitingHaveNoInventedUsage() throws {
    try fixture { db in
      let fact = Fact(time:now-10,source:1,model:"m",session:"CC-root",counts:Counts(output:20))
      try db.save([("test",fact)], changes:[:], samples:[],
                  helperLinks:[(1,"test","CC-root","one"),(1,"test","CC-root","two")])
      var meter = current()
      var waiter = meter.recent[0]
      waiter.jobs = nil
      waiter.running = false
      waiter.signal = ExecutionSnapshot.waitSignal("waiting_for_permission")
      waiter.last = now - 2
      meter.waiting = [waiter]
      meter.recent = []
      try JSONEncoder().encode(meter).write(to:cache)
      try JSONEncoder().encode(measurements()).write(to:Impact.file)
      let result = try query(["--state","waiting"])
      let rows = try nodes(result)
      let parent = try find(rows,"CC-root")
      XCTAssertEqual(parent["state"] as? String,"waiting")
      XCTAssertEqual(parent["idleSeconds"] as? Int,2)
      XCTAssertNil(parent["elapsedSeconds"])
      XCTAssertEqual(try object(parent,"direct")["records"] as? Int,0)
      let unassigned = try XCTUnwrap(rows.first { $0["kind"] as? String == "unassigned" })
      XCTAssertEqual(unassigned["confidence"] as? String,"unknown")
      XCTAssertEqual(try object(unassigned,"direct")["total"] as? Int,20)
      XCTAssertEqual(try object(result,"overall")["total"] as? Int,20)
      XCTAssertEqual(try object(result,"coverage")["conflictingRecords"] as? Int,1)
      XCTAssertNil(ExecutionSnapshot.waitSignal("idle"))
    }
  }

  func testStrictOptions() throws {
    for args in [["--since"],["--until","bogus"],["--root",""],["--limit","0"],
                 ["--state","sleeping"],["--account","missing"],["--offset","-1"],
                 ["--details","--compact"],["--json","--json"],["--command","diagnose"]] {
      XCTAssertThrowsError(try ExecutionOptions(args,now:now), "\(args)")
    }
  }
}
