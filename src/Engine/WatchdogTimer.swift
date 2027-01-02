import Foundation

/// A threshold is a fixed measurement, never a command or a free-form query.
struct TimerWatch:Codable,Equatable,Sendable {
  let metric:String
  var above:Double? = nil
  var provider:String? = nil
  var atLeast = false

  struct Metric:Sendable {
    let id:String, title:String, unit:String
    var maximum:Double = 100
    var integer = false
    var providers:[String] = []
    var requiresProvider = false
    var requiresDuration = false
    var json:ObjectMap {
      ["metric":id,"title":title,"unit":unit,"maximum":maximum,"integer":integer,
       "providers":providers,"requiresProvider":requiresProvider,"requiresDuration":requiresDuration]
    }
  }
  private static let accounts = ["CX","CC","AGG","AGC"]
  private static let providers = accounts + ["GR","LOCAL"]
  static let choices:[Metric] = [
    .init(id:"quota-5h",title:"5-hour quota used",unit:"%",providers:accounts,requiresProvider:true),
    .init(id:"quota-7d",title:"7-day quota used",unit:"%",providers:accounts,requiresProvider:true),
    .init(id:"quota-left-5h",title:"5-hour quota left",unit:"%",providers:accounts,requiresProvider:true),
    .init(id:"quota-left-7d",title:"7-day quota left",unit:"%",providers:accounts,requiresProvider:true),
    .init(id:"pace-5h",title:"5-hour quota pace",unit:"points/hour",maximum:400,providers:accounts,requiresProvider:true),
    .init(id:"pace-7d",title:"7-day quota pace",unit:"points/hour",maximum:400,providers:accounts,requiresProvider:true),
    .init(id:"tokens-today",title:"Tokens today",unit:"tokens",maximum:1e15,integer:true,providers:providers),
    .init(id:"tokens-minute",title:"Tokens in the last complete minute",unit:"tokens/min",maximum:1e15,integer:true,providers:providers),
    .init(id:"inactive",title:"Provider inactivity",unit:"seconds",maximum:0,integer:true,
          providers:accounts+["GR"],requiresProvider:true,requiresDuration:true),
    .init(id:"system-cpu",title:"System CPU",unit:"%"),
    .init(id:"ai-cpu",title:"AI CPU share",unit:"%"),
    .init(id:"ai-watts",title:"Estimated AI power",unit:"W",maximum:100_000),
    .init(id:"local-watts",title:"Estimated local AI power",unit:"W",maximum:100_000),
    .init(id:"host-writes",title:"Host disk writes",unit:"B/s",maximum:1e15),
    .init(id:"ai-writes",title:"AI process writes",unit:"B/s",maximum:1e15),
    .init(id:"waiting",title:"Waiting sessions",unit:"sessions",maximum:65_536,integer:true)
  ]
  var choice:Metric? { Self.choices.first { $0.id == metric } }
  var watchesRemaining:Bool { metric.hasPrefix("quota-left-") }
  static let remainingRequirement = "Quota-left alerts require AgentMeter 0.9.7 or later on the selected machine."
  static func supportsRemaining(_ version:String?) -> Bool {
    guard let version, FleetID.validVersion(version), let order = ReleaseVersion.compare(version,"0.9.7") else { return false }
    return order >= 0
  }

  /// Do not use the display percentage. Provider percentages that round-trip
  /// to 8 decimal places have an exact complement in the shared quota policy.
  /// Finer readings can round onto a threshold during subtraction (a tiny
  /// positive usage can leave exactly 100 in binary arithmetic). The nearest
  /// legal six-place threshold is the only one this can affect. Compare the
  /// original used reading to its exact complement, keeping the observation
  /// one representable step on the correct side if that information was lost.
  static func remaining(used:Double) -> Double {
    let amount = QuotaPolicy.amounts(from:0,to:used)
    let left = amount.left/amount.scale
    guard amount.scale == 1 else { return left }
    let nearest = (left*1_000_000).rounded()/1_000_000
    guard left == nearest else { return left }
    let boundary = QuotaPolicy.points(from:nearest,to:100)
    if used > boundary { return left.nextDown }
    if used < boundary { return left.nextUp }
    return left
  }
  func supported(on platform:String) -> Bool {
    choice != nil && !(platform == "Windows" && metric == "ai-writes")
  }

