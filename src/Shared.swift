import Foundation
import AgentMeterCore
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

var home: URL { EngineContext.active?.home ?? EngineContext.defaultHome }
var support: URL { EngineContext.active?.support ?? EngineContext.location(EngineContext.defaultHome) }
var cache: URL { support.appendingPathComponent("snapshot.json") }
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
/// Present on aggregates assembled from individual usage records. A legacy
/// aggregate cannot establish how many of its records reported a cache count.
struct CacheCoverage: Codable, Equatable {
  let known: Int
  let records: Int

  func merging(_ other: Self) -> Self? {
    guard known >= 0, known <= records, other.known >= 0, other.known <= other.records,
          records <= Int.max - other.records else { return nil }
    return Self(known:known + other.known, records:records + other.records)
  }
}

/// Shared display rules. Numeric token totals remain available as before.
struct CacheReading {
  let value: Int?
  let known: Int?
  let records: Int?
  var partial: Bool { value != nil && (known == nil || known != records) }
  var label: String { value.map { $0.formatted() + (partial ? "*" : "") } ?? "—" }
  var compactLabel: String { value.map { compact($0) + (partial ? "*" : "") } ?? "—" }
  var coverageLabel: String {
    if let known, let records { return "\(known) of \(records) records reported cache reads" }
    return value == nil ? "No confirmed cache reading" : "Recorded reads only. Coverage is unknown."
  }

  init(_ tokens: Int, known: Int? = nil, records: Int? = nil) {
    self.known = known
    self.records = records
    if let known {
      value = tokens >= 0 && known > 0 && known <= (records ?? Int.max) ? tokens : nil
    } else {
      value = tokens > 0 ? tokens : nil
    }
  }
}

