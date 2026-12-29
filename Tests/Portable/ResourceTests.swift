import Foundation
import XCTest
@testable import AgentMeterEngine

final class ResourceTests: XCTestCase {
  private let now = 1_798_320_000
  private typealias Row = [String: Any]

  private func isolated(_ body: () throws -> Void) throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let context = EngineContext(home: root, support: root, sources: Source.defaults)
    try EngineContext.$active.withValue(context) {
      XCTAssertEqual(Impact.file.deletingLastPathComponent().path, root.path)
      try body()
    }
  }

  private var sample: Row {
    let processes: [Row] = [
      ["pid": 10, "parent": 1, "born": "123", "provider": "Codex", "name": "codex", "child": false,
       "cpuPct": 20, "memoryBytes": 200, "readBps": 0, "writeBps": 100],
      ["pid": 11, "parent": 10, "parentAI": 10, "born": "124", "provider": "Codex", "name": "make",
       "child": true, "cpuPct": 50, "memoryBytes": 200, "writeBps": 30_000_000],
      ["pid": 12, "parent": 1, "born": "125", "provider": "Ollama", "name": "ollama",
       "memoryBytes": 10, "child": false],
    ]
    return ["sampleSeconds": 2.0, "cpuPct": 70, "physicalBytes": 1024, "memoryBytes": 410,
      "availableBytes": 256, "readBps": 0, "writeBps": 30_000_100, "directWriteBps": 100,
      "childWriteBps": 30_000_000, "linkedProcesses": 3, "cpuSamples": 2, "writeSamples": 2,
      "readSamples": 1, "processes": processes, "includeChildren": true,
      "monitor": ["cpuPct": 0.25, "memoryBytes": 10, "writeBps": 4],
      "thresholds": ["cpuPct": 69, "ramPct": 34, "writeMBps": 29]]
  }

  private var payload: Row {
    ["asOf": now, "cores": 8, "liveDashboard": true, "impact": sample]
  }

  private func rows(_ result: Row, _ key: String = "rows") throws -> [Row] {
    try XCTUnwrap(result[key] as? [Row])
  }

  private func capture(_ options: [String], _ data: Row? = nil) throws -> Row {
    let answer = try EngineRouter.query(["resource-bridge", "command"] + options + ["--json"],
                                        now: now, payload: data ?? payload)
    let text = try XCTUnwrap(answer["text"] as? String)
    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? Row)
  }

  func testCacheAndDashboardAliasesRankAndNormalizeTheSameReading() throws {
    try isolated {
      let observation = Impact.desktop(sample, at: now, cores: 8)
      try JSONEncoder().encode(observation).write(to: Impact.file)
      let options = ["impact", "--tree", "--pid", "10", "--sort", "write"]
      let desktop = try capture(options)
      let cached = try EngineRouter.query(options, now: now)
      for key in ["impact", "load", "matched", "rows", "processes", "matches"] {
        let live = try JSONSerialization.data(withJSONObject: [key: desktop[key] as Any], options: .sortedKeys)
        let saved = try JSONSerialization.data(withJSONObject: [key: cached[key] as Any], options: .sortedKeys)
        XCTAssertEqual(live, saved, key)
      }
      let items = try rows(desktop)
      XCTAssertEqual(items.compactMap { $0["id"] as? Int }, [10, 11])
      XCTAssertEqual(items.compactMap { $0["depth"] as? Int }, [0, 1])
      XCTAssertEqual(items.last?["cpu"] as? Double, 400)
      XCTAssertEqual(items.last?["cpuCores"] as? Double, 4)
      XCTAssertEqual(items.last?["cpuPercent"] as? Double, 50)
      XCTAssertEqual(items.last?["cpuPct"] as? Double, 50)
      XCTAssertEqual(items.last?["written"] as? Int, 60_000_000)
      XCTAssertEqual(items.last?["writeBps"] as? Int, 30_000_000)
      XCTAssertTrue(items.last?["readBps"] is NSNull)
      XCTAssertEqual(items.first?["readBps"] as? Int, 0)
      XCTAssertEqual(try rows(desktop,"processes").last?["born"] as? String, "124")
      let grouped = try capture(["disk", "--by", "provider", "--limit", "1"])
      XCTAssertEqual(grouped["timestamp"] as? Int, now)
      XCTAssertEqual(grouped["matches"] as? Int, 2)
      XCTAssertEqual(try rows(grouped,"clients").first?["id"] as? String, "Codex")
      XCTAssertEqual(try rows(grouped,"providers").first?["processes"] as? Int, 2)
      XCTAssertEqual((grouped["matched"] as? Row)?["count"] as? Int, 3)
      let local = try capture(["impact", "--scope", "local"])
      XCTAssertEqual(try rows(local).compactMap { $0["pid"] as? Int }, [12])
      XCTAssertTrue(try rows(local).first?["writeBps"] is NSNull)
      let compact = try capture(["disk", "--provider", "codex", "--scope", "children", "--compact"])
      XCTAssertEqual(compact["matches"] as? Int, 1)
      XCTAssertNil(compact["rows"])
      XCTAssertNil(compact["processes"])
    }
  }

  func testDiagnosticsShareThresholdsActionsAndMeasuredCoverage() throws {
    try isolated {
      var data = payload
      data["attention"] = 2
      data["readErrors"] = 4
      data["reported"] = [QuotaBridge.displayName(0)]
      data["quotas"] = ["0/300": ["usedPct": 88, "reset": now + 3600, "observed": now]]
      data["detected"] = [QuotaBridge.displayName(0), "Offline test source"]
      let desktop = try capture(["diagnose"], data)
      let badges = try EngineRouter.query(["resource-bridge", "findings"], now: now, payload: data)
      let checks = try rows(desktop, "diagnostics")
      XCTAssertEqual(checks.compactMap { $0["check"] as? String },
        try rows(badges, "diagnostics").compactMap { $0["check"] as? String })
      let targets = Set(checks.filter { $0["severity"] as? String == "warning" }.compactMap { $0["target"] as? String })
      XCTAssertEqual(targets, ["cpu", "ram", "disk", "agents", "settings", "quotas"])
      XCTAssertTrue(checks.contains { $0["check"] as? String == "Process I/O" && $0["severity"] as? String == "info" })
      XCTAssertTrue(checks.contains { $0["check"] as? String == "Process CPU" })
      XCTAssertTrue(checks.contains { $0["reading"] as? String == "No logs today" })
      XCTAssertTrue(checks.contains { $0["reading"] as? String == "12.0% left" })
      XCTAssertTrue(checks.contains { ($0["hint"] as? String)?.contains("PID 11") == true })
      XCTAssertEqual(desktop["partial"] as? Bool, true)
      XCTAssertEqual((desktop["monitor"] as? Row)?["cpuPct"] as? Double, 0.25)
      XCTAssertEqual((desktop["thresholds"] as? Row)?["writeMBps"] as? Int, 29)
      let impact = Impact.desktop(sample, at: now, cores: 8)
      try JSONEncoder().encode(impact).write(to: Impact.file)
      var meter = History().snapshot().meter
      meter.updated = now
      let review = AgentReview(failed: 1, blocked: 0, limited: 0, reported: 1, longRun: true)
      meter.quietReview = [Agent(review: review, id: "CX-q", provider: 0, model: "synthetic", last: now - 200)]
      meter.recent = [Agent(id: "CX-r", provider: 0, model: "synthetic", last: now - 500, running: true)]
      try JSONEncoder().encode(meter).write(to: cache)
      let native = try EngineRouter.query(["diagnose"], now: now)
      for reading in [desktop,native] {
        XCTAssertEqual(reading["linkedProcesses"] as? Int,3)
        XCTAssertEqual(reading["directProcesses"] as? Int,2)
        XCTAssertEqual(reading["childProcesses"] as? Int,1)
        XCTAssertEqual(reading["directWriteBps"] as? Double,100)
        XCTAssertEqual(reading["childWriteBps"] as? Double,30_000_000)
        XCTAssertEqual(reading["readBps"] as? Double,0)
        XCTAssertTrue(reading["diskWriteBps"] is NSNull)
        XCTAssertNil(reading["processes"])
        let route = FleetToolQuery(name:.diagnose)
        let scoped = try FleetProjection(query:route,key:[UInt8](repeating:3,count:32)).project(reading)
        XCTAssertEqual(scoped["childWriteBps"] as? Double,30_000_000)
        XCTAssertEqual(scoped["directWriteBps"] as? Double,100)
        XCTAssertTrue(scoped["diskWriteBps"] is NSNull)
        let json = try JSONSerialization.data(withJSONObject:scoped)
        XCTAssertFalse(String(decoding:json,as:UTF8.self).contains("PID 11"))
      }
      let findings = try rows(native, "diagnostics")
      XCTAssertTrue(findings.contains { $0["check"] as? String == "Agents to review" })
      XCTAssertTrue(findings.contains { $0["check"] as? String == "Busy signal" })
      XCTAssertTrue(findings.contains { $0["check"] as? String == "High AI writes" })
      XCTAssertFalse(native["partial"] as? Bool ?? true)
    }
  }

  func testMissingAndStaleCountersCannotTriggerOrImplyAZero() throws {
    try isolated {
      var raw = sample
      raw["sampleSeconds"] = 96
      raw["physicalBytes"] = false
      raw["memoryBytes"] = -1
      raw["availableBytes"] = true
      raw["thresholds"] = ["cpuPct": false, "ramPct": -1, "writeMBps": 0] as Row
      var data = payload
      data["impact"] = raw
      data["quotas"] = ["0/300": ["usedPct": 99, "reset": now - 10, "observed": now - 20]]
      let output = try capture(["impact"], data)
      let rates = try XCTUnwrap(output["impact"] as? Row)
      for key in ["cpuPercent", "cpuCores", "writeBps", "memoryBytes", "physicalBytes", "availableBytes"] {
        XCTAssertTrue(rates[key] is NSNull, key)
      }
      let findings = try rows(capture(["diagnose"], data), "diagnostics")
      XCTAssertEqual(findings.compactMap { $0["check"] as? String }, ["Rate sampling"])
      XCTAssertEqual((rates["thresholds"] as? Row)?["cpuPct"] as? Int, 60)
      data["asOf"] = now - 91
      XCTAssertThrowsError(try capture(["diagnose"], data))
      XCTAssertThrowsError(try EngineRouter.query(["impact","--sample"], now: now))
      XCTAssertThrowsError(try EngineRouter.query(["diagnose"], now: now))
      let stale = Impact.desktop(sample, at: now - 91, cores: 8)
      try JSONEncoder().encode(stale).write(to: Impact.file)
      XCTAssertThrowsError(try EngineRouter.query(["impact"], now: now))
      let state = try EngineRouter.query(["resource-bridge","cache","disk"], now: now)
      XCTAssertEqual(state["ready"] as? Bool, false)
      XCTAssertNil(measuredSum([Int.max,1]))
      XCTAssertNil(measuredSum([nil,nil]))
      XCTAssertEqual(measuredSum([nil,0]), 0)
    }
  }

  func testCounterDisagreementRetainsMeasurementsAndSkipsCPUFindings() throws {
    try isolated {
      var raw = sample
      raw["cpuPct"] = 100
      raw["cpuPctRaw"] = 112.5
      raw["systemCPUPercent"] = 75
      var data = payload
      data["impact"] = raw
      let output = try capture(["impact"], data)
      let gauges = try XCTUnwrap(output["impact"] as? Row)
      XCTAssertEqual(gauges["cpuPct"] as? Double, 100)
      XCTAssertEqual(gauges["cpuPctRaw"] as? Double, 112.5)
      XCTAssertEqual(gauges["cpuPercent"] as? Double, 112.5)
      XCTAssertEqual(gauges["cpuCores"] as? Double, 9)
      XCTAssertEqual(gauges["sampleSkew"] as? Bool, true)
      XCTAssertEqual(output["sampleSkew"] as? Bool, true)
      let findings = try rows(capture(["diagnose"], data), "diagnostics")
      XCTAssertFalse(findings.contains { $0["check"] as? String == "High AI CPU" })
      XCTAssertTrue(findings.contains { $0["check"] as? String == "High AI writes" })
      var history = IncidentResources(IncidentPeriod(at: now))
      raw["cpuPct"] = 98
      raw["cpuPctRaw"] = 98
      for i in 0..<15 {
        history.local(Impact.desktop(raw, at: now - i * 60, cores: 8).load)
      }
      var scan = IncidentScan(period: IncidentPeriod(at: now))
      history.evaluate(&scan)
      XCTAssertFalse(scan.checks.contains { $0.rule == .cpu })
    }
  }

  func testLiveUsageChangesRequireTwoMeasuredWindowsAndStayAnonymous() throws {
    try isolated {
      let h = History()
      h.tick(now)
      for i in 0..<3 {
        h.record("p\(i)", 0, "test", "CX-private", now - 910 - i, Counts(fresh: 1000))
        h.record("q\(i)", 0, "test", "CX-other", now - 910 - i, Counts(fresh: 2000))
        h.record("b\(i)", 0, "test", "CX-other", now - i, Counts(fresh: 500, cached: 90_000))
        if i < 2 { h.record("c\(i)", 0, "test", "CX-private", now - i, Counts(fresh: 60_000)) }
      }
      XCTAssertNil(h.snapshot().meter.usageIncrease)
      h.record("c2", 0, "test", "CX-private", now - 2, Counts(fresh: 60_000))
      var meter = h.snapshot().meter
      let change = try XCTUnwrap(meter.usageIncrease)
      XCTAssertEqual(change, ["sessions": 1, "current": 180_000, "previous": 3000])
      let item = try XCTUnwrap(EngineDiagnostics(meter).evaluate(nil, now: now).first { $0.check == "Session tokens increased" })
      XCTAssertFalse(item.summary.contains("private"))
      var data = payload
      data["usageIncrease"] = change
      let checks = try rows(capture(["diagnose"], data), "diagnostics")
      XCTAssertTrue(checks.contains { $0["reading"] as? String == item.reading })
      data["partial"] = true
      let partial = try rows(capture(["diagnose"], data), "diagnostics")
      XCTAssertFalse(partial.contains { $0["check"] as? String == item.check })
      meter.profileKeys = ["other"]
      XCTAssertNil(EngineDiagnostics(meter).increase)
    }
  }

  func testArchivedQueriesHonorMissingIntervalsAndOnlyJoinOverlappingUsage() throws {
    try isolated {
      let db = try Archive(write: true)
      let load = Impact.desktop(sample, at: now, cores: 8).load
      var earlier = load
      earlier.t = now - 120
      earlier.seconds = 60
      earlier.cpu = nil
      earlier.peakCPUPercent = nil
      earlier.written = nil
      let one = Fact(time: now - 1, source: 0, model: "test", session: "CX-s", counts: Counts(fresh: 17))
      let two = Fact(time: now - 2, source: 0, model: "other", session: "CX-e", counts: Counts(output: 7))
      try db.save([("1",one), ("2",two)], changes: [:], samples: [earlier, load])
      let summary = try EngineRouter.query(["disk", "--since", "1h"], now: now)
      XCTAssertEqual(summary["samples"] as? Int, 2)
      XCTAssertEqual(summary["observedSeconds"] as? Double, 62)
      XCTAssertEqual(summary["cpuObservedSeconds"] as? Double, 2)
      XCTAssertEqual(summary["averageCPUPercent"] as? Double, 70)
      XCTAssertEqual(summary["writtenSamples"] as? Int, 1)
      XCTAssertEqual(summary["written"] as? Int, 60_000_200)
      XCTAssertTrue(summary["diskWrite"] is NSNull)
      XCTAssertGreaterThan((summary["coverage"] as? Row)?["gapSeconds"] as? Int ?? 0, 3000)
      XCTAssertNil(summary["series"])
      for tool in ["impact","disk"] {
        let flags = [tool,"--since","1h","--details","--json"]
        let local = try EngineRouter.query(flags,now:now)
        let query = try FleetToolQuery(FleetControlCommand.Options(["inspect","studio"] + flags),now:now)
        let wire = try FleetToolReports.export(query,now:now,key:[UInt8](repeating:0x74,count:32))
        let checked = try FleetToolReports.checked(query,wire,at:now)
        let readings = try rows(local,"series")
        XCTAssertEqual(readings.count,2)
        XCTAssertNil(readings[0]["writeBps"])
        XCTAssertEqual(readings[1]["writeBps"] as? Double,30_000_100)
        XCTAssertEqual(try JSONSerialization.data(withJSONObject:readings,options:.sortedKeys),
                       try JSONSerialization.data(withJSONObject:rows(checked,"series"),options:.sortedKeys))
        XCTAssertTrue(ProcessReport.text(local,topic:tool).contains("2 nonempty time buckets"))
      }
      let matching = try EngineRouter.query(["impact", "--at", String(now-1)], now: now)
      XCTAssertEqual(matching["records"] as? Int, 1)
      XCTAssertEqual(matching["tokens"] as? Int, 17)
      XCTAssertEqual(matching["attribution"] as? String, "time overlap only")
      XCTAssertThrowsError(try EngineRouter.query(["impact", "--at", String(now-2)], now: now))
    }
  }

  func testOptionsRejectAmbiguousRequestsBeforeSampling() throws {
    try isolated {
      for args in [["disk","--limit","0"], ["impact","--sort","missing"], ["diagnose","--tree"],
                   ["impact","--since","1h","--sample"], ["impact","--scope","all","--at","10"],
                   ["impact","--tree","--by","provider"], ["disk","--json","--json"],
                   ["impact","--pid","-1"], ["impact","--until","today"], ["disk",""]] {
        XCTAssertThrowsError(try EngineRouter.query(["resource-bridge","prepare"] + args, now: now))
      }
      for topic in ["impact","disk","diagnose"] {
        XCTAssertTrue(EngineRouter.handles([topic]))
        XCTAssertNotNil(try EngineRouter.query(["help",topic], now: now)["help"])
      }
      XCTAssertFalse(EngineRouter.handles(["resource-bridge"]))
    }
  }
}
