import Foundation
import AgentMeterCore

/// Typed evidence only. No URLs, free-form strings, process names, account
/// labels, identities, filenames, rule bodies or network endpoints cross
/// the inspection boundary.
struct AIPrivacyEvidence:Codable,Equatable {
  typealias Fields = [String:String]
  static let names = ["codex":"Codex","claude":"Claude","gemini":"Gemini CLI","grok":"Grok",
    "cursor":"Cursor","antigravity":"Antigravity","opencode":"OpenCode","windsurf":"Windsurf",
    "chatgpt":"ChatGPT","ollama":"Ollama","lmstudio":"LM Studio","llama.cpp":"llama.cpp",
    "vllm":"vLLM","mlx-lm":"MLX","gpt4all":"GPT4All","localai":"LocalAI","koboldcpp":"KoboldCpp",
    "whisper":"Whisper","local":"Local AI","alpaca":"Alpaca","api":"API usage"]
  static let providers = Dictionary(uniqueKeysWithValues:names.map { ($0.value,$0.key) } + [("Gemini","gemini")])
  static let aliases = ["codex-desktop":"codex","claude-desktop":"claude"]
  // Only inventory IDs. Never turn a desktop version into evidence of a
  // CLI installation or treat an app's declared capability as a grant.
  static let relatedTools = ["codex":["codex-desktop"],"claude":["claude-desktop"],
                             "gemini":["gemini-desktop"],"antigravity":["antigravity-ide","agy"]]
  static let commandLine:Set<String> = ["codex","claude","gemini","grok","opencode"]
  static let models:Set<String> = ["ollama","lmstudio","llama.cpp","vllm","mlx-lm","gpt4all",
    "localai","koboldcpp","whisper","local","alpaca"]

  struct Use:Codable,Equatable {
    var processes:Int?
    var children:Int?
    var readBps:Int?
    var writeBps:Int?
    var partialIO:Bool?
    var helpers:[String]?
    var service:Bool?
    var tcp:Int?
    var tcpChecked:Int?
    var tcpPartial:Bool?
    var childTCP:Int?
    var input:Int?
    var cached:Int?
    var output:Int?
    var dayKnown:Bool?
    var recorded:AIPrivacyActivity?

    static let helperLabels = ["shell":"Shell","transfer":"Transfer client","vcs":"Version control",
      "browser":"Browser","build":"Build tool","archive":"Archiver","runtime":"Script runtime"]
    static func kind(_ name:String) -> String? {
      guard name.utf8.count <= 96 else { return nil }
      var key = name.lowercased()
      if key.hasSuffix(".exe") { key.removeLast(4) }
      switch key {
      case "bash","sh","zsh","fish","cmd","powershell","pwsh","dash": return "shell"
      case "curl","wget","rsync","scp","sftp","rclone": return "transfer"
      case "git","git-remote-https","svn","hg","gh": return "vcs"
      case "chrome","chromium","firefox","msedge","safari","google chrome","playwright": return "browser"
      case "cmake","make","ninja","cargo","rustc","swift","swift-driver","clang","gcc","msbuild": return "build"
      case "tar","7z","gzip","zip","unzip","xz","bzip2": return "archive"
      case "node","python","python3","ruby","deno","bun","julia","perl": return "runtime"
      default: return nil
      }
    }
    var valid:Bool {
      let helpers = helpers ?? []
      let n = processes ?? 0
      guard (0...65_536).contains(n), children.map({ (0...n).contains($0) }) != false,
            helpers.count <= min(children ?? 0,Self.helperLabels.count),Set(helpers).count == helpers.count,
            helpers.allSatisfy({ Self.helperLabels[$0] != nil }),
            [input,cached,output,readBps,writeBps].compactMap({$0}).allSatisfy({ (0...1_000_000_000_000_000).contains($0) }),
            (readBps == nil && writeBps == nil && partialIO == nil) || n > 0,
            service != false, (input == nil) == (output == nil),
            input != nil || (cached == nil && dayKnown == nil),
            n > 0 || service == true || input != nil || recorded != nil else { return false }
      if let tcp, let checked = tcpChecked {
        guard checked > 0, checked <= min(Int(AM_AI_TCP_LIMIT),n), (0...15).contains(tcp),
              tcpPartial == true || checked == n else { return false }
        if let childTCP {
          guard (children ?? 0) > 0, (0...15).contains(childTCP), childTCP & tcp == childTCP else { return false }
        }
      } else if tcp != nil || tcpChecked != nil || childTCP != nil || tcpPartial != nil { return false }
      return true
    }
  }

