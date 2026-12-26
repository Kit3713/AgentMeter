import Foundation
import CoreFoundation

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
  var firstMS: Int?, decodeMS: Int?, overallTPS: Double?

  private static func numeric(_ raw: Any?, upper: Double) -> Double? {
    guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
          (0...upper).contains(n.doubleValue) else { return nil }
    return n.doubleValue
  }

  static func parse(_ row: [String: Any]) -> LabEvidence? {
    let metadata = row["agentmeter"] as? [String:Any] ?? [:]
    let metrics = row["metrics"] as? [String:Any]
    let timings = row["timings"] as? [String:Any]
    let runtime: String
    // Explicit exporter metadata wins. An arbitrary OpenAI-compatible usage
    // object, a model name or a resident process cannot identify a runtime.
    if let declared = metadata["runtime"] {
      guard let name = declared as? String, runtimes.contains(name) else { return nil }
      runtime = name
    } else if row["done"] as? Bool == true, row["eval_count"] != nil, row["prompt_eval_count"] != nil {
      runtime = "ollama"
    } else if row["model_instance_id"] is String, row["stats"] is [String:Any] {
      runtime = "lmstudio"
    } else if timings?["predicted_n"] != nil, timings?["prompt_n"] != nil {
      runtime = "llama.cpp"
    } else if metrics?["generation_time_ms"] != nil, metrics?["queue_time_ms"] != nil,
              metrics?["mean_itl_ms"] != nil, metrics?["time_to_first_token_ms"] != nil {
      runtime = "vllm"
    } else {
      return nil
    }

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
    } else if ["failed", "error"].contains(row["status"] as? String ?? "") {
      evidence.kind = .failed
    }
    evidence.hostID = token("host_id", #"\A[a-f0-9]{16,64}\z"#)
    evidence.platform = token("platform", #"\A(?:macos|linux|windows)\z"#)
    let version = #"\A(?:sha256:)?[A-Za-z0-9][A-Za-z0-9._+-]{0,79}\z"#
    evidence.runtimeVersion = token("runtime_version", version)
    evidence.modelRevision = token("model_revision", version)
    evidence.quantization = token("quantization", #"\A[A-Za-z0-9][A-Za-z0-9._+-]{0,31}\z"#)
    evidence.context = integer("context_tokens", 1...1_000_000_000)
    evidence.concurrent = integer("concurrency", 1...1_000_000)
    evidence.queueDepth = integer("queue_depth", 0...1_000_000)
    evidence.state = (metadata["state"] as? String).flatMap(State.init(rawValue:))
    if evidence.kind != .restart {
      // Never turn a device power sample into a bill for a single workload.
      evidence.energyWh = numeric(metadata["request_energy_wh"], upper: 1_000_000)
    }
    if runtime == "vllm", let metrics, ((row["choices"] as? [Any])?.count ?? 1) <= 1,
       (row["n"] as? Int ?? 1) == 1 {
      func milliseconds(_ key: String) -> Int? {
        numeric(metrics[key], upper: 86_400_000).map { Int($0.rounded()) }
      }
      evidence.firstMS = milliseconds("time_to_first_token_ms")
      evidence.decodeMS = milliseconds("generation_time_ms")
      evidence.queueMS = milliseconds("queue_time_ms")
      // vLLM overall rate includes prefill. Do not combine it with LM Studio's
      // reported generation speed or derive a decode measurement from it.
      evidence.overallTPS = numeric(metrics["tokens_per_second"], upper: 1_000_000_000)
    }
    if evidence.queueMS == nil {
      evidence.queueMS = numeric(metadata["queue_ms"], upper: 86_400_000).map { Int($0.rounded()) }
    }
    return evidence
  }

  func apply(to counts: inout Counts) {
    var fields = counts.telemetry ?? [:]
    if kind == .failed || kind == .oom { fields["finish-code"] = 5 }
    if let firstMS { fields["ttft-ms"] = firstMS }
    if let queueMS { fields["queue-ms"] = queueMS }
    // vLLM measures the span between the first and last generated tokens.
    // There are N-1 intervals in that span, not N. No interval for N <= 1.
    if runtime == "vllm", let decodeMS, counts.output > 1 {
      fields["eval-ms"] = decodeMS
      fields["decode-count"] = counts.output - 1
    }
    counts.telemetry = fields.isEmpty ? nil : fields
  }

  static func decodeTPS(_ counts: Counts) -> Double? {
    guard let t = TimedTokens(prefill: false, counts: counts) else { return nil }
    return Double(t.count) * 1_000 / Double(t.milliseconds)
  }

  static func prefillTPS(_ counts: Counts) -> Double? {
    guard let t = TimedTokens(prefill: true, counts: counts) else { return nil }
    return Double(t.count) * 1_000 / Double(t.milliseconds)
  }
}

/// Match the same machine, model and load. Drop only the version being
/// investigated, never both. Missing information cannot identify a match.
struct LabCohort: Hashable, Codable {
  let source: Int, hostID: String, platform: String, runtime: String, model: String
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
          let e = c.lab, e.kind == .request, let host = e.hostID, let platform = e.platform,
          let runtimeVersion = e.runtimeVersion, let modelRevision = e.modelRevision,
          let quantization = e.quantization, let context = e.context, let concurrent = e.concurrent,
          let state = e.state, !fact.model.isEmpty, c.fresh >= 0, c.cached >= 0, c.output > 0 else { return nil }
    return LabCohort(source: fact.source, hostID: host, platform: platform,
      runtime: e.runtime, model: fact.model,
      runtimeVersion: varying == "runtime" ? nil : runtimeVersion,
      modelRevision: varying == "model" ? nil : modelRevision,
      quantization: quantization, context: context, concurrent: concurrent, state: state, queueDepth: e.queueDepth,
      inputBand: tokenBand(c.fresh + c.cached),
      cachedBand: c.cacheObserved ? tokenBand(c.cached) : -1,
      outputBand: tokenBand(c.output))
  }
}
