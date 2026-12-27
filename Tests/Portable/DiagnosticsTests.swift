import Foundation
import XCTest
@testable import AgentMeterEngine

final class DiagnosticsTests: XCTestCase {
  private let at = 1_798_320_000
  private var period: IncidentPeriod { IncidentPeriod(at: at) }
  private typealias Rule = IncidentObservation.Rule
  private func inProfile(_ body: (URL) throws -> Void) throws {
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let local = Source(label: "Local", key: "P8", kind: 6, path: dir.appendingPathComponent("local").path, enabled: true)
    let context = EngineContext(home: dir, support: dir, sources: Source.defaults + [local])
    try EngineContext.$active.withValue(context) { try body(dir) }
  }

  private func sample(_ minutes: Int, _ hot: Bool = false) -> Load {
    var l = Load(t: at - minutes * 60, seconds: 60, cores: 8, physical: 8_000_000_000,
                 systemCPU: nil, swap: hot ? 900_000_000 : 0, thermal: "Unknown",
                 direct: nil, children: nil, other: nil, visible: 5, sampled: 5)
    l.cpu = hot ? 720 : 24
    l.runtimeCPU = hot ? 400 : 0
    l.memory = hot ? 2_000_000_000 : 80_000_000
    l.availableMemory = hot ? 100_000_000 : 6_000_000_000
    l.children = hot ? 200_000_000 : 0
    l.written = l.children
    l.monitorCPU = 1.6
    l.monitorMemory = 20_000_000
    l.monitorWrites = 600
    return l
  }

  private func findings(_ scan: IncidentScan) -> Set<Rule> {
    Set(scan.checks.filter(\.triggered).map(\.rule))
  }

  private func resourceScan(_ bad: Bool, clock: Int? = nil) -> IncidentScan {
    let p = IncidentPeriod(at: clock ?? at)
    var resources = IncidentResources(p)
    for i in 0..<90 {
      var load = sample(i, bad && i < 15)
      load.t = p.at - i * 60
      resources.local(load)
    }
    var result = IncidentScan(period: p)
    resources.evaluate(&result)
    result.overhead = resources.overhead()
    return result
  }

  func testResourceReplayAndObserverOverhead() throws {
    let changed = resourceScan(true)
    XCTAssertEqual(findings(changed), [.cpu, .runtimeCPU, .writes, .children, .memory, .pressure, .swap])
    let writes = try XCTUnwrap(changed.checks.first { $0.rule == .children })
    XCTAssertEqual(writes.samples, 15)
    XCTAssertEqual(writes.baselineSamples, 5)
    XCTAssertEqual(writes.baseline, 0)
    XCTAssertEqual(try XCTUnwrap(writes.observed), 200_000_000 / 60.0, accuracy: 0.001)
    XCTAssertEqual(changed.overhead["cpuCores"] as? Double, 0.016)
    XCTAssertEqual(changed.overhead["cpuPercent"] as? Double, 0.2)
    XCTAssertEqual(changed.overhead["writeBytesPerSecond"] as? Double, 10)
    XCTAssertEqual(changed.overhead["memoryBytes"] as? Double, 20_000_000)
    XCTAssertTrue(findings(resourceScan(false)).isEmpty)
  }

  func testNoFalseAlertsOnFortyEightHealthyWorkloads() {
    var falsePositives = 0
    for seed in 0..<48 {
      var resources = IncidentResources(period)
      for i in 0..<90 {
        var reading = sample(i, (i + seed) % 17 == 0)
        // Two occasional peaks and moderate variation are not sustained increases.
        reading.cpu = Double(8 * ((seed * i + i / 3) % 26 + 20))
        if i == 4 { reading.cpu = 800 }
        if (i + seed) % 19 == 0 { reading.children = nil }
        resources.local(reading)
      }
      var scan = IncidentScan(period: period)
      resources.evaluate(&scan)
      XCTAssertGreaterThanOrEqual(scan.checks.count, 7)
      falsePositives += findings(scan).count
    }
    XCTAssertEqual(falsePositives, 0)
  }