  func accepts(_ record:TimerObservation) -> Bool {
    guard let choice, record.valid else { return false }
    guard let value = record.value else { return true }
    if choice.integer && value.rounded() != value { return false }
    let limit = metric.hasSuffix("-watts") ? PowerSample.maximum + 0.000001 : choice.maximum
    if metric != "inactive" && value > limit { return false }
    let quota = metric.hasPrefix("quota-") || metric.hasPrefix("pace-")
    guard (quota || metric == "tokens-today") == (record.reset != nil) else { return false }
    if quota { return record.source == "quota" }
    if metric == "waiting" { return record.source == "waiting" }
    if metric == "inactive" {
      guard record.source == "archive", let end = record.through else { return false }
      return value == Double(end-(record.since ?? end))
    }
    return record.source == "archive" || record.source == "dashboard"
  }
  var valid:Bool {
    guard let choice, provider.map(choice.providers.contains) ?? !choice.requiresProvider else { return false }
    if metric == "inactive" { return above == nil && !atLeast }
    guard let above, (0...choice.maximum).contains(above), !choice.integer || above.rounded() == above else { return false }
    if watchesRemaining && (above*1_000_000).rounded()/1_000_000 != above { return false }
    return true
  }
  var json:ObjectMap {
    var row:ObjectMap = ["metric":metric,"atLeast":atLeast]
    row["above"] = above
    row["provider"] = provider
    return row
  }
}

/// A timer's generation tracks explicit edits. Expiration is an independent
/// state transition and cannot turn a stale check-in into a renewal.
struct WatchdogTimer:Codable,Equatable,Sendable {
  let id:String
  var name:String? = nil
  let mode:String
  var watch:TimerWatch? = nil
  let createdAt:Int
  var checkedAt:Int
  let durationSeconds:Int
  var deadline:Int?
  var generation:Int
  var state:String
  var finishedAt:Int? = nil
  var observation:TimerObservation? = nil

