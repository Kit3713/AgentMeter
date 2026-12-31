import Foundation

/// Native, per-request fields from the dedicated Local AI source. A server
/// inventory by itself is never a request. Only unwrap terminal stream events.
enum LabResponse {
  static func terminal(_ row: ObjectMap) -> ObjectMap? {
    var result = row
    let event = row["type"] as? String ?? ""
    if event == "chat.end" || ["response.completed", "response.incomplete", "response.failed", "response.cancelled"].contains(event) {
      let key = event == "chat.end" ? "result" : "response"
      guard var inner = row[key] as? ObjectMap else { return nil }
      // An exporter may timestamp and annotate the outer event. Prefer the
      // response's own ID over a stream-event identifier for deduplication.
      for key in ["timestamp", "created", "created_at", "agentmeter", "session", "n", "remote_model", "remote_host"]
        where inner[key] == nil {
        inner[key] = row[key]
      }
      // A batched outer request cannot become a single-stream denominator
      // when the final payload drops its prompt or carries an individual n.
      // Pass an unknown stream count without copying any prompt data.
      if multipleStreams(row), !multipleStreams(inner) { inner["n"] = NSNull() }
      if inner["id"] == nil && inner["response_id"] == nil { inner["id"] = row["id"] }
      if event == "response.failed" || event == "response.cancelled" { inner["status"] = "failed" }
      if event == "response.incomplete" { inner["status"] = "incomplete" }
      result = inner
    } else if event.hasPrefix("response.") || event == "chat.start" || event.hasPrefix("model_load.") ||
              event.hasPrefix("prompt_processing.") || event.hasPrefix("reasoning.") ||
              event.hasPrefix("tool_call.") || event.hasPrefix("message.") {
      // Exporters can repeat cumulative usage on every streaming delta.
      // Even 100% progress or a substage's end precedes the final chat.end.
      return nil
    }
    if let status = result["status"] as? String,
       ["queued","in_progress","pending","running"].contains(status) { return nil }
    // Streaming responses can include cumulative usage in every delta.
    // Only a final usage chunk or explicitly finished choice can close it.
    if result["object"] as? String == "chat.completion.chunk" {
      guard let choices = result["choices"] as? [ObjectMap],
            choices.allSatisfy({ !(($0["finish_reason"] as? String) ?? "").isEmpty }) else { return nil }
    }
    if let done = result["done"] as? NSNumber, isBoolean(done), !done.boolValue { return nil }
    if let reason = result["done_reason"] as? String, ["load","unload"].contains(reason) { return nil }
    if result["tokens_evaluated"] != nil || result["tokens_predicted"] != nil {
      if let stop = result["stop"] {
        guard let flag = stop as? NSNumber, isBoolean(flag), flag.boolValue else { return nil }
      }
      if result["stop_reason"] == nil {
        switch result["stop_type"] as? String {
        case "eos", "word": result["stop_reason"] = "stop"
        case "limit": result["stop_reason"] = "length"
        default: break
        }
      }
    } else if result["stop_reason"] == nil, result["finish_reason"] == nil,
              (result["choices"] as? [ObjectMap])?.first?["finish_reason"] == nil,
              let stats = result["stats"] as? ObjectMap, lmStudioLegacy(result) {
      switch stats["stop_reason"] as? String {
      case "eosFound": result["stop_reason"] = "stop"
      case "maxPredictedTokensReached": result["stop_reason"] = "length"
      default: break
      }
    }
    return result
  }

  static func remote(_ row: ObjectMap) -> Bool {
    // A failed remote request can carry no output counts at all.
    guard row["eval_count"] != nil || (row["agentmeter"] as? ObjectMap)?["runtime"] as? String == "ollama"
    else { return false }
    return ["remote_model","remote_host"].contains { !((row[$0] as? String) ?? "").isEmpty }
  }

  static func lmStudioLegacy(_ row: ObjectMap) -> Bool {
    guard let engine = row["runtime"] as? ObjectMap, engine["name"] is String,
          engine["version"] is String, row["model_info"] is ObjectMap,
          row["usage"] is ObjectMap, let stats = row["stats"] as? ObjectMap else { return false }
    return stats["tokens_per_second"] != nil || stats["time_to_first_token"] != nil
  }

  static func studioTiming(_ stats: ObjectMap, legacy: Bool, rateLimit: Double = 1_000_000) -> [String:Int] {
    var fields = [String:Int]()
    if let n = stats["tokens_per_second"] as? NSNumber, !isBoolean(n),
       (0...rateLimit).contains(n.doubleValue) {
      fields["reported-tps"] = Int((n.doubleValue * 1_000).rounded())
    }
    let first = legacy ? "time_to_first_token" : "time_to_first_token_seconds"
    for (name,field) in [("ttft-ms",first),("load-ms","model_load_time_seconds")] {
      guard let n = stats[field] as? NSNumber, !isBoolean(n) else { continue }
      let duration = milliUnits(n.doubleValue)
      if duration >= 0 { fields[name] = Int(duration) }
    }
    // v0 generation_time is not a documented per-token denominator.
    return fields
  }

  static func runtime(_ row: ObjectMap) -> String? {
    if let done = row["done"] as? NSNumber, isBoolean(done), done.boolValue,
       row["eval_count"] != nil, row["prompt_eval_count"] != nil { return "ollama" }
    if (row["model_instance_id"] is String && row["stats"] is ObjectMap) || lmStudioLegacy(row) {
      return "lmstudio"
    }
    if let timings = row["timings"] as? ObjectMap,
       (timings["predicted_n"] != nil && (timings["predicted_ms"] != nil || timings["prompt_n"] != nil)) ||
       (timings["prompt_n"] != nil && timings["prompt_ms"] != nil) { return "llama.cpp" }
    if let stop = row["stop"] as? NSNumber, isBoolean(stop), stop.boolValue,
       row["tokens_predicted"] != nil, row["tokens_evaluated"] != nil { return "llama.cpp" }
    if let metrics = row["metrics"] as? ObjectMap, metrics["time_to_first_token_ms"] != nil,
       metrics["generation_time_ms"] != nil, metrics["queue_time_ms"] != nil,
       metrics["mean_itl_ms"] != nil { return "vllm" }
    return nil
  }

