import Foundation
import AgentMeterCore

// Detailed reports contain tool families, never command lines, filenames or session IDs.
struct FleetTool: Identifiable, Codable {
  let id:String
  var processes = 0, children = 0, agents = 0
  var cpuPercent:Double?, memoryBytes:Int?, readBps:Int?, writeBps:Int?, gpuMsPerSecond:Double?
  var input = 0, cached = 0, output = 0, records = 0, priced = 0
  var estimatedUSD:Double?
  var total:Int { input + cached + output }
  var valid:Bool {
    let known = ["Codex","Claude","Antigravity","Grok","Cursor","OpenCode","Windsurf","Gemini","ChatGPT","Local AI","Other"]
    return (known.contains(id) || LocalEngine.isLocal(id))
      && [processes,children,agents,records,priced].allSatisfy { (0...1000000000).contains($0) }
      && priced <= records && children <= processes
      && [input,cached,output,memoryBytes,readBps,writeBps].compactMap { $0 }.allSatisfy { (0...1000000000000000).contains($0) }
      && (0...101).contains(cpuPercent ?? 0) && (0...1e10).contains(gpuMsPerSecond ?? 0)
      && (0...1e12).contains(estimatedUSD ?? 0)
  }
  var costText:String { estimatedUSD.map { APICost.usd($0) + (priced < records ? "*" : "") } ?? "—" }
}
struct FleetModel:Codable {
  let tool:String, model:String
  let input:Int, cached:Int, output:Int
  var valid:Bool {
    FleetTool(id:tool).valid && model.range(of:#"\A[A-Za-z0-9][A-Za-z0-9._:/+@ -]{0,95}\z"#,options:.regularExpression) != nil
      && [input,cached,output].allSatisfy { (0...1000000000000000).contains($0) }
  }
  var line:String { "\(tool) · \(model)   ·   \(input.formatted()) input   \(cached.formatted()) cached   \(output.formatted()) output" }
}
struct FleetSummary: Codable {
  struct Leader: Codable {
    let host:String, value:Double
  }
  var leaders = [String:Leader]()
  var reporting = [String:Int]()
  private mutating func measure(_ key:String,_ host:String,_ value:Double?) {
    guard let value else { return }
    reporting[key,default:0] += 1
    guard value > 0 else { return }
    if let old = leaders[key], old.value > value || (old.value == value && old.host <= host) { return }
    leaders[key] = Leader(host:host,value:value)
  }
  var partialHosts = 0
  var hosts = 0, stale = 0, detailed = 0, estimatedAgents = 0, jobs = 0
  var tokens = 0, priced = 0, records = 0
  var estimatedUSD:Double?, aiCPUPercent:Double?, memoryBytes:Int?, writeBps:Int?
  var byProvider = [String:Int]()
  init(_ reports:[MachineReport], now:Int) {
    var cores = 0, cpu = 0.0
    for r in reports {
      guard r.fresh(now) else { stale += 1; continue }
      hosts += 1
      measure("cpuPercent",r.id,r.aiCPUPercent)
      measure("memoryBytes",r.id,r.aiMemoryBytes.map(Double.init))
      measure("writeBps",r.id,r.writeBytesPerSecond.map(Double.init))
      measure("runtimeCPUPercent",r.id,r.runtimeCPUPercent)
      if r.partial { partialHosts += 1 }
      if let n = r.aiCPUPercent { cores += r.cores; cpu += n * Double(r.cores) }
      if let n = r.aiMemoryBytes { memoryBytes = (memoryBytes ?? 0) + n }
      if let n = r.writeBytesPerSecond { writeBps = (writeBps ?? 0) + n }
      guard let tools = r.tools, !tools.isEmpty else {
        for row in r.tokens ?? [] { tokens += row.input + row.cached + row.output }
        continue
      }
      detailed += 1
      jobs += r.jobs ?? 0
      for tool in tools {
        estimatedAgents += tool.agents
        byProvider[tool.id,default:0] += tool.agents
        tokens += tool.total
        records += tool.records
        priced += tool.priced
        if let cost = tool.estimatedUSD { estimatedUSD = (estimatedUSD ?? 0) + cost }
      }
    }
    if cores > 0 { aiCPUPercent = cpu/Double(cores) }
  }
  var label:String {
    let price = estimatedUSD.map { APICost.usd($0) + (priced < records ? "*" : "") } ?? "—"
    return "\(hosts) live · \(partialHosts) partial · \(stale) stale · \(detailed) detailed · ≈\(estimatedAgents) agents · \(compact(tokens)) tokens · API est. \(price)"
  }
}

/// A single host's aggregate readings. No paths, process or session IDs, or prompts.
/// An opaque, opt-in installation ID survives changes to the user's SSH alias.
struct MachineReport: Identifiable, Codable {
  var version = 1
  var machineID: String?
  var agentMeterVersion: String?
  var historyKey: String { machineID ?? "legacy:" + id.lowercased() }
  var partial: Bool { truncated == true || tokensPartial == true || (tools == nil && tokens == nil) }
  var point: [Int] {
    func tenths(_ value: Double?) -> Int { value.flatMap { Int(exactly: ($0 * 10).rounded()) } ?? -1 }
    return [timestamp, tenths(aiCPUPercent), aiMemoryBytes ?? -1,
            writeBytesPerSecond ?? -1, tenths(runtimeCPUPercent)]
  }
  var localUsage:[[String:Int]]?
  var savings:Savings? {
    guard let localUsage,localUsage.count==3 else { return nil }
    var result=Savings()
    let fields=["input","cached","output","records","longInput","longCached","longOutput","longPrompts"]
    for (i,r) in localUsage.enumerated() {
      guard r.count==fields.count else { return nil }
      for (j,key) in fields.enumerated() {
        guard let n=r[key], (0...1000000000000000).contains(n),
              j<4 || n<=r[fields[j-4],default:0], i==0 || n>=localUsage[i-1][key,default:0] else { return nil }
      }
      result.periods[i].counts=Counts(fresh:r["input"]!,cached:r["cached"]!,output:r["output"]!)
      result.periods[i].longCounts=Counts(fresh:r["longInput"]!,cached:r["longCached"]!,output:r["longOutput"]!)
      result.periods[i].records=r["records"]!
      result.periods[i].longRecords=r["longPrompts"]!
    }
    return result
  }
  static func comparison(_ reports:[MachineReport],_ now:Int) -> (Savings,Int,Int) {
    let live=reports.filter{$0.fresh(now)}
    let measured=live.compactMap{$0.savings}
    var total=Savings()
    for s in measured {
      for i in total.periods.indices {
        total.periods[i].counts += s.periods[i].counts
        total.periods[i].longCounts += s.periods[i].longCounts
        total.periods[i].records += s.periods[i].records
        total.periods[i].longRecords += s.periods[i].longRecords
      }
    }
    return (total,measured.count,live.count)
  }
  static func fleetSavings(_ args:[String]) {
    guard args.count<=3 && args.dropFirst().allSatisfy({["--fleet","--json"].contains($0)}) else { Report.fail("agentmeter savings --fleet [--json]") }
    let (result,count,hosts)=comparison(combined(folder).items,epoch())
    guard count>0 else { Report.fail("No fresh hosts reported local savings.",2) }
    result.printComparison(json:args.contains("--json"),reporting:count,hosts:hosts)
  }
  var history:[[Int]]?
  mutating func includeHistory(_ prior:inout [[Int]]) {
    prior.removeAll { $0[0]/60 <= timestamp/60-60 || $0[0]/60 >= timestamp/60 }
    prior.append(point)
    history=prior
  }
  var readings:[String:[FleetReading]]?
  var truncated:Bool?
  var models:[FleetModel]?
  var tools:[FleetTool]?, jobs:Int?, busy:Int?, subagents:Int?, workers:Int?
  var launches:[String:[String:Int]]?
  mutating func enrich(_ sample:Impact, meter:Meter, shareModels:Bool = false) {
    var live = meter
    live.attach(sample)
    jobs = live.jobCount
    busy = live.busyCount
    subagents = live.childCount
    workers = sample.load.workerProcesses
    launches = live.launches
    var groups = [String:FleetTool]()
    for c in sample.clients("cpu") {
      var t = FleetTool(id:c.id)
      t.processes = c.count; t.children = c.tools; t.cpuPercent = sample.load.share(c.cpu)
      t.memoryBytes = c.memory; t.readBps = perSecond(c.read,sampleSeconds)
      t.writeBps = perSecond(c.written,sampleSeconds); t.gpuMsPerSecond = c.gpuMsPerSecond
      groups[c.id] = t
    }
    for i in live.today.indices where sources.indices.contains(i) && live.today[i].total > 0 {
      let name = ["Codex","Claude","Antigravity","Antigravity","Grok","Other","Local AI"][sources[i].kind]
      var t = groups[name] ?? FleetTool(id:name)
      let c = live.today[i]
      t.input += c.fresh; t.cached += c.cached; t.output += c.output
      if let costs = live.costs, costs.indices.contains(i) {
        let cost = costs[i]
        t.records += cost.records; t.priced += cost.priced
        if cost.priced > 0 { t.estimatedUSD = (t.estimatedUSD ?? 0) + cost.total }
      }
      groups[name] = t
    }
    for (key,count) in live.estimatedByProvider {
      let name = FleetTool(id:key).valid ? key : "Other"
      groups[name,default:FleetTool(id:name)].agents += count
    }
    if shareModels {
      var rows = [FleetModel]()
      for (key,c) in live.models {
        let parts = key.split(separator:" ",maxSplits:1)
        guard parts.count==2, let i=keys.firstIndex(of:String(parts[0])) else { continue }
        let family = ["Codex","Claude","Antigravity","Antigravity","Grok","Other","Local AI"][sources[i].kind]
        let row = FleetModel(tool:family,model:String(parts[1]),input:c.fresh,cached:c.cached,output:c.output)
        if row.valid { rows.append(row) }
      }
      models = Array(rows.sorted { $0.input+$0.cached+$0.output > $1.input+$1.cached+$1.output }.prefix(24))
    }
    tools = groups.values.sorted { $0.id < $1.id }
  }
  let id: String, platform: String, timestamp: Int, cores: Int
  let sampleSeconds: Double
  let systemCPUPercent: Double?, aiCPUPercent: Double?, runtimeCPUPercent: Double?
  let aiMemoryBytes: Int?, runtimeMemoryBytes: Int?, writeBytesPerSecond: Int?
  let readBytesPerSecond: Int?, diskReadBytesPerSecond: Int?, diskWriteBytesPerSecond: Int?
  let directWriteBytesPerSecond: Int?, childWriteBytesPerSecond: Int?
  let linked: Int, measured: Int, runtimes: [String]
  var tokens: [TokenTotal]?, tokensSince: Int?, tokensPartial: Bool?
  static let suffix = ".agentmeter.json"
  static var direct: URL { support.appendingPathComponent("DirectFleet",isDirectory:true) }
  static func combined(_ folder: URL?, linked: Bool = true, now: Int = epoch()) -> Inventory {
    let ssh = fm.fileExists(atPath: direct.path) ? scan(direct) : Inventory()
    let shared = folder.flatMap { $0.standardizedFileURL == direct.standardizedFileURL ? nil : scan($0) } ?? Inventory()
    do {
      let policy = try FleetPolicy.load()
      var inventory = merge(ssh, shared, now: now, policy: policy)
      if linked { HubRole.appendLinks(&inventory, now: now, policy: policy) }
      return inventory
    } catch { return Inventory(unavailable: true) }
  }

