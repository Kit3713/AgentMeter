import Foundation

struct Fact: Codable {
  var time: Int, source: Int, model: String, session: String, counts: Counts
  static let file = support.appendingPathComponent("usage.ndjson")
}
struct DiskSample: Codable {
  var t: Int, bytes: Int, active: Bool
  static let file = support.appendingPathComponent("disk.json")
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
    "-q", "query", "tokens", "models", "agents", "history", "disk", "resets", "alerts", "sources",
    "--json", "statusline",
  ]
  static let guide = """
    AgentMeter • local usage, no model calls
      agentmeter -q                    one line of quotas, activity and pace
      agentmeter sources               source keys, configured accounts and coverage
      agentmeter query --help          filters, grouping and examples
      agentmeter tokens | models       today's exact counts
      agentmeter agents                busy or recently active sessions
      agentmeter history 5m            1m, 5m, 15m, 1h or 1d buckets
      agentmeter disk                  measured host writes during observed periods
      agentmeter resets | alerts       fresh windows or attention needed
      agentmeter --json                complete usage snapshot
      agentmeter help --json           command schema for agents
    Remaining % is 5h/7d. ? means unavailable. CX Codex, CC Claude Code,
    AGG Antigravity Gemini, AGC Antigravity Claude/GPT, GR Grok.
    Exit 0 success, 1 bad request, 2 stale/missing data. No automatic routing.
    """
  static let queryGuide = """
    agentmeter query [filters] [--by GROUP] [--metric METRIC] [--limit N] [--json]
    --since 30m|2h|today|yesterday|7d|YYYY-MM-DD|ISO8601   default today
    --until YYYY-MM-DD|ISO8601|1h   exclusive; default now
    --provider codex|claude|antigravity|grok|other or source key
    --account "label" or key    --model substring    --session short-id
    --by \(groups.joined(separator:"|"))
    --metric \(metrics.joined(separator:"|"))
    --compare  compare with the preceding equal period when available
    Default total includes cache reads. Input excludes reads. Thinking and writes
    are included subsets. Cache rate is cached / (input + cached), in percent.
    Up to 7 local calendar days. Times use local time unless suffixed by Z.
    Examples
      agentmeter query --since 1h --by session --metric uncached --limit 3
      agentmeter query --provider codex --by model --metric output --json
      agentmeter query --since 30m --by account --compare
    """
  static func help(_ args: [String]) {
    if args.contains("--json") {
      json([
        "commands": commands,
        "query": [
          "filters": flags, "switches": ["--compare", "--json"], "metrics": metrics,
          "groups": groups, "default": "today,total,all",
          "time": "30m, 1h, today, yesterday, 7d or ISO8601",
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
    if let date = ISO8601DateFormatter().date(from: s) { return Int(date.timeIntervalSince1970) }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    f.isLenient = false
    if let d = f.date(from: s), f.string(from: d) == s { return Int(d.timeIntervalSince1970) }
    return nil
  }
  struct Values {
    var counts = Counts(), requests = 0
    mutating func add(_ c: Counts) {
      counts += c
      requests += 1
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
    var it = args.makeIterator()
    while let arg = it.next() {
      if ["--json", "--compare"].contains(arg) { continue }
      guard flags.contains(arg), let val = it.next(), !val.hasPrefix("--"), !val.isEmpty else {
        fail("Invalid option \(arg). Try agentmeter query --help")
      }
      opts[arg] = val
    }
    let now = meter.updated
    let since = opts["--since"] ?? "today"
    let group = opts["--by"] ?? "all"
    let metric = opts["--metric"] ?? "total"
    guard metrics.contains(metric), groups.contains(group), let start = moment(since, now),
      let lower = moment("7d", now), start >= lower,
      let end = opts["--until"].map({ moment($0, now) })
        ?? (since == "yesterday" ? moment("today", now) : now + 1), end > start, end <= now + 1,
      let limit = Int(opts["--limit"] ?? "20"), (1...1000).contains(limit)
    else { fail("Invalid time, group, metric or limit. Try agentmeter query --help") }
    let compare = args.contains("--compare")
    let prior = start - (end - start)
    if compare && prior < lower { fail("Comparison exceeds the seven-day history.") }
    var allowed = Set(sources.indices.filter { sources[$0].enabled })
    for flag in ["--provider", "--account"] {
      if let f = opts[flag]?.lowercased() {
        allowed = allowed.filter { i in
          let alias = ["codex", "claude", "antigravity", "antigravity", "grok", "other"][
            sources[i].kind]
          return (flag == "--provider" && alias == f) || keys[i].lowercased() == f
            || providers[i].lowercased() == f
        }
        if allowed.isEmpty { fail("No matching source. Run agentmeter sources.") }
      }
    }
    guard let data = try? Data(contentsOf: Fact.file) else {
      fail("Usage index unavailable. Open AgentMeter.", 2)
    }
    let formatter = DateFormatter()
    formatter.dateFormat = group == "day" ? "yyyy-MM-dd" : "MM-dd HH:mm"
    var current = [String: Values]()
    var past = [String: Values]()
    let decode = JSONDecoder()
    for line in data.split(separator: 10) {
      guard let f = try? decode.decode(Fact.self, from: line), allowed.contains(f.source),
        f.time >= (compare ? prior : start), f.time < end
      else { continue }
      if let filter = opts["--model"], !f.model.localizedCaseInsensitiveContains(filter) {
        continue
      }
      if let filter = opts["--session"], f.session.caseInsensitiveCompare(filter) != .orderedSame {
        continue
      }
      let key: String
      switch group {
      case "all": key = "all"
      case "provider":
        key =
          ["Codex", "Claude Code", "Antigravity", "Antigravity", "Grok", providers[f.source]][
            sources[f.source].kind]
      case "account": key = providers[f.source]
      case "session": key = f.session
      case "model": key = f.model
      default:
        let span = ["minute": 60, "5m": 300, "15m": 900, "hour": 3600][group] ?? 60
        let time = f.time + (f.time < start ? end - start : 0)
        key = formatter.string(from: Date(timeIntervalSince1970: Double(time - time % span)))
      }
      if f.time < start {
        past[key, default: Values()].add(f.counts)
      } else {
        current[key, default: Values()].add(f.counts)
      }
    }
    let timed = groups.suffix(5).contains(group)
    let labels = Set(current.keys).union(past.keys).sorted { a, b in
      if timed { return a > b }
      let first = current[a]?.value(metric) ?? 0
      let second = current[b]?.value(metric) ?? 0
      return first == second ? a < b : first > second
    }
    var rows = [[String: Any]]()
    for name in labels.prefix(limit) {
      let value = (current[name] ?? Values()).value(metric)
      let old = (past[name] ?? Values()).value(metric)
      var row: [String: Any] = ["key": name, "value": value as Any? ?? NSNull()]
      if compare {
        row["previous"] = old as Any? ?? NSNull()
        if let a = value, let b = old { row["delta"] = a - b }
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
      print(group, metric, compare ? "previous delta" : "")
      for row in rows {
        let cols = compare ? ["key", "value", "previous", "delta"] : ["key", "value"]
        print(
          cols.map { key in row[key].map { $0 is NSNull ? "?" : String(describing: $0) } ?? "?" }
            .joined(separator: "\t"))
      }
    }
  }
}
