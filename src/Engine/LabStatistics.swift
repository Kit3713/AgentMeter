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
  let runtime: String?, backend: String?, hostID: String?, platform: String?, runtimeVersion: String?
  let modelRevision: String?, quantization: String?, context: Int?

  init(source: Int, model: String, evidence: LabEvidence?) {
    self.source = source
    self.model = model
    runtime = evidence?.runtime
    backend = evidence?.backend
    hostID = evidence?.hostID
    platform = evidence?.platform
    runtimeVersion = evidence?.runtimeVersion
    modelRevision = evidence?.modelRevision
    quantization = evidence?.quantization
    context = evidence?.context
  }
  var sortKey: String {
    [String(source), model, runtime ?? "", backend ?? "", hostID ?? "", platform ?? "", runtimeVersion ?? "",
     modelRevision ?? "", quantization ?? "", String(context ?? 0)].joined(separator: "|")
  }
  var json: [String: Any] {
    [
      "source": keys[source], "model": model.isEmpty ? NSNull() : model as Any,
      "runtime": runtime as Any? ?? NSNull(), "backend": backend as Any? ?? NSNull(), "hostID": hostID as Any? ?? NSNull(),
      "platform": platform as Any? ?? NSNull(), "runtimeVersion": runtimeVersion as Any? ?? NSNull(),
      "modelRevision": modelRevision as Any? ?? NSNull(), "quantization": quantization as Any? ?? NSNull(),
      "contextTokens": context as Any? ?? NSNull()
    ]
  }
}

final class LabStatistics {
  static let timingKeys = ["queue-ms", "ttft-ms", "load-ms", "prefill-ms", "eval-ms", "total-ms",
                           "first-content-ms", "inter-token-ms"]
  static let speeds = ["prefill-tps", "decode-tps", "reported-tps", "overall-tps"]
  // One ordered measurement contract powers both inspectors. Keep personal
  // labels and raw request IDs out of the metadata sent to UI clients.
  static let guide: [[String: String]] = [
    ["key":"ttft-ms", "label":"First token", "unit":"ms", "reason":"Time to the first output token. A runtime may count reasoning before visible content."],
    ["key":"first-content-ms", "label":"First content", "unit":"ms", "reason":"vLLM scheduling to first visible text. Reasoning or tool tokens may precede text."],
    ["key":"inter-token-ms", "label":"Inter-token latency", "unit":"ms", "reason":"vLLM mean time between successive output tokens per request. Single-token responses have no interval."],
    ["key":"decode-tps", "label":"Decode", "unit":"tok/s", "reason":"Generated tokens per measured decode second. vLLM times the intervals after the first token."],
    ["key":"prefill-tps", "label":"Prefill", "unit":"tok/s", "reason":"Processed prompt tokens per measured prefill second. Excludes cache reads."],
    ["key":"reported-tps", "label":"Reported generation", "unit":"tok/s", "reason":"Generation speed reported by the runtime for each request."],
    ["key":"overall-tps", "label":"Overall generation", "unit":"tok/s", "reason":"vLLM output rate including prompt processing, excluding scheduler wait."],
    ["key":"queue-ms", "label":"Queue wait", "unit":"ms", "reason":"Time waiting for scheduling before the runtime began work."],
    ["key":"load-ms", "label":"Model load", "unit":"ms", "reason":"Reported load duration. A positive LM Studio v1 request load identifies a cold start. Other runtimes require explicit labels."],
    ["key":"prefill-ms", "label":"Prefill time", "unit":"ms", "reason":"Reported duration of prompt processing."],
    ["key":"eval-ms", "label":"Decode time", "unit":"ms", "reason":"Reported output evaluation duration. Read the decode rate alongside output sizes."],
    ["key":"total-ms", "label":"Total duration", "unit":"ms", "reason":"Total elapsed time when reported. Phase durations can overlap."],
    ["key":"concurrency", "label":"Concurrent requests", "unit":"", "reason":"In-flight requests including this one at the time of admission."],
    ["key":"queue-depth", "label":"Queue depth", "unit":"", "reason":"Other requests waiting in the same scheduler at admission."],
    ["key":"energy-wh", "label":"Attributed energy", "unit":"Wh", "reason":"Exporter-measured energy assigned to one request, including failed requests when measured."]
  ]