  static func merge(_ ssh: Inventory, _ shared: Inventory, now: Int, policy: FleetPolicy? = nil) -> Inventory {
    var result = Inventory(ignored: ssh.ignored + shared.ignored,
                           unavailable: ssh.unavailable || shared.unavailable)
    for (source, inventory) in [("ssh", ssh), ("folder", shared)] {
      for item in inventory.items { result.insert(item, via: source, now: now, policy: policy) }
    }
    return result
  }

  static var preference: URL { support.appendingPathComponent("reports-folder") }
  static var folder: URL? {
    if let context = EngineContext.active { return context.fleetFolder }
    guard let data = HubRole.limited(preference, 32_768),
          let s = String(data: data, encoding: .utf8), !s.utf8.contains(0),
          (s as NSString).isAbsolutePath else { return nil }
    return URL(fileURLWithPath:s, isDirectory:true)
  }
  static func validName(_ name: String) -> Bool {
    name.range(of: #"\A[A-Za-z0-9][A-Za-z0-9_-]{0,31}\z"#,options:.regularExpression) != nil
  }
  init(name: String, platform: String, sample: Impact) {
    let l = sample.load
    id = name
    machineID = (try? FleetPolicy.load())?.machineID
    agentMeterVersion = AM_VERSION
    self.platform = platform
    timestamp = l.t
    cores = l.cores
    sampleSeconds = l.seconds
    systemCPUPercent = l.systemCPU
    aiCPUPercent = l.machineShare
    aiMemoryBytes = l.memory
    runtimeCPUPercent = l.share(cpuSum(sample.localRows))
    runtimeMemoryBytes = measuredSum(sample.localRows.map { $0.memory })
    writeBytesPerSecond = perSecond(l.written, l.seconds)
    readBytesPerSecond = perSecond(l.read, l.seconds)
    diskReadBytesPerSecond = perSecond(l.diskRead, l.seconds)
    diskWriteBytesPerSecond = perSecond(l.diskWrite, l.seconds)
    directWriteBytesPerSecond = perSecond(l.direct, l.seconds)
    childWriteBytesPerSecond = perSecond(l.children, l.seconds)
    linked = sample.rows.count
    measured = sample.rows.filter { $0.cpu != nil }.count
    runtimes = Set(sample.localRows.map { $0.provider }).sorted()
  }
  func fresh(_ now: Int) -> Bool { (now - 150...now + 10).contains(timestamp) }
  var valid: Bool {
    guard machineID.map(FleetID.valid) ?? true, agentMeterVersion.map(FleetID.validVersion) ?? true,
      localUsage==nil || savings != nil, version == 1, Self.validName(id), ["macOS","Linux","Windows"].contains(platform),
      (1...65536).contains(cores), (1...4102444800).contains(timestamp),
      sampleSeconds.isFinite, sampleSeconds > 0, sampleSeconds <= 95,
      (0...10000000).contains(linked), (0...linked).contains(measured),
      runtimes.count <= 16, runtimes.allSatisfy(LocalEngine.isLocal)
    else { return false }
    if let history {
      guard !history.isEmpty, history.count<=60 else { return false }
      var previous:Int64=0
      for p in history {
        guard p.count==5, am_valid_point(Int64(timestamp),previous,Int64(p[0]),Int64(p[1]),Int64(p[2]),Int64(p[3]),Int64(p[4])) else { return false }
        previous=Int64(p[0])
      }
    }
    for (group,rows) in readings ?? [:] {
      guard FleetReading.groups.contains(group), rows.count<=96, rows.allSatisfy({ $0.valid(group) }) else { return false }
    }
    if let models, models.count > 24 || !models.allSatisfy({ $0.valid }) { return false }
    if let tools {
      guard tools.count <= 32, tools.allSatisfy({ $0.valid }), Set(tools.map { $0.id }).count == tools.count else { return false }
    }
    guard [jobs,busy,subagents,workers].compactMap({$0}).allSatisfy({ (0...10000000).contains($0) }) else { return false }
    for (source,targets) in launches ?? [:] {
      guard FleetTool(id:source).valid, targets.allSatisfy({ FleetTool(id:$0.key).valid && (0...10000000).contains($0.value) }) else { return false }
    }
    if let tokens {
      guard tokens.count <= TokenTotal.names.count, tokens.allSatisfy({ $0.valid }),
        Set(tokens.map { $0.provider }).count == tokens.count,
        let tokensSince, (0...timestamp).contains(tokensSince), timestamp - tokensSince <= 90000 else { return false }
    }
    return [aiCPUPercent, runtimeCPUPercent, systemCPUPercent].compactMap { $0 }.allSatisfy { (0...101).contains($0) }
      && [aiMemoryBytes,runtimeMemoryBytes,writeBytesPerSecond,readBytesPerSecond,diskReadBytesPerSecond,diskWriteBytesPerSecond,directWriteBytesPerSecond,childWriteBytesPerSecond].compactMap { $0 }.allSatisfy { (0...1000000000000000).contains($0) }
  }
  static func read(_ url: URL) -> MachineReport? {
    let limit=url.deletingLastPathComponent().standardizedFileURL.path == direct.standardizedFileURL.path ? 524288 : 16384
    guard let info = try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
      info.isRegularFile == true, info.isSymbolicLink == false, (info.fileSize ?? Int.max) <= limit,
      let handle = try? FileHandle(forReadingFrom:url) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount:limit+1), data.count <= limit,
      let item = try? JSONDecoder().decode(Self.self,from:data), item.valid,
      url.lastPathComponent == item.id + suffix else { return nil }
    return item
  }
  var tokenSummary: String? {
    guard let tokens else { return nil }
    let list = tokens.map { "\($0.provider) \(compact($0.uncached)) + \(compact($0.cached)) cached" }
    return (list.isEmpty ? "none" : list.joined(separator: ", ")) + (tokensPartial == true ? " (partial)" : "")
  }
  struct Inventory {
    var items = [MachineReport]()
    var connections = [String:String]()
    var ignored = 0
    var unavailable = false

