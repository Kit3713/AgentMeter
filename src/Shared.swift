import Foundation
import AgentMeterCore
import CoreFoundation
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
struct Counts: Codable, Equatable {
  var fresh = 0, cached = 0, output = 0, write: Int? = nil, reasoning: Int? = nil
  // Optional telemetry belongs to a single event. Counts totals never add it.
  var telemetry: [String:Int]? = nil
  var lab: LabEvidence? = nil
  var uncached: Int { fresh + output }
  var cachePercent: Double? {
    let value = am_cache_percent(Int64(fresh),Int64(cached))
    return value >= 0 ? value : nil
  }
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
  var feed: String? = nil
  var weeklyOnlyPlan: String? = nil
  var profileKey:String? = nil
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
    if time > now + 5 { return "clock mismatch" }
    if !valid(now) { return "stale" }
    return "fresh"
  }
  func valid(_ now: Int) -> Bool {
    guard sources.indices.contains(provider), sources[provider].enabled else { return false }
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
  func matches(_ text:String, title:String = "") -> Bool {
    let term=text.trimmingCharacters(in:.whitespacesAndNewlines)
    if term.isEmpty { return true }
    let fields=[providers[provider],keys[provider],id,model,title,signal ?? "",review?.summary ?? "",processID.map(String.init) ?? ""]
    if fields.contains(where:{ $0.localizedCaseInsensitiveContains(term) }) { return true }
    if jobs?.contains(where:{ "\($0.id) \($0.pid) \($0.label)".localizedCaseInsensitiveContains(term) }) == true { return true }
    return children?.contains { "\($0.model) \($0.id)".localizedCaseInsensitiveContains(term) } == true
  }
  func visible(_ scope:String, now:Int) -> Bool {
    switch scope {
    case "running": return running
    case "attention": return review?.flagged == true
    case "all": return true
    default: return running || last >= now-120
    }
  }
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
  // A verified wait is distinct from running or recent usage.
  var waiting: [Agent]? = nil
  var costs: [APICost]? = nil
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
    guard limit(i,300)?.valid(now) != true, let weekly = limit(i,10080), weekly.valid(now),
      let plan = weekly.weeklyOnlyPlan else { return nil }
    return am_weekly_plan(Int32(clamping:sources[i].kind), plan) ? plan : nil
  }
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
    let hit = c.cachePercent.map { String(format:"%.1f%%",$0) } ?? "—"
    let busy = recent.filter { $0.provider == i && $0.running }.count
    return [
      "\(providers[i]) · \(c.total.formatted()) tokens today · \(busy) busy",
      "\(c.fresh.formatted()) input excl. reads · \(c.output.formatted()) output",
      "\(c.cached.formatted()) cache reads · \(hit) of input",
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

// Only counters cross the status-line boundary. Never retain the incoming payload.
enum ClaudeFeed {
  static var file: URL { support.appendingPathComponent("claude-limits.json") }
  static func path(_ index:Int) -> URL {
    index==1 ? file : support.appendingPathComponent("claude-limits-\(keys[index]).json")
  }
  static func readings(_ index:Int) -> [Sample] {
    guard sources.indices.contains(index),sources[index].kind==1,sources[index].enabled,
      let bytes=try? Data(contentsOf:path(index)), let rows=try? JSONDecoder().decode([Sample].self,from:bytes)
    else { return [] }
    return rows.filter { $0.provider==1 }.map { var row=$0; row.provider=index; return row }
  }
  static var heartbeat: URL { support.appendingPathComponent("claude-status-time") }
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
  // A partial status update must never refresh the other window's timestamp.
  static func merged(_ previous: [Sample], _ incoming: [Sample], now: Int) -> [Sample] {
    var windows = [Int: Sample]()
    for value in previous + incoming where value.provider == 1 &&
      am_quota_fresh(1,Int32(clamping:value.minutes),value.used,Int64(value.reset),Int64(value.time),Int64(now)) {
      if let old = windows[value.minutes], old.time > value.time { continue }
      windows[value.minutes] = value
    }
    return windows.values.sorted { $0.minutes < $1.minutes }
  }
  static func save(_ incoming: [Sample], now: Int, index:Int=1) throws {
    let file=path(index)
    // Separate lock inode because atomic replacement changes the data inode.
    let lock = file.deletingPathExtension().appendingPathExtension("lock")
    #if os(Windows)
    let handle = lock.path.withCString(encodedAs: UTF16.self) {
      CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
    }
    guard let handle, handle != INVALID_HANDLE_VALUE else { throw CocoaError(.fileWriteUnknown) }
    defer { CloseHandle(handle) }
    #else
    let fd = open(lock.path, O_CREAT | O_RDWR, 0o600)
    guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
    defer { _ = close(fd) }
    guard lockf(fd, F_LOCK, 0) == 0 else { throw CocoaError(.fileWriteUnknown) }
    #endif
    let previous = (try? Data(contentsOf: file)).flatMap {
      try? JSONDecoder().decode([Sample].self, from: $0)
    } ?? []
    let next = merged(previous, incoming, now: now)
    let unchanged = previous.count == next.count && zip(previous, next).allSatisfy { a, b in
      a.provider == b.provider && a.minutes == b.minutes && a.reset == b.reset &&
      a.used == b.used && b.time >= a.time && b.time - a.time < 60
    }
    if !unchanged { try JSONEncoder().encode(next).write(to: file, options: .atomic) }
  }
  static func lastEmpty() -> Int? {
    (try? String(contentsOf:heartbeat, encoding:.utf8)).flatMap(Int.init)
  }
  static func status(_ m: Meter, now: Int) -> String {
    guard sources[1].enabled else { return "Claude Code is disabled in Sources." }
    let windows = m.limits.filter { $0.provider == 1 && $0.valid(now) }
    if m.noFiveHourCap(1,at:now) == "Ultra" { return "Claude Ultra · No 5-hour cap. The weekly limit still applies." }
    if windows.count >= 2 { return "Both Claude Code quota windows are fresh." }
    if let w = windows.first {
      return "Claude Code reports the \(w.minutes == 300 ? "5-hour" : "7-day") window only. The other window has no fresh data."
    }
    if let warning = m.problems.first(where: { $0.hasPrefix("Claude quota") }) { return warning }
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
      return "No AgentMeter status line detected in personal Claude Code settings. See Settings → Connect subscription limits."
    }
    guard fm.isExecutableFile(atPath:home.appendingPathComponent(".local/bin/agentmeter").path) else {
      return "The AgentMeter CLI link is missing. Check Diagnostics."
    }
    return "No Claude quota received. Desktop can log tokens without running a terminal status line. Check Claude usage or let an eligible interactive Claude Code terminal session respond normally."
  }
}

