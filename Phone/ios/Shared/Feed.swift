import Foundation

/// The one document the app reads. Every part may be missing: see SPEC.md.
struct Feed: Codable, Equatable {
  struct Agent: Codable, Equatable { var title: String?, busy: Bool? }
  struct Mac: Codable, Equatable { var seen: Double?, tokensToday: Double?, activeAgents: Double?, agents: [Agent]? }
  struct Window: Codable, Equatable { var label: String?, left: Double?, reset: Double? }
  struct Limit: Codable, Equatable { var name: String?, plan: String?, tokensToday: Double?, windows: [Window]? }
  struct Model: Codable, Equatable {
    var name: String?, detail: String?, speed: Double?, busy: Bool?, tempC: Double?, hot: Bool?, seen: Double?
  }
  struct Machine: Codable, Equatable { var name: String?, cpu: Double?, mem: Double?, seen: Double?, tokensToday: Double?, activeAgents: Double?, writeBps: Double?, partial: Bool? }
  struct Row: Codable, Equatable { var name: String?, usd: [Double?]? }
  struct Savings: Codable, Equatable { var seen: Double?, periods: [String]?, rows: [Row]?, tokens: [Double?]? }

  struct Fleet: Codable, Equatable { var fresh: Int?, stale: Int?, partial: Int? }
  var fleet: Fleet?
  var v: Int, now: Double
  var mac: Mac?, limits: [Limit]?, models: [Model]?, machines: [Machine]?, savings: Savings?

  static let old: Double = 150
  static func parse(_ data: Data) -> Feed? {
    guard data.count <= 1_000_000, let f = try? JSONDecoder().decode(Feed.self, from: data), f.now.isFinite else { return nil }
    return f
  }
  var busy: [Model] { (models ?? []).filter { $0.busy == true } }
  var fastest: Double? { busy.compactMap(\.speed).max() }
  /// The window with the least left that has not already started again.
  func lowest(_ at: Double) -> (name: String, window: Window)? {
    var best: (name: String, window: Window)?
    for l in limits ?? [] {
      for w in l.windows ?? [] {
        guard let left = w.left, (w.reset ?? .infinity) > at else { continue }
        if left < best?.window.left ?? .infinity { best = (l.name ?? "", w) }
      }
    }
    return best
  }
  func macIsOld(_ at: Double) -> Bool { mac?.seen.map { at - $0 > Self.old } ?? true }
}

enum Format {
  static func tokens(_ n: Double?) -> String {
    guard let n, n.isFinite, n >= 0 else { return "—" }
    for (size, unit) in [(1e9, "B"), (1e6, "M"), (1e3, "K")] where n >= size {
      let v = n / size
      return String(format: v >= 100 ? "%.0f" : "%.1f", v) + unit
    }
    return String(format: "%.0f", n)
  }
  static func bytes(_ n: Double?) -> String {
    guard let n, n.isFinite, n >= 0 else { return "—" }
    return n >= 1e9 ? String(format: "%.1f GB", n / 1e9) : String(format: "%.0f MB", n / 1e6)
  }
  static func money(_ n: Double?) -> String {
    guard let n, n.isFinite else { return "—" }
    if n < 1000 { return String(format: "$%.2f", n) }
    let f = NumberFormatter()
    f.locale = Locale(identifier: "en_US"); f.numberStyle = .decimal; f.maximumFractionDigits = 0
    return "$" + (f.string(from: n as NSNumber) ?? "—")
  }
  static func percent(_ n: Double?) -> String {
    guard let n, n.isFinite else { return "—" }
    return String(format: "%.0f%%", n)
  }
  static func speed(_ n: Double?) -> String {
    guard let n, n.isFinite else { return "—" }
    return String(format: "%.0f", n)
  }
  /// A length of time in its two largest units.
  static func span(_ seconds: Double) -> String {
    guard seconds.isFinite else { return "—" }
    let s = Int(max(0, min(seconds, 1e9)))
    if s < 60 { return "\(s)s" }
    if s < 3600 { return "\(s / 60)m" }
    if s < 86400 { return "\(s / 3600)h \(s % 3600 / 60)m" }
    return "\(s / 86400)d \(s % 86400 / 3600)h"
  }
  static func ago(_ t: Double?, _ now: Double) -> String { t.map { span(now - $0) + " ago" } ?? "never" }

  /// What was typed, as the feed's address. HTTPS only, no user names, no other schemes.
  static func address(_ typed: String) -> URL? {
    var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty, s.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
    if !s.contains("://") { s = "https://" + s }
    guard var c = URLComponents(string: s), c.scheme?.lowercased() == "https", let host = c.host, !host.isEmpty,
      c.user == nil, c.password == nil else { return nil }
    c.scheme = "https"; c.query = nil; c.fragment = nil
    let path = c.path.hasSuffix("/") ? String(c.path.dropLast()) : c.path
    c.path = path.hasSuffix("/feed.json") ? path : path + "/feed.json"
    return c.url
  }
}