  private(set) var requests = 0, failures = 0, oom = 0, restarts = 0
  private(set) var first = Int.max, last = 0
  private var cold = 0, warm = 0, multipleStreams = 0, timingConflicts = 0
  private var usage = Report.Values()
  private(set) var outputEnergy = LabOutputEnergy()
  private var observations = [String: [Double]]()
  private var timeline = [Int: LabPoint]()
  private let compareSizes: Bool
  private var input = [Double](), output = [Double](), fresh = [Double]()

  init(compareSizes: Bool = false) { self.compareSizes = compareSizes }

  // Two requests can share a broad histogram band while one is almost twice
  // the size of the other. Do not flag a longer raw time on that basis alone.
  struct Sizes {
    let input: Double?, output: Double?, fresh: Double?
    var json: [String:Any] {
      ["input": input as Any? ?? NSNull(), "output": output as Any? ?? NSNull(),
       "fresh": fresh as Any? ?? NSNull()]
    }
  }
  var sizes: Sizes {
    Sizes(input: LabQuantiles(input)?.p50, output: LabQuantiles(output)?.p50, fresh: LabQuantiles(fresh)?.p50)
  }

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
    guard counts?.telemetry?["remote-execution"] != 1 else { return }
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
    outputEnergy.add(c,evidence:evidence)
    if compareSizes {
      input.append(Double(c.fresh + c.cached))
      output.append(Double(c.output))
      if c.cacheObserved { fresh.append(Double(c.fresh)) }
    }
    if evidence?.state == .cold { cold += 1 }
    if evidence?.state == .warm { warm += 1 }
    if evidence?.multipleStreams == true { multipleStreams += 1 }
    if c.telemetry?["timing-conflict"] == 1 { timingConflicts += 1 }
    usage.add(c)
    if let bin { timeline[bin, default: LabPoint()].add(c) }
    observe("concurrency", evidence?.concurrent.map(Double.init))
    observe("queue-depth", evidence?.queueDepth.map(Double.init))
    observe("overall-tps", evidence?.overallTPS)
    observe("first-content-ms", evidence?.firstContentMS)
    if c.output > 1 { observe("inter-token-ms", evidence?.meanInterTokenMS) }
    for key in Self.timingKeys {
      guard let fields = c.telemetry, let n = fields[key],
            let adjustment = TimedTokens.correction(ms:n,remainder:fields[String(key.dropLast(3))+"-nanos"]) else { continue }
      observe(key,Double(n) + Double(adjustment)/1_000_000)
    }
    observe("decode-tps", LabEvidence.decodeTPS(c))
    observe("prefill-tps", LabEvidence.prefillTPS(c))
    if let reported = c.telemetry?["reported-tps"] { observe("reported-tps", Double(reported) / 1_000) }
  }

  func metric(_ key: String, _ ranks: LabQuantiles, details: Bool) -> [String: Any] {
    var fields = ranks.json(details:details)
    if key == "decode-tps" || key == "prefill-tps",
       let tokens = usage.sums[key], let duration = usage.sums[key + "-duration"] {
      let ns = usage.sums[key+"-ns-adjustment"] ?? 0
      fields["timedTokens"] = tokens
      if ns == 0 { fields["durationMS"] = duration }
      else { fields["durationMS"] = Double(duration)+Double(ns)/1_000_000 }
      fields["weightedTPS"] = usage.value(key)
    }
    return fields
  }

  func json(details: Bool, usdPerKWh: Double?) -> [String: Any] {
    var metrics = [String:[String:Any]]()
    for key in observations.keys {
      if let ranks = quantiles(key) { metrics[key] = metric(key,ranks,details:details) }
    }
    let energy = observations["energy-wh"]?.reduce(0, +)
    let usd = energy.flatMap { wh in usdPerKWh.map { wh * $0 / 1_000 } }
    var result: [String: Any] = [
      "requests": requests, "completed": completed, "failures": failures, "outOfMemory": oom,
      "restarts": restarts, "cold": cold, "warm": warm, "firstAt": first, "lastAt": last,
      "unknownStart": completed - cold - warm, "multipleStreams": multipleStreams, "timingConflicts": timingConflicts,
      "metrics": metrics, "energyWh": energy as Any? ?? NSNull(), "electricityUSD": usd as Any? ?? NSNull(),
      "efficiency":outputEnergy.report(requests:requests,failures:failures),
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
  var adjustments = [String:Int]()
  mutating func add(_ counts: Counts) {
    requests += 1
    timing.add(counts)
    guard let fields = counts.telemetry else { return }
    for phase in ["ttft","queue","load"] {
      let name = phase + "-ms"
      guard let ms = fields[name], let ns = fields[phase+"-nanos"],
            let correction = TimedTokens.correction(ms:ms,remainder:ns) else { continue }
      adjustments[name,default:0] += correction
    }
  }
  func json(time: Int) -> [String: Any] {
    var row: [String: Any] = ["from": time, "completed": requests, "failures": failures, "restarts": restarts]
    for name in ["decode-tps", "prefill-tps", "reported-tps", "ttft-ms", "queue-ms", "load-ms"] {
      if let value = timing.value(name) {
        let known = timing.known(name)
        if name.hasSuffix("-ms"), let sum = timing.sums[name], known > 0 {
          row[name] = (Double(sum) + Double(adjustments[name] ?? 0)/1_000_000) / Double(known)
        } else {
          row[name] = value
        }
        row[name + "Known"] = known
      }
    }
    return row
  }
}

struct LabPair {
  let before = LabStatistics(compareSizes: true), after = LabStatistics(compareSizes: true)
  var ordered: Bool { before.last < after.first }
  var matched: Bool { before.completed > 0 && after.completed > 0 }

  /// Screen for a large, sustained shift. Tails and denominators remain visible
  /// even where a small sample, overlap or a coverage gap suppresses a finding.
  func comparison(_ metric: String, partial: Bool, volumeShift: Bool = false) -> (summary: [String: Any], state: String) {
    let a = before.quantiles(metric), b = after.quantiles(metric)
    // Only the inclusive thresholds admit a few floating-point steps for
    // conversion, division and multiplication. Quantile separation is strict.
    func atLeast(_ value:Double,_ threshold:Double) -> Bool {
      value >= threshold || threshold - value <= 4 * max(value.ulp,threshold.ulp)
    }
    var delta: Double?
    if let a, let b, a.p50 > 0 {
      let change = 100 * (b.p50 / a.p50 - 1)
      if change.isFinite { delta = change }
    }
    let state: String
    if partial {
      state = "partial-index"
    } else if !ordered {
      state = "overlapping-versions"
    } else if volumeShift {
      state = "workload-shift"
    } else if let a, let b, a.p50 > 0, a.samples >= 8, b.samples >= 8,
              a.samples * 5 >= before.completed * 4, b.samples * 5 >= after.completed * 4 {
      if metric.hasSuffix("-ms") {
        state = atLeast(b.p50,a.p50 * 1.25) && atLeast(b.p50,a.p50 + 50) && b.p25 > a.p75 ? "slower" : "no-signal"
      } else {
        state = atLeast(a.p50 * 0.8,b.p50) && b.p75 < a.p25 ? "slower" : "no-signal"
      }
    } else {
      state = "insufficient"
    }
    return (["before": a.map { before.metric(metric,$0,details:true) } as Any? ?? NSNull(),
             "after": b.map { after.metric(metric,$0,details:true) } as Any? ?? NSNull(),
             "medianChangePct": delta as Any? ?? NSNull(), "state": state], state)
  }

  func json(cohort: LabCohort, partial: Bool) -> [String: Any] {
    var metrics = [String: [String: Any]](), signals = [String]()
    let old = before.sizes, new = after.sizes
    func changed(_ x: Double?, _ y: Double?) -> Bool {
      guard let x, let y else { return false }
      return max(x,y) > 1.1 * min(x,y)
    }
    let promptShift = changed(old.input,new.input) || changed(old.fresh,new.fresh)
    let outputShift = changed(old.output,new.output)
    var assessed = 0, excluded = 0
    for name in LabStatistics.timingKeys + LabStatistics.speeds {
      if !before.has(name) && !after.has(name) { continue }
      let shift = (promptShift && ["prefill-ms","ttft-ms","first-content-ms","total-ms","overall-tps"].contains(name))
        || (outputShift && ["eval-ms","total-ms","overall-tps"].contains(name))
      let result = comparison(name, partial: partial, volumeShift: shift)
      metrics[name] = result.summary
      if result.state == "slower" { signals.append(name) }
      if result.state == "slower" || result.state == "no-signal" { assessed += 1 }
      if result.state == "workload-shift" { excluded += 1 }
    }
    let assessment: String, action: String
    if partial {
      assessment = "partial-index"
      action = "Check index coverage and choose a fully retained interval before comparing builds."
    } else if !ordered {
      assessment = "overlapping-versions"
      action = "Select an interval with the earlier version followed by the later one without interleaving."
    } else if !signals.isEmpty {
      assessment = "slower"
      action = "Check queue load, background jobs and thermal throttling. Repeat the same workload under controlled conditions before attributing the change."
    } else if assessed > 0 {
      assessment = "no-signal"
      action = "No assessed metric crossed the review threshold. Check coverage and the tails for sporadic delays."
    } else if excluded > 0 {
      assessment = "workload-shift"
      action = "The amount of work changed inside a size band. Compare more closely matched requests."
    } else {
      assessment = "insufficient"
      action = "Use a positive baseline median and at least eight measurements covering 80% of completed requests for the same metric on each version."
    }
    let confidence = assessed == 0 ? "insufficient" : cohort.cachedBand < 0 || cohort.queueDepth == nil ? "limited" : "moderate"
    return [
      "source": keys[cohort.source], "hostID": cohort.hostID, "platform": cohort.platform,
      "runtime": cohort.runtime, "backend": cohort.backend as Any? ?? NSNull(),
      "model": cohort.model, "quantization": cohort.quantization,
      "runtimeVersion": cohort.runtimeVersion as Any? ?? NSNull(),
      "modelRevision": cohort.modelRevision as Any? ?? NSNull(),
      "contextTokens": cohort.context, "concurrency": cohort.concurrent, "state": cohort.state.rawValue,
      "queueDepth": cohort.queueDepth as Any? ?? NSNull(),
      "inputBand": cohort.inputBand, "outputBand": cohort.outputBand,
      "cachedBand": cohort.cachedBand < 0 ? NSNull() : cohort.cachedBand as Any,
      "beforeRequests": before.completed, "afterRequests": after.completed,
      "efficiency":LabOutputEnergy.comparison(before.outputEnergy,after.outputEnergy,
        counts:(before.completed,after.completed),blocked:partial || !ordered || outputShift || promptShift),
      "beforeLastAt": before.last, "afterFirstAt": after.first,
      "beforeMedianTokens": old.json, "afterMedianTokens": new.json,
      "metrics": metrics, "assessment": assessment, "slower": signals, "assessed": assessed,
      "severity": signals.isEmpty ? "info" : "review", "confidence": confidence, "action": action
    ]
  }
}
