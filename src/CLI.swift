import Foundation

@main struct Command {
  static func main() throws {
    let arg = CommandLine.arguments.dropFirst().first ?? ""
    let args = Array(CommandLine.arguments.dropFirst())
    if arg == "help" || args.contains("--help") || args.contains("-h") {
      Report.help(args)
      return
    }
    if arg == "sources" {
      for i in sources.indices {
        print(
          keys[i], providers[i],
          sources[i].enabled ? (available.contains(i) ? "detected" : "missing") : "off")
      }
      return
    }
    if arg == "statusline" {
      let data = FileHandle.standardInput.readDataToEndOfFile()
      guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        let rates = root["rate_limits"] as? [String: Any]
      else { return }
      var out = [Sample]()
      for (name, m) in [("five_hour", 300), ("seven_day", 10080)] {
        if let d = rates[name] as? [String: Any], let used = d["used_percentage"] as? Double,
          let reset = d["resets_at"] as? Int
        {
          out.append(Sample(provider: 1, minutes: m, used: used, reset: reset, time: epoch()))
        }
      }
      if !out.isEmpty {
        try ensureSupport()
        try JSONEncoder().encode(out).write(
          to: support.appendingPathComponent("claude-limits.json"), options: .atomic)
        print(
          out.map { "CC \($0.minutes==300 ? "5h":"7d") \($0.remaining)% left" }.joined(
            separator: "  "))
      }
      return
    }
    guard let data = try? Data(contentsOf: cache),
      let s = try? JSONDecoder().decode(Meter.self, from: data)
    else {
      fputs("AgentMeter has no snapshot yet. Open AgentMeter.app.\n", stderr)
      exit(2)
    }
    guard
      s.today.count == sources.count && s.recent.allSatisfy({ keys.indices.contains($0.provider) })
        && s.limits.allSatisfy({ keys.indices.contains($0.provider) })
    else {
      fputs("Refreshing sources. Reopen AgentMeter if needed.\n", stderr)
      exit(2)
    }
    let now = epoch()
    let age = now - s.updated
    let stale = age > 90 || age < -10
    let flags = (stale ? "STALE \(duration(age)) " : "") + (s.problems.isEmpty ? "" : "PARTIAL ")
    func percent(_ i: Int, _ m: Int) -> String {
      guard let l = s.limit(i, m), l.valid(now) else { return "?" }
      return "\(l.remaining)"
    }
    let quota = s.visible.map { "\(keys[$0]):\(percent($0,300))/\(percent($0,10080))" }.joined(
      separator: " ")
    func details(_ c: Counts) -> String {
      "input:\(c.fresh) cached:\(c.cached) out:\(c.output) total:\(c.total) excl-cache:\(c.uncached) of-input-write:\(c.write.map(String.init) ?? "?") of-out-thinking:\(c.reasoning.map(String.init) ?? "?")"
    }
    switch arg {
    case "query":
      if stale { Report.fail("Stale snapshot. Open AgentMeter.", 2) }
      Report.run(Array(args.dropFirst()), s)
    case "disk":
      let readings =
        (try? JSONDecoder().decode([DiskSample].self, from: Data(contentsOf: DiskSample.file)))
        ?? []
      let rows = readings.filter { now - $0.t <= 86400 }
      print(
        flags
          + "whole_mac observed_minutes=\(rows.count) written_bytes=\(rows.reduce(0){$0+$1.bytes}) busy_or_recent_bytes=\(rows.filter{$0.active}.reduce(0){$0+$1.bytes})"
      )
    case "--json":
      var obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
      obj["providers"] = providers
      obj["keys"] = keys
      obj["visible"] = s.visible
      obj["stale"] = stale
      obj["ageSeconds"] = age
      obj["totalToday"] = s.totalToday
      obj["validLimits"] = s.limits.filter { $0.valid(now) }.map {
        [
          "provider": $0.provider, "minutes": $0.minutes, "remaining": $0.remaining,
          "reset": $0.reset,
        ]
      }
      print(
        String(
          decoding: try JSONSerialization.data(withJSONObject: obj, options: .sortedKeys),
          as: UTF8.self))
    case "-q":
      print(
        "\(flags)left% 5h/7d \(quota) recent:\(s.recent.count) today:\(compact(s.totalToday)) pace:\(compact(s.perMinute))/min"
      )
    case "tokens":
      for i in s.visible { print(keys[i], details(s.today[i])) }
      print("ALL", details(sum(s.today)))
      print("\(flags)today \(s.totalToday)  7d \(sum(s.week).total)  next hour ~\(s.projectedHour)")
    case "agents":
      print("\(flags)\(s.recent.count) busy or active within 2m • tokens today")
      for a in s.recent {
        print(
          "\(keys[a.provider]) \(a.model) \(a.id) \(a.counts.total) \(a.running ? "busy":"recent") \(duration(now-a.last)) ago"
        )
      }
    case "models":
      for (k, v) in s.models.sorted(by: { $0.value.total > $1.value.total }) {
        print(k, details(v))
      }
    case "history":
      let interval = CommandLine.arguments.dropFirst(2).first ?? "1d"
      guard Timeline.labels.contains(interval), let bytes = try? Data(contentsOf: Timeline.file),
        let series = try? JSONDecoder().decode(Timeline.self, from: bytes)
      else {
        fputs("Expected history 1m, 5m, 15m, 1h or 1d and a current snapshot.\n", stderr)
        exit(1)
      }
      let df = DateFormatter()
      df.dateFormat = interval == "1d" ? "yyyy-MM-dd" : "MM-dd HH:mm"
      print(flags + "local-start " + s.visible.map { keys[$0] }.joined(separator: " ") + " total")
      for row in series.rows(interval) where row.counts.count == sources.count {
        print(
          df.string(from: Date(timeIntervalSince1970: Double(row.id))),
          s.visible.map { String(row.counts[$0]) }.joined(separator: " "), row.total)
      }
    case "resets":
      for l in s.limits where l.valid(now) {
        print(
          keys[l.provider], l.minutes == 300 ? "5h" : "7d", l.remaining, "% left • resets in",
          duration(l.reset - now))
      }
    case "alerts":
      let alerts = s.alarms(now) + s.problems
      print(
        flags
          + (alerts.isEmpty ? "No warnings in available windows" : alerts.joined(separator: "\n")))
    case "":
      print(
        "\(flags)Remaining % (5h/7d) • \(duration(age)) ago\n\(quota)\nToday \(compact(s.totalToday)) • \(compact(s.perMinute))/min (15m) • next hour ~\(compact(s.projectedHour)) • \(s.recent.count) busy/recent"
      )
      for a in s.alarms(now) + s.problems { print(a) }
    default:
      fputs("Try agentmeter --help\n", stderr)
      exit(1)
    }
    if stale { exit(2) }
  }
}