  var schema = 1
  var settings = [String:Fields]()
  var apps = [String:Fields]()
  var activity = [String:Use]()
  var observedAt:Int?
  var usageAt:Int?
  var networkAt:Int?
  var json:ObjectMap { PowerWire.object(self) }

  static func checked(_ raw:Any?,platform:String,now:Int) -> Self? {
    guard let row = raw as? ObjectMap, row.count <= 7, (1...4_102_444_800).contains(now),
          JSONSerialization.isValidJSONObject(row),
          let bytes = try? JSONSerialization.data(withJSONObject:row,options:[.sortedKeys,.withoutEscapingSlashes]),
          bytes.count <= 32_768, let sample = try? JSONDecoder().decode(Self.self,from:bytes),
          sample.valid(platform:platform,now:now),
          let roundtrip = try? JSONSerialization.data(withJSONObject:sample.json,options:[.sortedKeys,.withoutEscapingSlashes]),
          bytes == roundtrip else { return nil }
    return sample
  }

  func valid(platform:String,now:Int) -> Bool {
    guard schema == 1, settings.count <= 5, apps.count <= Self.names.count, activity.count <= Self.names.count,
          ["Linux","macOS","Windows"].contains(platform),
          [observedAt,usageAt,networkAt].compactMap({$0}).allSatisfy({ $0>0 && (now-150...now+5).contains($0) }) else { return false }
    for (id,values) in settings {
      guard values.count <= 40 else { return false }
      switch id {
      case "codex": if !CodexPrivacy.allowed(values) { return false }
      case "ollama": if !OllamaPrivacy.allowed(values) { return false }
      case "claude","gemini","grok": if !AIClientPreferences.allowed(id,values) { return false }
      default: return false
      }
    }
    for (id,values) in apps {
      guard Self.names[Self.aliases[id] ?? id] != nil, values.count <= 40 else { return false }
      switch platform {
      case "macOS": if !AppleAppPrivacy.allowed(id,values) { return false }
      case "Windows": if !WindowsAppPrivacy.allowed(id,values) { return false }
      case "Linux": if !LinuxAppPrivacy.allowed(id,values) { return false }
      default: return false
      }
    }
    var queried = 0, records = 0
    for (id,use) in activity {
      guard Self.names[id] != nil, use.valid, use.recorded?.valid(id,at:now) != false,
            id != "api" || (use.processes == nil && use.service == nil),
            use.processes == nil && use.service == nil || observedAt != nil,
            use.service == nil || (platform == "Linux" && ["whisper","ollama","llama.cpp","vllm"].contains(id)),
            use.input == nil && use.cached == nil && use.output == nil || usageAt != nil,
            use.tcp == nil || networkAt != nil else { return false }
      queried += use.tcpChecked ?? 0
      records += use.recorded?.records ?? 0
    }
    if let networkAt {
      guard queried > 0, let observedAt, (networkAt-90...networkAt+5).contains(observedAt) else { return false }
    }
    return queried <= Int(AM_AI_TCP_LIMIT) && records <= AIPrivacyActivity.maxRecords
  }

  static func rate(_ total:Int?,seconds:Double) -> Int? {
    guard let bytes = total, (0...1_000_000_000_000_000).contains(bytes),
          (0.1...95).contains(seconds) else { return nil }
    guard let value = perSecond(bytes,seconds), value <= 1_000_000_000_000_000 else { return nil }
    return value
  }