  func testMissingSamplesAndDuplicateMinutesCannotTriggerOrRecover() {
    var resources = IncidentResources(period)
    for _ in 0..<30 { resources.local(sample(0, true)) }
    for i in 1..<15 {
      var load = sample(i, true)
      load.seconds = i == 1 ? .nan : 0
      resources.local(load)
    }
    var scan = IncidentScan(period: period)
    resources.evaluate(&scan)
    XCTAssertTrue(scan.checks.isEmpty)
    var stale = IncidentResources(period)
    for i in 3..<80 { stale.local(sample(i, i < 15)) }
    stale.evaluate(&scan)
    XCTAssertTrue(scan.checks.isEmpty)
    XCTAssertTrue(stale.overhead()["cpuPercent"] is NSNull)
    XCTAssertEqual(stale.overhead()["cpuPercentSamples"] as? Int, 12)
  }

  func testFleetDoesNotBlendHostsOrCountSilentMachines() throws {
    var first = FleetTimeline.Host(id: "one", machineID: "abcd", platform: "Windows", timestamp: at, state: "fresh")
    first.history = (0..<90).map { [at - $0 * 60, $0 < 15 ? 630 : 100, -1, $0 < 15 ? 3_000_000 : 0, -1] }
    var other = FleetTimeline.Host(id: "two", machineID: nil, platform: "Linux", timestamp: at, state: "fresh")
    other.history = (0..<90).map { [at - $0 * 60, 500, 10, 0, 0] }
    let stale = FleetTimeline.Host(id: "three", machineID: nil, timestamp: at - 600,
                               history: first.history, state: "stale")
    let missing = FleetTimeline.Host(id: "four", machineID: nil)
    let revoked = FleetTimeline.Host(id: "off", machineID: nil, state: "revoked")
    let prefs = try IncidentOptions(["--fleet", "--details"], now: at)
    let scan = try DiagnosticsCommand.fleet([first, other, stale, missing, revoked], period: period, options: prefs)
    let active = scan.checks.filter(\.triggered)
    XCTAssertEqual(active.filter { $0.rule == .coverage }.map(\.host).sorted(), ["four", "three"])
    XCTAssertTrue(active.filter { $0.rule != .coverage }.allSatisfy { $0.host == "one" })
    XCTAssertTrue(active.contains { $0.rule == .cpuIncrease && $0.observed == 63 && $0.baseline == 10 })
    XCTAssertTrue(active.contains { $0.rule == .writes && $0.cause.contains("network") })
    XCTAssertFalse(scan.checks.contains { $0.host == "off" })
    XCTAssertEqual(scan.coverage["freshResources"] as? Int, 2)
    first.timestamp = at + 10
    let tolerated = try DiagnosticsCommand.fleet([first], period: period, options: prefs)
    XCTAssertEqual(tolerated.coverage["freshResources"] as? Int, 1)
    XCTAssertEqual(tolerated.checks.first { $0.rule == .coverage }?.observed, 0)
    XCTAssertTrue(findings(tolerated).contains(.cpuIncrease))
    XCTAssertThrowsError(try DiagnosticsCommand.fleet([first], period: period,
      options: IncidentOptions(["--host", "absent"], now: at)))
  }

  func testCacheObservationNormalizesMissingInvalidAndZero() throws {
    try inProfile { _ in
      let h = History()
      h.tick(at)
      let reader = LogReader(h)
      let time = ISO8601DateFormatter().string(from: dateAt(at))
      for (i, cached) in ([nil, false, 0, 5, 1000] as [Any?]).enumerated() {
        var usage: ObjectMap = ["input_tokens": 10, "output_tokens": 2]
        usage["cached_input_tokens"] = cached
        let payload: ObjectMap = ["response_id": String(i), "usage": usage, "turn_id": "t\(i)"]
        let row: ObjectMap = ["timestamp": time, "type": "token_usage_record", "payload": payload]
        reader.parse(try JSONSerialization.data(withJSONObject: row), "CX-example", false)
      }
      XCTAssertEqual(h.pending.map { $0.1.counts.cacheObserved }, [false, false, true, true, false])
      let db = try Archive(write: true)
      try db.save(h.pending, changes: [:], samples: [])
      try db.save([], changes: [:], samples: [], timings: [(0, "2", ["turn-ms": 1300])])
      var result: Counts?
      try db.visit(at, at + 1) { id, fact in if id == "2" { result = fact.counts } }
      XCTAssertEqual(result?.cacheObserved, true)
      XCTAssertEqual(result?.telemetry?["turn-ms"], 1300)
      XCTAssertFalse(Counts(fresh: 1).cacheObserved)
      XCTAssertTrue(Counts(cached: 1).cacheObserved)
    }
  }

