import Foundation

extension LabCommand {
  /// Keep human output compact, stable and identical in the Swift and Qt hosts.
  /// The JSON API keeps numeric nulls, full precision, tails and the timeline.
  static func table(_ result: [String:Any]) -> String {
    typealias Row = [String:Any]
    func number(_ n: Any?, _ unit: String = "") -> String {
      guard let x = n as? NSNumber else { return "—" }
      return String(format: "%.6g", locale: Locale(identifier:"en_US_POSIX"), x.doubleValue) + unit
    }
    func text(_ value: Any?) -> String {
      guard let s = value as? String else { return "—" }
      return s.components(separatedBy:.controlCharacters).joined(separator:" ")
    }
    var lines = [String]()
    if result["scope"] as? String == "device" {
      for device in result["devices"] as? [Row] ?? [] {
        var fields = [text(device["id"]), text(device["source"]), text(device["state"]),
                      "busy " + number(device["busyPct"],"%"), "VRAM " + number(device["vramUsedBytes"]," B"),
                      "temperature " + number(device["temperatureC"]," °C"), "power " + number(device["powerW"]," W")]
        if let memory = device["workerMemory"] as? Row {
          fields.append("worker VRAM " + number(memory["bytes"]," B") + " (" + text(memory["state"]) + ")")
        }
        lines.append(fields.joined(separator:" · "))
      }
      if lines.isEmpty { lines.append("No supported device readings.") }
      if let counters = result["processes"] as? Row {
        var fields = ["Runtime processes", text(counters["state"])]
        if counters["state"] as? String == "fresh" {
          let cores = number(counters["runtimeCPUCores"])
          fields += [number(counters["runtimeCPUPct"],"% CPU"), cores + (cores == "1" ? " core" : " cores"),
                     number(counters["runtimeMemoryBytes"]," B RAM"), number(counters["workerGPUMsPerSecond"]," worker GPU ms/s")]
        }
        lines.append(fields.joined(separator:" · "))
      }
      if result["truncated"] as? Bool == true { lines.append("Incomplete device coverage.") }
    } else {
      let rows = result["rows"] as? [Row] ?? []
      let compare = result["vary"] as? String
      if result["partial"] as? Bool == true { lines.append("Incomplete history. Findings suppressed.") }
      if let compare {
        let groups = number(result["matches"], result["matches"] as? Int == 1 ? " matched group" : " matched groups")
        let versions = compare + " " + text(result["before"]) + " → " + text(result["after"])
        lines.append([versions, groups, number(result["unmatchedRequests"], " unmatched")].joined(separator: " · "))
      } else if result["state"] as? String != "no-source" {
        let samples = result["observations"] as? Int ?? 0, groups = result["matches"] as? Int ?? 0
        lines.append("\(samples) " + (samples == 1 ? "observation" : "observations") + " · " +
                     "\(groups) " + (groups == 1 ? "build" : "builds"))
      }
      for row in rows {
        var fields = [text(row["source"]), text(row["runtime"]), text(row["model"])]
        if let backend = row["backend"] as? String { fields.append(text(backend)) }
        if let version = row["runtimeVersion"] as? String { fields.append(text(version)) }
        if let revision = row["modelRevision"] as? String { fields.append(text(revision)) }
        if let quantization = row["quantization"] as? String { fields.append(text(quantization)) }
        let metrics = row["metrics"] as? [String:Row] ?? [:]
        if compare != nil {
          fields.append("requests " + number(row["beforeRequests"]) + " → " + number(row["afterRequests"]))
          fields.append(text(row["assessment"]))
          fields.append("confidence " + text(row["confidence"]))
          for (key,label,unit) in [("decode-tps","decode P50"," tok/s"),("ttft-ms","first token P50"," ms")] {
            if let values = metrics[key] {
              let a = values["before"] as? Row, b = values["after"] as? Row
              fields.append(label + " " + number(a?["p50"]) + " → " + number(b?["p50"],unit))
            }
          }
          let slower = row["slower"] as? [String] ?? []
          for key in slower { fields.append(key + " " + number(metrics[key]?["medianChangePct"],"%")) }
        } else {
          fields += [number(row["requests"], row["requests"] as? Int == 1 ? " request" : " requests"),
                     number(row["failures"]," failed"),
                     number(row["restarts"], row["restarts"] as? Int == 1 ? " restart" : " restarts")]
          for (key, label) in [("weightedDecodeTPS", "decode"), ("weightedPrefillTPS", "prefill"), ("meanReportedTPS","mean reported")] {
            if row[key] is NSNumber { fields.append(label + " " + number(row[key]," tok/s")) }
          }
          if let timing = metrics["ttft-ms"] { fields.append("first token P95 " + number(timing["p95"]," ms")) }
          if let wh = row["energyWh"] { fields.append("attributed " + number(wh," Wh")) }
        }
        lines.append(fields.joined(separator:" · "))
        if let efficiency = row["efficiency"] as? Row {
          lines.append("  Output tokens/J  " + text(efficiency["value"]) + " · " + text(efficiency["detail"]))
        }
        if result["guide"] != nil {
          for key in metrics.keys.sorted() {
            guard let data = metrics[key] else { continue }
            func ranks(_ values: Row) -> String {
              let fields = ["p50","p90","p95","p99"].map { number(values[$0]) }
              var evidence = "n " + number(values["samples"])
              if let tokens = values["timedTokens"] as? Int, let ms = values["durationMS"] as? NSNumber {
                evidence += ", \(tokens) timed tok / \(ms.stringValue) ms"
              }
              return fields.joined(separator:"/") + " (" + evidence + ")"
            }
            let values = compare != nil
              ? ranks(data["before"] as? Row ?? [:]) + " → " + ranks(data["after"] as? Row ?? [:])
              : ranks(data)
            lines.append("  " + key + " P50/90/95/99 " + values)
          }
        }
      }
      if let matches = result["matches"] as? Int, matches > rows.count { lines.append("Showing \(rows.count) of \(matches).") }
    }
    if let note = result["note"] as? String { lines.append(note) }
    return lines.joined(separator:"\n")
  }
}
