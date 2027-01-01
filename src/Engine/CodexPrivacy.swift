import Foundation

/// A read-only summary of explicit base-file settings. Project files,
/// per-invocation options, profile overlays and managed requirements can all
/// change the effective policy. Nothing in a setting can select another file.
/// https://learn.chatgpt.com/docs/permissions
/// https://learn.chatgpt.com/docs/config-file/config-reference
/// https://learn.chatgpt.com/docs/agent-approvals-security
enum CodexPrivacy {
  typealias Fields = [String:String]
  private static let vocabulary:[String:Set<String>] = [
    "mode":["read-only","workspace-write","danger-full-access","custom","mixed","unknown"],
    "basis":["sandbox","builtin","named","mixed","unknown"],
    "base":["read-only","workspace","unknown"],
    "workspace":["read","write","deny","unknown"], "root":["read","write","deny","unknown"],
    "pathRules":["read","write","deny","mixed"], "denials":["present"], "pathWrites":["present"],
    "extraDirectories":["configured","empty","unknown"],
    "sandboxNetwork":["enabled","disabled","unknown"], "domains":["configured"],
    "proxy":["enabled","disabled","unknown"], "web":["disabled","cached","indexed","live","unknown"],
    "approval":["never","on-request","granular","legacy","unknown"],
    "reviewer":["user","auto_review","unknown"],
    "mcp":["configured","disabled"], MCPPackageReference.key:["exact","floating","unknown"],
    "plugins":["configured","disabled"],
    "apps":["enabled","disabled","unknown"], "legacyProfile":["present"],
    "history":["save-all","none","unknown"], "historyLimit":["configured","unknown"],
    "analytics":["enabled","disabled","unknown"], "feedback":["enabled","disabled","unknown"],
    "events":["none","configured","unknown"], "traces":["none","configured","unknown"],
    "metrics":["none","statsig","configured","unknown"],
    "prompts":["enabled","disabled","unknown"], "responses":["enabled","disabled","unknown"],
    "reviews":["enabled","disabled","unknown"], "hooks":["enabled","disabled","unknown"]
  ]
  static func capture(home:URL) -> Fields? {
    do {
      guard let data = try AIClientPreferences.read("codex",home:home) else { return ["status":"missing"] }
      return try project(data)
    } catch { return ["status":"unavailable"] }
  }

  static func allowed(_ fields:Fields) -> Bool {
    guard fields["status"] == "configured" else {
      return fields.count == 1 && ["missing","empty","unavailable"].contains(fields["status"] ?? "")
    }
    guard fields.count > 1, fields.count <= vocabulary.count+2, MCPPackageReference.valid("codex",fields),
          PrivacyRuleTargets.valid("codex",fields) else { return false }
    for (key,value) in fields where key != "status" && key != PrivacyRuleTargets.key {
      guard vocabulary[key]?.contains(value) == true else { return false }
    }
    let mode = fields["mode"]
    switch fields["basis"] {
    case nil: guard mode == nil else { return false }
    case "builtin","sandbox":
      guard ["read-only","workspace-write","danger-full-access"].contains(mode ?? "") else { return false }
    case "named": guard mode == "custom" else { return false }
    case "mixed": guard mode == "mixed" else { return false }
    case "unknown": guard mode == "unknown" else { return false }
    default: return false
    }
    if mode != "custom" {
      for key in ["base","workspace","root","pathRules","denials","pathWrites","domains"] where fields[key] != nil { return false }
      if mode != "workspace-write" || fields["basis"] != "sandbox" {
        guard fields["extraDirectories"] == nil, fields["sandboxNetwork"] == nil else { return false }
      }
    }
    if fields["pathWrites"] != nil && !["write","mixed"].contains(fields["pathRules"] ?? "") { return false }
    if fields["pathRules"] == "write" && fields["pathWrites"] == nil { return false }
    return true
  }
}

