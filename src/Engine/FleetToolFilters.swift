import Foundation

extension FleetToolQuery.Name {
  /// Empty choices mean an opaque ID issued for this dimension. Public enum
  /// values are the only other accepted inputs. Both endpoints check them.
  var filterOptions:[String:[String]] {
    let families = ["codex","claude","antigravity","grok","local","other"]
    let usage:[String:[String]] = [
      "--provider":families,"--account":[],"--session":[],"--helper":[],"--model":[]
    ]
    switch self {
    case .storage,.writers: return ["--bucket":["hour","day"]]
    case .analytics,.analyticsCosts:
      return usage.merging(["--agent":[],"--project":[],"--task":[],
                            "--hour":(0...23).map(String.init),"--weekday":(1...7).map(String.init)]) { a,_ in a }
    case .query,.queryCosts:
      return usage.merging(["--left":[],"--right":[]]) { a,_ in a }
    case .models: return usage
    case .agents: return ["--account":[],"--session":[],"--model":[]]
    case .prices: return ["--model":[]]
    case .quotas: return ["--account":[]]
    case .timers: return ["--timer":[]]
    case .accounts: return ["--account":[],"--provider":["codex","claude"]]
    case .helpers: return ["--account":[],"--session":[]]
    case .tree: return ["--root":[],"--account":[],"--state":["busy","recent","waiting","finished","unknown"]]
    case .impactLive,.diskLive:
      return ["--scope":["direct","children","local","all"],"--sort":["cpu","ram","read","write","gpu"],
              "--pid":[],
              "--provider":["codex","claude","antigravity","grok","cursor","opencode","windsurf","gemini",
                            "chatgpt","ollama","lmstudio","llama.cpp","mlx","vllm","localai","koboldcpp","gpt4all"]]
    case .incidents,.incidentCosts:
      let rules = IncidentObservation.Rule.allCases.filter {
        $0 != .coverage && ($0 == .cost) == (self == .incidentCosts)
      }
      return ["--rule":rules.map(\.rawValue),"--severity":["review","warning"]]
    case .lab,.compare:
      var values = ["--runtime":LabEvidence.runtimes,"--state":["cold","warm"],"--account":[],"--model":[]]
      if self == .compare { values["--vary"] = ["runtime","model"] }
      return values
    default: return [:]
    }
  }

  var switches:[String] {
    switch self {
    case .writers: return ["--whole-samples"]
    case .analytics,.analyticsCosts:
      return ["--details","--unassigned-agent","--unassigned-helper","--unassigned-project","--unassigned-task"]
    case .query,.queryCosts: return ["--details","--compare"]
    case .models,.incidents,.incidentCosts,.agents,.history,.tree,.lab,.compare,.prices,.alerts,.impact,.disk: return ["--details"]
    case .finance: return ["--details","--plan-windows"]
    case .accounts: return ["--models"]
    case .timers: return ["--details"]
    case .quotas: return ["--latest","--explain"]
    case .savings: return ["--calendar"]
    case .diagnose,.impactLive,.diskLive: return ["--sample"]
    default: return []
    }
  }
  var liveOnlySwitches:[String] { switches.filter { $0 == "--sample" || $0 == "--plan-windows" } }
  var bounds:[String:[Int]] {
    switch self {
    case .analytics,.analyticsCosts:
      return ["--offset":[0,1_000_000],"--compare-since":[1,4_102_444_800],"--compare-until":[2,4_102_444_801]]
    case .tree: return ["--offset":[0,50_000]]
    case .prices,.financeBackups: return ["--offset":[0,1_000_000]]
    case .timers: return ["--offset":[0,255]]
    case .impact,.disk,.incidents,.incidentCosts: return ["--at":[1,4_102_444_800]]
    default: return [:]
    }
  }
  var timeZone:Bool { [.storage,.writers,.analytics,.analyticsCosts].contains(self) }
  var selectorNames:Set<String> {
    Set(filterOptions.keys).union(switches).union(bounds.keys).union(timeZone ? ["--timezone"] : [])
  }
}

