import Foundation
import CoreFoundation

let home = FileManager.default.homeDirectoryForCurrentUser
#if os(macOS)
  let support = home.appendingPathComponent("Library/Application Support/AgentMeter")
#else
  let support = home.appendingPathComponent(".local/share/AgentMeter")
#endif
let cache = support.appendingPathComponent("snapshot.json")
let fm = FileManager.default
func epoch() -> Int { Int(Date().timeIntervalSince1970) }
func compact(_ n: Int) -> String {
  for (scale, unit) in [(1_000_000_000, "B"), (1_000_000, "M"), (1_000, "K")] where n >= scale {
    return String(format: n >= 100 * scale ? "%.0f" : "%.2f", Double(n) / Double(scale)) + unit
  }
  return String(n)
}
func duration(_ sec: Int) -> String {
  if sec >= 86400 { return "\(sec/86400)d \(sec%86400/3600)h" }
  if sec >= 3600 { return "\(sec/3600)h \(sec%3600/60)m" }
  if sec >= 60 { return "\(sec/60)m" }
  return "\(max(sec,0))s"
}
struct Counts: Codable, Equatable {
  var fresh = 0, cached = 0, output = 0, write: Int? = nil, reasoning: Int? = nil
  var uncached: Int { fresh + output }
  var total: Int { fresh + cached + output }
  static func += (a: inout Counts, b: Counts) {
    a.fresh += b.fresh
    a.cached += b.cached
    a.output += b.output
    if let w = b.write { a.write = (a.write ?? 0) + w }
    if let r = b.reasoning { a.reasoning = (a.reasoning ?? 0) + r }
  }
}
func sum(_ a: [Counts]) -> Counts { a.reduce(into: Counts()) { $0 += $1 } }
func blank() -> [Counts] { Array(repeating: Counts(), count: providers.count) }
struct Sample: Codable {
  var provider: Int, minutes: Int, used: Double, reset: Int, time: Int
  var remaining: Int { Int(leftPct.rounded()) }
  var leftPct: Double { (max(0,100-used)*10000).rounded()/10000 }
  var window: String { minutes == 300 ? "5h" : "7d" }
  var origin: String {
    switch sources[provider].kind {
    case 0: return "Codex session"
    case 1: return "Claude status line"
    default: return "agy usage"
    }
  }
  var summary:String {
    let u = used.formatted(.number.precision(.fractionLength(0...2)))
    let r = leftPct.formatted(.number.precision(.fractionLength(0...2)))
    return "\(u)% used · \(r)% left"
  }
  func state(_ now:Int) -> String {
    if reset <= now { return "reset passed" }
    if time > now + 5 { return "clock mismatch" }
    if !valid(now) { return "stale" }
    return "fresh"
  }
  func valid(_ now: Int) -> Bool {
    guard sources.indices.contains(provider), sources[provider].enabled,
      (0...100).contains(used), [300,10080].contains(minutes) else { return false }
    return reset > now && time <= now + 5 && now - time < ([2,3].contains(sources[provider].kind) ? 600 : 1800)
  }
}
struct ChildActivity: Codable {
  var id: String, time: Int, model: String
}
struct Agent: Codable, Identifiable {
  var children: [ChildActivity]? = nil
  var signal: String? = nil
  var id: String, provider: Int, model: String, last: Int, counts = Counts(), running: Bool = false
}
struct Meter: Codable {
  var updated: Int, today: [Counts], week: [Counts], recent: [Agent], perMinute: Int,
    projectedHour: Int
  var limits: [Sample], exhaust: [String: Int], days: [String: Int], models: [String: Counts],
    problems: [String]
  var busyCount: Int { recent.filter { $0.running }.count }
  var childCount: Int { recent.reduce(0) { $0 + ($1.children?.count ?? 0) } }
  var totalToday: Int { sum(today).total }
  func tightest(_ p:Int) -> Sample? {
    limits.filter { $0.provider == p && $0.valid(updated) }.max { $0.used < $1.used }
  }
  func limit(_ p: Int, _ m: Int) -> Sample? { limits.first { $0.provider == p && $0.minutes == m } }
  func risk(_ p: Int, _ m: Int) -> Int? { exhaust["\(p)-\(m)"] }
  func alarms(_ now: Int) -> [String] {
    limits.compactMap { l in
      guard l.valid(now) else { return nil }
      let window = l.minutes == 300 ? "5h" : "7d"
      let prefix = "\(keys[l.provider]) \(window) \(l.remaining)% left"
      if let t = risk(l.provider, l.minutes), t < l.reset {
        return prefix + " • may run out in " + duration(t - now)
      }
      return l.remaining <= 15 ? prefix + " • reset in " + duration(l.reset - now) : nil
    }
  }
}
func ensureSupport() throws {
  try fm.createDirectory(
    at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
}

struct TimeRow: Identifiable {
  var id: Int
  var counts: [Int]
  var total: Int { counts.reduce(0, +) }
}
struct Timeline: Codable {
  static let file = support.appendingPathComponent("time.json")
  static let labels = ["1m", "5m", "15m", "1h", "1d"]
  var minuteStart: Int
  var minutes: [[Int]]
  var hours: [[Int]]
  var days: [[Int]]
  func rows(_ label: String) -> [TimeRow] {
    if label == "1d" || label == "1h" {
      return (label == "1h" ? hours : days).reversed().map {
        TimeRow(id: $0[0], counts: Array($0.dropFirst()))
      }
    }
    let step = (label == "1m" ? 1 : label == "5m" ? 5 : 15) * 60
    var grouped = [Int: [Int]]()
    for (index, row) in minutes.enumerated() {
      let t = (minuteStart + index * 60) / step * step
      for i in row.indices {
        grouped[t, default: Array(repeating: 0, count: row.count)][i] += row[i]
      }
    }
    return grouped.keys.sorted(by: >).prefix(60).map { TimeRow(id: $0, counts: grouped[$0]!) }
  }
}

struct Source: Codable, Equatable {
  var label: String, key: String, kind: Int, path: String, enabled: Bool
  var url: URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true) }
  /// Antigravity's desktop app keeps the same records as its CLI in a sibling folder.
  var folders: [URL] {
    guard (kind == 2 || kind == 3), path == "~/.gemini/antigravity-cli/conversations" else { return [url] }
    return [url, home.appendingPathComponent(".gemini/antigravity/conversations", isDirectory: true)]
  }
  static let file = support.appendingPathComponent("sources.json")
  static let defaults: [Source] = [
    Source(label: "Codex", key: "CX", kind: 0, path: "~/.codex/sessions", enabled: true),
    Source(label: "Claude Code", key: "CC", kind: 1, path: "~/.claude/projects", enabled: true),
    Source(
      label: "AG Gemini", key: "AGG", kind: 2, path: "~/.gemini/antigravity-cli/conversations",
      enabled: true),
    Source(
      label: "AG Claude/GPT", key: "AGC", kind: 3, path: "~/.gemini/antigravity-cli/conversations",
      enabled: true),
    Source(label: "Grok", key: "GR", kind: 4, path: "~/.grok/sessions", enabled: true),
  ]
  static func load() -> [Source] {
    guard let data = try? Data(contentsOf: file),
      let list = try? JSONDecoder().decode([Source].self, from: data), list.count >= 5,
      list.count <= 32, Array(list.prefix(5).map { $0.kind }) == [0, 1, 2, 3, 4],
      list.allSatisfy({ (0...6).contains($0.kind) })
    else { return defaults }
    return list
  }
}
#if TESTING
  let sources =
    Source.defaults + [
      Source(label: "Development", key: "P6", kind: 0, path: "/fake/dev", enabled: true),
      Source(label: "Other", key: "P7", kind: 5, path: "/fake/custom", enabled: true),
      Source(label: "Local test", key: "P8", kind: 6, path: "/fake/runtime", enabled: true),
    ]