struct Counts: Codable, Equatable {
  var fresh = 0, cached = 0, output = 0, write: Int? = nil, reasoning: Int? = nil
  // Optional telemetry belongs to a single event. Counts totals never add it.
  var telemetry: [String:Int]? = nil
  var lab: LabEvidence? = nil
  var cacheCoverage: CacheCoverage? = nil
  var cacheReading: CacheReading {
    CacheReading(cached, known:cacheCoverage?.known, records:cacheCoverage?.records)
  }
  /// Call only at the individual event boundary, never on an SQL subtotal.
  func withCacheObservation() -> Self {
    var row = self
    row.cacheCoverage = CacheCoverage(known:cacheObserved ? 1 : 0, records:1)
    return row
  }
  var uncached: Int { fresh + output }
  var cachePercent: Double? {
    let value = am_cache_percent(Int64(fresh),Int64(cached))
    return value >= 0 ? value : nil
  }
  var total: Int { fresh + cached + output }
  static func += (a: inout Counts, b: Counts) {
    if a.cacheCoverage != nil || b.cacheCoverage != nil {
      if a.total == 0 { a.cacheCoverage = b.cacheCoverage }
      else if b.total > 0 {
        // A subtotal without evidence is not a single request. Keep the
        // numeric sum and fall back to the conservative legacy display.
        a.cacheCoverage = b.cacheCoverage.flatMap { a.cacheCoverage?.merging($0) }
      }
    }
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
  var feed: String? = nil
  var weeklyOnlyPlan: String? = nil
  var profileKey:String? = nil
  // A refill or correction can replace an observation in the same second.
  // This local marker prevents reuse of the previous interval after restart.
  var beginsPaceInterval:Bool? = nil
  // The low-balance alert starts at exactly 15% remaining. Both remaining
  // display values below round, so compare the provider's used share.
  var lowAllowance:Bool { (85...100).contains(used) }
  var remaining: Int { Int(leftPct.rounded()) }
  var leftPct: Double { (max(0,100-used)*10000).rounded()/10000 }
  var window: String { minutes == 300 ? "5h" : "7d" }
  var origin: String {
    if let feed { return feed }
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
    if now <= 0 || time > now && time-now > 5 { return "clock mismatch" }
    if !valid(now) { return "stale" }
    return "fresh"
  }
  func valid(_ now: Int) -> Bool {
    guard (1...253_402_300_799).contains(now), QuotaPolicy.valid(self) else { return false }
    return am_quota_fresh(Int32(clamping:sources[provider].kind), Int32(clamping:minutes), used,
      Int64(reset), Int64(time), Int64(now))
  }
}
struct ChildActivity: Codable {
  var id: String, time: Int, model: String
}
struct TerminalJob: Codable, Identifiable {
  let id: String, pid: Int, start: Int, tools: [String]
  var processBorn: UInt64? = nil
  var label: String { tools.isEmpty ? "Shell" : tools.joined(separator:" + ") }
}
struct AgentReview: Codable {
  var failed:Int, blocked:Int, limited:Int, reported:Int, longRun:Bool
  var cacheBeforePct:Int?, cacheAfterPct:Int?
  var flagged:Bool { cacheBeforePct != nil || am_needs_review(Int64(failed),Int64(blocked),Int64(limited),longRun) }
  var summary:String {
    var reasons = [String]()
    if failed>0 { reasons.append("\(failed) failed") }
    if blocked>0 { reasons.append("\(blocked) blocked") }
    if limited>0 { reasons.append("\(limited) at response limit") }
    if let before=cacheBeforePct, let after=cacheAfterPct {
      reasons.append("Cache reads \(before)% → \(after)%")
    }
    if longRun { reasons.append("Busy ≥15 min") }
    return reasons.joined(separator:" · ")
  }
}
struct Agent: Codable, Identifiable {
  var review:AgentReview?
  var reportedWait:Bool? = nil
  var jobs: [TerminalJob]? = nil
  var turnKey: String? = nil
  var processBorn: UInt64? = nil
  var jobsPartial: Bool? = nil
  var children: [ChildActivity]? = nil
  var signal: String? = nil
  var busySince: Int?, processID: Int?, contextCapacity: Int?
  var last15m: Counts?, previous15m: Counts?, records15m: Int?
  var models15m: [String:Counts]?
  var id: String, provider: Int, model: String, last: Int, counts = Counts(), running: Bool = false
}
struct Meter: Codable {
  var updated: Int, today: [Counts], week: [Counts], recent: [Agent], perMinute: Int,
    projectedHour: Int
  var limits: [Sample], exhaust: [String: Int], days: [String: Int], models: [String: Counts],
    problems: [String]
  // Quiet sessions with recent review signals stay outside all activity estimates.
  var quietReview: [Agent]? = nil
  var quotaPace: [String:QuotaPace]? = nil
  // Only the local snapshot writer attaches a bounded restart history.
  var quotaTrace: [String:QuotaPace.Trace]? = nil
  // Only counts from the strongest short-term change. No session metadata.
  var usageIncrease: [String: Int]? = nil
  // A verified wait is distinct from running or recent usage.
  var waiting: [Agent]? = nil
  var costs: [APICost]? = nil
  var cacheKnownToday: [Int]? = nil
  var apiCost: APICost { (costs ?? []).reduce(into:APICost()) { $0 += $1 } }
  var launches: [String:[String:Int]]? = nil
  var estimatedByProvider: [String:Int] {
    var sessions = [String:Int](), subs = [String:Int](), nested = [String:Int]()
    for a in recent where sources.indices.contains(a.provider) && sources[a.provider].kind < 5 {
      let group = Report.family(a.provider)
      let name = group == "Claude Code" ? "Claude" : group
      let latestChild = a.children?.map(\.time).max() ?? 0
      if a.running || (a.signal != "Codex turn ended" && a.last > max(updated-60,latestChild)) {
        sessions[name,default:0] += 1
      }
      subs[name,default:0] += (a.children ?? []).filter { $0.time > updated-60 }.count
    }
    for targets in (launches ?? [:]).values {
      for (name,n) in targets { nested[name,default:0] += n }
    }
    var counts = [String:Int]()
    for name in Set(sessions.keys).union(subs.keys).union(nested.keys) {
      let n = am_active_estimate(Int32(clamping:sessions[name] ?? 0),Int32(clamping:subs[name] ?? 0),Int32(clamping:nested[name] ?? 0))
      if n > 0 { counts[name] = Int(n) }
    }
    return counts
  }
  var estimatedAgents: Int { estimatedByProvider.values.reduce(0,+) }
  mutating func attach(_ impact: Impact) {
    var result = [String:[String:Int]]()
    for row in impact.rows {
      if let source = row.launchedBy { result[source,default:[:]][row.provider,default:0] += 1 }
    }
    launches = result
  }
  var jobCount: Int { recent.reduce(0) { $0 + ($1.jobs?.count ?? 0) } }
  var profileKeys:[String]? = nil
  var matchesProfiles:Bool {
    today.count == sources.count && (profileKeys.map { $0 == keys } ?? (sources.count == Source.defaults.count))
  }
  var checks: [String:Int]? = nil
  var fiveHourTokens: [Counts]? = nil
  func noFiveHourCap(_ i:Int, at now:Int) -> String? {
    guard let week = limit(i,10080), matchesQuotaBinding(week) else { return nil }
    let five = limit(i,300).flatMap { matchesQuotaBinding($0) ? $0 : nil }
    return QuotaPolicy.noFiveHourCap(i, five:five, week:week, now:now)
  }
  var busyCount: Int { recent.filter { $0.running }.count }
  var childCount: Int { recent.reduce(0) { $0 + ($1.children?.count ?? 0) } }
  var totalToday: Int { sum(today).total }
  func tightest(_ p:Int) -> Sample? {
    tightest(p,at:updated)
  }
  func tightest(_ p:Int,at now:Int) -> Sample? {
    limits.filter { $0.provider == p && $0.valid(now) && matchesQuotaBinding($0) }.max { $0.used < $1.used }
  }
  func limit(_ p: Int, _ m: Int) -> Sample? { limits.first { $0.provider == p && $0.minutes == m } }
  func risk(_ p: Int, _ m: Int) -> Int? { exhaust["\(p)-\(m)"] }
  /// The local indicator and managed reports share one threshold policy.
  /// Never recover account identities by parsing a rendered warning.
  func quotaAlerts(_ now:Int) -> [(sample:Sample, projected:Int?)] {
    limits.compactMap { sample in
      guard sample.valid(now), matchesQuotaBinding(sample) else { return nil }
      if let t = risk(sample.provider,sample.minutes), now < t, t < sample.reset { return (sample,t) }
      return sample.lowAllowance ? (sample,nil) : nil
    }
  }
  func alarms(_ now: Int) -> [String] {
    quotaAlerts(now).map { alert in
      let l = alert.sample
      let prefix = "\(keys[l.provider]) \(l.window) \(l.remaining)% left"
      if let t = alert.projected { return prefix + " • may run out in " + duration(t - now) }
      return prefix + " • reset in " + duration(l.reset - now)
    }
  }
}
func ensureSupport() throws {
  #if os(Windows)
  try fm.createDirectory(at:support, withIntermediateDirectories:true)
  #else
  try fm.createDirectory(at:support, withIntermediateDirectories:true, attributes:[.posixPermissions:0o700])
  #endif
}

struct TimeRow: Identifiable {
  var id: Int
  var counts: [Int]
  var total: Int { counts.reduce(0, +) }
}
struct Timeline: Codable {
  static var file: URL { support.appendingPathComponent("time.json") }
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

struct Source: Codable, Equatable, Sendable {
  var label: String, key: String, kind: Int, path: String, enabled: Bool
  var automaticFeed:Bool { kind == 5 && key.hasPrefix("API") }
  // Identity is deliberately independent of the label, list position and provider login.
  var fleetID:String? = nil
  static func validLink(_ id:String) -> Bool {
    id.range(of:#"\A[0-9a-f]{16}\z"#,options:.regularExpression) != nil
  }
  static func newLink() -> String { String(UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased().prefix(16)) }
  static func newKey() -> String { "P"+newLink().prefix(12).uppercased() }
  var configRoot:URL? {
    guard [0,1].contains(kind), url.lastPathComponent == (kind==1 ? "projects":"sessions") else { return nil }
    return url.deletingLastPathComponent()
  }
  private func url(in root: URL) -> URL {
    if path.hasPrefix("~/") { return root.appendingPathComponent(String(path.dropFirst(2)), isDirectory:true) }
    return URL(fileURLWithPath:path, isDirectory:true)
  }
  var url: URL { url(in:home) }
  /// Antigravity's desktop app keeps the same records as its CLI in a sibling folder.
  var folders: [URL] { folders(in:home) }
  func folders(in root:URL) -> [URL] {
    let url = url(in:root)
    guard (kind == 2 || kind == 3), path == "~/.gemini/antigravity-cli/conversations" else { return [url] }
    return [url, root.appendingPathComponent(".gemini/antigravity/conversations", isDirectory: true)]
  }
  static var file: URL { support.appendingPathComponent("sources.json") }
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
      list.prefix(5).map(\.key)==defaults.map(\.key),Set(list.map(\.key)).count==list.count,
      list.dropFirst(5).allSatisfy({$0.key.range(of:#"\AP[A-F0-9]{1,16}\z"#,options:.regularExpression) != nil}),
      list.allSatisfy({ (0...6).contains($0.kind) && ($0.fleetID.map(validLink) ?? true) })
    else { return defaults }
    return list
  }
}
var sources: [Source] { (EngineContext.active ?? EngineContext.native).sources }
var providers: [String] { (EngineContext.active ?? EngineContext.native).labels }
var keys: [String] { (EngineContext.active ?? EngineContext.native).keys }
var available: [Int] { (EngineContext.active ?? EngineContext.native).readable }
extension Meter {
  func cacheReads(_ provider: Int? = nil) -> CacheReading {
    if let provider, !today.indices.contains(provider) { return CacheReading(0) }
    let counts = provider.map { today[$0] } ?? sum(today)
    if counts.cacheCoverage != nil { return counts.cacheReading }
    let known = cacheKnownToday.flatMap { values -> Int? in
      guard values.count == today.count else { return nil }
      return provider.map { values[$0] } ?? values.reduce(0,+)
    }
    let records = costs.flatMap { values -> Int? in
      guard values.count == today.count else { return nil }
      return provider.map { values[$0].records } ?? values.reduce(0) { $0 + $1.records }
    }
    return CacheReading(counts.cached, known:known, records:records)
  }
  func cacheHitLabel(_ provider: Int? = nil) -> String {
    let reading = cacheReads(provider)
    guard reading.value != nil, let hit = (provider.map { today[$0] } ?? sum(today)).cachePercent else { return "—" }
    return String(format:"%.1f%%",hit) + (reading.partial ? "*" : "")
  }
  func windowDetail(_ i:Int, _ minutes:Int) -> String {
    let label = minutes == 300 ? "5h" : "7d"
    if minutes == 300, let plan = noFiveHourCap(i,at:updated) {
      return "5h · " + plan + " · Unlimited"
    }
    guard let q = limit(i,minutes) else { return label + " · No reading" }
    guard q.valid(updated) else { return label + " · " + q.state(updated) }
    return label + " · " + q.summary + " · resets in " + duration(q.reset-updated) + " · " + q.origin
  }
  func providerPreview(_ i:Int) -> String {
    let c = today[i]
    let reads = cacheReads(i)
    let hit = cacheHitLabel(i)
    let busy = recent.filter { $0.provider == i && $0.running }.count
    return [
      "\(providers[i]) · \(c.total.formatted()) tokens today · \(busy) busy",
      "\(c.fresh.formatted()) input excl. reads · \(c.output.formatted()) output",
      "\(reads.label) cache reads · \(hit) of input",
      reads.coverageLabel,
      windowDetail(i,300), windowDetail(i,10080),
      "Click for models, sessions, daily trends and live agents."
    ].joined(separator:"\n")
  }
  var visible: [Int] {
    today.indices.filter { i in
      i < sources.count && sources[i].enabled
        && (week[i].total > 0 || limits.contains(where: { $0.provider == i && $0.valid(updated) })
          || i >= Source.defaults.count || (sources[i].kind == 4 && available.contains(i)))
    }
  }
}