// This bounded reader recognizes a conservative subset of TOML. Consume every
// value, including unrelated arrays, inline tables, comments and multiline
// strings. A line in a string can never be treated as a setting. Unsupported
// syntax invalidates the observation. Only the final enum summary is retained.
struct CodexPolicyFile {
  enum Invalid:Error { case format }
  enum Value:Equatable {
    case text(String), boolean(Bool), roots(Bool), table, supplied, integer, other
    var text:String? { if case let .text(v) = self { return v }; return nil }
    var switchName:String {
      if case let .boolean(v) = self { return v ? "enabled":"disabled" }
      return "unknown"
    }
  }
  typealias Path = [String]
  private let input:[UInt8]
  // A second fixed-file reader may consume a value immediately using its
  // own allowlist. Never use the Codex mapping for another client's keys.
  var otherProjection:((Path,Value) -> Void)?
  private var pos = 0
  private(set) var values = [Path:Value]()
  private var launches = [String:MCPPackageReference.Launch]()
  private(set) var rootCategories = Set<PrivacyRuleTargets.Kind>()
  var packageReview:String? {
    MCPPackageReference.summarize(launches.values.compactMap { $0.reference })
  }
  private var sections = Set<Path>(), implied = Set<Path>()
  private var keys = Set<Path>()
  private var count = 0
  init(_ data:Data) throws {
    guard data.count <= 256*1024, let text = String(data:data,encoding:.utf8) else { throw Invalid.format }
    input = Array(text.replacingOccurrences(of:"\r\n",with:"\n").utf8)
    guard !input.contains(where:{ ($0 < 32 && ![9,10].contains($0)) || $0 == 127 }) else { throw Invalid.format }
  }
  private var byte:UInt8 { pos < input.count ? input[pos] : 0 }
  @discardableResult
  private mutating func take(_ c:UInt8) -> Bool {
    guard byte == c else { return false }
    pos += 1
    return true
  }
  private mutating func spaces() { while byte == 32 || byte == 9 { pos += 1 } }
  private mutating func lines() {
    repeat {
      spaces()
      if take(35) { while byte != 0 && byte != 10 { pos += 1 } }
    } while take(10)
  }
  private mutating func quoted(key:Bool) throws -> String? {
    let quote = byte
    pos += 1
    let multi = !key && pos+1 < input.count && input[pos] == quote && input[pos+1] == quote
    if multi { pos += 2 }
    var buffer = [UInt8]()
    while byte != 0 {
      if take(quote) {
        if !multi { return String(decoding:buffer,as:UTF8.self) }
        var n = 1
        while take(quote) { n += 1 }
        if n > 5 { throw Invalid.format }
        if n >= 3 { return nil }
        continue
      }
      if byte == 10 && !multi { throw Invalid.format }
      if quote == 34 && take(92) {
        guard byte != 0 else { throw Invalid.format }
        if multi && [9,10,32].contains(byte) {
          spaces()
          guard take(10) else { throw Invalid.format }
          continue
        }
        let escaped = byte
        pos += 1
        if escaped == 117 || escaped == 85 {
          let n = escaped == 117 ? 4 : 8
          guard pos+n <= input.count,
                input[pos..<(pos+n)].allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                let code = UInt32(String(decoding:input[pos..<(pos+n)],as:UTF8.self),radix:16),
                let scalar = Unicode.Scalar(code), code != 0 else { throw Invalid.format }
          pos += n
          if !multi { buffer += String(scalar).utf8 }
        } else {
          let escapes:[UInt8:UInt8] = [34:34,92:92,98:8,116:9,110:10,102:12,114:13]
          guard let value = escapes[escaped] else { throw Invalid.format }
          if !multi { buffer.append(value) }
        }
      } else {
        if !multi { buffer.append(byte) }
        pos += 1
      }
    }
    throw Invalid.format
  }
  private mutating func key() throws -> Path {
    var names = Path()
    repeat {
      spaces()
      let name:String
      if byte == 34 || byte == 39 {
        guard let value = try quoted(key:true) else { throw Invalid.format }
        name = value
      } else {
        let start = pos
        while (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
            || byte == 45 || byte == 95 { pos += 1 }
        guard start < pos else { throw Invalid.format }
        name = String(decoding:input[start..<pos],as:UTF8.self)
      }
      guard name.utf8.count <= 2048, names.count < 12 else { throw Invalid.format }
      names.append(name)
      spaces()
    } while take(46)
    return names
  }
  private mutating func value(_ path:Path?,depth:Int) throws -> Value {
    count += 1
    guard count <= 8192, depth <= 10 else { throw Invalid.format }
    spaces()
    if byte == 34 || byte == 39 {
      guard let text = try quoted(key:false) else { return .other }
      return .text(text)
    }
    if take(91) {
      var strings = true, any = false
      var prefix = [String]()
      let launch = path.flatMap { key -> String? in
        key.count == 3 && key.first == "mcp_servers" && key.last == "args" ? key[1]:nil
      }
      lines()
      while !take(93) {
        // Keep lists opaque except the separate reader's two known arrays
        // of rule tables. The synthetic component is never a user key.
        var element:Path?
        if otherProjection != nil, let path,
           path == ["permission","rules"] ||
             (path.first == "hooks" && (path.count == 2 || (path.count == 4 && path.last == "hooks"))) {
          element = path + ["\0\(pos)"]
        }
        let item = try value(element,depth:depth+1)
        if path == ["sandbox_workspace_write","writable_roots"],let selector = item.text {
          rootCategories.formUnion(PrivacyRuleTargets.matches(selector,write:true))
        }
        if launch != nil, prefix.count < 2 {
          if let arg = item.text, arg.utf8.count <= 256 { prefix.append(arg) }
          else { prefix.append("") }
        }
        strings = strings && item.text?.isEmpty == false
        any = true
        lines()
        if take(93) { break }
        guard take(44) else { throw Invalid.format }
        lines()
      }
      if let launch, strings {
        launches[launch,default:.init()].prefix = .init(prefix.first,prefix.dropFirst().first)
      }
      return strings ? .roots(any):.other
    }
    if take(123) {
      spaces()
      if take(125) { return .table }
      var seen = Set<Path>()
      repeat {
        let sub = try key()
        guard seen.insert(sub).inserted, take(61) else { throw Invalid.format }
        if let path { try assignment(path + sub,depth:depth+1) }
        else { _ = try value(nil,depth:depth+1) }
        spaces()
        if take(125) { return .table }
      } while take(44)
      throw Invalid.format
    }
    let start = pos
    while ![0,9,10,32,35,44,93,125].contains(byte) { pos += 1 }
    guard pos > start, pos-start <= 100 else { throw Invalid.format }
    let literal = String(decoding:input[start..<pos],as:UTF8.self)
    if literal == "true" || literal == "false" { return .boolean(literal == "true") }
    guard literal.range(of:#"\A[+-]?(?:0|[1-9](?:_?[0-9])*)(?:\.[0-9](?:_?[0-9])*)?(?:[eE][+-]?[0-9](?:_?[0-9])*)?\z"#,
                        options:.regularExpression) != nil else { throw Invalid.format }
    return UInt64(literal.replacingOccurrences(of:"_",with:"")) == nil ? .other:.integer
  }
  private mutating func reserve(_ path:Path) throws {
    guard path.count <= 16, !keys.contains(path), !sections.contains(path) else { throw Invalid.format }
    for n in 1..<path.count {
      let prefix = Array(path.prefix(n))
      guard !keys.contains(prefix) else { throw Invalid.format }
      implied.insert(prefix)
    }
  }
  private mutating func assignment(_ path:Path,depth:Int) throws {
    try reserve(path)
    guard !implied.contains(path) else { throw Invalid.format }
    let result = try value(path,depth:depth)
    keys.insert(path)
    if path.count == 3, path[0] == "mcp_servers" {
      let name = path[1]
      switch path[2] {
      case "command": launches[name,default:.init()].runner = MCPPackageReference.Runner(result.text)
      case "enabled": launches[name,default:.init()].disabled = result != .boolean(true)
      case "url": launches[name,default:.init()].remote = true
      default: break
      }
      guard launches.count <= 128 else { throw Invalid.format }
    }
    if let otherProjection { otherProjection(path,result); return }
    // Do not keep unrelated values, endpoint URLs, integration commands,
    // headers, environment variables or arbitrary helper text.
    guard let top = path.first else { return }
    let flag = result.switchName == "unknown" ? Value.other:result
    func known(_ set:[String]) -> Value {
      guard let text = result.text, set.contains(text) else { return .other }
      return result
    }
    switch top {
    case "sandbox_mode" where path.count == 1:
      values[path] = known(["read-only","workspace-write","danger-full-access"])
    case "approval_policy":
      values[path] = path.count == 1 ? known(["on-request","never","untrusted","on-failure"]):flag
    case "approvals_reviewer" where path.count == 1: values[path] = known(["user","auto_review"])
    case "web_search" where path.count == 1: values[path] = known(["disabled","cached","indexed","live"])
    case "default_permissions" where path.count == 1:
      values[path] = (result.text?.utf8.count ?? Int.max) <= 128 ? result:.other
    case "profile","profiles": values[[top]] = .supplied
    case "features" where path.count == 2 && ["apps","network_proxy","hooks"].contains(path[1]): values[path] = flag
    case "analytics","feedback": if path.count == 2 && path[1] == "enabled" { values[path] = flag }
    case "history" where path.count == 2:
      if path[1] == "persistence" { values[path] = known(["save-all","none"]) }
      if path[1] == "max_bytes" { values[path] = result == .integer ? .integer:.other }
    case "sandbox_workspace_write":
      if path == [top,"writable_roots"], case .roots = result { values[path] = result }
      else { values[path] = flag }
    case "permissions" where path.count >= 3:
      switch path[2] {
      case "extends": values[path] = known([":read-only",":workspace"])
      case "workspace_roots": values[path] = flag
      case "filesystem": values[path] = result == .table ? .table:known(["read","write","deny"])
      case "network" where path.count >= 4:
        if path[3] == "enabled" { values[path] = flag }
        if path[3] == "domains" { values[path] = known(["allow","deny"]) }
      default: break
      }
    case "otel":
      guard path.count >= 2 else { break }
      if ["exporter","trace_exporter","metrics_exporter"].contains(path[1]) {
        if path.count == 2 { values[path] = known(["none","otlp-http","otlp-grpc","statsig"]) }
        if path.count == 4, path[3] == "endpoint", result.text?.isEmpty == false { values[path] = .supplied }
      } else if path.count == 2 && ["log_user_prompt","log_agent_responses","log_guardian_assessments"].contains(path[1]) {
        values[path] = flag
      }
    case "plugins","mcp_servers":
      if path.count == 3, path[2] == "enabled", case .boolean = result { values[path] = result }
      else if path.count == 3, ["command","url"].contains(path[2]), result.text?.isEmpty == false {
        values[path] = .supplied
      }
    default: break
    }
  }
  mutating func parse() throws {
    var section = Path()
    lines()
    while byte != 0 {
      guard keys.count + sections.count < 4096 else { throw Invalid.format }
      if take(91) {
        let array = take(91)
        section = try key()
        guard take(93), !array || take(93) else { throw Invalid.format }
        if array {
          // Lists of hook or skill configurations cannot define base policy.
          guard ["hooks","skills","agents"].contains(section.first ?? "") ||
                  (otherProjection != nil && section == ["permission","rules"]) else { throw Invalid.format }
          section.append("\0\(pos)")
        }
        try reserve(section)
        sections.insert(section)
      } else {
        let path = try key()
        guard take(61) else { throw Invalid.format }
        try assignment(section+path,depth:0)
      }
      spaces()
      guard byte == 0 || byte == 10 || byte == 35 else { throw Invalid.format }
      lines()
    }
  }
}

extension CodexPrivacy {
  private typealias Value = CodexPolicyFile.Value
  private typealias Settings = [[String]:Value]

