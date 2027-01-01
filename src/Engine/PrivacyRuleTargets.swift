import Foundation

/// Names in explicit, supported policy selectors only. Never expand a path,
/// follow a link, open a target, or interpret a shell command. No path or
/// setting value is retained. A match describes possible access only.
enum PrivacyRuleTargets {
  static let key = "ruleTargets"
  static let clients = ["claude","gemini","codex"]
  enum Kind:String,CaseIterable {
    case credentials, browser, keychain, environment, startup, trust, hosts, agentSettings, monitor
    var label:String {
      switch self {
      case .credentials: return "SSH or cloud configuration"
      case .browser: return "Browser cookie storage"
      case .keychain: return "Keychain storage"
      case .environment: return "Environment files"
      case .startup: return "Startup configuration"
      case .trust: return "Certificate trust settings"
      case .hosts: return "Hosts file"
      case .agentSettings: return "AI tool settings"
      case .monitor: return "AgentMeter files"
      }
    }
  }

  static func matches(_ selector:String,write:Bool) -> Set<Kind> {
    guard (1...4096).contains(selector.utf8.count), !selector.contains("://") else { return [] }
    let path = selector.lowercased().replacingOccurrences(of:"\\",with:"/")
    let parts = path.split(separator:"/").map(String.init)
    guard !parts.contains(".."),let last = parts.last else { return [] }
    let names = Set(parts)
    var result = Set<Kind>()
    if !names.isDisjoint(with:[".ssh",".aws",".azure"]) || path.contains("/.config/gcloud/") {
      result.insert(.credentials)
    }
    if last == "cookies.sqlite" || last == "cookies.binarycookies" ||
        (last == "cookies" && !names.isDisjoint(with:["network","google","chromium","chrome","edge"])) {
      result.insert(.browser)
    }
    if names.contains("keychains") || last.hasSuffix(".keychain-db") { result.insert(.keychain) }
    if last == ".env" || last == "*.env" || (last.hasPrefix(".env.") &&
        ![".env.example",".env.sample",".env.template"].contains(last)) { result.insert(.environment) }
    guard write else { return result }
    if !names.isDisjoint(with:["launchagents","launchdaemons","autostart","crontab","cron.d"]) ||
        path.contains("/start menu/programs/startup") || path.contains("/systemd/user/") ||
        path.contains("/systemd/system/") { result.insert(.startup) }
    if !names.isDisjoint(with:["ca-certificates","ca-trust","trustsettings"]) { result.insert(.trust) }
    if last == "hosts" && parts.dropLast().last == "etc" { result.insert(.hosts) }
    if last == ".claude.json" || last == ".mcp.json" ||
        (!names.isDisjoint(with:[".codex",".claude",".gemini",".grok"]) &&
         ["config.toml","settings.json","settings.local.json"].contains(last)) { result.insert(.agentSettings) }
    if !names.isDisjoint(with:["agentmeter","agentmeter.app","agentmeter.exe","agentmeterdesktop.exe",
                               "io.github.kit3713.agentmeter"]) { result.insert(.monitor) }
    return result
  }

  static func merge(_ kinds:Set<Kind>,into fields:inout [String:String]) {
    guard !kinds.isEmpty else { return }
    let present = fields[key].flatMap(decode) ?? []
    fields[key] = present.union(kinds).map(\.rawValue).sorted().joined(separator:",")
  }

  static func decode(_ value:String) -> Set<Kind>? {
    guard (1...128).contains(value.utf8.count) else { return nil }
    let kinds = Set(value.split(separator:",").compactMap { Kind(rawValue:String($0)) })
    guard !kinds.isEmpty,kinds.map(\.rawValue).sorted().joined(separator:",") == value else { return nil }
    return kinds
  }

  static func valid(_ id:String,_ fields:[String:String]) -> Bool {
    guard let encoded = fields[key] else { return true }
    guard clients.contains(id),fields["status"] == "configured",let kinds = decode(encoded) else { return false }
    let read = id == "codex" ? ["read","mixed"].contains(fields["pathRules"] ?? "") :
      fields["read"]?.split(separator:"+").contains("allow") == true
    let write = id == "codex" ? fields["pathWrites"] != nil || fields["extraDirectories"] == "configured" :
      fields["edit"]?.split(separator:"+").contains("allow") == true || fields["sandboxPaths"] == "listed"
    if write { return true }
    return read && kinds.isSubset(of:[.credentials,.browser,.environment,.keychain])
  }

  static func review(_ id:String,fields:[String:String]) -> [ObjectMap] {
    var rows = [ObjectMap]()
    if let value = fields[key],valid(id,fields),let kinds = decode(value) {
      for kind in Kind.allCases where kinds.contains(kind) {
        rows.append(AIPrivacyReport.row(kind.label,"Named by a saved rule",
          "Check the matching allow or filesystem rule and its exceptions. A selector can match an example or an unrelated file. No target was opened and no access is confirmed.","review"))
      }
    }
    let unattended = fields["approval"] == "never" || fields["mode"] == "bypass"
    let broad = fields["mode"] == "danger-full-access" || fields["root"] == "write" || fields["sandbox"] == "off"
    if unattended && broad && fields["bypass"] != "blocked" && fields["bypass"] != "on" {
      rows.append(AIPrivacyReport.row("Command safeguards","Broad scope with fewer prompts",
        "Review the saved sandbox and approval choices together. Confirm the active project policy before running an unfamiliar task.","review"))
    }
    let content = ["promptLogging","replyLogging","toolContent"].contains { fields[$0] == "on" } ||
      ["prompts","responses","reviews"].contains { fields[$0] == "enabled" }
    if content && (fields["telemetry"] == "on" || fields["events"] == "configured" || fields["traces"] == "configured") {
      rows.append(AIPrivacyReport.row("Sensitive logging","Text and telemetry enabled",
        "Review which text the client logs and where those logs go. Saved switches cannot establish that data was sent.","review"))
    }
    return rows
  }
}
