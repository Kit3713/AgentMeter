import Foundation

/// Rank *reported requests*, not tokens. The query rejects a range that
/// exceeds its memory budget rather than silently sampling its leading edge.
struct LabQuantiles {
  let samples: Int, p50: Double, p90: Double, p95: Double, p99: Double, p25: Double, p75: Double
  init?(_ values: [Double]) {
    guard !values.isEmpty else { return nil }
    let ordered = values.sorted()
    func ranked(_ percent: Int) -> Double { ordered[(ordered.count * percent - 1) / 100] }
    samples = values.count
    p25 = ranked(25)
    p50 = ranked(50)
    p75 = ranked(75)
    p90 = ranked(90)
    p95 = ranked(95)
    p99 = ranked(99)
  }

  func json(details: Bool) -> [String: Any] {
    var result: [String: Any] = ["samples": samples, "p50": p50, "p95": p95]
    if details {
      result["p90"] = p90
      result["p99"] = p99
      result["p25"] = p25
      result["p75"] = p75
    }
    return result
  }
}

struct LabGroup: Hashable {
  let source: Int, model: String
  let runtime: String?, hostID: String?, platform: String?, runtimeVersion: String?
  let modelRevision: String?, quantization: String?, context: Int?

  init(source: Int, model: String, evidence: LabEvidence?) {
    self.source = source
    self.model = model
    runtime = evidence?.runtime
    hostID = evidence?.hostID
    platform = evidence?.platform
    runtimeVersion = evidence?.runtimeVersion
    modelRevision = evidence?.modelRevision
    quantization = evidence?.quantization
    context = evidence?.context
  }
  var sortKey: String {
    [String(source), model, runtime ?? "", hostID ?? "", platform ?? "", runtimeVersion ?? "",
     modelRevision ?? "", quantization ?? "", String(context ?? 0)].joined(separator: "|")
  }
  var json: [String: Any] {
    [
      "source": keys[source], "model": model.isEmpty ? NSNull() : model as Any,
      "runtime": runtime as Any? ?? NSNull(), "hostID": hostID as Any? ?? NSNull(),
      "platform": platform as Any? ?? NSNull(), "runtimeVersion": runtimeVersion as Any? ?? NSNull(),
      "modelRevision": modelRevision as Any? ?? NSNull(), "quantization": quantization as Any? ?? NSNull(),
      "contextTokens": context as Any? ?? NSNull()
    ]
  }
}

final class LabStatistics {
  static let timingKeys = ["queue-ms", "ttft-ms", "load-ms", "prefill-ms", "eval-ms", "total-ms"]
  static let speeds = ["prefill-tps", "decode-tps", "reported-tps", "overall-tps"]
  // One ordered measurement contract powers both inspectors. Keep personal
  // labels and raw request IDs out of the metadata sent to UI clients.
  static let guide: [[String: String]] = [
    ["key":"ttft-ms", "label":"First token", "unit":"ms", "reason":"Time to the first output token. A runtime may count reasoning before visible content."],
    ["key":"decode-tps", "label":"Decode", "unit":"tok/s", "reason":"Generated tokens per measured decode second. vLLM times the intervals after the first token."],
    ["key":"prefill-tps", "label":"Prefill", "unit":"tok/s", "reason":"Processed prompt tokens per measured prefill second. Excludes cache reads."],
    ["key":"reported-tps", "label":"Reported generation", "unit":"tok/s", "reason":"Generation speed reported by the runtime for each request."],
    ["key":"overall-tps", "label":"Overall generation", "unit":"tok/s", "reason":"vLLM output rate including prompt processing, excluding scheduler wait."],
    ["key":"queue-ms", "label":"Queue wait", "unit":"ms", "reason":"Time waiting for scheduling before the runtime began work."],
    ["key":"load-ms", "label":"Model load", "unit":"ms", "reason":"Reported model load duration. The exporter must independently label cold and warm starts."],
    ["key":"prefill-ms", "label":"Prefill time", "unit":"ms", "reason":"Reported duration of prompt processing."],
    ["key":"eval-ms", "label":"Decode time", "unit":"ms", "reason":"Reported output evaluation duration. Read the decode rate alongside output sizes."],
    ["key":"total-ms", "label":"Total duration", "unit":"ms", "reason":"Total elapsed time when reported. Phase durations can overlap."],
    ["key":"concurrency", "label":"Concurrent requests", "unit":"", "reason":"In-flight requests including this one at the time of admission."],
    ["key":"queue-depth", "label":"Queue depth", "unit":"", "reason":"Other requests waiting in the same scheduler at admission."],
    ["key":"energy-wh", "label":"Attributed energy", "unit":"Wh", "reason":"Exporter-measured energy assigned to one request, including failed requests when measured."]
  ]

