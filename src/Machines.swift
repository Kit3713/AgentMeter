import Foundation
import AgentMeterCore

// Only count records for which a reporter supplied evidence. An older
// positive subtotal proves reads occurred, but not how many requests
// reported them. Never infer request counts from the number of hosts.
struct FleetCacheCoverage {
  private var observed: Int?
  private var missingDenominator = false
  private var legacyReads = false

  mutating func add(_ value: CacheReading) {
    guard let records = value.records, (1...1_000_000_000).contains(records) else {
      missingDenominator = true
      return
    }
    if let known = value.known {
      guard (0...records).contains(known) else { missingDenominator = true; return }
      observed = (observed ?? 0) + known
    } else if value.value != nil { legacyReads = true }
  }

  var known: Int? {
    // A numeric records subtotal is not a complete denominator if a
    // contributing reporter never counted its requests.
    if missingDenominator || (legacyReads && observed == 0) { return nil }
    return observed
  }

  static func valid(known:Int?, records:Int?, cached:Int?) -> Bool {
    if let records, !(0...1_000_000_000).contains(records) { return false }
    guard let known else { return true }
    // An inconsistent source count can leave a positive numeric subtotal
    // after clamping. cacheKnown == 0 still suppresses that measurement.
    guard let cached, cached >= 0 else { return false }
    return (0...(records ?? 1_000_000_000)).contains(known)
  }
}