  static let maximumDuration = 30*86400
  static let lastTime = 4_102_444_800
  static func validName(_ text:String) -> Bool {
    text.utf8.count <= 48 && !text.hasSuffix(" ") &&
      text.range(of:#"\A[A-Za-z0-9][A-Za-z0-9 ._-]{0,47}\z"#,options:.regularExpression) != nil
  }

  static func ordered(_ items:[Self]) -> [Self] {
    items.sorted { a,b in
      if (a.state == "expired") != (b.state == "expired") { return a.state == "expired" }
      if a.state == "expired" { return (a.deadline ?? 0,a.id) < (b.deadline ?? 0,b.id) }
      return a.createdAt != b.createdAt ? a.createdAt > b.createdAt : a.id < b.id
    }
  }

  func valid(at now:Int) -> Bool {
    guard FleetID.valid(id), name.map(Self.validName) != false,
          (1...Self.lastTime).contains(now), createdAt > 0, createdAt <= checkedAt, checkedAt <= now,
          (1...Int(Int32.max)).contains(generation), generation > 1 || checkedAt == createdAt,
          (0...Self.maximumDuration).contains(durationSeconds) else { return false }
    let condition = mode == "condition"
    if condition {
      guard let watch, watch.valid, durationSeconds > 0 || watch.metric != "inactive",
            observation.map(watch.accepts) != false, observation?.triggeredAt == deadline else { return false }
      if let observed = observation?.through, !(checkedAt...now).contains(observed) { return false }
      if let since = observation?.since, since < checkedAt { return false }
      if let deadline, deadline < (observation?.since ?? checkedAt)+durationSeconds { return false }
      if let observation, let value = observation.value {
        let qualifies = watch.above.map { watch.atLeast ? value >= $0 : value > $0 }
        if let since = observation.since, let through = observation.through {
          guard qualifies != false, (through-since >= durationSeconds) == (deadline != nil) else { return false }
        } else if qualifies == true { return false }
      }
    } else {
      guard mode == "countdown" || mode == "heartbeat", durationSeconds > 0,
            deadline == checkedAt+durationSeconds, watch == nil, observation == nil else { return false }
    }
    switch state {
    case "active": return finishedAt == nil && (condition ? deadline == nil : (deadline ?? 0) > now)
    case "expired": return finishedAt == nil && deadline.map { $0 <= now } == true
    case "canceled","acknowledged":
      guard generation > 1, let finishedAt, (checkedAt...now).contains(finishedAt) else { return false }
      if state == "canceled" { return condition ? deadline == nil : (deadline ?? 0) > finishedAt }
      return deadline.map { $0 <= finishedAt } == true
    default: return false
    }
  }

  func json(at now:Int,includeName:Bool = false) -> ObjectMap {
    var value:ObjectMap = ["id":id,"mode":mode,"createdAt":createdAt,"checkedAt":checkedAt,
                           "durationSeconds":durationSeconds,"generation":generation,"state":state,
                           "alert":state == "expired"]
    value["deadline"] = deadline
    value["finishedAt"] = finishedAt
    if let deadline, state == "active" || state == "expired" {
      value["remainingSeconds"] = max(0,deadline-now)
    }
    if includeName { value["name"] = name }
    value["watch"] = watch?.json
    value["observation"] = observation?.json
    return value
  }

  static func checked(_ raw:ObjectMap,at now:Int) -> Self? {
    guard raw.count <= 16, raw["name"] == nil, JSONSerialization.isValidJSONObject(raw),
          let data = try? JSONSerialization.data(withJSONObject:raw,options:.sortedKeys), data.count <= 4096,
          let timer = try? JSONDecoder().decode(Self.self,from:data), timer.valid(at:now),
          let clean = try? JSONSerialization.data(withJSONObject:timer.json(at:now),options:.sortedKeys),
          clean == data else { return nil }
    return timer
  }
}

/// Public Fleet reports carry these counts and times only.
struct TimerSummary:Codable,Equatable,Sendable {
  let asOf:Int, active:Int, expired:Int
  let nextDeadline:Int?, earliestExpired:Int?

  init(asOf:Int,active:Int,expired:Int,nextDeadline:Int? = nil,earliestExpired:Int? = nil) {
    self.asOf = asOf
    self.active = active
    self.expired = expired
    self.nextDeadline = nextDeadline
    self.earliestExpired = earliestExpired
  }
  init(_ rows:[WatchdogTimer],now:Int) {
    let active = rows.filter { $0.state == "active" }
    let expired = rows.filter { $0.state == "expired" }
    self.init(asOf:now,active:active.count,expired:expired.count,
              nextDeadline:active.compactMap(\.deadline).min(),earliestExpired:expired.compactMap(\.deadline).min())
  }
  func valid(at now:Int) -> Bool {
    guard (1...WatchdogTimer.lastTime).contains(now), (1...WatchdogTimer.lastTime).contains(asOf),
          (now-10...now+10).contains(asOf),
          (0...256).contains(active), (0...256).contains(expired), active+expired <= 256,
          (expired > 0) == (earliestExpired != nil) else { return false }
    if let nextDeadline, active == 0 || nextDeadline <= asOf || nextDeadline-asOf > WatchdogTimer.maximumDuration { return false }
    if let earliestExpired, earliestExpired < 1 || earliestExpired > asOf { return false }
    return true
  }
  var json:ObjectMap {
    var row:ObjectMap = ["asOf":asOf,"active":active,"expired":expired]
    row["nextDeadline"] = nextDeadline
    row["earliestExpired"] = earliestExpired
    return row
  }
}
