import Foundation
import AgentMeterCore

/// Both native clients render the same drill targets and export the same
/// immutable query snapshot. Rendered names never enter the exported snapshot.
enum AnalyticsWorkspace {
  private static let timeOptions: Set<String> = [
    "--since", "--until", "--compare", "--compare-since", "--compare-until", "--timezone"
  ]
  private static let basicOptions = timeOptions.union(["--by", "--metric", "--limit", "--offset", "--fleet"])
  private static let titles = [
    "total": "All tokens", "input": "Fresh input", "cached": "Cache reads", "uncached": "Excl. reads",
    "responses": "Records", "ttft-ms": "First token", "decode-tps": "Decode speed", "prefill-tps": "Prefill speed",
    "reported-tps": "Reported speed", "total-ms": "Total latency", "turn-ms": "Turn time", "load-ms": "Model load",
    "api-microusd": "Est. API cost", "span-seconds": "Observed span", "cpu-pct": "AI CPU",
    "memory-bytes": "AI memory", "write-bps": "Process writes", "runtime-cpu-pct": "Runtime CPU",
    "write": "Cache writes", "thinking": "Reasoning", "queue-ms": "Queue time", "all": "All matched"
  ]
  static func title(_ key: String) -> String {
    titles[key] ?? key.replacingOccurrences(of: "-", with: " ").capitalized
  }
  private static func choices(_ values: [String]) -> [[String: String]] {
    values.map { ["id": $0, "title": title($0)] }
  }
  /// Each field supplies a query with incompatible selectors removed.
  /// The front ends append only the single value entered by the user.
  private static func refinements(_ query: AnalyticsQuery, selection: [String: String]) -> [[String: Any]] {
    var fields = [(String, String, String)]()
    if query.fleet { fields.append(("machine", "Machine", "Alias or stable machine ID")) }
    if !query.hostMetric {
      fields += [
        ("provider", "Provider", "Provider family, e.g. Codex or Claude"),
        ("account", "Account", query.fleet ? "Synchronized account key" : "Account key or label")
      ]
    }
    if !query.fleet {
      fields += [
        ("model", "Model contains", "Part of the recorded model name"),
        ("exact-model", "Exact model", "Complete recorded model name"),
        ("project", "Project", "Project alias in Finance"),
        ("task", "Task", "Task alias in Finance"),
        ("session", "Session", "Short session key including its profile"),
        ("helper", "Helper", "Session key followed by / and the helper ID")
      ]
    }
    fields += [("weekday", "Weekday", "Monday = 1, Sunday = 7"), ("hour", "Hour", "Clock hour from 0 through 23")]
    return fields.map { id, label, hint in
      let key = "--" + id
      var base = selection
      base["--offset"] = nil
      base["--unassigned-" + id] = nil
      base[key] = nil
      if id == "model" || id == "exact-model" {
        base["--model"] = nil
        base["--exact-model"] = nil
      }
      return ["id": key, "title": label, "hint": hint, "value": selection[key] ?? "", "options": base]
    }
  }

