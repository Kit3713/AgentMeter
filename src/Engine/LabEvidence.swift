import Foundation

/// Individual observations in a dedicated local usage folder. A restart or failed
/// request can be observed without a token total. It must never add a token event.
struct LabEvent {
  var source: Int, id: String, time: Int, model: String, evidence: LabEvidence
  var counts: Counts? = nil
}

/// Explicit, finite metadata only. Never retain prompts, tool parameters, URLs,
/// error text, environment variables, or arbitrary keys from an exporter.
struct LabEvidence: Codable, Equatable {
  enum Kind: String, Codable { case request, failed, oom, restart }
  enum State: String, Codable { case cold, warm }
  static let runtimes = ["ollama", "lmstudio", "llama.cpp", "vllm", "mlx"]
  var runtime: String
  var kind: Kind = .request
  var hostID: String?, platform: String?, runtimeVersion: String?, modelRevision: String?, quantization: String?
  var context: Int?, concurrent: Int?, queueDepth: Int?, queueMS: Int?
  var state: State?
  var energyWh: Double?
  var energyScopeConflict: Bool?
  var reportedZeroOutput: Bool?
  var incompleteOutput: Bool?
  var firstMS: Int?, decodeMS: Int?, overallTPS: Double?
  var backend: String?, multipleStreams: Bool?
  var firstContentMS: Double?, meanInterTokenMS: Double?

  private static func numeric(_ raw: Any?, upper: Double) -> Double? {
    guard let n = raw as? NSNumber, !isBoolean(n),
          (0...upper).contains(n.doubleValue) else { return nil }
    return n.doubleValue
  }