  private(set) var requests = 0, failures = 0, oom = 0, restarts = 0
  private(set) var first = Int.max, last = 0
  private var cold = 0, warm = 0
  private var usage = Report.Values()
  private var observations = [String: [Double]]()
  private var timeline = [Int: LabPoint]()

  var completed: Int { requests - failures }
  var total: Int { requests + restarts }
  private func observe(_ key: String, _ value: Double?) {
    guard let value, value.isFinite, value >= 0 else { return }
    observations[key, default: []].append(value)
  }
  func quantiles(_ key: String) -> LabQuantiles? {
    LabQuantiles(observations[key] ?? [])
  }
  func has(_ key: String) -> Bool { observations[key] != nil }

  func add(time: Int, evidence: LabEvidence?, counts: Counts?, bin: Int? = nil) {
    first = min(time, first)
    last = max(time, last)
    let event = evidence?.kind ?? .request
    if event == .restart {
      restarts += 1
      if let bin { timeline[bin, default: LabPoint()].restarts += 1 }
      return
    }
    requests += 1
    observe("energy-wh", evidence?.energyWh)
    if event == .failed || event == .oom || counts?.telemetry?["finish-code"] == 5 {
      failures += 1
      if event == .oom { oom += 1 }
      if let bin { timeline[bin, default: LabPoint()].failures += 1 }
      return
    }
    guard let c = counts else { return }
    if evidence?.state == .cold { cold += 1 }
    if evidence?.state == .warm { warm += 1 }
    usage.add(c)
    if let bin { timeline[bin, default: LabPoint()].add(c) }
    observe("concurrency", evidence?.concurrent.map(Double.init))
    observe("queue-depth", evidence?.queueDepth.map(Double.init))
    observe("overall-tps", evidence?.overallTPS)
    for key in Self.timingKeys {
      if let n = c.telemetry?[key] { observe(key, Double(n)) }
    }
    observe("decode-tps", LabEvidence.decodeTPS(c))
    observe("prefill-tps", LabEvidence.prefillTPS(c))
    if let reported = c.telemetry?["reported-tps"] { observe("reported-tps", Double(reported) / 1_000) }
  }

  func json(details: Bool, usdPerKWh: Double?) -> [String: Any] {
    let metrics = observations.mapValues { LabQuantiles($0)!.json(details: details) }
    let energy = observations["energy-wh"]?.reduce(0, +)
    let usd = energy.flatMap { wh in usdPerKWh.map { wh * $0 / 1_000 } }
    var result: [String: Any] = [
      "requests": requests, "completed": completed, "failures": failures, "outOfMemory": oom,
      "restarts": restarts, "cold": cold, "warm": warm, "firstAt": first, "lastAt": last,
      "metrics": metrics, "energyWh": energy as Any? ?? NSNull(), "electricityUSD": usd as Any? ?? NSNull(),
      "weightedDecodeTPS": usage.value("decode-tps") as Any? ?? NSNull(),
      "weightedPrefillTPS": usage.value("prefill-tps") as Any? ?? NSNull(),
      "meanReportedTPS": usage.value("reported-tps") as Any? ?? NSNull()
    ]
    if details { result["timeline"] = timeline.keys.sorted().map { timeline[$0]!.json(time: $0) } }
    return result
  }
}

