import Foundation
import AgentMeterCore

/// Fixed inventory fields only. A Fleet request can never direct a reporter
/// to a website, package manager, executable or file of the caller's choice.
enum DeveloperDiagnostics {
  static let help = """
    agentmeter doctor [--machine HOST] [--refresh [--tool ID] | --inspect] [--json]
    agentmeter doctor [--machine HOST] --privacy [--inspect] [--json]
    agentmeter doctor [--machine HOST] --defer ID --version VERSION [--apply] [--json]
    agentmeter doctor [--machine HOST] --restore ID --version VERSION [--apply] [--json]
    Review developer tools, GPU support, recent counters and observation coverage.
    Reads local metadata and existing Fleet receipts. A refresh checks public
    versions on GitHub, npm, PyPI, Homebrew, Microsoft, Google, Cursor, Grok and LM Studio.
    This check does not install software.
    A selected reporter needs an Insights grant to supply its software inventory.
    Public checks run on the controller and never send your version list.
    Use --inspect to recheck the inventory without asking publishers.
    On macOS this can read a signed Antigravity CLI version in isolation.
    A remote version probe requires administrator, Insights and tool updates.
    Use --privacy to review saved AI rules, recent activity and request counts.
    Remote detail needs insights and ai-privacy access on 0.9.2 or newer.
    See the update command for Update Center and release IDs. Set aside a version
    for 24 hours with --defer or bring it back with --restore.
    """
  static let legacyTools = ["claude","codex","gemini","ollama","llama.cpp","lmstudio","vllm","mlx-lm"]
  static let tools = legacyTools + ["agy","grok","antigravity","antigravity-ide","chatgpt","codex-desktop",
                                   "claude-desktop","gemini-desktop","cursor","windsurf","zed","vscode",
                                   "gpt4all","opencode","copilot"]
  static let names = ["claude":"Claude Code","codex":"Codex CLI","gemini":"Gemini CLI","ollama":"Ollama",
                      "llama.cpp":"llama.cpp","lmstudio":"LM Studio","vllm":"vLLM","mlx-lm":"MLX LM",
                      "agy":"Antigravity CLI","grok":"Grok CLI","antigravity":"Antigravity",
                      "antigravity-ide":"Antigravity IDE","chatgpt":"ChatGPT","codex-desktop":"Codex Desktop",
                      "claude-desktop":"Claude Desktop","gemini-desktop":"Gemini Desktop","cursor":"Cursor",
                      "windsurf":"Windsurf","zed":"Zed","vscode":"Visual Studio Code",
                      "gpt4all":"GPT4All","opencode":"OpenCode","copilot":"GitHub Copilot CLI"]
  static let fields:Set<String> = ["schema","asOf","platform","version","tools","system","counters"]
  static let sizes:Set<String> = ["physicalBytes","availableBytes","swapBytes","diskAvailable","diskCapacity"]
  static let metrics:Set<String> = ["systemCPUPercent","systemGPUPercent"]
  static func safeVersion(_ s:String) -> Bool {
    s.utf8.count <= 44 && s.range(of:#"\A[bv]?[0-9]{1,9}(?:\.[0-9]{1,9}){0,3}(?:-(?:rc|alpha|beta|dev|preview)\.?[0-9]{0,6})?\z"#,
                              options:.regularExpression) != nil
  }
  static func validInstallation(_ id:String,_ value:String) -> Bool {
    tools.contains(id) && (safeVersion(value) || (["agy","grok"].contains(id) && value == "Unknown"))
  }
  static func capture(now:Int,privacyWatch:Bool = false,observer:(AIObserverCoverage.Sample) -> Void = { _ in }) -> ObjectMap {
    var row:ObjectMap = ["schema":1,"asOf":now,"platform":FleetInspection.platformName,"version":AM_VERSION]
    var observed = ObjectMap()
    var versions = [String:String]()
    if !StorageDevices.isolated {
      if !privacyWatch,let capacity = StorageDevices.systemCapacity() {
        observed["diskAvailable"] = capacity.available
        observed["diskCapacity"] = capacity.total
      }
      versions = DeveloperTools.installed()
      if !privacyWatch { row["system"] = DeveloperSystem.read(now:now).json }
    }
    if let saved = ResourceCapture.savedObservation(at:now), (now-90...now+5).contains(saved.impact.load.t) {
      let load = saved.impact.load
      observer(.init(saved.impact,source:saved.source))
      observed["observed"] = load.t
      if load.physical > 0 { observed["physicalBytes"] = load.physical }
      observed["availableBytes"] = load.availableMemory
      observed["swapBytes"] = load.swap
      observed["systemCPUPercent"] = MachineReport.cpu(load.systemCPU)
      observed["systemGPUPercent"] = MachineReport.cpu(load.systemGPUPercent)
    } else { observer(.unavailable) }
    row["tools"] = versions.filter { validInstallation($0.key,$0.value) }
    row["counters"] = observed
    return row
  }