  func testHistoricalUsageAndCoverageFromReopenedArchive() throws {
    try inProfile { dir in
      func fixture(_ window: Int, _ i: Int) -> (String, Fact) {
        let changed = window == 0
        let counts = Counts(fresh: changed ? 150_000 : 2_000, cached: changed ? 0 : 20_000,
                            output: 100, telemetry: ["cache-observed": 1, "finish-code": changed ? 5 : 1])
        return ("\(window)-\(i)", Fact(time: at - 900 * window - i, source: 0,
          model: "gpt-6.3-astra", session: "CX-example", counts: counts))
      }
      let rows = (0...8).flatMap { w in (0..<5).map { fixture(w, $0) } }
      do {
        let db = try Archive(write: true)
        for _ in 0..<2 { try db.save(rows, changes: [:], samples: [], index: IndexResult(now: at)) }
      }
      let options = ["--at", String(at), "--details", "--json"]
      let report = try DiagnosticsCommand.run(options, now: at)
      XCTAssertTrue(JSONSerialization.isValidJSONObject(report))
      let findings = try XCTUnwrap(report["rows"] as? [[String: Any]])
      XCTAssertEqual(Set(findings.compactMap { $0["rule"] as? String }),
                     ["cache-drop", "token-spike", "cost-spike", "repeated-failures"])
      XCTAssertTrue(findings.allSatisfy { $0["samples"] as? Int == 5 })
      XCTAssertTrue(findings.allSatisfy { $0["action"] != nil && $0["evidence"] != nil })
      XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("incident-state.json").path))
      let before = try DiagnosticsCommand.run(["--at", String(at - 900)], now: at)
      XCTAssertEqual(before["active"] as? Int, 0)
      var partial = IndexResult(now: at)
      partial.unreadable = 1
      try Archive(write: true).save([], changes: [:], samples: [], index: partial)
      let incomplete = try DiagnosticsCommand.run(options, now: at)
      let included = try XCTUnwrap(incomplete["rows"] as? [[String: Any]])
      XCTAssertEqual(included.compactMap { $0["rule"] as? String }, ["repeated-failures"])
    }
  }

  func testMissingCacheAndDifferentScopesCannotCreateIncidents() throws {
    try inProfile { _ in
      var data = IncidentUsage(period)
      for window in 0..<8 {
        for i in 0..<4 {
          let counts = Counts(fresh: window == 0 ? 15_000 : 1_000, cached: window == 0 ? 0 : 9_000,
                              output: 10, telemetry: ["finish-code": window == 0 ? 5 : 1])
          data.record(Fact(time: at - 900 * window - i, source: 1, model: "new",
                           session: "CC-s\(i)", counts: counts))
          data.record(Fact(time: at - 900 * window - i, source: 0, model: "old", session: "CX-s",
                           counts: Counts(fresh: 700, output: 1)))
        }
      }
      var result = IncidentScan(period: period)
      data.evaluate(&result)
      XCTAssertTrue(findings(result).isEmpty)
      XCTAssertFalse(result.checks.contains { $0.rule == .cache || $0.rule == .cost })
    }
  }

  func testMatchedSpeedRequiresEvidenceAndRuntimeFailuresNeedNoUsage() throws {
    try inProfile { _ in
      func matched(_ changed: Bool, _ complete: Bool) -> IncidentScan {
        var data = IncidentUsage(period)
        for i in 0..<20 {
          let current = i < 5
          let info = LabEvidence(runtime: "vllm", hostID: complete ? "0123456789abcdef" : nil,
            platform: "linux", runtimeVersion: changed && !current ? "1.2" : "1.3",
            modelRevision: "rev", quantization: "fp16", context: 2048, concurrent: 1, state: .warm)
          let counts = Counts(fresh: 40, output: 101,
                              telemetry: ["decode-count": 100, "eval-ms": current ? 5000 : 1000], lab: info)
          data.record(Fact(time: at - (current ? i : i + 900), source: 5, model: "model",
                           session: "P8-local", counts: counts))
        }
        var result = IncidentScan(period: period)
        data.evaluate(&result)
        return result
      }
      let speed = try XCTUnwrap(matched(false, true).checks.first { $0.rule == .speed })
      XCTAssertTrue(speed.triggered)
      XCTAssertEqual(speed.observed, 20)
      XCTAssertEqual(speed.baseline, 100)
      XCTAssertEqual(speed.samples, 5)
      XCTAssertEqual(speed.baselineSamples, 15)
      XCTAssertTrue(findings(matched(true, true)).isEmpty)
      XCTAssertTrue(findings(matched(false, false)).isEmpty)
      var data = IncidentUsage(period)
      for i in 0..<4 {
        data.lifecycle(LabEvent(source: 5, id: "\(i)", time: at, model: "m",
                                evidence: LabEvidence(runtime: "ollama", kind: i == 0 ? .oom : .failed)))
      }
      var scan = IncidentScan(period: period)
      data.evaluate(&scan)
      XCTAssertEqual(findings(scan), [.oom, .runtimeFailure])
    }
  }

  func testRuntimeFailureWithUsageCountsOnceAlongsideStandaloneEvents() throws {
    try inProfile { _ in
      let db = try Archive(write: true)
      func event(_ id: String, kind: LabEvidence.Kind = .failed) -> LabEvent {
        LabEvent(source: 5, id: id, time: at, model: "m",
                 evidence: LabEvidence(runtime: "ollama", kind: kind))
      }
      let failed = event("joined")
      let fact = Fact(time: at, source: 5, model: "m", session: "P8-local",
                      counts: Counts(fresh: 100, output: 1, lab: failed.evidence))
      try db.save([(failed.id, fact)], changes: [:], samples: [],
                  labEvents: [failed, event("second"), event("restart", kind: .restart)])
      let first = try DiagnosticsCommand.local(db, live: nil, period: period, details: true)
      XCTAssertFalse(findings(first).contains(.runtimeFailure))
      try db.save([], changes: [:], samples: [], labEvents: [event("third"), event("oom", kind: .oom)])
      let second = try DiagnosticsCommand.local(db, live: nil, period: period, details: true)
      XCTAssertEqual(findings(second), [.runtimeFailure, .oom])
      let failure = try XCTUnwrap(second.checks.first { $0.rule == .runtimeFailure })
      XCTAssertEqual(failure.observed, 3)
      XCTAssertEqual(failure.samples, 4)
    }
  }
}