// The CLI paints a terminal using cursor movement, including incremental updates.
// Keep a bounded character grid in memory. Never log or persist terminal output.
struct PlanScreen {
  var rows = Array(repeating:Array(repeating:Character(" "),count:140),count:48)
  var x = 0, y = 0
  // Everything printed so far. A long startup message pushes the plan name off the screen.
  var printed = ""
  mutating func render(_ data:Data) -> String {
    var state = 0, seq = ""
    for c in String(decoding:data,as:UTF8.self).unicodeScalars {
      if state == 3 {
        if c.value == 7 { state = 0 } else if c.value == 27 { state = 1 }
        continue
      }
      if c.value == 27 { state = 1; continue }
      if state == 1 {
        state = c == "[" ? 2 : c == "]" ? 3 : 0
        seq = ""
        continue
      }
      if state == 2 {
        if c.value < 64 { if seq.count < 32 { seq.unicodeScalars.append(c) }; continue }
        state = 0
        if c != "m" { printed += " " }
        let args = seq.split(separator:";").compactMap { Int($0) }
        let n = min(1000,max(1,args.first ?? 1))
        switch c {
        case "A": y -= n
        case "B": y += n
        case "C": x += n
        case "D": x -= n
        case "G": x = n-1
        case "H","f": y = n-1; x = args.count > 1 ? min(140,max(1,args[1]))-1 : 0
        case "J": if seq == "2" { rows = PlanScreen().rows }
        case "K": for i in (seq == "2" ? 0 : min(x,140))..<140 { rows[y][i] = " " }
        default: break
        }
        x = min(140,max(0,x)); y = min(47,max(0,y))
        continue
      }
      if c.value == 10 || c.value >= 32 { printed.unicodeScalars.append(c) }
      if c.value == 13 { x = 0 }
      else if c.value == 10 { y = min(47,y+1) }
      else if c.value >= 32 && x < 140 { rows[y][x] = Character(c); x += 1 }
    }
    return rows.map { String($0).trimmingCharacters(in:.whitespaces) }.joined(separator:"\n")
  }
}
enum PlanParser {
  static func codexTier(_ value:Any?) -> String? {
    switch (value as? String)?.lowercased() {
    case "promax": return "Pro Max"
    case "pro": return "Pro"
    case "prolite": return "Pro Lite"
    default: return nil
    }
  }
  static func codex(_ data:Data,now:Int) -> [Sample] {
    typealias Map = [String:Any]
    guard let root = try? JSONSerialization.jsonObject(with:data) as? Map,
      root["id"] as? Int == 2, let result = root["result"] as? Map,
      let plan = (result["rateLimitsByLimitId"] as? Map)?["codex"] as? Map ?? result["rateLimits"] as? Map
    else { return [] }
    return ["primary","secondary"].compactMap { key in
      guard let obj = plan[key] as? Map, let m = obj["windowDurationMins"] as? Int,
        [300,10080].contains(m), let pct = obj["usedPercent"] as? NSNumber,
        CFGetTypeID(pct) != CFBooleanGetTypeID(), (0...100).contains(pct.doubleValue),
        let reset = obj["resetsAt"] as? Int, reset > now else { return nil }
      let only = m == 10080 && key == "primary" && plan["secondary"] is NSNull
      return Sample(provider:0,minutes:m,used:pct.doubleValue,reset:reset,time:now,feed:"Codex account",
        weeklyOnlyPlan:only ? codexTier(plan["planType"]) : nil)
    }
  }
  static func match(_ pattern:String,_ input:String) -> [String]? {
    guard let re = try? NSRegularExpression(pattern:pattern,options:.caseInsensitive),
          let m = re.firstMatch(in:input,range:NSRange(input.startIndex...,in:input)) else { return nil }
    return (1..<m.numberOfRanges).map { i in Range(m.range(at:i),in:input).map { String(input[$0]) } ?? "" }
  }
  static func reset(_ raw:String, minutes:Int, now:Int) -> Int? {
    var cal = Calendar(identifier:.gregorian)
    if let tz = match(#"\(([A-Za-z_]+/[A-Za-z_/]+|UTC|GMT)\)"#,raw)?.first, let zone = TimeZone(identifier:tz) { cal.timeZone = zone }
    let date = Date(timeIntervalSince1970:Double(now))
    guard let parts = match(#"resets?\s+(?:on\s+)?(?:(mon|tue|wed|thu|fri|sat|sun)[a-z]*,?\s+|([a-z]{3})[a-z]*\s+(\d{1,2}),?\s+)?(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)\b"#,raw),
      let hour = Int(parts[3]), (1...12).contains(hour), let minute = Int(parts[4].isEmpty ? "0" : parts[4]), minute < 60 else { return nil }
    var c = DateComponents()
    c.hour = hour % 12 + (parts[5].lowercased() == "pm" ? 12 : 0)
    c.minute = minute
    c.second = 0
    if !parts[0].isEmpty { c.weekday = ["sun","mon","tue","wed","thu","fri","sat"].firstIndex(of:parts[0].lowercased()).map { $0+1 } }
    if !parts[1].isEmpty {
      guard let month = ["jan","feb","mar","apr","may","jun","jul","aug","sep","oct","nov","dec"].firstIndex(of:parts[1].lowercased()) else { return nil }
      c.month = month+1; c.day = Int(parts[2])
    }
    if minutes == 10080 && c.weekday == nil && c.month == nil { return nil }
    guard let next = cal.nextDate(after:date,matching:c,matchingPolicy:.strict),
      next.timeIntervalSince(date) <= Double(minutes*60+3600) else { return nil }
    return Int(next.timeIntervalSince1970)
  }
  static func claude(_ screen:String, printed:String = "", now:Int) -> [Sample] {
    var result = [Sample](), section = "", minutes = 0
    func finish() {
      guard minutes > 0, let parts = match(#"(?<![\d.\-])(\d{1,3}(?:\.\d+)?)\s*%\s*(used|left|remaining|consumed)\b"#,section),
        let pct = Double(parts[0]), pct <= 100, let reset = reset(section,minutes:minutes,now:now) else { return }
      let used = ["left","remaining"].contains(parts[1].lowercased()) ? 100-pct : pct
      result.append(Sample(provider:1,minutes:minutes,used:used,reset:reset,time:now,feed:"Claude /usage"))
    }
    for line in screen.split(separator:"\n") {
      let original = line.trimmingCharacters(in:.whitespaces)
      let s = original.lowercased()
      if s.hasPrefix("current ") || s.hasPrefix("weekly") || s.hasPrefix("extra usage") || s.hasPrefix("usage credits") {
        finish()
        minutes = s.hasPrefix("current session") ? 300 :
          (s.hasPrefix("current week") || s.hasPrefix("weekly")) && s.contains("all models") ? 10080 : 0
        section = ""
      }
      if minutes > 0 { section += " " + original }
    }
    finish()
    // Never infer an unlimited plan from a missing percentage alone. Ultra
    // accounts with temporary caps still have a Current session section.
    let text = screen.lowercased()
    if result.count == 1, result[0].minutes == 10080,
       text.range(of:#"\bclaude[ \t]+ultra\b"#,options:.regularExpression) != nil
         || printed.range(of:#"·[ \t]*claude[ \t]+ultra\b"#,options:[.regularExpression,.caseInsensitive]) != nil,
       !text.contains("current session"),
       !text.contains("5-hour"), !text.contains("five-hour") {
      result[0].weeklyOnlyPlan = "Ultra"
    }
    return result
  }
}