  static func multipleStreams(_ row: ObjectMap) -> Bool {
    if let requested = row["n"] {
      guard let n = requested as? NSNumber, !isBoolean(n), n.doubleValue == 1 else { return true }
    }
    if let choices = row["choices"] {
      guard let entries = choices as? [Any], entries.count <= 1 else { return true }
      if let choice = entries.first as? ObjectMap, let index = choice["index"] {
        guard let n = index as? NSNumber, !isBoolean(n), n.doubleValue == 0 else { return true }
      }
    }
    // A flat token-ID array can encode a single prompt. A batch of texts
    // or token arrays cannot supply per-stream timing denominators.
    if let prompts = row["prompt"] as? [Any], prompts.count > 1,
       prompts.first is String || prompts.first is [Any] { return true }
    return false
  }

  static func failure(_ row: ObjectMap) -> LabEvidence.Kind? {
    let error = row["error"] as? ObjectMap
    for field in [error?["type"], error?["code"], row["error_code"]] {
      if let code = field as? String, ["oom", "out_of_memory", "cuda_out_of_memory", "model_out_of_memory"]
        .contains(code.lowercased()) { return .oom }
    }
    if let status = row["status"] as? String,
       ["failed","error","cancelled","canceled","aborted"].contains(status) { return .failed }
    if let error, !error.isEmpty { return .failed }
    if let text = row["error"] as? String, !text.isEmpty { return .failed }
    return nil
  }
}

extension LabEvidence {
  /// Read only whitelisted metadata present on a response or captured with
  /// it by an exporter. Never join a later inventory by model name.
  mutating func loadConfiguration(_ row: ObjectMap, metadata: ObjectMap) {
    let version = #"\A(?:sha256:)?[A-Za-z0-9][A-Za-z0-9._+-]{0,79}\z"#
    let precision = #"\A[A-Za-z0-9][A-Za-z0-9._+-]{0,31}\z"#
    let engineName = #"\A[A-Za-z0-9][A-Za-z0-9._+-]{0,95}\z"#
    func text(_ raw: Any?, _ pattern: String) -> String? {
      guard let value = raw as? String, value.utf8.count <= 96,
            value.range(of:pattern,options:.regularExpression) != nil else { return nil }
      return value
    }
    func positive(_ raw: Any?) -> Int? {
      guard let value = raw as? NSNumber, !isBoolean(value),
            let count = raw as? Int, (1...1_000_000_000).contains(count) else { return nil }
      return count
    }
    // Disagreeing settings cannot identify a matched historical workload.
    func consistent<T: Equatable>(_ explicit: T?, _ native: T?) -> T? {
      if let explicit, let native, explicit != native { return nil }
      return explicit ?? native
    }
    let instance = metadata["instance"] as? ObjectMap
    let server = metadata["server"] as? ObjectMap
    var build: String?, revision: String?, quant: String?, capacity: Int?, engine: String?
    switch runtime {
    case "ollama":
      build = text(server?["version"],version)
      if let instance, let model = row["model"] as? String,
         (instance["model"] ?? instance["name"]) as? String == model {
        revision = text(instance["digest"], #"\A(?:sha256:)?[0-9a-f]{64}\z"#)
        quant = text((instance["details"] as? ObjectMap)?["quantization_level"],precision)
        capacity = positive(instance["context_length"])
      }
    case "lmstudio":
      if LabResponse.lmStudioLegacy(row) {
        let backend = row["runtime"] as? ObjectMap
        let info = row["model_info"] as? ObjectMap
        engine = text(backend?["name"],engineName)
        build = text(backend?["version"],version)
        quant = text(info?["quant"],precision)
        capacity = positive(info?["context_length"])
      } else if let id = row["model_instance_id"] as? String, !id.isEmpty,
                let instances = instance?["loaded_instances"] as? [ObjectMap], instances.count <= 128 {
        let matching = instances.filter { $0["id"] as? String == id }
        if let item = matching.first, matching.count == 1 {
          quant = text((instance?["quantization"] as? ObjectMap)?["name"],precision)
          capacity = positive((item["config"] as? ObjectMap)?["context_length"])
        }
      }
    case "llama.cpp":
      // llama.cpp emits its own build ID in OpenAI-compatible responses.
      // The same field from another provider has no such meaning.
      build = text(row["system_fingerprint"], #"\Ab[1-9][0-9]{0,8}-[A-Fa-f0-9]{6,40}\z"#)
      capacity = positive((row["generation_settings"] as? ObjectMap)?["n_ctx"])
    case "vllm":
      build = text(server?["version"],version)
      if let model = row["model"] as? String, instance?["id"] as? String == model {
        capacity = positive(instance?["max_model_len"])
      }
    default: break
    }
    backend = consistent(text(metadata["backend"],engineName),engine)
    runtimeVersion = consistent(text(metadata["runtime_version"],version),build)
    modelRevision = consistent(text(metadata["model_revision"],version),revision)
    quantization = consistent(text(metadata["quantization"],precision),quant)
    context = consistent(positive(metadata["context_tokens"]),capacity)
    if (engine != nil && backend == nil) || (LabResponse.lmStudioLegacy(row) && engine == nil) {
      runtimeVersion = nil
    }
  }
}