    /// Both identity and label are unique in a visible fleet. An identity
    /// collision never upgrades a folder or hub into an SSH target.
    mutating func insert(_ item: MachineReport, via route: String, now: Int, policy: FleetPolicy? = nil) {
      let alias = item.id.lowercased()
      guard policy?.accepts(item) != false else { ignored += 1; return }
      let matches = items.indices.filter { i in
        items[i].id.lowercased() == alias || (item.machineID != nil && items[i].machineID == item.machineID)
      }
      if let i = matches.first {
        ignored += 1
        let old = items[i]
        let oldAlias = old.id.lowercased()
        // An ambiguous alias is never grounds for joining different machines.
        if matches.count > 1 || (old.machineID != nil && item.machineID != nil && old.machineID != item.machineID) {
          unavailable = true
          return
        }
        let oldRoute = connections[oldAlias] ?? ""
        func priority(_ name: String) -> Int { name == "ssh" ? 2 : name == "folder" ? 1 : 0 }
        if old.fresh(now) {
          guard item.fresh(now) else { return }
          guard priority(route) > priority(oldRoute) ||
            (priority(route) == priority(oldRoute) && item.timestamp > old.timestamp) else { return }
        } else if !item.fresh(now) && item.timestamp <= old.timestamp { return }
        items[i] = item
        connections.removeValue(forKey: oldAlias)
      } else {
        guard items.count < 64 else { ignored += 1; return }
        items.append(item)
      }
      connections[alias] = route
    }
  }
  static func scan(_ folder: URL) -> Inventory {
    guard let list = try? fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
    else { return Inventory(unavailable:true) }
    var result = Inventory()
    let urls = list.filter { $0.lastPathComponent.hasSuffix(suffix) }.sorted { $0.path < $1.path }
    result.ignored = max(0, urls.count - 64)
    for url in urls.prefix(64) {
      if let report = read(url) { result.items.append(report) } else { result.ignored += 1 }
    }
    return result
  }
}

/// Speeds from an AI speed monitor (github.com/abc3-Mac/ai-speed-monitor) at an address the user enters.
struct SpeedReport: Decodable {
  struct Host: Decodable, Identifiable {
    struct Memory: Decodable { let gpu_temp: Double? }
    let name: String, model: String?
    let last_write: Double?, live_write: Double?, phase: String?, seen_ago: Double?, recent_n: Int?
    let mem: Memory?, hot: Double?, periods: [String: [Double]]?
    var id: String { name }
    var busy: Bool { (seen_ago ?? .infinity) < 60 && ((phase ?? "idle") != "idle" || (recent_n ?? 0) > 0) }
    /// Tokens written per second now, or in the last finished reply.
    var speed: Double? { [live_write, last_write].compactMap { $0 }.first { $0 > 0 && $0.isFinite } }
    var hotNow: Bool { (mem?.gpu_temp ?? 0) >= (hot ?? 80) }
    var idleAllWeek: Bool { !busy && periods?["week"].map { $0.allSatisfy { $0 == 0 } } == true }
  }
  let hosts: [Host]
  static let preference = "speedMonitor"
  static func address(_ text: String?) -> URL? {
    guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
      let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil
    else { return nil }
    return url.path.hasSuffix("/api/state") ? url : url.appendingPathComponent("api/state")
  }
  static func parse(_ data: Data) -> SpeedReport? {
    guard data.count <= 1_048_576 else { return nil }
    return try? JSONDecoder().decode(Self.self, from: data)
  }
}

enum MachineCommand {
  static let guide = """
  agentmeter report --name HOST [--tokens] [--details] [--snapshot] [--models] [--history] [--announce] [--folder DIR [--every 15..60]]
  agentmeter machines [--folder DIR] [--name HOST] [--json] [--compact]
  report measures this machine independently for one second. Without --folder it prints JSON.
  A folder must already exist. Use a unique label per machine. With --every, keep updating a
  single HOST.agentmeter.json file until stopped. No network listener or automatic file transfer.
  --details includes per-tool CPU, memory, disk, available GPU, estimated activity and cost.
  --snapshot includes numeric activity, usage, quota and process rows on stdout only.
  --history includes one resource sample per minute over the last hour of this run.
  --models adds up to 24 model names and token breakdowns. Use only with trusted recipients.
  --announce advertises only the host alias via Bonjour on macOS with --every.
  --tokens adds today's Codex, Claude Code, local AI and Grok totals from this user's local logs, counted
  from the machine's own midnight. No session, model, account label or path is included.
  machines reads the specified folder or the one selected in the desktop app. Results older than
  150 seconds or over 10 seconds in the future are marked stale. Linux memory is summed RSS.
  """
  static func run(_ args: [String]) {
    var options = [String:String]()
    var it = args.dropFirst().makeIterator()
    let send = args[0] == "report"
    while let key = it.next() {
      guard options[key] == nil else { Report.fail(guide) }
      if (["--json","--compact"].contains(key) && !send) || (["--snapshot","--tokens","--details","--models","--history","--announce"].contains(key) && send) { options[key] = "yes"; continue }
      guard key == "--name" || key == "--folder" || (send && key == "--every"),
        let value = it.next(), !value.isEmpty, !value.hasPrefix("--") else { Report.fail(guide) }
      options[key] = value
    }
    if let name = options["--name"], !MachineReport.validName(name) { Report.fail(guide) }
    let folder = options["--folder"].map { URL(fileURLWithPath:$0,isDirectory:true) }
    if !send {
      let inventory: MachineReport.Inventory
      if let folder {
        do { inventory = MachineReport.merge(.init(), MachineReport.scan(folder), now: epoch(), policy: try FleetPolicy.load()) }
        catch { Report.fail("Cannot read the fleet policy.", 2) }
      } else { inventory = MachineReport.combined(MachineReport.folder) }
      guard !inventory.unavailable || !inventory.items.isEmpty else { Report.fail("Reports folder unavailable",2) }
      let now = epoch()
      let reports = inventory.items.filter { options["--name"] == nil || $0.id == options["--name"] }
      let fleet = FleetSummary(reports,now:now)
      if options["--compact"] != nil {
        let summary = try? JSONSerialization.jsonObject(with:JSONEncoder().encode(fleet))
        Report.json(["fleet":summary ?? [:],"ignored":inventory.ignored])
        return
      }
      if options["--json"] != nil {
        let data = reports.map { r -> [String:Any] in
          var fields = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as? [String:Any]) ?? [:]
          fields["connection"]=inventory.connections[r.id.lowercased()]
          fields["fresh"] = r.fresh(now)
          fields["ageSeconds"] = now - r.timestamp
          fields["memoryBasis"] = r.platform == "Linux" ? "rss" : r.platform == "Windows" ? "workingSet" : "footprint"
          return fields
        }
        let rollup = try? JSONSerialization.jsonObject(with:JSONEncoder().encode(fleet))
        Report.json(["machines":data,"ignored":inventory.ignored,"fleet":rollup ?? [:]])
      } else {
        print(fleet.label)
        for r in reports {
          let state = r.fresh(now) ? "current" : "STALE"
          print(r.id,r.platform,state,"age=\(now-r.timestamp)s","AI",pct(r.aiCPUPercent),"runtimes",pct(r.runtimeCPUPercent),
            "RAM",bytes(r.aiMemoryBytes),"writes",bytes(r.writeBytesPerSecond)+"/s",r.runtimes.joined(separator:","))
          for tool in r.tools ?? [] {
            print(" ",tool.id,"≈",tool.agents,"agents",pct(tool.cpuPercent),"CPU",bytes(tool.memoryBytes),tool.total,"tokens",tool.costText)
          }
          for model in r.models ?? [] { print(" ",model.line) }
          if let history=r.history { print(" ",history.count,"resource samples · use --json for measurements") }
          if let usage = r.tokenSummary { print("  tokens since host midnight ·",usage) }
        }
        if reports.isEmpty { print("No matching reports") }
        if inventory.ignored > 0 { print("Ignored",inventory.ignored,"unreadable, invalid or excess reports") }
      }
      return
    }
    guard let name = options["--name"] else { Report.fail(guide) }
    var interval = 0
    if let raw = options["--every"] {
      guard folder != nil, let n = Int(raw), (15...60).contains(n) else { Report.fail(guide) }
      interval = n
    }
    #if os(macOS)
    let probe = MacProbe()
    let platform = "macOS"
    #elseif os(Linux)
    let probe = LinuxProbe()
    let platform = "Linux"
    #else
    Report.fail("This platform has no process sampler.",2)
    #endif
    #if os(macOS) || os(Linux)
    let shareModels = options["--models"] != nil
    let snapshot = options["--snapshot"] != nil
    if snapshot && folder != nil { Report.fail(guide) }
    let limit=snapshot ? 524288 : 16384
    let detailed = options["--details"] != nil || shareModels || snapshot
    #if os(macOS)
    var announcement:NetService?
    if options["--announce"] != nil {
      guard interval > 0 else { Report.fail(guide) }
      announcement = NetService(domain:"local.",type:"_agentmeter._tcp.",name:name,port:9)
      announcement?.publish(options:.noAutoRename)
    }
    defer { announcement?.stop() }
    #else
    if options["--announce"] != nil { Report.fail("Use your platform's DNS-SD publisher or folder discovery.") }
    #endif
    func recentMeter() -> Meter? {
      guard detailed, let data = try? Data(contentsOf:cache), let m = try? JSONDecoder().decode(Meter.self,from:data),
        (epoch()-90...epoch()+5).contains(m.updated), midnight(m.updated)==midnight(epoch()),
        m.matchesProfiles else { return nil }
      return m
    }
    var counter = options["--tokens"] == nil && (!detailed || recentMeter() != nil) ? nil : TokenCounter()
    // Read existing logs first so that import work stays out of the process sample.
    if interval == 0 { _ = counter?.update(epoch()) }
    _ = probe.sample(epoch(),children:true)
    Thread.sleep(forTimeInterval:1)
    var history=[[Int]]()
    repeat {
      let sample = probe.sample(epoch(),children:true)
      var report = MachineReport(name:name,platform:platform,sample:sample)
      if let live = recentMeter(), options["--tokens"] == nil {
        report.enrich(sample,meter:live,shareModels:shareModels)
        if snapshot { report.capture(sample,live,shareModels) }
        report.tokensPartial = !live.problems.isEmpty
      } else if detailed || counter != nil {
        if counter == nil { counter = TokenCounter() }
        guard let counter else { return }
        report.tokens = counter.update(report.timestamp,budget:interval > 0 ? 5 : 0)
        report.tokensSince = counter.since
        report.tokensPartial = counter.partial
        if snapshot { report.capture(sample,counter.meter,shareModels) }
        if detailed { report.enrich(sample,meter:counter.meter,shareModels:shareModels) }
      }
      if detailed, report.tokensPartial != true, !Savings.indices.isEmpty, let archive=try? Archive(),
         let local=try? Savings.load(archive,report.timestamp), local.first != nil {
        report.localUsage=local.numeric
      }
      if options["--history"] != nil && report.valid && sample.load.visible>0 { report.includeHistory(&history) }
      if report.valid && sample.load.visible > 0 {
        do {
          var bytes = try JSONEncoder().encode(report)
          while bytes.count>limit, (report.history?.count ?? 0)>1 {
            report.history?.removeFirst()
            bytes=try JSONEncoder().encode(report)
          }
          guard bytes.count <= limit else { Report.fail("Report too large. Try without --models.",2) }
          if let folder {
            let url = folder.appendingPathComponent(name + MachineReport.suffix)
            if fm.fileExists(atPath:url.path) && MachineReport.read(url)?.id != name {
              Report.fail("Destination is not a matching report.",2)
            }
            try bytes.write(to:url,options:.atomic)
          } else { print(String(decoding:bytes,as:UTF8.self)) }
        } catch { Report.fail("Cannot write report. Check the selected directory.",2) }
      } else if interval == 0 { Report.fail("No usable sample. Retry after wake.",2) }
      if interval > 0 { RunLoop.current.run(until:Date().addingTimeInterval(Double(interval))) }
    } while interval > 0
    #endif
  }
}