  static func parse(_ row: [String: Any]) -> LabEvidence? {
    let metadata = row["agentmeter"] as? [String:Any] ?? [:]
    let metrics = row["metrics"] as? [String:Any]
    let detected = LabResponse.runtime(row)
    let runtime = metadata["runtime"] == nil ? detected : metadata["runtime"] as? String
    // A model name, idle server or generic OpenAI-compatible usage object
    // cannot identify a runtime. Do not compare contradictory adapters.
    guard !LabResponse.remote(row), let runtime, runtimes.contains(runtime),
          detected == nil || detected == runtime else { return nil }

    func token(_ key: String, _ pattern: String) -> String? {
      guard let value = metadata[key] as? String, value.utf8.count <= 96,
            value.range(of: pattern, options: .regularExpression) != nil else { return nil }
      return value
    }
    func integer(_ key: String, _ range: ClosedRange<Int>) -> Int? {
      guard let n = numeric(metadata[key], upper: Double(range.upperBound)),
            let i = Int(exactly: n), range.contains(i) else { return nil }
      return i
    }
    var evidence = LabEvidence(runtime: runtime)
    if let raw = metadata["event"] {
      guard let text = raw as? String, let event = Kind(rawValue: text) else { return nil }
      evidence.kind = event
    }
    if let failure = LabResponse.failure(row), evidence.kind == .request || (evidence.kind == .failed && failure == .oom) {
      evidence.kind = failure
    }
    evidence.hostID = token("host_id", #"\A[a-f0-9]{16,64}\z"#)
    evidence.platform = token("platform", #"\A(?:macos|linux|windows)\z"#)
    evidence.loadConfiguration(row,metadata:metadata)
    evidence.concurrent = integer("concurrency", 1...1_000_000)
    evidence.queueDepth = integer("queue_depth", 0...1_000_000)
    evidence.state = (metadata["state"] as? String).flatMap(State.init(rawValue:))
    if runtime == "lmstudio", row["model_instance_id"] is String,
       let stats = row["stats"] as? ObjectMap,
       let load = numeric(stats["model_load_time_seconds"],upper:86_400), load > 0 {
      // LM Studio v1 documents this as a load performed for this request.
      // A missing or zero value alone does not verify a warm start.
      evidence.state = evidence.state == .warm ? nil : .cold
    }
    if evidence.kind != .restart {
      // Never turn a device power sample into a bill for a single workload.
      if let wh = numeric(metadata["request_energy_wh"],upper:1_000_000) {
        if let scope = metadata["request_energy_scope"], scope as? String != "request" {
          evidence.energyScopeConflict = true
        } else {
          evidence.energyWh = wh
          let usage = row["usage"] as? ObjectMap
          let stats = row["stats"] as? ObjectMap
          let counters = [row["eval_count"],row["tokens_predicted"],stats?["total_output_tokens"],
                          usage?["output_tokens"],usage?["completion_tokens"],row["output"]]
          // A positive count is already evidence. Preserve the distinction
          // between a reported zero and a missing legacy output counter.
          if counters.contains(where:{ numeric($0,upper:0) == 0 }) { evidence.reportedZeroOutput = true }
          if row["status"] as? String == "incomplete" || row["incomplete_details"] is ObjectMap {
            evidence.incompleteOutput = true
          }
        }
      }
    }
    if LabResponse.multipleStreams(row) { evidence.multipleStreams = true }
    if runtime == "vllm", let metrics, evidence.multipleStreams != true {
      func milliseconds(_ key: String) -> Int? {
        numeric(metrics[key], upper: 86_400_000).map { Int($0.rounded()) }
      }
      evidence.firstMS = milliseconds("time_to_first_token_ms")
      evidence.decodeMS = milliseconds("generation_time_ms")
      evidence.queueMS = milliseconds("queue_time_ms")
      if let first = numeric(metrics["time_to_first_token_ms"],upper:86_400_000),
         let content = numeric(metrics["time_to_first_content_token_ms"],upper:86_400_000), content >= first {
        evidence.firstContentMS = content
      }
      evidence.meanInterTokenMS = numeric(metrics["mean_itl_ms"],upper:86_400_000)
      // vLLM overall rate includes prefill. Do not combine it with LM Studio's
      // reported generation speed or derive a decode measurement from it.
      evidence.overallTPS = numeric(metrics["tokens_per_second"], upper: 1_000_000_000)
    }
    if evidence.queueMS == nil {
      evidence.queueMS = numeric(metadata["queue_ms"], upper: 86_400_000).map { Int($0.rounded()) }
    }
    return evidence
  }

  // Keep precision only for the phase already accepted by the parser. The
  // whole-ms field remains readable by clients without remainder support.
  static func keepDuration(_ key:String, milliseconds:Any?, in fields: inout [String:Int]) {
    guard let ms = numeric(milliseconds,upper:86_400_000),
          fields[key+"-ms"] == Int(ms.rounded()) else { return }
    let ns = Int64((ms * 1_000_000).rounded())
    // At a sub-ns distance from 0.5 ms both fields must round from the same ns.
    fields[key+"-ms"] = Int(durationMilliseconds(ns))
    keepDuration(key,nanoseconds:ns,in:&fields)
  }

  private static func keepDuration(_ key:String, nanoseconds ns:Int64, in fields: inout [String:Int]) {
    guard ns >= 0, let rounded = fields[key+"-ms"], durationMilliseconds(ns) == Int64(rounded) else { return }
    let remainder = Int(ns % 1_000_000)
    fields[key+"-nanos"] = remainder > 0 ? remainder : nil
  }

  func apply(to counts: inout Counts, native row:ObjectMap = [:]) {
    var fields = counts.telemetry ?? [:]
    if kind == .failed || kind == .oom { fields["finish-code"] = 5 }
    if let firstMS {
      fields["ttft-ms"] = firstMS
      fields["ttft-nanos"] = nil
    }
    if let queueMS { fields["queue-ms"] = queueMS }
    // vLLM measures the span between the first and last generated tokens.
    // There are N-1 intervals in that span, not N. No interval for N <= 1.
    if runtime == "vllm", let decodeMS, counts.output > 1 {
      fields["eval-ms"] = decodeMS
      fields["decode-count"] = counts.output - 1
    }
    // Partial token usage is still chargeable. Failed or multi-stream work
    // cannot supply a successful request's normalized throughput.
    if kind != .request || multipleStreams == true {
      for key in ["eval-ms","eval-nanos","decode-count","prefill-ms","prefill-nanos","prefill-count","reported-tps","ttft-ms","ttft-nanos"] {
        fields[key] = nil
      }
    } else {
      let metrics = runtime == "vllm" ? row["metrics"] as? ObjectMap : nil
      let queue = Self.numeric(metrics?["queue_time_ms"],upper:86_400_000)
        ?? Self.numeric((row["agentmeter"] as? ObjectMap)?["queue_ms"],upper:86_400_000)
      Self.keepDuration("queue",milliseconds:queue,in:&fields)
      if runtime == "ollama" {
        for (key,field) in [("eval","eval_duration"),("prefill","prompt_eval_duration"),
                            ("load","load_duration"),("total","total_duration")] {
          if let n = row[field] as? NSNumber, !isBoolean(n), let ns = row[field] as? Int {
            Self.keepDuration(key,nanoseconds:Int64(ns),in:&fields)
          }
        }
      } else if runtime == "lmstudio", let stats = row["stats"] as? ObjectMap,
                row["model_instance_id"] is String || LabResponse.lmStudioLegacy(row) {
        let first = row["model_instance_id"] is String ? "time_to_first_token_seconds" : "time_to_first_token"
        for (key,field) in [("ttft",first),("load","model_load_time_seconds")] {
          if let seconds = Self.numeric(stats[field],upper:86_400) {
            Self.keepDuration(key,milliseconds:seconds * 1_000,in:&fields)
          }
        }
      } else if runtime == "llama.cpp", let timings = row["timings"] as? ObjectMap {
        Self.keepDuration("eval",milliseconds:timings["predicted_ms"],in:&fields)
        Self.keepDuration("prefill",milliseconds:timings["prompt_ms"],in:&fields)
      } else if let metrics {
        Self.keepDuration("eval",milliseconds:metrics["generation_time_ms"],in:&fields)
        Self.keepDuration("ttft",milliseconds:metrics["time_to_first_token_ms"],in:&fields)
      }
    }
    counts.telemetry = fields.isEmpty ? nil : fields
  }

  static func decodeTPS(_ counts: Counts) -> Double? {
    guard let t = TimedTokens(prefill: false, counts: counts) else { return nil }
    return Double(t.count) * 1_000 / t.durationMS
  }

  static func prefillTPS(_ counts: Counts) -> Double? {
    guard let t = TimedTokens(prefill: true, counts: counts) else { return nil }
    return Double(t.count) * 1_000 / t.durationMS
  }
}

/// Match the same machine, model and load. Drop only the version being
/// investigated, never both. Missing information cannot identify a match.
struct LabCohort: Hashable, Codable {
  let source: Int, hostID: String, platform: String, runtime: String, model: String
  let backend: String?
  let runtimeVersion: String?, modelRevision: String?, quantization: String
  let context: Int, concurrent: Int, state: LabEvidence.State, queueDepth: Int?
  let inputBand: Int, cachedBand: Int, outputBand: Int

  /// Lower inclusive edge of a power-of-two band. Zero has its own band.
  static func tokenBand(_ tokens: Int) -> Int {
    tokens > 0 ? 1 << (Int.bitWidth - 1 - tokens.leadingZeroBitCount) : 0
  }

  static func match(_ fact: Fact, varying: String? = nil) -> LabCohort? {
    let c = fact.counts
    guard varying == nil || varying == "runtime" || varying == "model",
          let e = c.lab, e.kind == .request, e.multipleStreams != true, c.telemetry?["finish-code"] != 5,
          c.telemetry?["timing-conflict"] != 1,
          let host = e.hostID, let platform = e.platform,
          let runtimeVersion = e.runtimeVersion, let modelRevision = e.modelRevision,
          let quantization = e.quantization, let context = e.context, let concurrent = e.concurrent,
          let state = e.state, !fact.model.isEmpty, c.fresh >= 0, c.cached >= 0,
          c.fresh <= Int.max - c.cached, c.output > 0 else { return nil }
    return LabCohort(source: fact.source, hostID: host, platform: platform,
      runtime: e.runtime, model: fact.model, backend:e.backend,
      runtimeVersion: varying == "runtime" ? nil : runtimeVersion,
      modelRevision: varying == "model" ? nil : modelRevision,
      quantization: quantization, context: context, concurrent: concurrent, state: state, queueDepth: e.queueDepth,
      inputBand: tokenBand(c.fresh + c.cached),
      cachedBand: c.cacheObserved ? tokenBand(c.cached) : -1,
      outputBand: tokenBand(c.output))
  }
}