  static func checked(_ raw:Any?,at now:Int) -> ObjectMap? {
    guard let doc = raw as? ObjectMap, Set(doc.keys).isSubset(of:fields),
          QuotaPolicy.number(doc["schema"]) as? Int == 1, (1...4_102_444_800).contains(now),
          let t = QuotaPolicy.number(doc["asOf"]) as? Int, (now-90...now+5).contains(t),
          let platform = doc["platform"] as? String, ["macOS","Linux","Windows"].contains(platform),
          let version = doc["version"] as? String, FleetID.validVersion(version),
          let versions = doc["tools"] as? [String:String],
          versions.allSatisfy({ validInstallation($0.key,$0.value) }),
          let info = doc["counters"] as? ObjectMap else { return nil }
    for (key,value) in info {
      guard let n = QuotaPolicy.number(value) else { return nil }
      if key == "observed" {
        guard let stamp = n as? Int, (t-90...t+5).contains(stamp) else { return nil }
      } else if sizes.contains(key) {
        guard n as? Int != nil, (0...1_000_000_000_000_000).contains(n.doubleValue) else { return nil }
      } else if !metrics.contains(key) || !(0...100).contains(n.doubleValue) { return nil }
    }
    for (available,capacity) in [("diskAvailable","diskCapacity"),("availableBytes","physicalBytes")] {
      if let free = info[available] as? Int, let total = info[capacity] as? Int, free > total { return nil }
    }
    if let inventory = doc["system"] {
      guard let system = DeveloperSystem.checked(inventory), system.platform == platform, system.valid(at:t) else { return nil }
    }
    return doc
  }