private struct LabPoint {
  var requests = 0, failures = 0, restarts = 0
  var timing = Report.Values()
  mutating func add(_ counts: Counts) {
    requests += 1
    timing.add(counts)
  }
  func json(time: Int) -> [String: Any] {
    var row: [String: Any] = ["from": time, "completed": requests, "failures": failures, "restarts": restarts]
    for name in ["decode-tps", "prefill-tps", "reported-tps", "ttft-ms", "queue-ms", "load-ms"] {
      if let value = timing.value(name) {
        row[name] = value
        row[name + "Known"] = timing.known(name)
      }
    }
    return row
  }
}

struct LabPair {
  let before = LabStatistics(), after = LabStatistics()
  var ordered: Bool { before.last < after.first }
  var matched: Bool { before.completed > 0 && after.completed > 0 }

  /// Screen for a large, sustained shift. Tails and denominators remain visible
  /// even where a small sample, overlap or a coverage gap suppresses a finding.
  func comparison(_ metric: String, partial: Bool) -> (summary: [String: Any], state: String) {
    let a = before.quantiles(metric), b = after.quantiles(metric)
    let delta = a.flatMap { old in b.flatMap { new in old.p50 > 0 ? 100 * (new.p50 / old.p50 - 1) : nil } }
    let state: String
    if partial {
      state = "partial-index"
    } else if !ordered {
      state = "overlapping-versions"
    } else if let a, let b, a.samples >= 8, b.samples >= 8,
              a.samples * 5 >= before.completed * 4, b.samples * 5 >= after.completed * 4 {
      if metric.hasSuffix("-ms") {
        state = b.p50 >= a.p50 * 1.25 && b.p50 - a.p50 >= 50 && b.p25 > a.p75 ? "slower" : "no-signal"
      } else {
        state = a.p50 > 0 && b.p50 <= a.p50 * 0.8 && b.p75 < a.p25 ? "slower" : "no-signal"
      }
    } else {
      state = "insufficient"
    }
    return (["before": a?.json(details: true) as Any? ?? NSNull(),
             "after": b?.json(details: true) as Any? ?? NSNull(),
             "medianChangePct": delta as Any? ?? NSNull(), "state": state], state)
  }

  func json(cohort: LabCohort, partial: Bool) -> [String: Any] {
    var metrics = [String: [String: Any]](), signals = [String]()
    var assessment = "insufficient"
    for name in LabStatistics.timingKeys + LabStatistics.speeds {
      if !before.has(name) && !after.has(name) { continue }
      let result = comparison(name, partial: partial)
      metrics[name] = result.summary
      if result.state == "slower" { signals.append(name) }
      if result.state != "insufficient" { assessment = result.state }
    }
    if !signals.isEmpty { assessment = "slower" }
    if !ordered { assessment = "overlapping-versions" }
    if partial { assessment = "partial-index" }
    return [
      "source": keys[cohort.source], "hostID": cohort.hostID, "platform": cohort.platform,
      "runtime": cohort.runtime, "model": cohort.model, "quantization": cohort.quantization,
      "runtimeVersion": cohort.runtimeVersion as Any? ?? NSNull(),
      "modelRevision": cohort.modelRevision as Any? ?? NSNull(),
      "contextTokens": cohort.context, "concurrency": cohort.concurrent, "state": cohort.state.rawValue,
      "queueDepth": cohort.queueDepth as Any? ?? NSNull(),
      "inputBand": cohort.inputBand, "outputBand": cohort.outputBand,
      "cachedBand": cohort.cachedBand < 0 ? NSNull() : cohort.cachedBand as Any,
      "beforeRequests": before.completed, "afterRequests": after.completed,
      "beforeLastAt": before.last, "afterFirstAt": after.first,
      "metrics": metrics, "assessment": assessment, "slower": signals
    ]
  }
}
