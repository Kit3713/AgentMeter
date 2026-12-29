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
    case .analytics,.analyticsCosts:
      return usage.merging(["--agent":[],"--project":[],"--task":[],
                            "--hour":(0...23).map(String.init),"--weekday":(1...7).map(String.init)]) { a,_ in a }
    case .query,.queryCosts:
      return usage.merging(["--left":[],"--right":[]]) { a,_ in a }
    case .models: return usage
    case .agents: return ["--account":[],"--session":[],"--model":[]]
    case .quotas: return ["--account":[]]
    case .accounts: return ["--account":[],"--provider":["codex","claude"]]
    case .helpers: return ["--account":[],"--session":[]]
    case .tree: return ["--root":[],"--account":[],"--state":["busy","recent","waiting","finished","unknown"]]
    case .impactLive,.diskLive:
      return ["--scope":["direct","children","local","all"],"--sort":["cpu","ram","read","write","gpu"],
              "--provider":["codex","claude","antigravity","grok","cursor","opencode","windsurf","gemini",
                            "chatgpt","ollama","lmstudio","llama.cpp","mlx","vllm","localai","koboldcpp","gpt4all"]]
    case .lab,.compare:
      var values = ["--runtime":LabEvidence.runtimes,"--state":["cold","warm"],"--account":[],"--model":[]]
      if self == .compare { values["--vary"] = ["runtime","model"] }
      return values
    default: return [:]
    }
  }
}

extension FleetToolQuery {
  var pair:Bool { selections?["--left"] != nil }
  var modelComparison:Bool { selections?["--vary"] == "model" }
  static func runtimeVersion(_ value:String) -> Bool {
    value.utf8.count <= 23 && value.range(of:#"\A[0-9]{1,5}(?:\.[0-9]{1,5}){1,3}\z"#,options:.regularExpression) != nil
  }
  var validSelections:Bool {
    guard let selections else { return true }
    let options = name.filterOptions
    guard !selections.isEmpty, selections.count <= options.count else { return false }
    for (field,value) in selections {
      guard let choices = options[field],
            choices.isEmpty ? FleetID.valid(value) : choices.contains(value) else { return false }
    }
    if name == .accounts && selections.count > 1 { return false }
    if pair || selections["--right"] != nil {
      guard let left = selections["--left"], let right = selections["--right"], left != right,
            ["model","provider-model","account-model"].contains(by ?? ""),
            metric == name.metrics.first else { return false }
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
      for name in selections.keys.sorted() { put(name,selections[name]) }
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
      return [flag,value]
    }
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

  func sessions(_ input:ObjectMap) throws -> ObjectMap {
    guard !values.isEmpty else { return input }
    let rows = try (input["sessions"] as? [ObjectMap] ?? []).filter { row in
      for (name,field) in [("session","id"),("account","key"),("model","model")] {
        if let expected = values["--"+name] {
          guard let value = row[field] as? String, try identifier(name,value) == expected else { return false }
        }
      }
      return true
    }
    var result = input
    result["sessions"] = rows
    result["matches"] = rows.count
    return result
  }
}