  static func project(_ data:Data) throws -> Fields {
    var parser = try CodexPolicyFile(data)
    try parser.parse()
    let saved = parser.values
    var result = Fields()
    func choice(_ name:String,_ key:[String]) {
      guard let entry = saved[key] else { return }
      if let text = entry.text, vocabulary[name]?.contains(text) == true { result[name] = text }
      else { result[name] = "unknown" }
    }
    result["apps"] = saved[["features","apps"]]?.switchName
    result["hooks"] = saved[["features","hooks"]]?.switchName
    result["proxy"] = saved[["features","network_proxy"]]?.switchName
    choice("web",["web_search"])
    choice("reviewer",["approvals_reviewer"])
    choice("history",["history","persistence"])
    if let limit = saved[["history","max_bytes"]] { result["historyLimit"] = limit == .integer ? "configured":"unknown" }
    for (key,field) in [("analytics",["analytics","enabled"]),("feedback",["feedback","enabled"]),
                        ("prompts",["otel","log_user_prompt"]),("responses",["otel","log_agent_responses"]),
                        ("reviews",["otel","log_guardian_assessments"])] {
      result[key] = saved[field]?.switchName
    }
    for (key,name) in [("events","exporter"),("traces","trace_exporter"),("metrics","metrics_exporter")] {
      let prefix = ["otel",name]
      let backends = ["otlp-http","otlp-grpc"]
      let configured = backends.filter { saved[prefix + [$0,"endpoint"]] == .supplied }
      if !configured.isEmpty {
        result[key] = configured.count == 1 ? "configured":"unknown"
      } else if let entry = saved[prefix] {
        if entry.text == "none" { result[key] = "none" }
        else if entry.text == "statsig" && key == "metrics" { result[key] = "statsig" }
        else if backends.contains(entry.text ?? "") { result[key] = "configured" }
        else { result[key] = "unknown" }
      }
    }
    for (key,name) in [("mcp","mcp_servers"),("plugins","plugins")] {
      let names = Set(saved.keys.compactMap { $0.count == 3 && $0[0] == name ? $0[1]:nil })
      if !names.isEmpty {
        result[key] = names.allSatisfy { saved[[name,$0,"enabled"]] == .boolean(false) } ? "disabled":"configured"
      }
    }

    result[MCPPackageReference.key] = parser.packageReview
    let prompts = saved.filter { $0.key.count == 3 && $0.key.prefix(2).elementsEqual(["approval_policy","granular"]) }
    if !prompts.isEmpty {
      let types = ["sandbox_approval","rules","mcp_elicitations","request_permissions","skill_approval"]
      result["approval"] = prompts.allSatisfy { types.contains($0.key[2]) && $0.value.switchName != "unknown" }
        ? "granular":"unknown"
    } else if let policy = saved[["approval_policy"]] {
      switch policy.text {
      case "on-request": result["approval"] = "on-request"
      case "never": result["approval"] = "never"
      case "untrusted","on-failure": result["approval"] = "legacy"
      default: result["approval"] = "unknown"
      }
    }
    if saved.keys.contains(where:{ ["profiles","profile"].contains($0.first ?? "") }) {
      result["legacyProfile"] = "present"
    }
    try filePolicy(saved,into:&result)
    if result["mode"] == "workspace-write",result["extraDirectories"] == "configured" {
      PrivacyRuleTargets.merge(parser.rootCategories,into:&result)
    }
    if result.isEmpty { return ["status":"empty"] }
    result["status"] = "configured"
    guard allowed(result) else { throw CodexPolicyFile.Invalid.format }
    return result
  }