  static func display(_ value:ObjectMap,now:Int) -> ObjectMap {
    render(value,now:now,catalog:[:])
  }
  static func render(_ value:ObjectMap,now:Int,catalog:[String:String]) -> ObjectMap {
    let installed = value["tools"] as? [String:String] ?? [:]
    let counters = value["counters"] as? ObjectMap ?? [:]
    var rows = [ObjectMap]()
    func add(_ section:String,_ title:String,_ measurement:String,_ note:String,_ state:String = "info") {
      rows.append(["section":section,"title":title,"value":measurement,"note":note,"state":state])
    }
    var updates = 0
    func compare(_ key:String,_ name:String,_ version:String) {
      let section = key == "agentmeter" ? "AgentMeter" : "AI tools"
      guard version != "Unknown" else {
        add(section,name,version,"The launcher is present. An installed version is required for comparison.","unknown")
        return
      }
      guard let lookup = ReleaseCatalog.channel(key,installed:version,doctor:value) else {
        add(section,name,version,"Use the installed CLI’s own release channel.","unknown")
        return
      }
      guard let latest = catalog[lookup],
            ReleaseCatalog.GrokChannel(rawValue:lookup)?.accepts(latest) != false else {
        add(section,name,version,"No recent release check", "unknown")
        return
      }
      guard let order = ReleaseVersion.compare(version,latest) else {
        add(section,name,version,"Published \(latest) · Different version scheme","unknown")
        return
      }
      if order < 0 { updates += 1 }
      add(section,name,version,order < 0 ? "Version \(latest) available" :
          order == 0 ? "Matches the latest stable release" : "Ahead of stable \(latest)",order < 0 ? "update":"ok")
    }
    compare("agentmeter","AgentMeter",value["version"] as? String ?? "—")
    for id in tools {
      if let v = installed[id] { compare(id,names[id] ?? id,v) }
      else if id == "claude" || id == "codex" {
        add("AI tools",names[id] ?? id,"Unverified","No supported installation metadata", "unknown")
      }
    }
    let at = value["asOf"] as? Int ?? now
    if let system = DeveloperSystem.checked(value["system"]) {
      rows += system.rows
    }
    let observed = counters["observed"] as? Int
    let current = ExecutionSnapshot.state(observed,now:now) == "fresh"
    if let t = observed {
      let label = t > now+5 ? "Clock mismatch" : duration(max(0,now-t)) + " old"
      add("Collector","Resource sample",label,"At the time of this check",current ? "ok":"unknown")
    } else {
      add("Collector","Resource sample","Unavailable","Open the dashboard or start fleet watch with history.","unknown")
    }
    if let capacity = counters["diskCapacity"] as? Int, capacity > 0,
       let available = counters["diskAvailable"] as? Int {
      let low = Double(available)/Double(capacity) < 0.1
      add("System","Free space",bytes(available),low ? "Below 10%. Check build folders in Storage." : "Of \(bytes(capacity))",low ? "warning":"ok")
    }
    if let available = counters["availableBytes"] as? Int {
      let physical = counters["physicalBytes"] as? Int
      let low = physical.map { $0 > 0 && Double(available)/Double($0) < 0.05 } ?? false
      let kind = ResourceMemoryBasis(platform:value["platform"] as? String ?? "").available
      let capacity = physical.flatMap { $0 > 0 ? Double($0)/1_073_741_824 : nil }
      let total = capacity.map { " · " + $0.formatted(.number.precision(.fractionLength(0...2))) + " GiB total" } ?? ""
      let status = current && capacity != nil ? (low ? "warning":"info") : "unknown"
      add("System","Available memory",bytes(available),kind + total + (current ? "" : " · No current sample"),status)
    }
    if let n = counters["swapBytes"] as? Int {
      add("System","Swap in use",bytes(n),"Check memory pressure before starting another build.",current ? "info":"unknown")
    }
    let hints = ["Version checks use public release catalogs. Managed channels can lag behind a public release.",
                 "Missing metadata does not prove a tool is absent. Only the selected machine supplies installed versions."]
    let availability = catalog.isEmpty ? "Releases unchecked" :
      (updates == 1 ? "1 update found" : "\(updates) updates found")
    let verified = installed.values.filter(safeVersion).count
    let inventory = "\(installed.count) AI " + (installed.count == 1 ? "tool":"tools") + " detected"
    let versions = verified == installed.count ? "" : " · \(verified) with a known version"
    return ["title":"Developer checks","summary":inventory + versions + " · " + availability,
            "source":(value["platform"] as? String ?? "Reporter") + " · " + dateAt(at).formatted(date:.abbreviated,time:.shortened),
            "rows":rows,"notes":hints]
  }
}

/// Compare only stable numeric releases using each publisher's ordering.
/// A rolling build number must never be ranked against a semantic version.
enum ReleaseVersion {
  static func components(_ raw:String) -> [Int]? {
    guard DeveloperDiagnostics.safeVersion(raw), !raw.contains("-") else { return nil }
    let value = raw.hasPrefix("v") || raw.hasPrefix("b") ? String(raw.dropFirst()) : raw
    let parts = value.split(separator:".")
    let numbers = parts.compactMap { Int($0) }
    guard numbers.count == parts.count, !raw.hasPrefix("b") || numbers.count == 1 else { return nil }
    return numbers
  }
  static func compare(_ a:String,_ b:String) -> Int? {
    guard var x = components(a), var y = components(b), (x.count == 1) == (y.count == 1) else { return nil }
    if x.count > 1 {
      x += Array(repeating:0,count:4-x.count)
      y += Array(repeating:0,count:4-y.count)
    }
    return x == y ? 0 : (x.lexicographicallyPrecedes(y) ? -1 : 1)
  }
}
