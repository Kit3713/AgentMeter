import Foundation

/// Both desktops ask the engine for the same measurement labels, sample basis
/// and incident actions. The default machine-readable document stays numeric.
struct IncidentDisplay: Codable {
  struct Row: Codable, Identifiable {
    let id: String, scope: String, title: String, badge: String, state: String, severity: String
    let observed: String, baseline: String, comparison: String, samples: String, basis: String
    let cause: String, action: String, button: String, operation: String
    let currentFraction: Double?, previousFraction: Double?
  }
  let heading: String, period: String, empty: String, overhead: String
  let gaps: [String], machines: [String], rows: [Row]

  private static func numeric(_ n: Double, decimals: Int = 2) -> String {
    n.formatted(.number.precision(.fractionLength(0...decimals)))
  }

  static func measurement(_ value: Double?, _ unit: String) -> String {
    guard let value, value.isFinite else { return "—" }
    switch unit {
    case "bytes", "bytes/s":
      let rate = unit == "bytes/s" ? "/s" : ""
      let labels = ["B", "KB", "MB", "GB", "TB", "PB"]
      var i = 0, scaled = value
      while scaled >= 1_000 && i + 1 < labels.count { i += 1; scaled /= 1_000 }
      return numeric(scaled) + " " + labels[i] + rate
    case "estimated USD / 15 min":
      return value > 0 && value < 0.01 ? "<$0.01" : "$" + value.formatted(.number.precision(.fractionLength(2)))
    case "tokens / 15 min": return numeric(value) + " tokens"
    case "tokens/s": return numeric(value, decimals: 3) + " tok/s"
    case "seconds running", "seconds since report", "seconds":
      return Int(exactly: value).map(duration) ?? numeric(value) + " s"
    case _ where unit.hasPrefix("%"):
      return (value > 0 && value < 0.01 ? "<0.01" : numeric(value)) + "%"
    default: return numeric(value) + " " + unit
    }
  }

  private static func time(_ t: Int) -> String {
    dateAt(t).formatted(date: .abbreviated, time: .shortened)
  }