// Detailed reports contain tool families, never command lines, filenames or session IDs.
struct FleetTool: Identifiable, Codable {
  let id:String
  var processes = 0, children = 0, agents = 0
  var cpuPercent:Double?, memoryBytes:Int?, readBps:Int?, writeBps:Int?, gpuMsPerSecond:Double?
  var input = 0, cached = 0, output = 0, records = 0, priced = 0
  var estimatedUSD:Double?
  var cacheKnown:Int?
  var cacheReading:CacheReading { CacheReading(cached,known:cacheKnown,records:records) }
  var cacheLabel:String { cacheReading.label }
  var cachePartial:Bool { cacheReading.partial }
  var withMeasuredCPU: Self {
    var result = self
    result.cpuPercent = MachineReport.cpu(cpuPercent)
    return result
  }
  var total:Int { input + cached + output }
  var valid:Bool {
    let known = ["Codex","Claude","Antigravity","Grok","Cursor","OpenCode","Windsurf","Gemini","ChatGPT","Local AI","Other"]
    return (known.contains(id) || LocalEngine.isLocal(id))
      && [processes,children,agents,records,priced].allSatisfy { (0...1000000000).contains($0) }
      && priced <= records && children <= processes
      && FleetCacheCoverage.valid(known:cacheKnown,records:records,cached:cached)
      && [input,cached,output,memoryBytes,readBps,writeBps].compactMap { $0 }.allSatisfy { (0...1000000000000000).contains($0) }
      && (0...101).contains(cpuPercent ?? 0) && (0...1e10).contains(gpuMsPerSecond ?? 0)
      && (0...1e12).contains(estimatedUSD ?? 0)
  }
  var costText:String { estimatedUSD.map { APICost.usd($0) + (priced < records ? "*" : "") } ?? "—" }
}
struct FleetModel:Codable {
  let tool:String, model:String
  let input:Int, cached:Int, output:Int
  var cacheKnown:Int?, records:Int?
  var cacheReading:CacheReading { CacheReading(cached,known:cacheKnown,records:records) }
  var cacheLabel:String { cacheReading.label }
  var cachePartial:Bool { cacheReading.partial }
  var valid:Bool {
    FleetTool(id:tool).valid && model.range(of:#"\A[A-Za-z0-9][A-Za-z0-9._:/+@ -]{0,95}\z"#,options:.regularExpression) != nil
      && [input,cached,output].allSatisfy { (0...1000000000000000).contains($0) }
      && FleetCacheCoverage.valid(known:cacheKnown,records:records,cached:cached)
  }
  var line:String { "\(tool) · \(model)   ·   \(input.formatted()) input   \(cacheLabel) cached   \(output.formatted()) output" }
}
struct FleetSummary: Codable {
  struct Leader: Codable {
    let host:String, value:Double
  }
  var leaders = [String:Leader]()
  var reporting = ["cpuPercent":0,"runtimeCPUPercent":0,"memoryBytes":0,"writeBps":0,
                   "processStorage":0,"windowsTransfers":0,"jobs":0,"tokens":0,"estimatedAgents":0,
                   "records":0,"estimatedUSD":0,"incompletePricing":0]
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
  var cached:Int?, cacheKnown:Int?
  var estimatedUSD:Double?, aiCPUPercent:Double?, memoryBytes:Int?, writeBps:Int?
  // Local inventory fields only. Existing reports still publish their own
  // per-process measurement, which has a different boundary on Windows.
  var reportingCores:Int?, processStorageBps:Int?, windowsTransferBps:Int?
  var byProvider = [String:Int]()
  init(_ reports:[MachineReport], now:Int) {
    var cores = 0, cpu = 0.0
    var cache = FleetCacheCoverage()
    for r in reports {
      guard r.fresh(now) else { stale += 1; continue }
      hosts += 1
      let measuredCPU = MachineReport.cpu(r.aiCPUPercent)
      let runtimeCPU = MachineReport.cpu(r.runtimeCPUPercent)
      measure("cpuPercent",r.id,measuredCPU)
      measure("memoryBytes",r.id,r.aiMemoryBytes.map(Double.init))
      measure("writeBps",r.id,r.writeBytesPerSecond.map(Double.init))
      measure("runtimeCPUPercent",r.id,runtimeCPU)
      if r.partial || measuredCPU != r.aiCPUPercent || runtimeCPU != r.runtimeCPUPercent { partialHosts += 1 }
      if let n = measuredCPU { cores += r.cores; cpu += n * Double(r.cores) }
      if let n = r.aiMemoryBytes { memoryBytes = (memoryBytes ?? 0) + n }
      if let n = r.writeBytesPerSecond {
        writeBps = (writeBps ?? 0) + n
        if r.platform == "Windows" {
          windowsTransferBps = (windowsTransferBps ?? 0) + n
          reporting["windowsTransfers",default:0] += 1
        } else {
          processStorageBps = (processStorageBps ?? 0) + n
          reporting["processStorage",default:0] += 1
        }
      }
      if let n = r.jobs { jobs += n; reporting["jobs",default:0] += 1 }
      if r.tools != nil || r.tokens != nil { reporting["tokens",default:0] += 1 }
      if r.tools != nil { detailed += 1; reporting["estimatedAgents",default:0] += 1 }
      guard let tools = r.tools, !tools.isEmpty else {
        var usage = false
        for row in r.tokens ?? [] {
          tokens += row.input + row.cached + row.output
          if row.input + row.cached + row.output > 0 {
            usage = true
            cached = (cached ?? 0) + row.cached
            cache.add(CacheReading(row.cached))
          }
        }
        if usage { reporting["incompletePricing",default:0] += 1 }
        else if r.tools != nil { reporting["records",default:0] += 1 }
        continue
      }
      var hasRecords = true, hasPrice = false, incompletePrice = r.tokensPartial == true
      for tool in tools {
        estimatedAgents += tool.agents
        byProvider[tool.id,default:0] += tool.agents
        tokens += tool.total
        if tool.total > 0 {
          if tool.records == 0 { hasRecords = false }
          if tool.estimatedUSD == nil || tool.priced < tool.records { incompletePrice = true }
          cached = (cached ?? 0) + tool.cached
          cache.add(tool.cacheReading)
        }
        records += tool.records
        priced += tool.priced
        if let cost = tool.estimatedUSD {
          hasPrice = true
          estimatedUSD = (estimatedUSD ?? 0) + cost
        }
      }
      if hasRecords { reporting["records",default:0] += 1 }
      if hasPrice { reporting["estimatedUSD",default:0] += 1 }
      if incompletePrice || !hasRecords { reporting["incompletePricing",default:0] += 1 }
    }
    if cores > 0 { reportingCores = cores; aiCPUPercent = cpu/Double(cores) }
    cacheKnown = cache.known
  }
  var apiLabel:String? {
    let partial = priced < records || (reporting["incompletePricing"] ?? 0) > 0
    return estimatedUSD.map { APICost.usd($0) + (partial ? "*" : "") }
  }
  var label:String {
    let agents = (reporting["estimatedAgents"] ?? 0) == 0 ? "—" : "≈\(estimatedAgents)"
    let usage = (reporting["tokens"] ?? 0) == 0 ? "—" : compact(tokens)
    return "\(hosts) live · \(partialHosts) partial · \(stale) stale · \(detailed) detailed · \(agents) agents · \(usage) tokens · API est. \(apiLabel ?? "—")"
  }
}

// Eligibility belongs to the viewer's selected route. Exclude this value
// from synthesized Codable in both directions, including on older reports.
// A cached observation keeps its real timestamp through pause and resume.
private struct FleetRouteState:Codable { var paused = false }
private extension KeyedEncodingContainer {
  mutating func encode(_ value:FleetRouteState,forKey key:Key) throws {}
}
private extension KeyedDecodingContainer {
  func decode(_ type:FleetRouteState.Type,forKey key:Key) throws -> FleetRouteState { FleetRouteState() }
}

/// A single host's aggregate readings. No paths, process or session IDs, or prompts.
/// An opaque, opt-in installation ID survives changes to the user's SSH alias.
struct MachineReport: Identifiable, Codable {
  private var routeState = FleetRouteState()
  var routePaused:Bool { routeState.paused }
  /// Historical cards still need the original quantities. Never use this
  /// shortcut for a live total or to authorize an operation.
  var observedSummary:FleetSummary {
    var copy = self
    copy.routeState.paused = false
    return FleetSummary([copy],now:timestamp)
  }
  var version = 1
  var machineID: String?
  var agentMeterVersion: String?
  // Set only when a one-shot poll uses the reporter's own recent collector.
  // Timestamp and sampleSeconds always remain the actual observation.
  var collectorSnapshot:Bool?
  // These optional v1 fields describe the host, separate from the linked
  // AI process sample. Old reporters cannot establish an empty scan.
  var physicalBytes:Int?, availableBytes:Int?
  var noAIDetected:Bool?
  var collectorState:String?, lastHistoryAt:Int?
  var serviceMetrics:[RuntimeServiceReading]?
  var waiting:FleetWaiting?
  var timers:TimerSummary?
  var power:PowerSample?, powerHistory:[[Int]]?, powerEnergy:PowerEnergy?
  // Bound the already shared tool totals to the reporter's actual day.
  var usageDayStart:Int?
  mutating func setCollection(source:String,snapshot:Bool) {
    collectorState = source
    if source == "desktop" || source == "history" { collectorSnapshot = true }
    if source == "history" { lastHistoryAt = timestamp }
    if snapshot { timers = TimerStore.peek(now:timestamp) }
    else { serviceMetrics = nil; waiting = nil; timers = nil }
  }
  var systemHistory:[[Int]]?
  var systemPoint:[Int] {
    let cpu = Self.cpu(systemCPUPercent).map { Int(($0 * 10).rounded()) } ?? -1
    return [timestamp,cpu,availableBytes ?? -1,diskReadBytesPerSecond ?? -1,diskWriteBytesPerSecond ?? -1]
  }
  static func validSystemPoint(_ point:[Int], at timestamp:Int) -> Bool {
    guard point.count == 5, (1...4_102_444_800).contains(timestamp),
          point[0] > 0, point[0] <= timestamp, point[0] > timestamp-3600,
          (-1...1000).contains(point[1]) else { return false }
    return point.dropFirst(2).allSatisfy { (-1...1_000_000_000_000_000).contains($0) }
  }
  mutating func includeSystemHistory(_ prior:inout [[Int]]) {
    prior.removeAll { !Self.validSystemPoint($0,at:timestamp) ||
                      $0[0]/60 <= timestamp/60-60 || $0[0]/60 >= timestamp/60 }
    prior.append(systemPoint)
    systemHistory = prior
  }
  // A reordered account list can keep the same length. Never attach today's
  // per-profile totals to a different identity, date or stale observation.
  static func currentMeter(_ meter:Meter, now:Int) -> Bool {
    MonitorCommand.valid(meter) && ExecutionSnapshot.state(meter.updated,now:now) == "fresh" &&
      midnight(meter.updated) == midnight(now)
  }
  static func cachedMeter(now:Int) -> Meter? {
    guard let meter = ExecutionSnapshot.read(Meter.self,cache), currentMeter(meter,now:now) else { return nil }
    return meter
  }
  /// Sampling windows can cross CPU accounting ticks. Keep the raw archive
  /// intact and suppress out-of-capacity observations only in shared reports.
  static func cpu(_ percentage: Double?) -> Double? {
    guard let percentage, (0...100).contains(percentage) else { return nil }
    return percentage
  }
  // Some v1 reporters admitted one point above the host's capacity to
  // tolerate CPU tick skew. Preserve the observation and other counters,
  // but never turn it into a CPU sample in a mean, ranking or chart.
  static func measuredPoint(_ point:[Int]) -> [Int] {
    guard point.count == 5, point[1] > 1000 || point[4] > 1000 else { return point }
    var row = point
    if row[1] > 1000 { row[1] = -1 }
    if row[4] > 1000 { row[4] = -1 }
    return row
  }
  var historyKey: String { machineID ?? "legacy:" + id.lowercased() }
  var partial: Bool { truncated == true || tokensPartial == true || (tools == nil && tokens == nil) }
  var point: [Int] {
    func tenths(_ value: Double?) -> Int { Self.cpu(value).flatMap { Int(exactly: ($0 * 10).rounded()) } ?? -1 }
    return [timestamp, tenths(aiCPUPercent), aiMemoryBytes ?? -1,
            writeBytesPerSecond ?? -1, tenths(runtimeCPUPercent)]
  }
  var localUsage:[[String:Int]]?
  var savings: Savings? {
    guard tokensPartial != true, let localUsage, (localUsage.last?["records"] ?? 0) > 0 else { return nil }
    return Savings(reported: localUsage)
  }
  static func comparison(_ reports: [MachineReport], _ now: Int) -> (Savings, Int, Int) {
    var total = Savings(), covered = 0, live = 0
    for report in reports where report.fresh(now) {
      live += 1
      guard let estimate = report.savings else { continue }
      for i in total.periods.indices { total.periods[i].add(estimate.periods[i]) }
      covered += 1
    }
    return (total, covered, live)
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
    var coverage = [String:FleetCacheCoverage]()
    for c in sample.clients("cpu") {
      var t = FleetTool(id:c.id)
      t.processes = c.count; t.children = c.tools; t.cpuPercent = Self.cpu(sample.load.share(c.cpu))
      t.memoryBytes = c.memory; t.readBps = perSecond(c.read,sampleSeconds)
      t.writeBps = perSecond(c.written,sampleSeconds); t.gpuMsPerSecond = c.gpuMsPerSecond
      groups[c.id] = t
    }
    for i in live.today.indices where sources.indices.contains(i) && live.today[i].total > 0 {
      let name = ["Codex","Claude","Antigravity","Antigravity","Grok","Other","Local AI"][sources[i].kind]
      var t = groups[name] ?? FleetTool(id:name)
      let c = live.today[i]
      t.input += c.fresh; t.cached += c.cached; t.output += c.output
      let reading = live.cacheReads(i)
      coverage[name,default:FleetCacheCoverage()].add(reading)
      t.cacheKnown = coverage[name]?.known
      if let costs = live.costs, costs.indices.contains(i) {
        let cost = costs[i]
        t.records += reading.records ?? cost.records; t.priced += cost.priced
        if cost.priced > 0 { t.estimatedUSD = (t.estimatedUSD ?? 0) + cost.total }
      } else { t.records += reading.records ?? 0 }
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
        let row = FleetModel(tool:family,model:String(parts[1]),input:c.fresh,cached:c.cached,output:c.output,
                             cacheKnown:c.cacheCoverage?.known,records:c.cacheCoverage?.records)
        if row.valid { rows.append(row) }
      }
      models = Array(rows.sorted { $0.input+$0.cached+$0.output > $1.input+$1.cached+$1.output }.prefix(24))
    }
    tools = groups.values.sorted { $0.id < $1.id }
    if midnight(meter.updated) == midnight(timestamp) { usageDayStart = midnight(timestamp) }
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
      var inventory = merge(ssh, shared, now: now, policy: policy, pauses:FleetHub.Pauses())
      if linked { HubRole.appendLinks(&inventory, now: now, policy: policy) }
      return inventory
    } catch { return Inventory(unavailable: true) }
  }

  static func merge(_ ssh: Inventory, _ shared: Inventory, now: Int, policy: FleetPolicy? = nil,
                    pauses:FleetHub.Pauses? = nil) -> Inventory {
    var result = Inventory(ignored: ssh.ignored + shared.ignored,
                           unavailable: ssh.unavailable || shared.unavailable, pauses:pauses)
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
    machineID = (try? FleetPolicy.load())?.publicID
    agentMeterVersion = AM_VERSION
    self.platform = platform
    timestamp = l.t
    cores = l.cores
    sampleSeconds = l.seconds
    systemCPUPercent = Self.cpu(l.systemCPU)
    physicalBytes = l.physical > 0 ? l.physical : nil
    if let available = l.availableMemory, available >= 0, available <= l.physical {
      availableBytes = available
    }
    noAIDetected = sample.noAIDetected
    power = l.power
    serviceMetrics = platform == "Linux" ? l.serviceMetrics : nil
    aiCPUPercent = Self.cpu(l.machineShare)
    aiMemoryBytes = l.memory
    runtimeCPUPercent = Self.cpu(l.share(cpuSum(sample.localRows)))
    runtimeMemoryBytes = measuredSum(sample.localRows.map { $0.memory })
    writeBytesPerSecond = l.storageRateBytes(\.written)
    readBytesPerSecond = l.storageRateBytes(\.read)
    diskReadBytesPerSecond = l.storageRateBytes(\.diskRead)
    diskWriteBytesPerSecond = l.storageRateBytes(\.diskWrite)
    directWriteBytesPerSecond = l.storageRateBytes(\.direct)
    childWriteBytesPerSecond = l.storageRateBytes(\.children)
    linked = sample.linkedProcessCount
    measured = max(sample.rows.filter { $0.cpu != nil }.count,l.measuredCPU ?? 0)
    runtimes = Set(sample.localRows.map { $0.provider }).sorted()
  }
  func fresh(_ now: Int) -> Bool { !routePaused && (now - 150...now + 10).contains(timestamp) }
  var valid: Bool {
    guard machineID.map(FleetID.valid) ?? true, agentMeterVersion.map(FleetID.validVersion) ?? true,
      localUsage.map({ Savings(reported: $0) != nil }) ?? true, version == 1, Self.validName(id), ["macOS","Linux","Windows"].contains(platform),
      (1...65536).contains(cores), (1...4102444800).contains(timestamp),
      sampleSeconds.isFinite, sampleSeconds > 0, sampleSeconds <= 95,
      agentMeterVersion == nil || sampleSeconds >= 0.1,
      (0...10000000).contains(linked), (0...linked).contains(measured),
      runtimes.count <= 16, runtimes.allSatisfy(LocalEngine.isLocal)
    else { return false }
    if let physicalBytes, !(1...1_000_000_000_000_000).contains(physicalBytes) { return false }
    if let availableBytes, availableBytes < 0 || availableBytes > (physicalBytes ?? -1) { return false }
    if let collectorState, !["desktop","history","on-demand","unknown"].contains(collectorState) { return false }
    if let lastHistoryAt, lastHistoryAt <= 0 || lastHistoryAt > timestamp+5 { return false }
    if let waiting, !waiting.valid(at:timestamp) || (waiting.tools.first?.count ?? 0) > linked { return false }
    guard validPower else { return false }
    if let timers, !timers.valid(at:timestamp) { return false }
    if let start = usageDayStart {
      guard tools != nil, (0...timestamp).contains(start), timestamp-start <= 90_000,
            tokensSince == nil || tokensSince == start else { return false }
    }
    if let serviceMetrics {
      guard platform == "Linux", serviceMetrics.count <= RuntimeServiceReading.ids.count,
            Set(serviceMetrics.map(\.id)).count == serviceMetrics.count,
            serviceMetrics.allSatisfy(\.valid) else { return false }
    }
    if noAIDetected == true {
      guard linked == 0, measured == 0, serviceMetrics?.isEmpty != false, (aiCPUPercent ?? 0) == 0,
            [aiMemoryBytes,writeBytesPerSecond,readBytesPerSecond,directWriteBytesPerSecond,childWriteBytesPerSecond]
              .allSatisfy({ ($0 ?? 0) == 0 }) else { return false }
    }
    if let systemHistory {
      guard !systemHistory.isEmpty, systemHistory.count <= 60 else { return false }
      var previous = -1
      for point in systemHistory {
        guard Self.validSystemPoint(point,at:timestamp), point[0]/60 > previous else { return false }
        previous = point[0]/60
      }
    }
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
    let list = tokens.map { "\($0.provider) \(compact($0.uncached)) + \(CacheReading($0.cached).compactLabel) cached" }
    return (list.isEmpty ? "none" : list.joined(separator: ", ")) + (tokensPartial == true ? " (partial)" : "")
  }
  struct Inventory {
    var items = [MachineReport]()
    var connections = [String:String]()
    var ignored = 0
    var unavailable = false
    // A valid SSH registration can share its installation with another alias.
    // Its connection still exists even though only one row contributes totals.
    var directAliases = [String:String]()
    var pauses:FleetHub.Pauses?

    /// Both identity and label are unique in a visible fleet. An identity
    /// collision never upgrades a folder or hub into an SSH target.
    mutating func insert(_ observation: MachineReport, via route: String, now: Int, policy: FleetPolicy? = nil) {
      var item = observation
      item.routeState.paused = pauses?.contains(item.id,via:route) == true
      let alias = item.id.lowercased()
      guard policy?.accepts(item) != false else { ignored += 1; return }
      if route == "ssh", let machineID = item.machineID { directAliases[alias] = machineID }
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

extension Impact {
  /// A collector may send fewer detail rows than the number it linked.
  /// The direct counter is bytes. Each child belongs in this count once.
  var linkedProcessCount:Int { max(rows.count,load.linked ?? 0) }
}

/// Speeds from an AI speed monitor (github.com/abc3-Mac/ai-speed-monitor) at an address the user enters.
struct SpeedReport: Decodable {
  static let pollSeconds:TimeInterval = 4
  static let liveSeconds:TimeInterval = 60
  // Local receipt timing cannot be supplied or overridden by the feed.
  private enum CodingKeys:String,CodingKey { case hosts }
  private var requestedAt = Date()
  struct Host: Decodable, Identifiable {
    struct Memory: Decodable { let gpu_temp: Double? }
    let name: String, model: String?
    let last_write: Double?, live_write: Double?, phase: String?, recent_n: Int?
    private var seen_ago: Double?
    let mem: Memory?, hot: Double?, periods: [String: [Double]]?
    var id: String { name }
    fileprivate func aged(by elapsed:TimeInterval) -> Self {
      var value = self
      value.seen_ago = age.flatMap { elapsed >= 0 ? $0 + elapsed : nil }
      return value
    }
    var age:Double? { seen_ago.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } }
    var fresh:Bool { (age ?? .infinity) < SpeedReport.liveSeconds }
    private var phaseName:String? { phase?.trimmingCharacters(in:.whitespacesAndNewlines).lowercased() }
    var busy:Bool { fresh && (liveSpeed != nil || phaseName == "writing" || (recent_n ?? 0) > 0) }
    var liveSpeed:Double? {
      guard fresh, phaseName != "idle", let n = live_write, n.isFinite, n > 0 else { return nil }
      return n
    }
    var speed:Double? { liveSpeed ?? last_write.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
    var rateLabel:String {
      guard let n = speed else { return fresh ? "—" : age == nil ? "Age unknown" : "Stale" }
      let amount = n < 0.01 ? "<0.01" : n.formatted(.number.precision(.fractionLength(0...2)))
      return (liveSpeed != nil ? "Live " : "Last ") + amount
    }
    var temperatureC:Double? {
      guard fresh, let t = mem?.gpu_temp, (0...250).contains(t) else { return nil }
      return t
    }
    var hotNow:Bool {
      guard let t = temperatureC else { return false }
      let threshold = hot ?? 80
      return (0...250).contains(threshold) && t >= threshold
    }
    var idleAllWeek:Bool {
      guard fresh, !busy, let week = periods?["week"], !week.isEmpty else { return false }
      return week.allSatisfy { $0 == 0 }
    }
  }
  let hosts: [Host]
  func visible(at now:Date) -> [Host] {
    // Include request latency. An old response cannot keep reporting live
    // speed or heat after a stalled request, clock correction or sleep.
    let elapsed = now.timeIntervalSince(requestedAt)
    return Array(hosts.lazy.map { $0.aged(by:elapsed) }.filter { !$0.idleAllWeek }.prefix(8))
  }
  static let preference = "speedMonitor"
  static func address(_ text: String?) -> URL? {
    guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
      let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil
    else { return nil }
    return url.path.hasSuffix("/api/state") ? url : url.appendingPathComponent("api/state")
  }
  static func parse(_ data: Data, requestedAt:Date = Date()) -> SpeedReport? {
    guard data.count <= 1_048_576, var report = try? JSONDecoder().decode(Self.self,from:data) else { return nil }
    report.requestedAt = requestedAt
    return report
  }
}

enum MachineCommand {
  static let guide = """
  agentmeter report --name HOST [--tokens] [--details] [--snapshot] [--models] [--history] [--announce] [--folder DIR [--every 15..60]]
  agentmeter machines [--folder DIR] [--name HOST] [--json] [--compact]
  report samples this machine for one second. The default shares only resource counters.
  Without --folder it prints JSON. Token counting keeps log cursors in memory only.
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
  /// Both command-line hosts validate the complete command before opening a
  /// usage source or starting the one-second process sample.
  struct Options: Equatable {
    let reporting: Bool
    let name: String?
    let folder: URL?
    let interval: Int
    let snapshot, models, details, tokens, history, announce, json, compact: Bool

    init(_ args: [String]) throws {
      guard args.first == "report" || args.first == "machines" else { throw EngineFailure(guide) }
      reporting = args.first == "report"
      let switches = reporting ? ["--tokens","--details","--models","--snapshot","--history","--announce"]
                               : ["--json","--compact"]
      var values = [String:String]()
      var it = args.dropFirst().makeIterator()
      while let key = it.next() {
        guard values[key] == nil else { throw EngineFailure(guide) }
        if switches.contains(key) { values[key] = "yes"; continue }
        guard key == "--name" || key == "--folder" || (reporting && key == "--every"),
              let value = it.next(), !value.isEmpty, !value.hasPrefix("--"), !value.utf8.contains(0)
        else { throw EngineFailure(guide) }
        values[key] = value
      }
      name = values["--name"]
      guard name.map(MachineReport.validName) ?? !reporting else { throw EngineFailure(guide) }
      folder = values["--folder"].map { URL(fileURLWithPath:$0,isDirectory:true) }
      snapshot = values["--snapshot"] != nil
      models = values["--models"] != nil
      details = values["--details"] != nil || models || snapshot
      tokens = values["--tokens"] != nil
      history = values["--history"] != nil
      announce = values["--announce"] != nil
      json = values["--json"] != nil
      compact = values["--compact"] != nil
      if let raw = values["--every"] {
        guard folder != nil, let n = Int(raw), (15...60).contains(n) else { throw EngineFailure(guide) }
        interval = n
      } else { interval = 0 }
      guard !(snapshot && folder != nil), !announce || interval > 0 else { throw EngineFailure(guide) }
      if reporting, let folder {
        var directory: ObjCBool = false
        guard fm.fileExists(atPath:folder.path,isDirectory:&directory), directory.boolValue else {
          throw EngineFailure("Cannot write report. Check the selected directory.",2)
        }
      }
    }
  }

  static func inventory(_ options: Options, now: Int) throws -> String {
    guard !options.reporting else { throw EngineFailure(guide) }
    let inventory: MachineReport.Inventory
    if let folder = options.folder {
      do {
        inventory = MachineReport.merge(.init(), MachineReport.scan(folder), now:now, policy:try FleetPolicy.load())
      } catch { throw EngineFailure("Cannot read the fleet policy.",2) }
    } else { inventory = MachineReport.combined(MachineReport.folder, now:now) }
    guard !inventory.unavailable || !inventory.items.isEmpty else { throw EngineFailure("Reports folder unavailable",2) }
    let reports = inventory.items.filter { options.name == nil || $0.id == options.name }
    let fleet = FleetSummary(reports,now:now)
    if options.compact || options.json {
      let summary = try JSONSerialization.jsonObject(with:JSONEncoder().encode(fleet))
      var document: [String:Any] = ["fleet":summary, "ignored":inventory.ignored]
      if !options.compact {
        document["machines"] = try reports.map { r -> [String:Any] in
          guard var fields = try JSONSerialization.jsonObject(with:JSONEncoder().encode(r)) as? [String:Any]
          else { throw EngineFailure("Unable to encode machine report.",2) }
          fields["connection"] = inventory.connections[r.id.lowercased()]
          fields["fresh"] = r.fresh(now)
          if r.routePaused { fields["paused"] = true }
          fields["ageSeconds"] = max(0,now - r.timestamp)
          fields["memoryBasis"] = r.platform == "Linux" ? "rss" : r.platform == "Windows" ? "workingSet" : "footprint"
          return fields
        }
      }
      return String(decoding:try JSONSerialization.data(withJSONObject:document,options:[.sortedKeys]),as:UTF8.self)
    }
    var lines = [fleet.label]
    for r in reports {
      let state = r.routePaused ? "PAUSED" : r.fresh(now) ? "current" : "STALE"
      let text = [r.id,r.platform,state,"age=\(max(0,now-r.timestamp))s","AI",pct(MachineReport.cpu(r.aiCPUPercent)),
                  "runtimes",pct(MachineReport.cpu(r.runtimeCPUPercent)),"RAM",bytes(r.aiMemoryBytes),
                  r.platform == "Windows" ? "process-transfers" : "process-writes",bytes(r.writeBytesPerSecond)+"/s",
                  r.runtimes.joined(separator:",")]
      lines.append(text.joined(separator:" "))
      for tool in r.tools ?? [] {
        lines.append("  \(tool.id) ≈ \(tool.agents) agents \(pct(MachineReport.cpu(tool.cpuPercent))) CPU \(bytes(tool.memoryBytes)) RAM \(tool.total) tokens \(tool.costText)")
      }
      for model in r.models ?? [] { lines.append("  " + model.line) }
      if let history = r.history { lines.append("  \(history.count) resource samples · use --json for measurements") }
      if let usage = r.tokenSummary { lines.append("  tokens since host midnight · " + usage) }
    }
    if reports.isEmpty { lines.append("No matching reports") }
    if inventory.ignored > 0 { lines.append("Ignored \(inventory.ignored) unreadable, invalid or excess reports") }
    return lines.joined(separator:"\n")
  }

  /// One invocation owns one set of ephemeral log cursors and, if requested,
  /// its minute history. A plain report never opens a meter or token reader.
  final class Reporter {
    let options: Options
    let name: String
    private var counter: TokenCounter?
    private var history = [[Int]](), systemHistory = [[Int]](), powerHistory = [[Int]]()
    private var recentHeadless:HeadlessSample?

    init(_ options: Options, now: Int) throws {
      guard options.reporting, let name = options.name else { throw EngineFailure(guide) }
      self.options = options
      self.name = name
      if options.snapshot, !options.tokens, !options.history, options.interval == 0, options.folder == nil {
        recentHeadless = HeadlessSample.read(now:now)
      }
      // Import before the first process sample. Reuse these same cursors
      // between intervals without starting an archive writer or collector.
      if options.tokens || (options.details && MachineReport.cachedMeter(now:now) == nil) {
        counter = TokenCounter(includeDetailedSources:options.details)
        if options.interval == 0 && recentHeadless == nil { _ = counter?.update(now) }
      }
    }

    /// Several controllers can look at the same machine at once. Use the
    /// same app observation rather than starting a sampler for each viewer.
    /// A mismatched pair, old or future data, or an invalid report goes
    /// through the original fresh-probe path. Continuous publishers keep
    /// their own sampling windows and cursors.
    func published(now:Int, platform:String) -> Data? {
      guard options.snapshot, !options.tokens, !options.history, options.interval == 0,
            options.folder == nil else { return nil }
      let desktop = ExecutionSnapshot.read(Impact.self,Impact.file)
      if let saved = recentHeadless, saved.impact.load.t > (desktop?.load.t ?? 0),
         let view = try? saved.usage(now:now) {
        return try? encode(saved.impact,platform:platform,published:view.meter,headless:saved)
      }
      guard let sample = desktop,
            (now-30...now).contains(sample.load.t), midnight(sample.load.t) == midnight(now),
            (1...65_536).contains(sample.load.cores), sample.rows.count <= 65_536,
            am_process_seconds(sample.load.seconds),
            let meter = MachineReport.cachedMeter(now:now),
            (now-30...now).contains(meter.updated), abs(sample.load.t-meter.updated) <= 5 else { return nil }
      return try? encode(sample,platform:platform,published:meter)
    }

    func encode(_ sample: Impact, platform: String, published:Meter? = nil,
                headless:HeadlessSample? = nil) throws -> Data? {
      let load = sample.load
      // Qt may have no recognized AI process on an otherwise readable host.
      let observed = load.visible > 0 || load.monitorMemory != nil || load.monitorCPU != nil
      guard observed, am_process_seconds(load.seconds) else {
        if options.interval > 0 { return nil }
        throw EngineFailure("No usable sample. Retry after wake.",2)
      }
      var report = MachineReport(name:name,platform:platform,sample:sample)
      report.setCollection(source:headless != nil ? "history" : published == nil ? "on-demand" : "desktop",
                           snapshot:options.snapshot)
      if options.snapshot {
        report.waiting = headless?.waiting
        report.includeHourEnergy()
      }
      if published != nil {
        report.collectorSnapshot = true
        if sample.includeChildren == false { report.truncated = true }
      }
      if options.details, !options.tokens, let live = published ?? MachineReport.cachedMeter(now:load.t) {
        report.enrich(sample,meter:live,shareModels:options.models)
        if options.snapshot { report.capture(sample,live,options.models) }
        report.tokensPartial = !live.problems.isEmpty
      } else if options.details || options.tokens {
        let reader = counter ?? TokenCounter(includeDetailedSources:options.details)
        counter = reader
        report.tokens = reader.update(report.timestamp,budget:options.interval > 0 ? 5 : 0)
        report.tokensSince = reader.since
        report.tokensPartial = reader.partial
        if options.snapshot { report.capture(sample,reader.meter,options.models) }
        if options.details { report.enrich(sample,meter:reader.meter,shareModels:options.models) }
      }
      if options.details, report.tokensPartial != true, !Savings.indices.isEmpty, let archive = try? Archive(),
         let local = try? Savings.load(archive,report.timestamp), local.first != nil {
        report.localUsage = local.numeric
      }
      guard report.valid else {
        if options.interval > 0 { return nil }
        throw EngineFailure("No usable sample. Retry after wake.",2)
      }
      if options.history {
        report.includeHistory(&history)
        report.includeSystemHistory(&systemHistory)
        report.includePowerHistory(&powerHistory)
      }
      let limit = options.snapshot ? 524_288 : 16_384
      var bytes = try JSONEncoder().encode(report)
      while bytes.count > limit, (report.history?.count ?? 0) > 1 {
        report.history?.removeFirst()
        if (report.systemHistory?.count ?? 0) > 1 { report.systemHistory?.removeFirst() }
        if (report.powerHistory?.count ?? 0) > 1 { report.powerHistory?.removeFirst() }
        bytes = try JSONEncoder().encode(report)
      }
      guard bytes.count <= limit else { throw EngineFailure("Report too large. Try without --models.",2) }
      return bytes
    }
  }

  static func run(_ args: [String]) {
    do {
      let options = try Options(args)
      // Inventory uses the selected reports folder and direct cache. Opening
      // a reporter catalog here would hide the native folder preference and
      // inspect unrelated provider settings for a read-only query.
      if !options.reporting {
        print(try inventory(options,now:epoch()))
        return
      }
      let context = EngineContext.active ?? EngineContext.nativeCatalog(
        skipUsageArchive:!options.details, metadataOnly:!options.details && !options.tokens)
      try EngineContext.$active.withValue(context) { try perform(options) }
    } catch let error as EngineFailure {
      Report.fail(error.message,error.code)
    } catch { Report.fail("Cannot write report. Check the selected directory.",2) }
  }

  private static func perform(_ options: Options) throws {
    #if os(macOS)
    let probe = MacProbe()
    let platform = "macOS"
    var announcement: NetService?
    if options.announce, let name = options.name {
      announcement = NetService(domain:"local.",type:"_agentmeter._tcp.",name:name,port:9)
      announcement?.publish(options:.noAutoRename)
    }
    defer { announcement?.stop() }
    #elseif os(Linux)
    let probe = LinuxProbe()
    let platform = "Linux"
    if options.announce { throw EngineFailure("Use your platform's DNS-SD publisher or folder discovery.") }
    #else
    throw EngineFailure("This platform has no process sampler.",2)
    #endif
    #if os(macOS) || os(Linux)
    let reporter = try Reporter(options,now:epoch())
    if let bytes = reporter.published(now:epoch(),platform:platform) {
      print(String(decoding:bytes,as:UTF8.self))
      return
    }
    _ = probe.sample(epoch(),children:true)
    Thread.sleep(forTimeInterval:1)
    repeat {
      try AgentAccess.cli(["report"],repeatSample:true)
      let sample = probe.sample(epoch(),children:true)
      if let bytes = try reporter.encode(sample,platform:platform) {
        if let folder = options.folder {
          let url = folder.appendingPathComponent(reporter.name + MachineReport.suffix)
          if fm.fileExists(atPath:url.path) && MachineReport.read(url)?.id != reporter.name {
            throw EngineFailure("Destination is not a matching report.",2)
          }
          try bytes.write(to:url,options:.atomic)
        } else { print(String(decoding:bytes,as:UTF8.self)) }
      }
      if options.interval > 0 { RunLoop.current.run(until:Date().addingTimeInterval(Double(options.interval))) }
    } while options.interval > 0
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
    guard !routePaused else { return [] }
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