  private mutating func services(_ ids:[String]) {
    for name in ids {
      let app:String
      switch name {
      case "ollama.service": app = "ollama"
      case "whisper-api.service","wyoming-whisper.service": app = "whisper"
      case "llama.cpp.service","llama-server.service": app = "llama.cpp"
      case "vllm.service": app = "vllm"
      default: continue
      }
      activity[app,default:Use()].service = true
    }
  }

  /// A basic reporting connection already carries process groups. Never
  /// supplement it with programs or permissions from the viewer.
  static func shared(_ host:MachineReport) -> Self {
    var evidence = Self()
    evidence.observedAt = host.timestamp
    for tool in host.tools ?? [] where tool.valid {
      guard let id = providers[tool.id] else { continue }
      var use = Use()
      if (1...65_536).contains(tool.processes) {
        use.processes = tool.processes
        if !host.partial || tool.children > 0 { use.children = tool.children }
        use.readBps = tool.readBps
        use.writeBps = tool.writeBps
        // A group rate can be a subtotal of the processes with readable
        // counters. The shared report omits the individual pair counts.
        use.partialIO = host.partial ? true : nil
      }
      if tool.total > 0 {
        evidence.usageAt = host.timestamp
        use.input = tool.input
        use.output = tool.output
        if !tool.cachePartial { use.cached = tool.cacheReading.value }
        use.dayKnown = host.usageDayStart != nil
      }
      if use.valid { evidence.activity[id] = use }
    }
    evidence.services((host.serviceMetrics ?? []).map(\.id))
    return evidence
  }

  static func capture(now:Int,details:Bool,includeUserMCP:Bool = true) -> Self {
    var evidence = Self()
    if details {
      evidence.settings = AIClientPreferences.capture(home:home,includeUserMCP:includeUserMCP)
      evidence.settings["codex"] = CodexPrivacy.capture(home:home)
      evidence.settings["ollama"] = OllamaPrivacy.capture(home:home)
      #if os(macOS)
      evidence.apps = AppleAppPrivacy.capture(home:home)
      #elseif os(Windows)
      evidence.apps = WindowsAppPrivacy.capture(home:home)
      #elseif os(Linux)
      evidence.apps = LinuxAppPrivacy.capture(home:home)
      #endif
    }
    if let meter = MachineReport.cachedMeter(now:now) {
      evidence.addUsage(meter)
    }
    if details,let records = try? AIPrivacyActivity.read(at:now) {
      for (family,report) in records { evidence.activity[family,default:Use()].recorded = report }
    }
    if let impact = ResourceCapture.savedObservation(at:now)?.impact,
       (now-90...now+5).contains(impact.load.t),impact.rows.count <= 65_536 {
      evidence.add(impact,at:now,network:details && !StorageDevices.isolated)
    }
    return evidence
  }

  mutating func addUsage(_ meter:Meter) {
    // A partial cache subtotal cannot represent an entire family. Older
    // evidence has no coverage field, so keep that figure unknown.
    var missingCache = Set<String>()
    var invalid = Set<String>()
    for index in meter.today.indices where sources.indices.contains(index) && sources[index].enabled {
      let counts = meter.today[index], kind = sources[index].kind
      guard let family = AIPrivacyActivity.family(kind), !invalid.contains(family),
            counts.fresh > 0 || counts.output > 0 || counts.cached > 0 else { continue }
      var use = activity[family] ?? Use()
      use.dayKnown = true
      func add(_ quantity:Int?,_ next:Int) -> Int? {
        guard (0...1_000_000_000_000_000).contains(next), (quantity ?? 0) <= 1_000_000_000_000_000-next else { return nil }
        return (quantity ?? 0)+next
      }
      guard let input = add(use.input,counts.fresh), let output = add(use.output,counts.output) else {
        invalid.insert(family)
        activity[family] = nil
        continue
      }
      use.input = input
      use.output = output
      let reading = meter.cacheReads(index)
      if !missingCache.contains(family), !reading.partial, let value = reading.value,
         let total = add(use.cached,value) { use.cached = total }
      else { missingCache.insert(family); use.cached = nil }
      if use.valid { activity[family] = use }
    }
    usageAt = activity.values.contains { $0.input != nil } ? meter.updated : nil
  }

