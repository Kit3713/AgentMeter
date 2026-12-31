import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

final class LabTests: XCTestCase {
  private typealias Row = [String: Any]
  private let now = 1_798_323_400
  private let local = 5

  private func isolated(_ body: (URL) throws -> Void) throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let profile = Source(label: "Local test", key: "P1", kind: 6, path: root.appendingPathComponent("usage").path, enabled: true)
    let context = EngineContext(home: root, support: root, sources: Source.defaults + [profile])
    try EngineContext.$active.withValue(context) { try body(root) }
  }

  private func metadata(_ version: String = "1.0") -> Row {
    ["runtime": "vllm", "host_id": "1234567890abcdef", "platform": "linux",
     "runtime_version": version, "model_revision": "rev-01", "quantization": "FP8",
     "context_tokens": 4096, "concurrency": 1, "queue_depth": 0, "state": "warm",
     "request_energy_wh": 0.5]
  }

  private func response(_ id: String, at: Int, version: String = "1.0", elapsed: Int = 500) -> Row {
    ["id": id, "model": "synthetic", "created": at, "agentmeter": metadata(version),
     "usage": ["prompt_tokens": 200, "completion_tokens": 21, "prompt_tokens_details": ["cached_tokens": 20]],
     "metrics": ["time_to_first_token_ms": 120.2, "generation_time_ms": elapsed,
                 "queue_time_ms": 4.5, "tokens_per_second": 31.25, "mean_itl_ms": 25] as Row,
     "prompt": "must be omitted", "output": "must be omitted"]
  }

  private func persist(_ reader: LogReader, to archive: Archive, partial: Bool = false) throws {
    let h = reader.h
    try archive.save(h.pending, changes: [:], samples: [], labEvents: h.labEvents,
                     index: IndexResult(now: now, exhausted: partial))
  }
  private func reader() -> LogReader {
    let h = History()
    h.tick(now)
    return LogReader(h)
  }

  func testSelectionKeysSurviveChangingRanksForTwoHosts() throws {
    try isolated { _ in
      let db = try Archive(write: true)
      let firstHost = "1111111111111111", secondHost = "2222222222222222"
      let summary = ["--details"]
      let compare = ["compare", "--before", "1.0", "--after", "2.0", "--details"]
      func add(_ reader: LogReader, _ host: String, version: String, ago: Int) {
        var row = response("hidden-request-\(ago)", at: now - ago, version: version)
        var meta = metadata(version)
        meta["host_id"] = host
        row["agentmeter"] = meta
        reader.local(row,local)
      }
      func ranking(_ args: [String]) throws -> [String] {
        let report = try LabCommand.run(args, now: now)
        let rows = try XCTUnwrap(report["rows"] as? [Row])
        let keys = try rows.map { row in
          let key = try XCTUnwrap(row["selectionKey"] as? String)
          let title = try XCTUnwrap(row["selectionTitle"] as? String)
          XCTAssertTrue(title.contains(try XCTUnwrap(row["hostID"] as? String)))
          XCTAssertFalse(key.contains("hidden-request"))
          XCTAssertTrue(JSONSerialization.isValidJSONObject(row))
          return key
        }
        XCTAssertEqual(Set(keys).count,keys.count)
        return keys
      }
      let initial = reader()
      add(initial,firstHost,version:"1.0",ago:600)
      add(initial,secondHost,version:"1.0",ago:500)
      add(initial,secondHost,version:"1.0",ago:400)
      add(initial,firstHost,version:"2.0",ago:90)
      add(initial,secondHost,version:"2.0",ago:100)
      try persist(initial,to:db)
      let oldBuilds = try ranking(summary), oldMatches = try ranking(compare)
      XCTAssertEqual(oldBuilds.count,4)
      XCTAssertEqual(oldMatches.count,2)
      let updates = reader()
      add(updates,firstHost,version:"1.0",ago:300)
      add(updates,firstHost,version:"1.0",ago:200)
      add(updates,secondHost,version:"2.0",ago:30)
      try persist(updates,to:db)
      let builds = try ranking(summary), matches = try ranking(compare)
      XCTAssertEqual(Set(builds),Set(oldBuilds))
      XCTAssertEqual(builds.first,oldBuilds.dropFirst().first)
      XCTAssertEqual(matches,Array(oldMatches.reversed()))
    }
  }

  func testSelectionIdentityIncludesConfigurationAndComparisonPair() throws {
    let versions = ["compare", "--before", "1.0", "--after", "2.0"]
    let query = try LabQuery(versions, now: now)
    let row: Row = ["source":"LOCAL", "hostID":"1234567890abcdef", "platform":"linux",
      "runtime":"ollama", "model":"demo|2:xx", "runtimeVersion":"1.2", "modelRevision":"rev01",
      "quantization":"Q4", "contextTokens":4096, "state":"warm", "concurrency":1, "queueDepth":0,
      "inputBand":256, "cachedBand":0, "outputBand":64]
    func key(_ input: Row, _ q: LabQuery) throws -> String {
      try XCTUnwrap(q.identified(input)["selectionKey"] as? String)
    }
    let original = try key(row, query)
    for field in row.keys {
      var changed = row
      changed[field] = NSNull()
      XCTAssertNotEqual(try key(changed,query),original,field)
    }
    var changed = row
    changed["metrics"] = ["decode-tps":40]
    changed["lastAt"] = now
    changed["beforeRequests"] = 12
    XCTAssertEqual(try key(changed,LabQuery(versions + ["--details","--since","1h"],now:now)),original)
    XCTAssertNotEqual(try key(row,LabQuery(versions + ["--vary","model"],now:now)),original)
    XCTAssertNotEqual(try key(row,LabQuery(["compare","--before","1.0","--after","2.1"],now:now)),original)
    XCTAssertNotEqual(try key(row,LabQuery(["compare","--before","0.9","--after","2.0"],now:now)),original)
    XCTAssertNotEqual(try key(row,LabQuery([],now:now)),original)
    XCTAssertNotEqual(try key(["model":"a|b","runtimeVersion":"c"],query),
                      try key(["model":"a","runtimeVersion":"b|c"],query))
  }

  func testVLLMSingleStreamAndDurationBoundaries() throws {
    try isolated { _ in
      let log = reader()
      var row = response("one", at: now)
      log.local(row, local)
      let c = try XCTUnwrap(log.h.pending.first?.1.counts)
      XCTAssertEqual(c.fresh, 180)
      XCTAssertEqual(c.cached, 20)
      XCTAssertEqual(c.output, 21)
      XCTAssertEqual(c.telemetry?["decode-count"], 20)
      XCTAssertEqual(c.telemetry?["ttft-ms"], 120)
      XCTAssertEqual(c.telemetry?["queue-ms"], 5)
      XCTAssertEqual(c.lab?.overallTPS, 31.25)
      XCTAssertNil(c.telemetry?["reported-tps"])
      XCTAssertEqual(LabEvidence.decodeTPS(c), 40)
      var report = Report.Values()
      report.add(c)
      XCTAssertEqual(report.value("decode-tps"), 40)
      row["id"] = "single-token"
      row["usage"] = ["prompt_tokens": 3, "completion_tokens": 1]
      log.local(row, local)
      XCTAssertNil(log.h.pending.last?.1.counts.telemetry?["eval-ms"])
      row["id"] = "multistream"
      row["choices"] = [["index": 0], ["index": 1]]
      row["usage"] = ["prompt_tokens": 3, "completion_tokens": 20]
      log.local(row, local)
      XCTAssertNil(log.h.pending.last?.1.counts.telemetry?["eval-ms"])
      XCTAssertNil(log.h.pending.last?.1.counts.lab?.overallTPS)
      row["id"] = "missing"
      row["choices"] = nil
      row["metrics"] = ["generation_time_ms": true, "time_to_first_token_ms": -1, "tokens_per_second": Double.infinity] as Row
      log.local(row, local)
      XCTAssertNil(log.h.pending.last?.1.counts.telemetry?["ttft-ms"])
      XCTAssertNil(log.h.pending.last?.1.counts.telemetry?["eval-ms"])
      XCTAssertNil(log.h.pending.last?.1.counts.lab?.overallTPS)
    }
  }

  func testProviderBoundariesAndMissingTelemetry() throws {
    try isolated { _ in
      let log = reader()
      log.local(["model": "m", "created": now, "id": "a", "done": true, "eval_count": 40,
                 "eval_duration": 500_000_000, "prompt_eval_count": 50, "prompt_eval_cached_count": 40,
                 "prompt_eval_duration": 200_000_000], local)
      let a = try XCTUnwrap(log.h.pending.last?.1.counts)
      XCTAssertEqual(a.lab?.runtime, "ollama")
      XCTAssertEqual(LabEvidence.prefillTPS(a), 50)
      log.local(["model": "m", "created": now, "id": "b", "usage": ["prompt_tokens": 50, "completion_tokens": 10],
                 "timings": ["prompt_n": 20, "cache_n": 30, "prompt_ms": 100, "predicted_n": 10, "predicted_ms": 200]], local)
      let b = try XCTUnwrap(log.h.pending.last?.1.counts)
      XCTAssertEqual(b.lab?.runtime, "llama.cpp")
      XCTAssertEqual(LabEvidence.prefillTPS(b), 200)
      XCTAssertEqual(LabEvidence.decodeTPS(b), 50)
      log.local(["model_instance_id": "m", "created": now, "response_id": "c",
                 "stats": ["input_tokens": 50, "total_output_tokens": 10, "reasoning_output_tokens": 5,
                           "tokens_per_second": 37.5, "model_load_time_seconds": 0.0] as Row], local)
      let c = try XCTUnwrap(log.h.pending.last?.1.counts)
      XCTAssertEqual(c.lab?.runtime, "lmstudio")
      XCTAssertNil(c.lab?.state)
      XCTAssertEqual(c.total, 60)
      XCTAssertEqual(c.telemetry?["load-ms"], 0)
      XCTAssertNil(LabEvidence.decodeTPS(c))
      XCTAssertNil(LabEvidence.prefillTPS(Counts(fresh: 10, cached: 40, telemetry: ["prefill-ms": 100])))
      XCTAssertNil(LabEvidence.prefillTPS(Counts(fresh: 20, telemetry: ["prefill-ms": 100, "prefill-count": -1])))
      XCTAssertNil(LabEvidence.parse(["model": "vllm-server", "usage": ["completion_tokens": 10]]))
    }
  }

  func testConflictingCacheEvidenceAndUnfinishedGeneration() throws {
    try isolated { _ in
      let log = reader()
      var record: Row = ["model":"m", "created":now, "id":"conflict",
        "usage":["prompt_tokens":50, "completion_tokens":10, "prompt_tokens_details":["cached_tokens":0]] as Row,
        "timings":["cache_n":30, "prompt_n":20, "prompt_ms":100, "predicted_n":10, "predicted_ms":200]]
      log.local(record, local)
      let c = try XCTUnwrap(log.h.pending.last?.1.counts)
      XCTAssertEqual(c.cached, 0)
      XCTAssertTrue(c.cacheObserved)
      XCTAssertNil(LabEvidence.prefillTPS(c))
      XCTAssertEqual(LabEvidence.decodeTPS(c), 50)
      record = ["model":"m", "created":now, "id":"cache", "done":true,
                "eval_count":20, "prompt_eval_count":50, "prompt_eval_duration":100_000_000]
      for invalid: Any in [-1, 60, true, "unknown", NSNull()] as [Any] {
        record["prompt_eval_cached_count"] = invalid
        log.local(record, local)
      }
      XCTAssertEqual(log.h.pending.count, 1)
      record["prompt_eval_cached_count"] = nil
      record["done"] = false
      log.local(record, local)
      record["done"] = 1
      let data = try JSONSerialization.data(withJSONObject: record)
      log.other(data, "session", local)
      record["done"] = true
      record["id"] = nil
      record["timestamp"] = "invalid"
      log.local(record, local)
      XCTAssertEqual(log.h.pending.count, 1)
      record["response_id"] = "ollama"
      log.local(record, local)
      XCTAssertEqual(log.h.pending.count, 2)
      XCTAssertEqual(LabEvidence.prefillTPS(log.h.pending[1].1.counts), 500)
      XCTAssertFalse(log.h.pending[1].1.counts.cacheObserved)
    }
  }

  func testRollingLocalRatesCrossMidnightWithoutLeakingDailyTotals() throws {
    try isolated { _ in
      let h = History()
      let boundary = midnight(now)
      let timestamp = boundary + 120
      h.tick(timestamp - 900)
      let c = Counts(fresh: 30, output: 11, telemetry: ["eval-ms":100, "decode-count":10])
      h.record("outside", local, "older", "P1-test", timestamp - 900, c)
      h.tick(timestamp - 899)
      h.record("before", local, "overnight", "P1-test", timestamp - 899, c)
      h.tick(timestamp)
      h.record("after", local, "today", "P1-test", timestamp, c)
      h.record("future", local, "future", "P1-test", timestamp + 1, c)
      let snapshot = h.snapshot()
      XCTAssertEqual(Set(snapshot.localRates.keys), ["P1 overnight", "P1 today"])
      XCTAssertEqual(snapshot.localRates["P1 overnight"]?.value("decode-tps"), 100)
      XCTAssertEqual(snapshot.meter.today[local].total, 41)
      XCTAssertNil(snapshot.meter.models["P1 overnight"])
      h.tick(timestamp + 1)
      let next = h.snapshot()
      XCTAssertEqual(Set(next.localRates.keys), ["P1 today", "P1 future"])
      XCTAssertEqual(next.meter.today[local].total, 82)
    }
  }

  func testRollingLocalRatesExcludeForwardedOllamaUsageBeforeAndAfterRestore() throws {
    try isolated { _ in
      let log = reader()
      let native:Row = ["id":"native","model":"same","created":now,"done":true,
                        "prompt_eval_count":10,"eval_count":5,"eval_duration":100_000_000]
      var remote = native
      remote["id"] = "forwarded"
      remote["remote_model"] = "elsewhere"
      remote["eval_count"] = 40
      log.local(native,local)
      log.local(remote,local)
      log.local(["id":"generic","model":"unknown","created":now,"input":4,"output":3],local)
      let archive = try Archive(write:true)
      try persist(log,to:archive)
      let restored = History()
      restored.tick(now)
      restored.restoring = true
      try archive.visit(now-900,now+1,helpers:true) { id,fact in
        restored.record(id,fact.source,fact.model,fact.session,fact.time,fact.counts)
      }
      for snapshot in [log.h.snapshot(),restored.snapshot()] {
        XCTAssertEqual(snapshot.meter.today[local].total,72)
        XCTAssertEqual(snapshot.localRates["P1 same"]?.requests,1)
        XCTAssertEqual(snapshot.localRates["P1 same"]?.counts.output,5)
        XCTAssertEqual(snapshot.localRates["P1 same"]?.value("decode-tps"),50)
        XCTAssertEqual(snapshot.localRates["P1 unknown"]?.requests,1)
        XCTAssertNil(snapshot.localRates["P1 unknown"]?.value("decode-tps"))
      }
      let report = try LabCommand.run(["--json"],now:now)
      XCTAssertEqual(report["remoteExcluded"] as? Int,1)
      XCTAssertEqual(report["observations"] as? Int,2)
      XCTAssertEqual(report["withoutMetadata"] as? Int,1)
      XCTAssertTrue((report["note"] as? String)?.contains("unverified") == true)
    }
  }

  func testLifecycleWithoutTokensAndDeduplicationAfterRestart() throws {
    try isolated { root in
      let log = reader()
      var bad = response("failed", at: now)
      for kind in ["failed", "oom", "restart"] {
        var meta = metadata()
        meta["event"] = kind
        var row: Row = ["created": now, "id": kind, "agentmeter": meta, "error": "private text"]
        if kind != "restart" { row["model"] = "synthetic" }
        log.local(row, local)
        log.local(row, local)
        if kind == "failed" {
          bad["id"] = "partial-failure"
          bad["agentmeter"] = meta
          log.local(bad, local)
        }
      }
      log.local(response("one", at: now - 5), local)
      XCTAssertEqual(log.h.pending.count, 2)
      do {
        let db = try Archive(write: true)
        try persist(log, to: db)
        try persist(log, to: db)
      }
      let db = try Archive()
      XCTAssertEqual(try db.eventCount(0, now + 1, limit: 100), 2)
      var standalone = [LabEvent]()
      try db.visitLab(0, now + 1, lifecycleOnly: true) { standalone.append($0) }
      XCTAssertEqual(standalone.count, 3)
      XCTAssertTrue(standalone.allSatisfy { $0.counts == nil })
      let query = try LabQuery(["--details"], now: now)
      let result = try LabCommand.report(query, archive: db, selected: [local], usdPerKWh: 0.25)
      let rows = try XCTUnwrap(result["rows"] as? [Row])
      XCTAssertEqual(rows.count, 2)
      let data = try XCTUnwrap(rows.first { $0["model"] as? String == "synthetic" })
      XCTAssertEqual(data["requests"] as? Int, 4)
      XCTAssertEqual(data["completed"] as? Int, 1)
      XCTAssertEqual(data["failures"] as? Int, 3)
      XCTAssertEqual(data["outOfMemory"] as? Int, 1)
      XCTAssertEqual(data["energyWh"] as? Double, 2)
      XCTAssertEqual(data["electricityUSD"] as? Double, 0.0005)
      XCTAssertEqual(data["weightedDecodeTPS"] as? Int, 40)
      XCTAssertEqual(rows.first { $0["model"] is NSNull }?["restarts"] as? Int, 1)
      let serialized = String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
      for text in ["private text", "must be omitted", "partial-failure", root.path] {
        XCTAssertFalse(serialized.contains(text))
      }
    }
  }

  func testAcceptOnlyWhitelistedDimensions() throws {
    var meta = metadata()
    meta["host_id"] = "local host"
    meta["runtime_version"] = "https://unwanted.invalid"
    meta["quantization"] = "ask me anything"
    meta["model_revision"] = "/path/to/model"
    meta["context_tokens"] = -12
    meta["request_energy_wh"] = true
    meta["concurrency"] = false
    meta["queue_depth"] = 0
    meta["state"] = "unknown"
    meta["prompt"] = "private"
    let evidence = try XCTUnwrap(LabEvidence.parse(["agentmeter": meta]))
    XCTAssertNil(evidence.hostID)
    XCTAssertNil(evidence.runtimeVersion)
    XCTAssertNil(evidence.modelRevision)
    XCTAssertNil(evidence.quantization)
    XCTAssertNil(evidence.context)
    XCTAssertNil(evidence.energyWh)
    XCTAssertNil(evidence.concurrent)
    XCTAssertNil(evidence.state)
    XCTAssertEqual(evidence.queueDepth, 0)
    XCTAssertFalse(String(decoding: try JSONEncoder().encode(evidence), as: UTF8.self).contains("private"))
    meta["event"] = "erroneous"
    XCTAssertNil(LabEvidence.parse(["agentmeter": meta]))
  }

  func testMeasuredRegressionWithSameHostAndKnownConfounders() throws {
    try isolated { _ in
      let db = try Archive(write: true)
      let log = reader()
      for i in 0..<10 {
        log.local(response("old-\(i)", at: now - 300 + i), local)
        log.local(response("new-\(i)", at: now - 100 + i, version: "2.0", elapsed: 1_000), local)
      }
      var unmatched = response("other", at: now)
      var meta = metadata()
      meta["host_id"] = "eeeeeeeeeeeeeeee"
      unmatched["agentmeter"] = meta
      log.local(unmatched, local)
      try persist(log, to: db)
      let args = ["compare", "--before", "1.0", "--after", "2.0", "--json"]
      let result = try LabCommand.run(args, now: now)
      XCTAssertEqual(result["matches"] as? Int, 1)
      XCTAssertEqual(result["unmatchedRequests"] as? Int, 1)
      let row = try XCTUnwrap((result["rows"] as? [Row])?.first)
      XCTAssertEqual(row["assessment"] as? String, "slower")
      XCTAssertEqual(row["beforeRequests"] as? Int, 10)
      XCTAssertEqual(row["afterRequests"] as? Int, 10)
      let metric = try XCTUnwrap((row["metrics"] as? [String: Row])?["decode-tps"])
      XCTAssertEqual(metric["medianChangePct"] as? Double, -50)
      XCTAssertEqual((metric["before"] as? Row)?["p95"] as? Double, 40)
      XCTAssertEqual((metric["after"] as? Row)?["p50"] as? Double, 20)
      XCTAssertTrue(JSONSerialization.isValidJSONObject(result))
      try persist(log, to: db, partial: true)
      let partial = try LabCommand.run(args, now: now)
      XCTAssertEqual((partial["rows"] as? [Row])?.first?["assessment"] as? String, "partial-index")
    }
  }

  func testNoUpgradeClaimForMismatchedOrInsufficientEvidence() throws {
    try isolated { _ in
      let log = reader()
      log.local(response("one", at: now), local)
      let fact = try XCTUnwrap(log.h.pending.first?.1)
      let baseline = try XCTUnwrap(LabCohort.match(fact, varying: "runtime"))
      var changed = fact
      changed.counts.lab?.runtimeVersion = "2.0"
      XCTAssertEqual(LabCohort.match(changed, varying: "runtime"), baseline)
      XCTAssertNotEqual(LabCohort.match(changed), LabCohort.match(fact))
      changed.counts.lab?.modelRevision = "rev-02"
      XCTAssertNotEqual(LabCohort.match(changed, varying: "runtime"), baseline)
      changed = fact
      changed.counts.lab?.state = .cold
      XCTAssertNotEqual(LabCohort.match(changed, varying: "runtime"), baseline)
      changed.counts.lab?.context = nil
      XCTAssertNil(LabCohort.match(changed))
      changed = fact
      changed.counts.output = 32
      XCTAssertNotEqual(LabCohort.match(changed, varying: "runtime"), baseline)
      let pair = LabPair()
      pair.before.add(time: now - 5, evidence: fact.counts.lab, counts: fact.counts)
      pair.after.add(time: now - 1, evidence: fact.counts.lab, counts: fact.counts)
      XCTAssertEqual(pair.comparison("decode-tps", partial: false).state, "insufficient")
      pair.before.add(time: now, evidence: fact.counts.lab, counts: fact.counts)
      XCTAssertEqual(pair.comparison("decode-tps", partial: false).state, "overlapping-versions")
      XCTAssertEqual([0,1,2,3,4,5,511,512].map(LabCohort.tokenBand), [0,1,2,2,4,4,256,512])
    }
  }

  func testSameBandLongerOutputAloneCannotProveSlowdown() throws {
    try isolated { _ in
      let db = try Archive(write: true)
      let log = reader()
      for i in 0..<10 {
        for version in ["1.0","2.0"] {
          let old = version == "1.0"
          var row = response("task-" + version + "-\(i)", at: now - (old ? 100 : 20) + i,
                             version: version, elapsed: old ? 620 : 1_240)
          row["usage"] = ["prompt_tokens":200, "completion_tokens":old ? 32 : 63,
                          "prompt_tokens_details":["cached_tokens":20]] as Row
          log.local(row, local)
        }
      }
      try persist(log, to: db)
      let report = try LabCommand.run(["compare","--before","1.0","--after","2.0"], now: now)
      let row = try XCTUnwrap((report["rows"] as? [Row])?.first)
      let metrics = try XCTUnwrap(row["metrics"] as? [String:Row])
      XCTAssertEqual(row["assessment"] as? String, "no-signal")
      XCTAssertEqual(row["confidence"] as? String, "moderate")
      XCTAssertEqual(metrics["eval-ms"]?["state"] as? String, "workload-shift")
      XCTAssertEqual(metrics["decode-tps"]?["medianChangePct"] as? Double, 0)
    }
  }

  func testBuildCapAndUnavailableElectricityDoNotMislead() throws {
    try isolated { root in
      let db = try Archive(write: true)
      let log = reader()
      try fm.createDirectory(at:root.appendingPathComponent(".agentmeter"),withIntermediateDirectories:true)
      try Data("invalid".utf8).write(to:FinanceSettings.file)
      for i in 0...256 {
        var row = response("id-\(i)", at: now)
        row["model"] = "demo-\(i)"
        log.local(row, local)
      }
      try persist(log, to: db)
      XCTAssertThrowsError(try LabCommand.run([], now: now)) { failure in
        XCTAssertEqual((failure as? EngineFailure)?.code, 2)
      }
      let result = try LabCommand.run(["--model","demo-250"], now: now)
      XCTAssertEqual(result["costState"] as? String, "configuration-error")
      let row = try XCTUnwrap((result["rows"] as? [Row])?.first)
      XCTAssertNil(row["electricityUSD"] as? Double)
      XCTAssertEqual(row["weightedDecodeTPS"] as? Int, 40)
    }
  }

  func testExactRanksAndZeroDistinctFromMissing() throws {
    let ranks = try XCTUnwrap(LabQuantiles((1...100).reversed().map(Double.init)))
    XCTAssertEqual([ranks.p50, ranks.p90, ranks.p95, ranks.p99], [50,90,95,99])
    XCTAssertNil(LabQuantiles([]))
    let series = LabStatistics()
    series.add(time: 1, evidence: nil, counts: Counts(output: 5, telemetry: ["ttft-ms": 0]))
    series.add(time: 2, evidence: nil, counts: Counts(output: 5))
    XCTAssertEqual(series.quantiles("ttft-ms")?.samples, 1)
    XCTAssertEqual(series.quantiles("ttft-ms")?.p50, 0)
    XCTAssertNil(series.quantiles("decode-tps"))
    XCTAssertTrue(series.json(details: false, usdPerKWh: nil)["energyWh"] is NSNull)
  }

  func testTimeFilterAndCLIValidation() throws {
    try isolated { _ in
      let db = try Archive(write: true)
      let log = reader()
      for t in [now - 60, now - 59, now] { log.local(response(String(t), at: t), local) }
      try persist(log, to: db)
      let summary = try LabCommand.run(["summary", "--since", "1m", "--runtime", "vllm", "--account", "P1",
                                       "--model", "synthetic", "--state", "warm", "--details"], now: now)
      XCTAssertEqual(summary["observations"] as? Int, 2)
      XCTAssertEqual(summary["binSeconds"] as? Int, 2)
      let row = try XCTUnwrap((summary["rows"] as? [Row])?.first)
      XCTAssertEqual((row["timeline"] as? [Row])?.count, 2)
      XCTAssertEqual((try LabCommand.run(["--state", "cold"], now: now))["matches"] as? Int, 0)
      for args in [["--unknown"], ["--account", "CX"], ["--state", "hot"], ["--limit", "0"],
                   ["--runtime", "missing"], ["--json", "--json"], ["--since", "no"], ["devices", "--model", "m"],
                   ["compare", "--before", "1.0", "--after", "1.0"], ["--vary", "runtime"]] {
        XCTAssertThrowsError(try LabCommand.run(args, now: now))
      }
    }
  }

  func testDeviceOnlyAdaptersAndMissingHardware() throws {
    try isolated { root in
      XCTAssertTrue(LabDevices.amd(root: root).isEmpty)
      let card = root.appendingPathComponent("card0/device")
      let channel = card.appendingPathComponent("hwmon/hwmon2")
      try fm.createDirectory(at: channel, withIntermediateDirectories: true)
      func set(_ file: String, _ value: String) throws {
        try Data((value + "\n").utf8).write(to: card.appendingPathComponent(file))
      }
      try set("vendor", "0x1002")
      try set("gpu_busy_percent", "0")
      try set("mem_info_vram_total", "8192")
      try set("mem_info_vram_used", "6144")
      try set("hwmon/hwmon2/name", "amdgpu")
      try set("hwmon/hwmon2/temp1_input", "78500")
      try set("hwmon/hwmon2/power1_average", "100500000")
      let amd = try XCTUnwrap(LabDevices.amd(root: root).first)
      XCTAssertEqual(amd.temperature, 78.5)
      XCTAssertEqual(amd.power, 100.5)
      XCTAssertEqual(amd.powerScope,"Average SoC power, includes CPU on APUs")
      XCTAssertEqual(amd.busy, 0)
      XCTAssertEqual(amd.usedBytes, 6144)
      XCTAssertEqual(amd.json["scope"] as? String, "device")
      try set("gpu_busy_percent", "105")
      try set("mem_info_vram_used", "12288")
      let partial = try XCTUnwrap(LabDevices.amd(root: root).first)
      XCTAssertNil(partial.busy)
      XCTAssertNil(partial.usedBytes)
      try fm.removeItem(at:channel.appendingPathComponent("power1_average"))
      try set("hwmon/hwmon2/power1_input","98000000")
      let instant = try XCTUnwrap(LabDevices.amd(root: root).first)
      XCTAssertEqual(instant.power,98)
      XCTAssertEqual(instant.powerScope,"Instantaneous SoC power, includes CPU on APUs")
      try set("hwmon/hwmon2/power1_input","250000000001")
      XCTAssertNil(LabDevices.amd(root:root).first?.power)
      try set("hwmon/hwmon2/power1_input","40000000")
      try fm.createDirectory(at:card.appendingPathComponent("hwmon/hwmon3"),withIntermediateDirectories:true)
      try set("hwmon/hwmon3/name","amdgpu")
      let ambiguous = try XCTUnwrap(LabDevices.amd(root:root).first)
      XCTAssertNil(ambiguous.temperature)
      XCTAssertNil(ambiguous.power)
      XCTAssertNil(ambiguous.powerScope)
      XCTAssertEqual(ambiguous.totalBytes,8_192)
      for i in 1...LabDevices.limit {
        try fm.createDirectory(at:root.appendingPathComponent("card\(i)"),withIntermediateDirectories:true)
      }
      XCTAssertTrue(LabDevices.amdReadings(root:root).truncated)
      let raw = AMLabDevice(usedBytes: 0, totalBytes: 16_000, index: 0, busyPercent: -1,
                            temperatureC: 84, powerMilliwatts: 92_500, denied: 1)
      let nvml = LabDevices.nvidia(raw)
      XCTAssertEqual(nvml.denied, ["busy"])
      XCTAssertNil(nvml.busy)
      XCTAssertEqual(nvml.usedBytes, 0)
      XCTAssertEqual(nvml.power, 92.5)
      var denied = raw
      denied.busyPercent = 0
      denied.denied = 15
      let rejected = LabDevices.nvidia(denied)
      XCTAssertEqual(rejected.json["state"] as? String,"denied")
      XCTAssertEqual(rejected.json["availableCounters"] as? Int,0)
      XCTAssertNil(rejected.powerScope)
      XCTAssertEqual(LabDevices.runtime(nil, now: now)["state"] as? String, "missing")
    }
  }

  func testTerminalResponsesDoNotIncludeIntermediateUsageOrRemoteFailures() throws {
    try isolated { _ in
      let log = reader()
      var chunk = response("a",at:now)
      chunk["object"] = "chat.completion.chunk"
      chunk["choices"] = [["index":0,"finish_reason":NSNull()] as Row]
      log.local(chunk,local)
      chunk["choices"] = []
      log.local(chunk,local)
      XCTAssertEqual(log.h.pending.count,1)
      XCTAssertEqual(LabEvidence.decodeTPS(try XCTUnwrap(log.h.pending.first?.1.counts)),40)
      var malformed = chunk
      malformed["type"] = "response.completed"
      malformed["response"] = NSNull()
      XCTAssertNil(LabResponse.terminal(malformed))
      chunk["id"] = "b"
      chunk["choices"] = [["index":1,"finish_reason":"stop"] as Row]
      log.local(chunk,local)
      XCTAssertEqual(log.h.pending.count,2)
      XCTAssertNil(LabEvidence.decodeTPS(try XCTUnwrap(log.h.pending.last?.1.counts)))
      log.local(["model":"test","created":now,"id":"remote","agentmeter":["runtime":"ollama"],
                 "status":"error","remote_host":"ignored"],local)
      XCTAssertTrue(log.h.labEvents.isEmpty)
      XCTAssertEqual(log.h.pending.count,2)
    }
  }

  func testProcessGPURequiresKnownWorkerAndSameLifetime() throws {
    var load = Load(t: now, seconds: 1, cores: 8, physical: 8_000_000_000,
                    systemCPU: nil, swap: nil, thermal: "unknown", direct: nil, children: nil, other: nil,
                    visible: 6, sampled: 1)
    load.runtimeCPU = 125
    let worker = ImpactRow(born: 100, id: 9, parent: 1, root: 9, name: "llama-server",
                           provider: "llama.cpp", child: false)
    var reused = worker, duplicate = worker, child = worker, ui = worker
    reused.id = 10
    duplicate.id = 11
    child.id = 12
    child.child = true
    ui.id = 13
    ui.name = "LM Studio"
    ui.provider = "LM Studio"
    var impact = Impact(load: load, rows: [worker,reused,duplicate,duplicate,child,ui], notes: [])
    let interested = LabDevices.Workers(impact, now: now) { $0.id != reused.id }
    XCTAssertEqual(interested.rows.map(\.id), [9])
    let partial = interested.memory(denied: false, samples: [0])
    XCTAssertEqual(partial["bytes"] as? Int64, 0)
    XCTAssertEqual(partial["measured"] as? Int, 1)
    XCTAssertEqual(partial["state"] as? String, "partial")
    XCTAssertTrue(interested.memory(denied: false, samples: [nil])["bytes"] is NSNull)
    XCTAssertTrue(interested.memory(denied: false, samples: [-1])["bytes"] is NSNull)
    XCTAssertEqual(interested.memory(denied: true, samples: [1])["state"] as? String, "denied")
    let process = LabDevices.runtime(impact, now: now)
    XCTAssertEqual(process["runtimeCPUCores"] as? Double, 1.25)
    XCTAssertEqual(process["runtimeCPUPct"] as? Double, 15.625)
    XCTAssertNil(process["inference"])
    impact.load.workerProcesses = 2
    impact.load.runtimeGPUProcesses = 1
    impact.load.runtimeGPUMsPerSecond = 0
    XCTAssertEqual(LabDevices.runtime(impact,now:now)["workerGPUMsPerSecond"] as? Double,0)
    impact.load.runtimeGPUProcesses = 3
    impact.load.runtimeObservedSeconds = 0
    impact.load.runtimeMemory = 2048
    let unavailable = LabDevices.runtime(impact,now:now)
    XCTAssertTrue(unavailable["workerGPUMsPerSecond"] is NSNull)
    XCTAssertTrue(unavailable["workersWithGPUCounters"] is NSNull)
    XCTAssertTrue(unavailable["runtimeCPUPct"] is NSNull)
    XCTAssertEqual(unavailable["runtimeMemoryBytes"] as? Int,2048)
    impact.load.seconds = 0
    impact.load.runtimeObservedSeconds = nil
    XCTAssertTrue(LabDevices.runtime(impact,now:now)["runtimeCPUCores"] is NSNull)
    impact.load.t = now+6
    XCTAssertEqual(LabDevices.runtime(impact,now:now)["state"] as? String,"clock-skew")
    impact.load.t = now
    impact.load.t -= 91
    XCTAssertNil(LabDevices.runtime(impact,now:now)["runtimeMemoryBytes"])
    let stale = LabDevices.Workers(impact, now: now) { _ in XCTFail("No PID check for stale snapshots"); return true }
    XCTAssertEqual(stale.memory(denied: false, samples: [])["state"] as? String, "stale")
    XCTAssertTrue(stale.rows.isEmpty)
  }
}