  private static func dateRange(_ range: Range<Int>, _ zone: TimeZone) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = zone
    formatter.dateFormat = "MMM d, yyyy HH:mm:ss"
    let start = range.lowerBound == 0 ? "First record" : formatter.string(from: dateAt(range.lowerBound))
    return start + " – " + formatter.string(from: dateAt(range.upperBound))
  }

  private static func timings(_ total: [String: Any]) -> [[String: String]] {
    guard let data = total["distributions"] as? [String: Any] else { return [] }
    return ModelDistribution.titles.indices.dropFirst(3).compactMap { index in
      let key = String(cString: am_dimension(Int32(index)))
      guard let row = data[key] as? [String: Any], let bounds = row["upperInclusive"] as? [Int],
            let samples = row["samples"] as? Int, let unit = row["unit"] as? String else { return nil }
      var result = ["name": ModelDistribution.titles[index], "unit": unit, "samples": String(samples)]
      for p in ["p50", "p90", "p95", "p99"] {
        guard let bin = row[p + "Bin"] as? Int, (0...bounds.count).contains(bin), !bounds.isEmpty else { continue }
        if bin == bounds.count { result[p] = "> " + String(bounds[bin - 1]) }
        else { result[p] = String(bin == 0 ? 0 : bounds[bin - 1] + 1) + "–" + String(bounds[bin]) }
      }
      return result
    }
  }

  private static func present(_ row: inout [String: Any], unit: String, query: AnalyticsQuery) {
    func formatted(_ raw: Any?, delta: Bool = false) -> String {
      guard let number = raw as? NSNumber else { return "—" }
      let x = number.doubleValue
      let sign = delta && x > 0 ? "+" : ""
      switch unit {
      case "microUSD": return sign + "$" + (x / 1_000_000).formatted(.number.precision(.fractionLength(2...6)))
      case "bytes", "bytes/s":
        return sign + ByteCountFormatter.string(fromByteCount: number.int64Value, countStyle: .file) +
          (unit == "bytes/s" ? "/s" : "")
      case "%": return sign + x.formatted(.number.precision(.fractionLength(0...2))) + (delta ? " pp" : "%")
      default: return sign + number.int64Value.formatted()
      }
    }
    var text = formatted(row["value"])
    let known = row["known"] as? Int ?? 0
    let records = row["records"] as? Int ?? 0
    if row["state"] as? String == "partial" { text += "*" }
    let reporting = String(known) + " / " + String(records)
    row["reading"] = text
    row["reporting"] = reporting
    var info: [String] = []
    if let host = row["hostState"] as? String { info.append(host.capitalized) }
    if ["session", "helper"].contains(query.group), let span = row["spanSeconds"] as? Int,
       let active = row["activeMinutes"] as? Int {
      info += [duration(span) + " span", String(active) + " active min"]
    }
    if let n = row["longestGapSeconds"] as? Int { info.append("Longest gap " + duration(n)) }
    row["detail"] = info.joined(separator: " · ")
    var tooltip = [title(query.metric) + " · " + text + (["%", "bytes", "bytes/s", "microUSD"].contains(unit) ? "" : " " + unit)]
    tooltip.append(reporting + (query.hostMetric ? " samples measured" : " records reporting"))
    if let previous = row["previous"] as? [String: Any] {
      let earlier = formatted(previous["value"]) + (previous["state"] as? String == "partial" ? "*" : "")
      let change = formatted(row["delta"], delta: true)
      row["earlier"] = earlier
      row["change"] = change
      tooltip.append("Earlier " + earlier + " · Change " + change)
    }
    if !info.isEmpty { tooltip.append(info.joined(separator: " · ")) }
    row["hint"] = tooltip.joined(separator: "\n")
  }

  private static func cards(_ total: [String: Any], unit: String, query: AnalyticsQuery,
                            coverage: [String: Any]) -> [[String: String]] {
    func card(_ title: String, _ reading: String?, _ detail: String) -> [String: String] {
      ["title": title, "value": reading ?? "—", "detail": detail]
    }
    var entries = [card(title(query.metric), total["reading"] as? String,
                        unit == "microUSD" ? "API equivalent · USD" : unit)]
    if query.comparison != nil {
      entries.append(card("Earlier", total["earlier"] as? String, "Comparison period"))
      entries.append(card("Change", total["change"] as? String, "Selected minus earlier"))
    } else if query.fleet {
      let reporting = coverage["reporting"] as? Int ?? 0
      let hosts = coverage["hosts"] as? Int ?? 0
      entries.append(card("Machines", "\(reporting) / \(hosts)", "With matching data"))
    } else if query.metric == "output" {
      entries.append(card("All tokens", (total["total"] as? Int)?.formatted(), "Includes cache reads"))
    } else {
      entries.append(card("Recorded output", (total["output"] as? Int)?.formatted(), "Tokens"))
    }
    entries.append(card("Coverage", total["reporting"] as? String, query.hostMetric ? "Measured / samples" : "Reporting / records"))
    return entries
  }

  static func attach(to result: inout [String: Any], report: AnalyticsReport, saved: [String]) throws {
    let query = report.query
    var selection = query.filters.filter { !["--labels", "--json", "--details", "--heatmap", "--compact"].contains($0.key) }
    selection["--by"] = query.group
    selection["--metric"] = query.metric
    selection["--since"] = selection["--since"] ?? "7d"
    let dimension = query.hostMetric ? "resources" : query.fleet ? "usage" : "local"
    let groups = AnalyticsQuery.groups.filter { name in
      if !query.fleet { return true }
      if !query.hostMetric, name == "provider" || name == "account" { return true }
      return ["all", "machine", "day", "hour", "weekday", "heatmap"].contains(name)
    }
    let metrics = query.hostMetric ? AnalyticsQuery.hostMetrics : query.fleet ? AnalyticsQuery.syncedMetrics :
      Report.metrics + ["span-seconds"]
    let modes: [[String: Any]] = [("local", "This machine"), ("usage", "Fleet usage"), ("resources", "Fleet resources")]
      .map { key, label in
        var options = selection.filter { timeOptions.contains($0.key) }
        if key != "local" {
          options["--fleet"] = ""
          options["--machine"] = query.fleet ? selection["--machine"] : nil
        }
        if key == "resources" { options["--metric"] = "cpu-pct" }
        return ["id": key, "title": label, "options": options]
      }
    let activeFilters = selection.keys.sorted().filter { !basicOptions.contains($0) }
    let chips = activeFilters.map { key -> [String: Any] in
      let value = selection[key] ?? ""
      let label = title(String(key.dropFirst(2))) + (value.isEmpty ? "" : " · " + value)
      var options = selection
      options[key] = nil
      options["--offset"] = nil
      return ["title": label, "options": options]
    }
    var workspace: [String: Any] = [
      "selection": selection, "groups": choices(groups), "metrics": choices(metrics), "filters": chips,
      "refinements": refinements(query, selection: selection),
      "mode": dimension, "modes": modes, "saved": saved,
      "range": dateRange(query.period, query.zone), "timings": timings(result["overall"] as? [String: Any] ?? [:])
    ]
    let coverage = report.current.coverage
    if !query.fleet && coverage["retentionDays"] != nil {
      let days = coverage["retentionDays"] as? Int
      let label = days.map { $0 == 1 ? "1 calendar day" : "\($0) calendar days" } ?? "All recorded history"
      workspace["retention"] = ["days": days.map(String.init) ?? "all", "summary": label]
    }
    if let prior = query.comparison { workspace["baseline"] = dateRange(prior, query.zone) }
    if query.offset > 0 {
      var page = selection
      page["--offset"] = String(max(0, query.offset - query.limit))
      workspace["previousPage"] = page
    }
    if query.offset + query.limit < (result["matches"] as? Int ?? 0) {
      var page = selection
      page["--offset"] = String(query.offset + query.limit)
      workspace["nextPage"] = page
    }
    let unit = result["unit"] as? String ?? ""
    if var total = result["overall"] as? [String: Any] {
      present(&total, unit: unit, query: query)
      result["overall"] = total
      workspace["cards"] = cards(total, unit: unit, query: query, coverage: report.current.coverage)
    }
    if var rows = result["rows"] as? [[String: Any]] {
      for i in rows.indices {
        present(&rows[i], unit: unit, query: query)
        guard let drill = rows[i]["drill"] as? [String] else { continue }
        rows[i]["destination"] = destination(query, selection, drill, row: rows[i])
      }
      result["rows"] = rows
    }
    if var cells = result["heatmap"] as? [[String: Any]] {
      for i in cells.indices {
        present(&cells[i], unit: unit, query: query)
        guard let day = cells[i]["weekday"] as? Int, let hour = cells[i]["hour"] as? Int else { continue }
        let drill = ["--weekday", String(day), "--hour", String(hour)]
        cells[i]["destination"] = destination(query, selection, drill, row: cells[i], cell: true)
      }
      result["heatmap"] = cells
    }
    let safe = report.result(labels: false)
    workspace["csv"] = AnalyticsExport.csv(safe)
    workspace["json"] = String(decoding: try JSONSerialization.data(withJSONObject: safe, options: [.sortedKeys]), as: UTF8.self)
    result["workspace"] = workspace
  }

  private static func destination(_ query: AnalyticsQuery, _ selection: [String: String], _ drill: [String],
                                  row: [String: Any], cell: Bool = false) -> [String: String] {
    var next = selection
    next["--offset"] = nil
    // A relative interval becomes fixed at the time of the click.
    next["--since"] = String(query.period.lowerBound)
    next["--until"] = String(query.period.upperBound)
    if let prior = query.comparison {
      next["--compare"] = nil
      next["--compare-since"] = String(prior.lowerBound)
      next["--compare-until"] = String(prior.upperBound)
      if drill.contains("--since") {
        next["--compare-since"] = (row["previousFrom"] as? Int).map(String.init)
        next["--compare-until"] = (row["previousUntil"] as? Int).map(String.init)
      }
    }
    var it = drill.makeIterator()
    while let key = it.next() {
      if key == "--exact-model" { next["--model"] = nil }
      if key.hasPrefix("--unassigned-") {
        next["--" + key.dropFirst("--unassigned-".count)] = nil
        next[key] = ""
      } else {
        next["--unassigned-" + key.dropFirst(2)] = nil
        next[key] = it.next()
      }
    }
    let base = query.fleet && next["--machine"] == nil ? "machine" : query.hostMetric ? "day" : "provider"
    if cell { next["--by"] = base; return next }
    switch query.group {
    case "machine": next["--by"] = query.hostMetric ? "hour" : "provider"
    case "provider": next["--by"] = "account"
    case "account": next["--by"] = query.fleet ? "day" : "model"
    case "model", "task": next["--by"] = "session"
    case "project": next["--by"] = "task"
    case "session": next["--by"] = "helper"
    case "helper", "day": next["--by"] = "hour"
    default: next["--by"] = base
    }
    return next
  }
}