#else
  let sources = Source.load()
#endif
let providers = sources.map { $0.label }
let keys = sources.map { $0.key }
let available = sources.indices.filter {
  sources[$0].enabled && sources[$0].folders.contains { fm.isReadableFile(atPath: $0.path) }
}
extension Meter {
  var visible: [Int] {
    today.indices.filter { i in
      i < sources.count && sources[i].enabled
        && (week[i].total > 0 || limits.contains(where: { $0.provider == i && $0.valid(updated) })
          || (i >= 5 && available.contains(i)))
    }
  }
}

// Only counters cross the status-line boundary. Never retain the incoming payload.
enum ClaudeFeed {
  static let file = support.appendingPathComponent("claude-limits.json")
  static let heartbeat = support.appendingPathComponent("claude-status-time")
  static func parse(_ data: Data, now: Int) -> [Sample]? {
    guard let root = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else { return nil }
    let rates = root["rate_limits"] as? [String:Any] ?? [:]
    var out = [Sample]()
    for (name, minutes) in [("five_hour",300),("seven_day",10080)] {
      guard let window = rates[name] as? [String:Any],
        let n = window["used_percentage"] as? NSNumber,
        CFGetTypeID(n) != CFBooleanGetTypeID(), (0...100).contains(n.doubleValue),
        let reset = window["resets_at"] as? Int, reset > now else { continue }
      out.append(Sample(provider:1,minutes:minutes,used:n.doubleValue,reset:reset,time:now))
    }
    return out
  }
  static func lastEmpty() -> Int? {
    (try? String(contentsOf:heartbeat, encoding:.utf8)).flatMap(Int.init)
  }
  static func status(_ m: Meter, now: Int) -> String {
    guard sources[1].enabled else { return "Claude Code is disabled in Sources." }
    let windows = m.limits.filter { $0.provider == 1 && $0.valid(now) }
    if windows.count >= 2 { return "Both Claude Code quota windows are fresh." }
    if let w = windows.first {
      return "Claude Code reports the \(w.minutes == 300 ? "5-hour" : "7-day") window only. The other window has no fresh data."
    }
    if let t = lastEmpty(), t <= now && now - t < 1800 {
      return "Claude Code ran the status line \(duration(now-t)) ago without a current 5-hour or 7-day quota. Token tracking is independent."
    }
    if m.limits.contains(where: { $0.provider == 1 }) {
      return "The last Claude Code quota expired. Waiting for a fresh status update."
    }
    let settings = home.appendingPathComponent(".claude/settings.json")
    guard let bytes = try? Data(contentsOf:settings),
          let obj = try? JSONSerialization.jsonObject(with:bytes) as? [String:Any],
          let line = obj["statusLine"] as? [String:Any], let cmd = line["command"] as? String,
          cmd.contains("agentmeter"), cmd.contains("statusline") else {
      return "No AgentMeter status line detected in personal Claude Code settings. Check Settings → Connect Claude quotas."
    }
    guard fm.isExecutableFile(atPath:home.appendingPathComponent(".local/bin/agentmeter").path) else {
      return "The AgentMeter CLI link is missing. Check Diagnostics."
    }
    return "No Claude quota received. Desktop can log tokens without running a terminal status line. Check Claude usage or let an eligible interactive Claude Code terminal session respond normally."
  }
}