extension DiagnosticsTests {
  func testLiveQuietJobRequiresMatchedLifetimesAndNoActiveChild() throws {
    try inProfile { _ in
      var meter = History().snapshot().meter
      meter.updated = at
      var session = Agent(busySince: at - 1_200, processID: 22, id: "CC-id", provider: 1,
                          model: "model", last: at - 700, running: true)
      session.processBorn = 100
      meter.recent = [session]
      var impact = Impact(load: sample(0), rows: [
        ImpactRow(born: 100, id: 22, parent: 5, root: 22, name: "claude", provider: "Claude",
                  child: false, cpu: 0, read: 0, written: 0),
        ImpactRow(born: 101, id: 23, parent: 22, root: 22, name: "sh", provider: "Claude",
                  child: true, cpu: 0, read: 0, written: 0),
      ], notes: [])
      func inspect() throws -> Set<Rule> {
        let live = ExecutionSnapshot(now: at, meter: meter, impact: impact)
        return findings(try DiagnosticsCommand.local(nil, live: live, period: period, details: true))
      }
      XCTAssertEqual(try inspect(), [.agent])
      meter.recent[0].jobs = [TerminalJob(id: "task", pid: 23, start: at - 950, tools: [], processBorn: 101)]
      XCTAssertEqual(try inspect(), [.subprocess])
      meter.recent[0].busySince = at - 10
      XCTAssertTrue(try inspect().isEmpty)
      meter.recent[0].busySince = at - 1_200
      meter.recent[0].jobsPartial = true
      XCTAssertTrue(try inspect().isEmpty)
      meter.recent[0].jobsPartial = false
      impact.includeChildren = false
      XCTAssertTrue(try inspect().isEmpty)
      impact.includeChildren = true
      impact.load.seconds = 0.01
      XCTAssertTrue(try inspect().isEmpty)
      impact.load.seconds = 1
      XCTAssertEqual(try inspect(), [.subprocess])
      impact.rows[1].born = 500
      XCTAssertTrue(try inspect().isEmpty)
      impact.rows[1].born = 101
      impact.rows[1].cpu = 70
      XCTAssertTrue(try inspect().isEmpty)
      impact.rows[1].cpu = 0
      impact.rows[1].written = nil
      XCTAssertTrue(try inspect().isEmpty)
      impact.rows[1].written = 0
      impact.rows.append(ImpactRow(born: 102, id: 24, parent: 23, root: 22, name: "cc", provider: "Claude",
                                   child: true, cpu: 50))
      XCTAssertTrue(try inspect().isEmpty)
      meter.updated -= 100
      XCTAssertTrue(try inspect().isEmpty)
    }
  }