  mutating func add(_ impact:Impact,at now:Int,network:Bool) {
    let load = impact.load
    observedAt = load.t
    services((load.serviceMetrics ?? []).filter(\.valid).map(\.id))
    guard impact.rows.allSatisfy({ $0.id > 0 }),
          Set(impact.rows.map(\.id)).count == impact.rows.count else { return }
    let completeInventory = load.processScopeComplete == true && impact.includeChildren != false &&
      (load.linked ?? impact.rows.count) == impact.rows.count
    let classified = impact.rows.compactMap { row in Self.providers[row.provider].map { ($0,row) } }
    let groups = Dictionary(grouping:classified,by:{ $0.0 })
    for (id,items) in groups {
      var use = activity[id] ?? Use()
      let rows = items.map { $0.1 }
      use.processes = rows.count
      if impact.includeChildren != false {
        let children = rows.filter(\.child)
        use.children = children.count
        use.helpers = Set(children.compactMap { Use.kind($0.name) }).sorted()
      }
      let complete = !rows.contains { $0.taskIOPartial == true || $0.read == nil || $0.written == nil }
      use.partialIO = !complete || !completeInventory
      use.readBps = Self.rate(measuredSum(rows.map { $0.read }),seconds:load.seconds)
      use.writeBps = Self.rate(measuredSum(rows.map { $0.written }),seconds:load.seconds)
      if use.valid { activity[id] = use }
    }
    guard network,(now-90...now+5).contains(load.t) else { return }
    checkConnections(classified,now:now,completeInventory:completeInventory)
  }
}

extension AIPrivacyEvidence {
  typealias ConnectionReader = (inout [AMAIConnection]) -> Void

  /// Only the current, locally attributed processes are eligible. The
  /// adapter independently rechecks ownership and process lifetime. A
  /// reporter cannot submit a PID or choose a network destination.
  mutating func checkConnections(_ grouped:[(String,ImpactRow)],now:Int,completeInventory:Bool = true,
                                 read:ConnectionReader = { values in
    let n = Int32(values.count)
    values.withUnsafeMutableBufferPointer { am_ai_connections($0.baseAddress,n) }
  }) {
    var ids = Set<Int>(), labels = [(String,Bool)](), values = [AMAIConnection]()
    // Prefer the app before its helpers if the process limit is reached.
    for child in [false,true] {
      for (id,row) in grouped where row.child == child {
        if values.count >= Int(AM_AI_TCP_LIMIT) { break }
        guard activity[id]?.processes != nil, let born = row.born,born != 0,
              let pid = Int32(exactly:row.id),pid > 0,let parent = Int32(exactly:row.parent),parent >= 0,
              !row.name.isEmpty,row.name.utf8.count < 64,!row.name.utf8.contains(0),ids.insert(row.id).inserted else { continue }
        var identity = AMAIConnection()
        identity.pid = pid; identity.parent = parent; identity.born = born
        withUnsafeMutableBytes(of:&identity.name) { $0.copyBytes(from:row.name.utf8) }
        values.append(identity)
        labels.append((id,child))
      }
    }
    guard !values.isEmpty else { return }
    read(&values)
    guard values.count == labels.count else { return }
    for (index,value) in values.enumerated() where value.coverage == 1 || value.coverage == 2 {
      let (id,child) = labels[index]
      let flags = Int(value.flags)
      guard var use = activity[id],(0...15).contains(flags) else { continue }
      use.tcp = (use.tcp ?? 0) | flags
      if child, use.children != nil { use.childTCP = (use.childTCP ?? 0) | flags }
      use.tcpChecked = (use.tcpChecked ?? 0)+1
      if value.coverage != 1 { use.tcpPartial = true }
      activity[id] = use
      networkAt = now
    }
    for id in Array(activity.keys) {
      guard var use = activity[id],let count = use.tcpChecked else { continue }
      if !completeInventory || count != use.processes || use.children == nil { use.tcpPartial = true }
      activity[id] = use
    }
  }
}