extension MachineReport {
  struct Diagnostic {
    let metric:String, unit:String, state:String, action:String
    let rank:Int, recentCount:Int, baselineCount:Int
    let recent:Double?, baseline:Double?
    init(_ h:AMHealth) {
      metric=String(cString:h.metric); unit=String(cString:h.unit)
      state=String(cString:h.state); action=String(cString:h.action)
      rank=Int(h.rank); recentCount=Int(h.recentCount); baselineCount=Int(h.baselineCount)
      recent=h.recent<0 ? nil : h.recent
      baseline=h.baseline<0 ? nil : h.baseline
    }
    func fields(_ details:Bool) -> [String:Any] {
      var row:[String:Any]=["metric":metric,"state":state,"unit":unit]
      row["recentMedian"]=recent; row["baselineMedian"]=baseline
      if details {
        row["action"]=action
        row["recentSamples"]=recentCount; row["baselineSamples"]=baselineCount
      }
      return row
    }
    var label:String {
      switch metric {
      case "cpuPct": return "AI CPU"
      case "memoryBytes": return "AI memory"
      case "runtimeCPUPercent": return "Runtime CPU"
      case "writeBps": return "AI writes"
      default: return "Report"
      }
    }
  }
  func diagnostics(at now:Int) -> [Diagnostic] {
    let points=(history ?? []).filter{$0.count==5}.prefix(60).flatMap{$0.map{Int64($0)}}
    return points.withUnsafeBufferPointer { buffer in
      (0...4).compactMap { i -> Diagnostic? in
        let h=am_health(Int64(now),Int64(timestamp),buffer.baseAddress,Int32(buffer.count/5),
                        Int32(i),partial ? 1:0,platform=="Windows" ? 1:0)
        return h.rank<0 ? nil : Diagnostic(h)
      }.sorted{$0.rank>$1.rank}
    }
  }
}