  func testAckCooldownAndRecoveryNeedPositiveEvidence() throws {
    try inProfile { dir in
      let file = dir.appendingPathComponent("state.json")
      let scan = resourceScan(true)
      let id = try XCTUnwrap(scan.checks.first { $0.rule == .children }?.id)
      func run(_ args: [String], _ input: IncidentScan) throws -> [[String: Any]] {
        let request = try IncidentOptions(args, now: input.period.at)
        let report = try IncidentState.apply(request, to: input, file: file)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(report))
        return try XCTUnwrap(report["rows"] as? [[String: Any]])
      }
      let poll = ["poll", "--rule", "child-writes", "--cooldown", "60"]
      XCTAssertEqual(try run(poll, scan).count, 1)
      XCTAssertEqual(try run([], scan).first { $0["id"] as? String == id }?["state"] as? String, "cooldown")
      XCTAssertTrue(try run(poll, resourceScan(true, clock: at + 59)).isEmpty)
      XCTAssertEqual(try run(poll, resourceScan(true, clock: at + 60)).count, 1)
      let ack = try run(["ack", id, "--for", "180"], resourceScan(true, clock: at + 61))
      XCTAssertEqual(ack.first?["state"] as? String, "acknowledged")
      XCTAssertTrue(try run(poll, resourceScan(true, clock: at + 130)).isEmpty)
      let beforeGap = try Data(contentsOf: file)
      XCTAssertTrue(try run(poll, IncidentScan(period: IncidentPeriod(at: at + 140))).isEmpty)
      XCTAssertEqual(try Data(contentsOf: file), beforeGap)
      let replay = try run(["--at", String(at)], scan)
      XCTAssertTrue(replay.allSatisfy { $0["state"] as? String == "open" })
      XCTAssertEqual(try run(["unack", id], resourceScan(true, clock: at + 150)).first?["state"] as? String, "open")
      XCTAssertEqual(try run(poll, resourceScan(true, clock: at + 151)).count, 1)
      let recovery = try run(poll, resourceScan(false, clock: at + 1_200))
      XCTAssertEqual(recovery.first?["state"] as? String, "recovered")
      XCTAssertTrue(try run(poll, resourceScan(false, clock: at + 1_201)).isEmpty)
      XCTAssertThrowsError(try run(["ack", id], resourceScan(false, clock: at + 1_202)))
      try Data("bad".utf8).write(to: file)
      XCTAssertThrowsError(try run(poll, scan))
      XCTAssertEqual(try Data(contentsOf: file), Data("bad".utf8))
    }
  }

  func testFilteredPollDoesNotConsumeHiddenIncidents() throws {
    var state = IncidentState()
    let request = try IncidentOptions(["poll", "--limit", "1"], now: at)
    let first = try state.report(request, resourceScan(true))
    let next = try state.report(request, resourceScan(true))
    XCTAssertEqual(state.entries.count, 2)
    XCTAssertEqual(first["matches"] as? Int, 7)
    XCTAssertEqual(next["matches"] as? Int, 6)
    XCTAssertEqual(next["suppressed"] as? Int, 1)
  }

  func testArgumentValidationAndExactBoundaries() throws {
    for args in [["--limit", "0"], ["--limit", "201"], ["--json", "--json"], ["--at", String(at + 1)],
                 ["poll", "--at", String(at)], ["--host", "one", "--fleet"], ["ack", "bad"],
                 ["ack", "aaaaaaaaaaaaaaaa", "--for", "0"], ["poll", "--cooldown", "1"],
                 ["--for", "60"], ["--severity", "unknown"], ["--rule", "missing"], ["delete"]] {
      XCTAssertThrowsError(try IncidentOptions(args, now: at), "\(args)")
    }
    XCTAssertNil(period.index(at + 1))
    XCTAssertEqual(period.index(at), 0)
    XCTAssertEqual(period.index(at - 899), 0)
    XCTAssertEqual(period.index(at - 900), 1)
    XCTAssertEqual(period.index(period.baselineFrom), 96)
    XCTAssertNil(period.index(period.baselineFrom - 1))
  }
}

