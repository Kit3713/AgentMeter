import Foundation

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
  var remaining: Int { max(0, 100 - Int(used.rounded())) }
  func valid(_ now: Int) -> Bool {
    reset > now && time <= now + 60 && now - time < ((provider >= 2) ? 600 : 1800)
  }
}
struct Agent: Codable, Identifiable {
  var id: String, provider: Int, model: String, last: Int, counts = Counts(), running: Bool = false
}
struct Meter: Codable {
  var updated: Int, today: [Counts], week: [Counts], recent: [Agent], perMinute: Int,
    projectedHour: Int
  var limits: [Sample], exhaust: [String: Int], days: [String: Int], models: [String: Counts],
    problems: [String]
  var totalToday: Int { sum(today).total }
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
  sources[$0].enabled && fm.isReadableFile(atPath: sources[$0].url.path)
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