  private static func filePolicy(_ saved:Settings,into result:inout Fields) throws {
    let sandbox = saved[["sandbox_mode"]]
    let extra = saved.keys.contains { $0.first == "sandbox_workspace_write" }
    let profile = saved[["default_permissions"]]
    guard profile != nil || sandbox != nil || extra else { return }
    if profile != nil && (sandbox != nil || extra) {
      result["mode"] = "mixed"
      result["basis"] = "mixed"
      return
    }
    result["mode"] = "unknown"
    result["basis"] = "unknown"
    if let sandbox {
      guard let text = sandbox.text, ["read-only","workspace-write","danger-full-access"].contains(text) else { return }
      result["basis"] = "sandbox"
      result["mode"] = text
      guard text == "workspace-write" else { return }
      result["sandboxNetwork"] = saved[["sandbox_workspace_write","network_access"]]?.switchName
      if let roots = saved[["sandbox_workspace_write","writable_roots"]] {
        if case let .roots(any) = roots { result["extraDirectories"] = any ? "configured":"empty" }
        else { result["extraDirectories"] = "unknown" }
      }
      return
    }
    guard let name = profile?.text else { return }
    let builtins = [":read-only":"read-only",":workspace":"workspace-write",":danger-full-access":"danger-full-access"]
    if let mode = builtins[name] {
      result["basis"] = "builtin"
      result["mode"] = mode
      return
    }
    guard name.range(of:#"\A[A-Za-z0-9_.-]{1,128}\z"#,options:.regularExpression) != nil else { return }
    let rules = saved.filter { $0.key.count >= 3 && $0.key[0] == "permissions" && $0.key[1] == name }
    guard !rules.isEmpty else { return }
    result["basis"] = "named"
    result["mode"] = "custom"
    var pathRules = Set<String>()
    for (key,entry) in rules {
      switch key[2] {
      case "extends" where key.count == 3:
        switch entry.text {
        case ":read-only": result["base"] = "read-only"
        case ":workspace": result["base"] = "workspace"
        default: result["base"] = "unknown"
        }
      case "workspace_roots" where key.count == 4:
        guard entry.switchName != "unknown" else { throw CodexPolicyFile.Invalid.format }
        if entry == .boolean(true) {
          result["extraDirectories"] = "configured"
          PrivacyRuleTargets.merge(PrivacyRuleTargets.matches(key[3],write:true),into:&result)
        }
      case "network" where key.count >= 4:
        if key[3] == "enabled" && key.count == 4 { result["sandboxNetwork"] = entry.switchName }
        if key[3] == "domains" && key.count == 5, ["allow","deny"].contains(entry.text ?? "") {
          result["domains"] = "configured"
        }
      case "filesystem" where key.count >= 4:
        if entry == .table || key[3] == "glob_scan_max_depth" { continue }
        guard let permission = entry.text, ["read","write","deny"].contains(permission),
              key.count == 4 || key.count == 5 else { throw CodexPolicyFile.Invalid.format }
        if permission == "deny" { result["denials"] = "present" }
        if key.count == 4 || key[4] == "." {
          if key[3] == ":workspace_roots" { result["workspace"] = permission; continue }
          if key[3] == ":root" { result["root"] = permission; continue }
        }
        if permission == "write" { result["pathWrites"] = "present" }
        if permission != "deny" {
          let selector = key.dropFirst(3).joined(separator:"/")
          PrivacyRuleTargets.merge(PrivacyRuleTargets.matches(selector,write:permission == "write"),into:&result)
        }
        pathRules.insert(permission)
      default: break
      }
    }
    if !pathRules.isEmpty { result["pathRules"] = pathRules.count == 1 ? pathRules.first:"mixed" }
  }
}

extension CodexPrivacy {
  /// Localized descriptions are regenerated by the viewer from fixed choices.
  /// No filenames, profile names, commands, server addresses or free text.
  static func rows(_ fields:Fields) -> [ObjectMap] {
    guard allowed(fields) else { return [] }
    var rows = [ObjectMap]()
    func add(_ title:String,_ value:String,_ note:String,_ state:String = "info") {
      rows.append(["title":title,"value":value,"note":note,"state":state])
    }
    switch fields["status"] {
    case "unavailable":
      add("Codex settings","Unavailable","The saved settings could not be read or interpreted safely. Live access is unknown.","unknown")
      return rows
    case "missing":
      add("Codex settings","No base file found","Codex may use another location, default settings or managed policies.","unknown")
      return rows
    case "empty":
      add("Codex settings","No supported settings found","This base file has no explicit settings for the checks below.","unknown")
      return rows
    default: break
    }
    if fields["legacyProfile"] != nil {
      add("Configuration profiles","Older profile syntax","Current clients use separate profile files. This check leaves those files untouched.","unknown")
    }
    let scope = fields["basis"] == "builtin" ? "Built-in profile":"Saved sandbox"
    switch fields["mode"] {
    case "read-only": add("File access","Read only","\(scope). Local commands can read files beyond the project. This setting allows no edits.","limited")
    case "workspace-write":
      add("File access","Workspace writes","\(scope). Commands can edit workspace files and usually temporary files. Reads may extend outside the workspace.","info")
    case "danger-full-access":
      add("File access","No sandbox limit","The saved setting removes local file and command network restrictions. Operating system and managed policies can still apply.","review")
    case "mixed":
      add("File access","Mixed permission settings","Both sandbox and permission profile settings appear. Managed policy can affect which applies.","unknown")
    case "custom":
      let base = ["workspace":"Workspace base","read-only":"Read-only base","unknown":"Other inheritance"][fields["base"] ?? ""]
      add("File access",base ?? "Custom profile","Only explicit rules in the selected profile are shown. Inherited and more specific rules can change the result.",base == "Other inheritance" ? "unknown":"info")
      let choices = ["read":"Read","write":"Write","deny":"Deny"]
      for (key,label) in [("workspace","Workspace rule"),("root","Filesystem root rule")] {
        guard let permission = fields[key] else { continue }
        add(label,choices[permission] ?? "Unknown",
            key == "root" ? "A root rule can apply outside the workspace. More specific rules may override it.":"This rule covers the profile’s workspace roots.",
            permission == "write" && key == "root" ? "review" : permission == "unknown" ? "unknown":"info")
      }
      if let rule = fields["pathRules"] {
        let writes = fields["pathWrites"] != nil
        add("Other file rules",writes ? "Includes writes":choices[rule] ?? "Mixed",
            "Specific rules may reach outside the project. " + (fields["denials"] != nil ? "Deny rules are also saved.":"Paths stay private."),
            writes ? "review":"info")
      }
    case "unknown": add("File access","Unresolved settings","The saved file does not identify a supported policy for these rules.","unknown")
    default: break
    }
    if let extra = fields["extraDirectories"] {
      let label = ["configured":"Additional roots","empty":"Empty list"][extra] ?? "Unknown"
      add("Additional directories",label,"Paths stay private. Extra roots can extend the scope of workspace rules.",
          extra == "configured" ? "review":extra == "empty" ? "info":"unknown")
    }
    func flag(_ key:String) -> String {
      ["enabled":"On","disabled":"Off","configured":"Configured","none":"Off","statsig":"Built-in"][fields[key] ?? ""] ?? "Unknown"
    }
    func group(_ items:[(String,String)]) -> String {
      items.compactMap { key,label in fields[key] == nil ? nil : label + " " + flag(key) }.joined(separator:" · ")
    }
    if let net = fields["sandboxNetwork"] {
      add("Command network",flag("sandboxNetwork"),"Command traffic is separate from searches, integrations and model requests.",
          net == "enabled" ? "review":net == "disabled" ? "limited":"unknown")
    } else if let mode = fields["mode"], mode != "danger-full-access" {
      add("Command network","Unknown","No explicit network setting could be attributed to this policy.","unknown")
    }
    if fields["domains"] != nil || fields["proxy"] != nil {
      var labels = [String]()
      if fields["domains"] != nil { labels.append("Domain rules saved") }
      if fields["proxy"] != nil { labels.append("Proxy " + flag("proxy")) }
      let label = labels.joined(separator:" · ")
      add("Command network proxy",label,"Domain rules require an active proxy. This check cannot verify enforcement or destinations.","unknown")
    }
    if let search = fields["web"] {
      let choice = ["disabled":"Off","cached":"Cached results","indexed":"Index-gated access","live":"Live search"]
      add("Web search",choice[search] ?? "Unknown","Cached mode uses indexed results. Index-gated and live modes can reach external sources.",
          ["indexed","live"].contains(search) ? "review":search == "unknown" ? "unknown":"info")
    }
    switch fields["approval"] {
    case "never": add("Approval prompts","Never ask","Commands outside the allowed scope can still fail. This policy does not grant broader access.","review")
    case "on-request": add("Approval prompts","On request","Codex can ask for approval when needed. Allowed commands can run without a prompt.","ask")
    case "granular": add("Approval prompts","By request type","Individual categories can permit or reject prompts. Check the client for the active rules.","ask")
    case "legacy": add("Approval prompts","Older setting","Current clients may reject this saved approval mode. Review the configuration.","unknown")
    case "unknown": add("Approval prompts","Unknown","The saved approval policy could not be interpreted.","unknown")
    default: break
    }
    if let role = fields["reviewer"] {
      add("Reviewer",["user":"You","auto_review":"Automatic review"][role] ?? "Unknown",
          "Saved reviewer for eligible approval requests. This does not establish who approved any action.",
          role == "auto_review" ? "review":role == "user" ? "ask":"unknown")
    }
    let tools = group([("mcp","MCP servers"),("plugins","Plugins"),("apps","Apps"),("hooks","Hooks")])
    if let code = fields[MCPPackageReference.key],let reference = MCPPackageReference(rawValue:code) {
      rows.append(reference.row)
    }
    if !tools.isEmpty {
      add("Integrations",tools,"Only explicit entries are shown. A configured integration may be inactive. No connection was tested.","info")
    }
    if fields["history"] != nil || fields["historyLimit"] != nil {
      let label = ["save-all":"Save entries","none":"Saving off"][fields["history"] ?? ""] ?? "Saving unknown"
      let limit = fields["historyLimit"] == "configured" ? " · Size cap set":""
      add("Local history",label + limit,"Applies to the local history file. Session data and other logs can be stored separately.")
    }
    let reports = group([("analytics","Analytics"),("feedback","Feedback")])
    if !reports.isEmpty {
      add("Client reporting",reports,"Turning off built-in analytics does not disable separate telemetry exporters. Feedback allows a manual submission.")
    }
    let exports = group([("events","Events"),("metrics","Metrics"),("traces","Traces")])
    if !exports.isEmpty {
      add("Telemetry exporters",exports,"Built-in metrics follow the analytics setting. This check cannot confirm delivery.",
          ["events","metrics","traces"].contains { fields[$0] == "configured" } ? "review":"info")
    }
    let text = group([("prompts","Prompts"),("responses","Responses"),("reviews","Approval reviews")])
    if !text.isEmpty {
      add("Text in telemetry",text,"An enabled log exporter may include this sensitive content. This check reads no history or log entries.",
          ["prompts","responses","reviews"].contains { fields[$0] == "enabled" } ? "review":"info")
    }
    return rows
  }
}