extension FleetToolQuery {
  static let switches = Set(Name.allCases.flatMap(\.switches))
  static let zones = Set(TimeZone.knownTimeZoneIdentifiers).union(["UTC"])
  var pair:Bool { selections?["--left"] != nil }
  var modelComparison:Bool { selections?["--vary"] == "model" }
  var comparePeriod:Bool { selections?["--compare"] != nil }
  var details:Bool { selections?["--details"] != nil }
  var wholeSamples:Bool { name == .writers && selections?["--whole-samples"] != nil }
  var liveOnly:Bool { name.liveOnlySwitches.contains { selections?[$0] != nil } }
  var nativeSample:Bool { selections?["--sample"] != nil }
  var planWindows:Bool { name == .finance && selections?["--plan-windows"] != nil }
  static let planPermissions:[FleetCapability] = [.costs,.insights]
  var timerDetails:Bool { name == .timers && details }
  static let timerPermissions:[FleetCapability] = [.timers,.insights]
  var requiredScopes:[FleetCapability] {
    if timerDetails { return Self.timerPermissions }
    return planWindows ? Self.planPermissions : [permission]
  }
  // Single-scope requests retain their original envelope. Both sides must
  // agree on the exact additional authorization for a combined report.
  var combinedScopes:[String]? { planWindows || timerDetails ? requiredScopes.map(\.rawValue) : nil }
  func permitted(by grant:FleetGrant?,now:Int) -> Bool {
    requiredScopes.allSatisfy { grant?.permits($0,now:now) == true }
  }
  func allowed(for role:FleetRole) -> Bool {
    let allowed = role.maximum
    return requiredScopes.allSatisfy(allowed.contains)
  }
  /// Expose dotted releases and only the native public build format recognized
  /// by LabResponse. Other runtimes' fingerprints can be opaque identifiers.
  static func runtimeVersion(_ value:String,runtime:String? = nil) -> Bool {
    guard value.utf8.count <= 51 else { return false }
    if value.hasPrefix("b") {
      return (runtime == nil || runtime == "llama.cpp") &&
        value.range(of:#"\Ab[1-9][0-9]{0,8}-[A-Fa-f0-9]{6,40}\z"#,options:.regularExpression) != nil
    }
    return value.range(of:#"\A[0-9]{1,5}(?:\.[0-9]{1,5}){1,3}\z"#,options:.regularExpression) != nil
  }
  func validSelections(at now:Int) -> Bool {
    guard let selections else { return true }
    let options = name.filterOptions
    let bounds = name.bounds, switches = name.switches
    guard !selections.isEmpty, selections.count <= name.selectorNames.count else { return false }
    for (field,value) in selections {
      if let choices = options[field] {
        guard choices.isEmpty ? FleetID.valid(value) : choices.contains(value) else { return false }
      } else if let limits = bounds[field] {
        guard let n = Int(value), String(n) == value, (limits[0]...limits[1]).contains(n) else { return false }
        if field == "--at" && n > now { return false }
      } else if field == "--timezone" && name.timeZone {
        guard value.utf8.count <= 64, Self.zones.contains(value) else { return false }
      } else if switches.contains(field) && value.isEmpty {
        if field.hasPrefix("--unassigned-"),
           selections["--" + field.dropFirst("--unassigned-".count)] != nil { return false }
      } else { return false }
    }
    if selections["--compare-since"] != nil || selections["--compare-until"] != nil {
      guard let start = selections["--compare-since"].flatMap(Int.init),
            let end = selections["--compare-until"].flatMap(Int.init),
            end <= now + 1, start < end, end-start <= 90*86400 else { return false }
    }
    if selections["--bucket"] == "hour" && (interval(at:now)?.count ?? Int.max) > 31*86400 { return false }
    if name == .accounts && selections["--account"] != nil && selections["--provider"] != nil { return false }
    if name == .timers && selections["--timer"] != nil && selections["--offset"] != nil { return false }
    if comparePeriod && details { return false }
    if pair || selections["--right"] != nil {
      guard let left = selections["--left"], let right = selections["--right"], left != right,
            ["model","provider-model","account-model"].contains(by ?? ""),
            metric == name.metrics.first, !comparePeriod, !details else { return false }
    }
    return true
  }

  /// Strict local serialization for saved views. No connection, host,
  /// authentication choice or action can be hidden in a remembered query.
  var arguments:[String] {
    var result = name.rawValue.split(separator:" ").map(String.init)
    func put(_ option:String,_ value:String?) {
      if let value { result += [option,value] }
    }
    put("--since",since)
    put("--until",until.map(String.init))
    put("--by",by)
    put("--metric",metric)
    put("--month",month)
    put("--filter-by",filterBy)
    put("--filter",filter)
    put("--before",before)
    put("--after",after)
    if limit != 20 { put("--limit",String(limit)) }
    if let selections {
      for name in selections.keys.sorted() {
        if Self.switches.contains(name) { result.append(name) }
        else { put(name,selections[name]) }
      }
    }
    return result
  }
}

/// Request-local lookup. Compare opaque keys while streaming records through
/// the normal aggregate. Never send the reporter a private string to search for
/// and never build or persist a reversible identity table on the controller.
final class FleetToolFilters {
  let projection:FleetProjection
  let values:[String:String]
  private var memo = [String:[String:String]]()
  private var remaining = 1_048_576

  init(_ query:FleetToolQuery,key:[UInt8]) {
    projection = FleetProjection(query:query,key:key)
    values = query.selections ?? [:]
  }

  func identifier(_ section:String,_ value:String) throws -> String {
    if let known = memo[section]?[value] { return known }
    guard let token = try projection.secret(value,section:section) else { return "" }
    let size = value.utf8.count + 128
    if size <= remaining {
      remaining -= size
      memo[section,default:[:]][value] = token
    }
    return token
  }

  /// Each caller provides its own fixed list of local options. Model matching
  /// here is always exact, including when a local CLI also accepts substrings.
  func flags(_ allowed:[String]) -> [String] {
    allowed.flatMap { flag -> [String] in
      guard let value = values[flag] else { return [] }
      return FleetToolQuery.switches.contains(flag) ? [flag] : [flag,value]
    }
  }

  /// Resolve a process and its creation counter within a single local
  /// capture. A reused PID, missing birth time or stale key never selects
  /// an unrelated process. Zero cannot match any valid process in output().
  func resources(_ args:[String],now:Int) throws -> ObjectMap {
    var options = try ResourceOptions(args,now:now)
    let snapshot = try ResourceCapture.local(now:now,options:options)
    if let selected = values["--pid"] {
      options.pid = 0
      for row in snapshot.impact?.rows ?? [] {
        guard let born = row.born, born != 0 else { continue }
        if try identifier("process","\(row.id)/\(born)") == selected {
          options.pid = row.id
          break
        }
      }
    }
    return try snapshot.output(options,now:now)
  }
  var usage:[String] {
    var options = flags(["--provider","--account","--session","--helper"])
    if let model = values["--model"] { options += ["--exact-model",model] }
    return options
  }

  /// Some legacy report commands use the locally validated account key.
  /// Require a unique enabled match and refuse an unknown or stale ID.
  func account() throws -> [String] {
    guard let value = values["--account"] else { return [] }
    let indices = try sources.indices.filter { index in
      guard sources[index].enabled else { return false }
      return try identifier("account",keys[index]) == value
    }
    guard indices.count == 1, let index = indices.first, !keys[index].hasPrefix("--"),
          ProfileSettings.resolve(keys[index],in:sources) == index else { throw FleetTools.invalid }
    return ["--account",keys[index]]
  }

}
