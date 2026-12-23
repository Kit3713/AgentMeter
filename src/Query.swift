import Foundation

struct Fact: Codable {
  var time: Int, source: Int, model: String, session: String, counts: Counts

}
struct Report {
  static let metrics = [
    "total", "uncached", "input", "cached", "output", "write", "thinking", "responses",
    "cache-rate",
  ]
  static let groups = [
    "all", "provider", "account", "model", "session", "minute", "5m", "15m", "hour", "day",
  ]
  static let flags = [
    "--since", "--until", "--provider", "--account", "--model", "--session", "--metric", "--by",
    "--limit",
  ]
  static let commands = [
    "-q", "query", "tokens", "models", "agents", "history", "disk", "impact", "diagnose", "resets",
    "brief", "report", "machines", "alerts", "sources",
    "--json", "statusline",
  ]
  static let guide = """
    AgentMeter • local usage, no model calls
      agentmeter brief [--json]        busiest tools, system and local runtime impact
      agentmeter report --help         headless Mac/Linux aggregate reporter
      agentmeter machines --help       inspect reports from a shared folder
      agentmeter -q                    one line of quotas, activity and pace
      agentmeter sources               source keys, configured accounts and coverage
      agentmeter query --help          filters, grouping and examples
      agentmeter tokens | models       today's exact counts
      agentmeter agents                busy or recently active sessions
      agentmeter history 5m            1m, 5m, 15m, 1h or 1d buckets
      agentmeter impact [--json]       process and machine load
      agentmeter diagnose              resource warnings and session changes
      agentmeter disk                  host, client and child process writes
      agentmeter resets | alerts       fresh windows or attention needed
      agentmeter --json                complete usage snapshot
      agentmeter help --json           command schema for agents
    Remaining % is 5h/7d. ? means unavailable. CX Codex, CC Claude Code,
    AGG Antigravity Gemini, AGC Antigravity Claude/GPT, GR Grok.
    Exit 0 success, 1 bad request, 2 stale/missing data. No automatic routing.
    """
  static let queryGuide = """
    agentmeter query [filters] [--by GROUP] [--metric METRIC] [--limit N] [--json]
    --since 30m|2h|today|yesterday|7d|month|all|YYYY-MM-DD|ISO8601   default today
    --until YYYY-MM-DD|ISO8601|1h   exclusive; default now
    --provider codex|claude|antigravity|grok|local|other or source key
    --account "label" or key    --model substring    --session short-id
    --by \(groups.joined(separator:"|"))
    --metric \(metrics.joined(separator:"|"))
    --compare  compare with the preceding equal period when available
    Default total includes cache reads. Input excludes reads. Thinking and writes
    are included subsets. For write and thinking, known/requests shows how many
    records reported the metric. Partial totals omit unreported values.
    Cache rate is cached / (input + cached), in percent.
    Available indexed history. Dates are local. Intraday labels include the UTC offset.
    Examples
      agentmeter query --since 1h --by session --metric uncached --limit 3
      agentmeter query --provider codex --by model --metric output --json
      agentmeter query --since 30m --by account --compare
    """
  static func help(_ args: [String]) {
    if args.contains("--json") {
      json([
        "commands": commands,
        "brief":"snapshot only, top CPU, memory and write rate, --json",
        "report":"--name HOST [--folder DIR [--every 15..60]]",
        "machines":"[--folder DIR] [--name HOST] [--json]",
        "impact": [
          "filters": ["--provider", "--limit", "--sort", "--by provider", "--since", "--until",
                      "--scope", "--pid"],
          "liveScopes": ["direct", "children", "all", "local"],
          "sort": ["cpu", "ram", "read", "write"],
          "scope": "global load, filtered process rows",
          "unit": "bytes per sample, cpuPercent of machine, cpuCores in logical cores, legacy cpu in percent per core",
        ],
        "query": [
          "filters": flags, "switches": ["--compare", "--json"], "metrics": metrics,
          "groups": groups, "default": "today,total,all",
          "time": "30m, 1h, today, yesterday, 7d, month, all or ISO8601",
        ], "exit": ["0": "ok", "1": "invalid", "2": "missing/stale"],
      ])
    } else {
      print(args.contains("query") ? queryGuide : guide)
    }
  }
  static func json(_ value: Any) {
    if let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) {
      print(String(decoding: data, as: UTF8.self))
    }
  }
  static func fail(_ text: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(code)
  }
  static func moment(_ s: String, _ now: Int) -> Int? {
    let cal = Calendar.current
    let day = cal.startOfDay(for: Date(timeIntervalSince1970: Double(now)))
    if s == "all" { return 0 }
    if s == "month" {
      return cal.dateInterval(of: .month, for: day).map { Int($0.start.timeIntervalSince1970) }
    }
    if s == "today" || s == "yesterday" || s == "7d" {
      return Int(
        cal.date(byAdding: .day, value: s == "today" ? 0 : s == "7d" ? -6 : -1, to: day)!
          .timeIntervalSince1970)
    }
    if let last = s.last, let unit = ["h": 3600, "m": 60, "d": 86400][String(last)],
      let n = Int(s.dropLast()), (1...10080).contains(n)
    {
      return now + 1 - n * unit
    }
    let iso = ISO8601DateFormatter()
    if let date = iso.date(from: s) { return Int(date.timeIntervalSince1970) }
    iso.formatOptions.insert(.withFractionalSeconds)
    if let date = iso.date(from: s) { return Int(date.timeIntervalSince1970) }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    f.isLenient = false
    if let d = f.date(from: s), f.string(from: d) == s { return Int(d.timeIntervalSince1970) }
    return nil
  }
  static func family(_ i: Int) -> String {
    switch sources[i].kind {
    case 0: return "Codex"
    case 1: return "Claude Code"
    case 2, 3: return "Antigravity"
    case 4: return "Grok"
    case 6: return "Local AI"
    default: return providers[i]
    }
  }
  struct Values {
    var counts = Counts(), requests = 0
    var writesKnown = 0, thinkingKnown = 0
    mutating func add(_ c: Counts) {
      counts += c
      requests += 1
      if c.write != nil { writesKnown += 1 }
      if c.reasoning != nil { thinkingKnown += 1 }
    }
    func known(_ metric: String) -> Int {
      switch metric {
      case "write": return writesKnown
      case "thinking": return thinkingKnown
      default: return requests
      }
    }
    func value(_ metric: String) -> Int? {
      switch metric {
      case "input": return counts.fresh
      case "cached": return counts.cached
      case "uncached": return counts.uncached
      case "output": return counts.output
      case "write": return counts.write
      case "thinking": return counts.reasoning
      case "responses": return requests
      case "cache-rate":
        let n = counts.fresh + counts.cached
        return n > 0 ? Int((100 * Double(counts.cached) / Double(n)).rounded()) : nil
      default: return counts.total
      }
    }
  }
  static func run(_ args: [String], _ meter: Meter) {
    var opts = [String: String]()
    var seen = Set<String>()
    var it = args.makeIterator()
    while let arg = it.next() {
      guard seen.insert(arg).inserted else { fail("Duplicate option \(arg). Try agentmeter query --help") }
      if ["--json", "--compare"].contains(arg) { continue }
      guard flags.contains(arg), let val = it.next(), !val.hasPrefix("--"),
            !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        fail("Invalid option \(arg). Try agentmeter query --help")
      }
      opts[arg] = val
    }
    let now = meter.updated
    let since = opts["--since"] ?? "today"
    let group = opts["--by"] ?? "all"
    let metric = opts["--metric"] ?? "total"
    guard metrics.contains(metric), groups.contains(group), let start = moment(since, now),
      start >= 0,
      let end = opts["--until"].map({ moment($0, now) })
        ?? (since == "yesterday" ? moment("today", now) : now + 1), end > start, end <= now + 1,
      let limit = Int(opts["--limit"] ?? "20"), (1...1000).contains(limit)
    else { fail("Invalid time, group, metric or limit. Try agentmeter query --help") }
    let compare = args.contains("--compare")
    let prior = start - (end - start)
    if compare && prior < 0 { fail("Select a bounded period to compare.") }
    var allowed = Set(sources.indices.filter { sources[$0].enabled })
    for flag in ["--provider", "--account"] {
      if let f = opts[flag]?.lowercased() {
        allowed = allowed.filter { i in
          let alias = ["codex", "claude", "antigravity", "antigravity", "grok", "other", "local"][
            sources[i].kind]
          return (flag == "--provider" && (alias == f || family(i).lowercased() == f)) || keys[i].lowercased() == f
            || providers[i].lowercased() == f
        }
        if allowed.isEmpty { fail("No matching source. Run agentmeter sources.") }
      }
    }
    guard let db = try? Archive() else {
      fail("Usage index unavailable. Open AgentMeter.", 2)
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    // The two local 01:00 hours at the end of DST are different buckets.
    formatter.dateFormat = group == "day" ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm Z"
    var bucketStarts = [String: Int]()
    var current = [String: Values]()
    var past = [String: Values]()
    do {
      try db.visit(compare ? prior : start, end) { _, f in
        guard allowed.contains(f.source) else { return }
        if let filter = opts["--model"], !f.model.localizedCaseInsensitiveContains(filter) {
          return
        }
        if let filter = opts["--session"], f.session.caseInsensitiveCompare(filter) != .orderedSame
        {
          return
        }
        let key: String
        switch group {
        case "all": key = "all"
        case "provider": key = family(f.source)
        case "account": key = providers[f.source]
        case "session": key = f.session
        case "model": key = f.model
        default:
          let span = ["minute": 60, "5m": 300, "15m": 900, "hour": 3600][group] ?? 60
          let time = f.time + (f.time < start ? end - start : 0)
          let offset = formatter.timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(time)))
          let bucket = time - (time + offset) % span
          key = formatter.string(from: Date(timeIntervalSince1970: Double(bucket)))
          bucketStarts[key] = bucket
        }
        if f.time < start {
          past[key, default: Values()].add(f.counts)
        } else {
          current[key, default: Values()].add(f.counts)
        }
      }
    } catch { fail("Unable to read local history.", 2) }
    let timed = groups.suffix(5).contains(group)
    let labels = Set(current.keys).union(past.keys).sorted { a, b in
      if timed { return bucketStarts[a, default: 0] > bucketStarts[b, default: 0] }
      let first = current[a]?.value(metric) ?? 0
      let second = current[b]?.value(metric) ?? 0
      return first == second ? a < b : first > second
    }
    let names = group == "session" ? db.names() : [:]
    let showCoverage = metric == "write" || metric == "thinking"
    var rows = [[String: Any]]()
    for name in labels.prefix(limit) {
      let latest = current[name] ?? Values()
      let earlier = past[name] ?? Values()
      let value = latest.value(metric)
      let old = earlier.value(metric)
      var row: [String: Any] = ["key": name, "value": value as Any? ?? NSNull()]
      if let title = names[name] { row["name"] = title }
      if showCoverage {
        row["known"] = latest.known(metric)
        row["requests"] = latest.requests
        if compare {
          row["previousKnown"] = earlier.known(metric)
          row["previousRequests"] = earlier.requests
        }
      }
      if compare {
        row["previous"] = old as Any? ?? NSNull()
        if let a = value, let b = old, latest.known(metric) == latest.requests,
           earlier.known(metric) == earlier.requests { row["delta"] = a - b }
      }
      rows.append(row)
    }
    if args.contains("--json") {
      json([
        "from": start, "until": end, "metric": metric, "by": group, "matches": labels.count,
        "rows": rows, "warnings": meter.problems,
      ])
    } else {
      if !meter.problems.isEmpty { print("PARTIAL", meter.problems.joined(separator: ", ")) }
      if rows.isEmpty {
        print("No matching recorded activity")
        return
      }
      var columns = ["key", "value"]
      if showCoverage { columns += ["known", "requests"] }
      if compare {
        columns.append("previous")
        if showCoverage { columns += ["previousKnown", "previousRequests"] }
        columns.append("delta")
      }
      if !names.isEmpty { columns.append("name") }
      print(([group, metric] + columns.dropFirst(2)).joined(separator: "\t"))
      for row in rows {
        print(
          columns.map { key in row[key].map { $0 is NSNull ? "?" : String(describing: $0) } ?? (key == "name" ? "" : "?") }
            .joined(separator: "\t"))
      }
    }
  }
}