extension DiagnosticsTests {
  func testSynchronizedVolumeRequiresCompleteUnambiguousProviderMinutes() throws {
    let host = FleetTimeline.Host(id: "demo", machineID: String(repeating: "2", count: 32),
                                  timestamp: at, state: "fresh")
    let end = at / 60 * 60
    let complete = IncidentPeriod(at: end - 1)
    let rows = (1...75).map { minute in
      FleetTimeline.Usage(minute: end - minute * 60, provider: "Codex", account: "CX",
                          fresh: minute <= 15 ? 20_000 : 500, cached: 30_000, output: 100,
                          records: 3, partial: false)
    }
    func check(_ records: [FleetTimeline.Usage]) -> IncidentScan {
      var scan = IncidentScan(period: period)
      IncidentFleetUsage.evaluate(records, host: host, period: complete, into: &scan)
      return scan
    }
    let scan = check(rows)
    let signal = try XCTUnwrap(scan.checks.first)
    XCTAssertEqual(signal.host, "demo")
    XCTAssertEqual(signal.scope, "Codex")
    XCTAssertEqual(signal.rule, .tokens)
    XCTAssertEqual(signal.observed, 301_500)
    XCTAssertEqual(signal.baseline, 9_000)
    XCTAssertEqual(signal.samples, 45)
    XCTAssertEqual(signal.baselineSamples, 4)
    XCTAssertEqual(signal.window?.until, end)
    XCTAssertTrue(signal.triggered)
    XCTAssertTrue(check(Array(rows.dropFirst())).checks.isEmpty)
    XCTAssertTrue(check(rows + [rows[5]]).checks.isEmpty)
    var incomplete = rows
    incomplete[32].partial = true
    XCTAssertTrue(check(incomplete).checks.isEmpty)
    let aggregate = FleetTimeline.Usage(minute: rows[5].minute, provider: "Codex", account: nil,
                                        fresh: 20_000, cached: 30_000, output: 100, records: 3, partial: false)
    XCTAssertTrue(check(rows + [aggregate]).checks.isEmpty)
    let separate = FleetTimeline.Usage(minute: rows[6].minute, provider: "Codex", account: "P0",
                                       fresh: 20_000, cached: 30_000, output: 100, records: 3, partial: false)
    let split = try XCTUnwrap(check(rows + [separate]).checks.first)
    XCTAssertEqual(split.observed, 321_600)
  }

  func testReadOnlyPresentationRecoveryAndClear() throws {
    try inProfile { dir in
      let file = dir.appendingPathComponent("notifications.json")
      let active = resourceScan(true)
      let id = try XCTUnwrap(active.checks.first { $0.rule == .children }?.id)
      func command(_ args: [String], _ scan: IncidentScan) throws -> [String: Any] {
        try IncidentState.apply(IncidentOptions(args, now: scan.period.at), to: scan, file: file)
      }
      _ = try command(["ack", id], active)
      let unchanged = try Data(contentsOf: file)
      XCTAssertThrowsError(try command(["clear", id], active))
      let report = try command(["--details", "--rule", "child-writes"], active)
      XCTAssertTrue(DiagnosticsCommand.text(report).contains("Muted"))
      XCTAssertEqual(IncidentDisplay(report).rows.first?.operation, "unack")
      XCTAssertEqual(try Data(contentsOf: file), unchanged)
      let recovery = resourceScan(false, clock: at + 2_400)
      let result = try command([], recovery)
      XCTAssertEqual(IncidentDisplay(result).rows.first?.operation, "clear")
      _ = try command(["clear", id], recovery)
      XCTAssertEqual(try command([], recovery)["matches"] as? Int, 0)
      let date = String(at - 1200)
      let replay = try DiagnosticsCommand.run(["--at", date, "--display"], now: at)
      XCTAssertTrue(JSONSerialization.isValidJSONObject(replay))
      XCTAssertTrue((replay["display"] as? [String: Any])?["period"] as? String != nil)
      XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("incident-state.json").path))
    }
  }

  func testFutureFleetObservationNotAnIncidentDuringReplay() throws {
    let future = FleetTimeline.Host(id: "after", machineID: nil, latestObserved: at + 300, state: "clock-skew")
    let request = try IncidentOptions(["--host", "AFTER", "--at", String(at), "--details"], now: at + 600)
    let snapshot = try DiagnosticsCommand.fleet([future], period: period, options: request)
    XCTAssertTrue(snapshot.checks.isEmpty)
    XCTAssertFalse(snapshot.gaps.isEmpty)
  }
}