  init(_ result: [String: Any]) {
    let at = result["at"] as? Int ?? 0
    let from = result["from"] as? Int ?? 0
    let coverage = result["coverage"] as? [String: Any] ?? [:]
    let matches = result["matches"] as? Int ?? 0
    let active = result["active"] as? Int ?? 0
    let checks = result["assessed"] as? Int ?? 0
    let fleet = result["fleet"] as? Bool == true
    let replay = result["replay"] as? Bool == true
    let data = result["rows"] as? [[String: Any]] ?? []
    let clipped = matches > data.count ? " · Showing \(data.count) of \(matches)" : ""
    let hostCount = coverage["hosts"] as? Int ?? 0
    let hosts = fleet ? (hostCount == 1 ? " · 1 machine" : " · \(hostCount) machines") : ""
    machines = (coverage["machines"] as? [[String: Any]] ?? []).compactMap {
      $0["state"] as? String == "revoked" ? nil : $0["host"] as? String
    }
    heading = "\(active) active · \(checks) checks" + hosts + clipped
    period = (replay ? "Replay" : "Snapshot") + " · " + Self.time(from) + " – " + Self.time(at)
    gaps = coverage["gaps"] as? [String] ?? []
    if active > 0 && data.isEmpty && (result["suppressed"] as? Int ?? 0) >= active {
      empty = "Active notices are acknowledged or in cooldown."
    } else {
      empty = checks == 0 ? "No checks with enough evidence in this selection."
        : "No incident threshold crossed in the measured checks."
    }
    if let observer = result["overhead"] as? [String: Any], !observer.isEmpty {
      let cpu = Self.measurement(observer["cpuPercent"] as? Double, "% of machine")
      let cores = (observer["cpuCores"] as? Double).map { " (" + Self.numeric($0, decimals: 3) + " cores)" } ?? ""
      let memory = Self.measurement(observer["memoryBytes"] as? Double, "bytes")
      let writes = Self.measurement(observer["writeBytesPerSecond"] as? Double, "bytes/s")
      overhead = cpu == "—" && memory == "—" && writes == "—"
        ? "AgentMeter overhead unavailable. Check the latest process sample."
        : "AgentMeter median · CPU \(cpu)\(cores) · RAM \(memory) · Process writes \(writes)"
    } else { overhead = "" }

    rows = data.compactMap { item in
      guard let id = item["id"] as? String, let rule = item["rule"] as? String,
            let title = item["title"] as? String, let label = item["scope"] as? String,
            let state = item["state"] as? String, let severity = item["severity"] as? String,
            let unit = item["unit"] as? String else { return nil }
      let recent = item["observed"] as? Double, prior = item["baseline"] as? Double
      let maximum = max(recent ?? 0, prior ?? 0)
      func fraction(_ n: Double?) -> Double? { n.map { maximum == 0 ? 0 : $0 / maximum } }
      let count = item["samples"] as? Int ?? 0, previous = item["baselineSamples"] as? Int ?? 0
      let evidence = item["evidence"] as? [String: Any] ?? [:]
      let host = item["host"] as? String ?? "local"
      var scope = fleet ? host : label
      if fleet, let provider = evidence["provider"] as? String { scope += " · " + provider }
      if let session = evidence["session"] as? String { scope += " · " + session }
      if let helper = evidence["helper"] as? String { scope += " / " + helper }
      let observation = Self.measurement(recent, unit)
      let historical = Self.measurement(prior, unit)
      let earlier = coverage["usageFrom"] as? Int ?? result["baselineFrom"] as? Int ?? 0
      let confidence = item["confidence"] as? String ?? "unknown"
      var detail = "\(count) samples"
      var basis = unit
      switch IncidentObservation.Rule(rawValue: rule) {
      case .speed:
        detail = "\(count) recent · \(previous) earlier matching requests"
        basis = "Median " + (evidence["method"] as? String ?? "generation speed")
      case .cache, .tokens, .cost:
        detail = "\(count) records · \(previous) earlier windows"
        basis = unit + " · Baseline is the median of 15-minute windows"
        if let end = item["until"] as? Int, evidence["completeMinutes"] != nil {
          basis += " · Complete minutes ending " + Self.time(end)
        }
      case .failures, .blocks:
        detail = "\(count) reported stops"
        basis = "Review threshold · 3 matching stop reasons in 15 minutes"
      case .oom, .runtimeFailure:
        detail = count == 1 ? "1 runtime event" : "\(count) runtime events"
        basis = "Reported by the runtime in the selected 15 minutes"
      case .agent:
        detail = "Latest busy signal"
        basis = "Review threshold · 10 minutes without new activity"
      case .subprocess:
        detail = "Latest verified job sample"
        basis = "Job age ≥15 min · Owner quiet ≥10 min · Latest sample only"
      case .coverage:
        detail = count > 0 ? "Latest cached report" : "No usable report"
        basis = "Reports expire after 150 seconds"
      default:
        detail = "\(count) measured minutes · \(previous) earlier windows"
        basis = unit + " · Median per 15-minute window"
        if let cores = evidence["cpuCores"] as? Double { basis += " · " + Self.numeric(cores) + " cores" }
      }
      if prior != nil {
        let start = evidence["baselineBasis"] as? String == "earlier window medians" || fleet
          ? item["baselineFrom"] as? Int ?? earlier : earlier
        basis += " · Earlier samples since " + Self.time(start)
      }
      let badge: String, button: String, operation: String
      switch state {
      case "acknowledged":
        badge = "Muted"
        button = "Resume alerts"
        operation = "unack"
        if let until = item["acknowledgedUntil"] as? Int { basis += " · Muted until " + Self.time(until) }
      case "recovered":
        badge = "Recovered"
        button = "Dismiss recovery"
        operation = "clear"
      default:
        badge = severity == "warning" ? "Warning" : "Review"
        button = "Mute 1 hour"
        operation = "ack"
        if let next = item["nextNotification"] as? Int { basis += " · Next alert after " + Self.time(next) }
      }
      let comparison = prior == nil ? observation : observation + " vs " + historical
      return Row(id: id, scope: scope, title: title, badge: badge, state: state, severity: severity,
        observed: observation, baseline: historical, comparison: comparison,
        samples: detail + " · \(confidence.capitalized) confidence", basis: basis, cause: item["cause"] as? String ?? "",
        action: item["action"] as? String ?? "", button: replay ? "" : button, operation: replay ? "" : operation,
        currentFraction: fraction(recent), previousFraction: fraction(prior))
    }
  }
}

extension DiagnosticsCommand {
  static func text(_ result: [String: Any]) -> String {
    let display = IncidentDisplay(result)
    var lines = [display.heading, display.period]
    if display.rows.isEmpty { lines.append(display.empty) }
    for item in display.rows {
      lines.append("[\(item.badge)] \(item.title) · \(item.scope) · \(item.comparison) · \(item.id)")
      if !item.cause.isEmpty { lines += ["  " + item.samples, "  " + item.basis, "  " + item.cause] }
      lines.append("  " + item.action)
    }
    lines += display.gaps
    if !display.overhead.isEmpty { lines.append(display.overhead) }
    return lines.joined(separator: "\n")
  }
}
