import Foundation
import AgentMeterCore

/// Deidentified chart data from the regular machine report. Rebuild an
/// allowlisted view instead of forwarding report JSON or local snapshots.
struct FleetDashboardPreview {
  let host:FleetTimeline.Host
  let report:MachineReport?
  let now:Int
  let fresh:Bool
  private var captured:Int? { host.state == "clock-skew" ? nil : report?.timestamp ?? host.timestamp }
  private var transfer:Bool { (report?.platform ?? host.platform) == "Windows" }
  private var writeLabel:String { transfer ? "AI transfers" : "AI process writes" }

  private static func safe(_ family:String) -> Bool {
    !family.utf8.contains(0) && FleetTool(id:family).valid
  }
  private var tools:[FleetTool] { (report?.tools ?? []).filter { Self.safe($0.id) } }

  private var history:[[Int]] {
    guard let captured, (1...4_102_444_800).contains(captured), captured <= now+10 else { return [] }
    var points = [Int:[Int]]()
    // Never extend a legacy report with another route's samples based on an
    // alias alone. Keep the history supplied by that actual report.
    let retained = report == nil || host.machineID != nil ? host.history : []
    let candidates = retained + (report?.history ?? []) + (report.map { [$0.point] } ?? [])
    for point in candidates where point.count == 5 {
      guard am_valid_point(Int64(captured),0,Int64(point[0]),Int64(point[1]),Int64(point[2]),
                           Int64(point[3]),Int64(point[4])) else { continue }
      let minute = point[0]/60
      if points[minute]?[0] ?? 0 <= point[0] { points[minute] = point }
    }
    return points.keys.sorted().compactMap { points[$0] }
  }

  var metrics:ObjectMap {
    var row = ObjectMap()
    if let report {
      row["sampleSeconds"] = report.sampleSeconds
      row["cores"] = report.cores
      row["systemCPUPercent"] = report.systemCPUPercent
      row["aiCPUPercent"] = report.aiCPUPercent
      row["runtimeCPUPercent"] = report.runtimeCPUPercent
      row["aiMemoryBytes"] = report.aiMemoryBytes
      row["runtimeMemoryBytes"] = report.runtimeMemoryBytes
      row["writeBytesPerSecond"] = report.writeBytesPerSecond
      row["readBytesPerSecond"] = report.readBytesPerSecond
      row["diskWriteBytesPerSecond"] = report.diskWriteBytesPerSecond
      row["diskReadBytesPerSecond"] = report.diskReadBytesPerSecond
      row["directWriteBytesPerSecond"] = report.directWriteBytesPerSecond
      row["childWriteBytesPerSecond"] = report.childWriteBytesPerSecond
      row["jobs"] = report.jobs
      row["busy"] = report.busy
      row["subagents"] = report.subagents
      row["workers"] = report.workers
      row["linked"] = report.linked
      row["measured"] = report.measured
      // Use the same single-source preference as FleetSummary, retaining
      // missing totals for hosts that only shared process counters.
      let summary = FleetSummary([report],now:report.timestamp)
      if report.tokens != nil || report.tools != nil {
        row["totalTokens"] = summary.tokens
        row["estimatedUSD"] = summary.estimatedUSD
      }
      if report.tools != nil { row["estimatedAgents"] = summary.estimatedAgents }
    } else if let point = history.last, point[0] == captured {
      if point[1] >= 0 { row["aiCPUPercent"] = Double(point[1])/10 }
      if point[2] >= 0 { row["aiMemoryBytes"] = point[2] }
      if point[3] >= 0 { row["writeBytesPerSecond"] = point[3] }
      if point[4] >= 0 { row["runtimeCPUPercent"] = Double(point[4])/10 }
    }
    return row
  }

  // Keep only numeric dimensions that the read-only dashboard can render.
  // Account references, model strings, session IDs and source paths stay out.
  private static let counts:Set<String> = [
    "input","cached","output","uncached","total","records","write","thinking","cachePct"
  ]
  private static let fields:[String:Set<String>] = [
    "agents":counts.union(["last","last15mUncached","last15mOutput","running","jobs","subagents",
                           "busySince","contextCapacity"]),
    "usage":counts.union(["estimatedUSD","pricedRecords"]),
    "models":counts,
    "processes":["cpuPct","memoryBytes","readBps","writeBps","gpuMsPerSecond"],
    "quotas":["minutes","sourceIndex","usedPct","remainingPct","reset","observed","uncapped"]
  ]
  func sharedReport(_ metrics:ObjectMap) -> ObjectMap {
    guard let captured, captured > 0, captured <= now+10 else { return [:] }
    var row = metrics
    row["fresh"] = fresh
    row["timestamp"] = captured
    row["ageSeconds"] = max(0,now-captured)
    row["history"] = history
    row["partial"] = host.partial || report?.partial == true
    row["writeBasis"] = transfer ? "process transfers" : "process storage"
    if let platform = report?.platform ?? host.platform, ["macOS","Windows","Linux"].contains(platform) {
      row["platform"] = platform
    }
    guard var report else { return row }
    row["tokensSince"] = report.tokensSince
    row["tokensPartial"] = report.tokensPartial
    row["truncated"] = report.truncated
    row["runtimes"] = report.runtimes.filter(Self.safe)
    row["localUsage"] = report.savings?.numeric
    row["tokens"] = report.tokens?.map { t -> ObjectMap in
      ["provider":t.provider,"input":t.input,"cached":t.cached,"output":t.output]
    }
    if report.tools != nil {
      row["tools"] = tools.map { t -> ObjectMap in
        var values:ObjectMap = ["id":t.id,"processes":t.processes,"children":t.children,"agents":t.agents,
                                "input":t.input,"cached":t.cached,"output":t.output,"records":t.records,"priced":t.priced]
        values["cpuPercent"] = t.cpuPercent
        values["memoryBytes"] = t.memoryBytes
        values["readBps"] = t.readBps
        values["writeBps"] = t.writeBps
        values["gpuMsPerSecond"] = t.gpuMsPerSecond
        values["estimatedUSD"] = t.estimatedUSD
        values["cacheKnown"] = t.cacheKnown
        return values
      }
    }
    row["launches"] = report.launches?.filter { Self.safe($0.key) }.mapValues {
      $0.filter { Self.safe($0.key) }
    }
    var readings = [String:[ObjectMap]]()
    for (group,entries) in report.readings ?? [:] {
      guard let fields = Self.fields[group] else { continue }
      readings[group] = entries.compactMap { entry -> ObjectMap? in
        guard Self.safe(entry.tool), group != "quotas" || (fresh && entry.current(now)) else { return nil }
        let values = entry.values.filter { fields.contains($0.key) && $0.value >= 0 }
        var result:ObjectMap = ["tool":entry.tool,"values":values]
        result["cacheKnown"] = entry.cacheKnown
        result["records"] = entry.records
        return result
      }
    }
    if readings["models"]?.isEmpty != false, let models = report.models {
      readings["models"] = models.filter { Self.safe($0.tool) }.map { m -> ObjectMap in
        let values = ["input":m.input,"cached":m.cached,"output":m.output,"total":m.input+m.cached+m.output]
        var result:ObjectMap = ["tool":m.tool,"values":values]
        result["cacheKnown"] = m.cacheKnown
        result["records"] = m.records
        return result
      }
    }
    row["readings"] = readings
    report.history = row["history"] as? [[Int]]
    row["diagnostics"] = report.diagnostics(at:now).map { $0.fields(true) }
    return row
  }

  func overview(_ data:ObjectMap) -> String {
    var parts = [String]()
    if let n = data["estimatedAgents"] as? Int { parts.append("≈\(n) " + (n == 1 ? "agent" : "agents")) }
    if let n = data["totalTokens"] as? Int { parts.append(compact(n) + " tokens") }
    if let cpu = data["aiCPUPercent"] as? Double { parts.append(pct(cpu) + " AI CPU") }
    if let ram = data["aiMemoryBytes"] as? Int { parts.append(bytes(ram) + " RAM") }
    if let writes = data["writeBytesPerSecond"] as? Int {
      parts.append(bytes(writes) + (transfer ? "/s transferred" : "/s written"))
    }
    if parts.isEmpty { return captured == nil ? "Waiting for a report" : "No shared counters" }
    return (fresh ? "" : "Last observed · ") + parts.joined(separator:" · ")
  }

  /// A small display table also works when a headless reporter shares only
  /// aggregate rates. Keep each page on its own topic, even with no readings.
  func page(_ name:FleetToolQuery.Name, shared:ObjectMap, subtitle:String) -> ObjectMap {
    let titles = name.titles
    var rows = [ObjectMap](), notes = [String]()
    if !fresh, captured != nil { notes.append("Historical report. These values describe the last observation.") }
    if shared["partial"] as? Bool == true { notes.append("The reporter supplied partial coverage.") }
    func add(_ title:String, _ value:String, _ note:String = "") {
      rows.append(["title":title,"value":value,"note":note])
    }
    func count(_ title:String, _ key:String, _ note:String = "") {
      if let n = shared[key] as? Int { add(title,n.formatted(),note) }
    }
    func cpu(_ title:String, _ key:String, _ note:String = "") {
      if let n = shared[key] as? Double { add(title,pct(n),note) }
    }
    func rate(_ title:String, _ key:String, _ note:String = "") {
      if let n = shared[key] as? Int { add(title,bytes(n) + "/s",note) }
    }
    func mix(_ name:String, _ input:Int, _ cached:String, _ output:Int, _ total:Int) {
      add(name,total.formatted() + " tokens","\(input.formatted()) input · \(cached) cached · \(output.formatted()) output")
    }
    let records = shared["readings"] as? [String:[ObjectMap]] ?? [:]
    switch name {
    case .agents,.tree:
      count("Estimated agents","estimatedAgents","Across reported tools")
      count("Busy sessions","busy")
      count("Jobs","jobs")
      count("Subagents","subagents")
      count("Workers","workers")
      count("Linked processes","linked","Processes associated with AI clients")
      for tool in tools where tool.agents > 0 || tool.processes > 0 {
        add(tool.id,"≈\(tool.agents) " + (tool.agents == 1 ? "agent" : "agents"),
            "\(tool.processes) " + (tool.processes == 1 ? "process" : "processes") + " · \(tool.children) children")
      }
      if name == .tree { notes.append("The standard report groups activity by tool. Session links require a detailed read.") }
    case .history,.analytics:
      count("Reported usage","totalTokens","Since the reporter’s local midnight")
      if tools.isEmpty {
        for t in report?.tokens ?? [] {
          mix(t.provider,t.input,CacheReading(t.cached).label,t.output,t.input+t.cached+t.output)
        }
      } else {
        for t in tools where t.total > 0 { mix(t.id,t.input,t.cacheLabel,t.output,t.total) }
      }
      notes.append("An asterisk marks incomplete cache coverage. Historical token buckets require a detailed read.")
    case .quotas:
      for row in records["quotas"] ?? [] {
        guard let tool = row["tool"] as? String, let v = row["values"] as? [String:Double],
              let minutes = v["minutes"], let observed = v["observed"], let reset = v["reset"] else { continue }
        let label = v["uncapped"] == 1 ? "No 5h cap" : pct(v["remainingPct"]) + " left"
        let note = "Observed " + duration(now-Int(observed)) + " ago · Reset in " + duration(Int(reset)-now)
        add(tool + (minutes == 300 ? " · 5h" : " · 7d"),label,note)
      }
      if rows.isEmpty { notes.append("No current quota window is available from this reporter.") }
    case .finance:
      for t in tools where t.estimatedUSD != nil {
        add(t.id,t.costText,"API estimate · \(t.priced) of \(t.records) records priced")
      }
      notes.append("Estimates cover reported API usage. Bills, plans and budgets need separate cost access.")
    case .impactLive:
      cpu("AI CPU","aiCPUPercent","Share of total machine capacity")
      cpu("System CPU","systemCPUPercent")
      if let n = shared["aiMemoryBytes"] as? Int { add("AI memory",bytes(n)) }
      count("Measured processes","measured","Processes with a CPU reading")
      for t in tools where t.cpuPercent != nil || t.memoryBytes != nil {
        add(t.id,pct(t.cpuPercent),bytes(t.memoryBytes) + " memory")
      }
    case .storage,.diskLive:
      rate("Host disk writes","diskWriteBytesPerSecond","All workloads")
      rate(writeLabel,"writeBytesPerSecond","Across tracked AI activity")
      rate("Direct clients","directWriteBytesPerSecond")
      rate("Child tools","childWriteBytesPerSecond")
      rate("Host disk reads","diskReadBytesPerSecond","All workloads")
      for t in tools {
        if let n = t.writeBps { add(t.id,bytes(n) + "/s",writeLabel) }
      }
      if transfer { notes.append("Windows process transfers can include network and device traffic.") }
      notes.append("Snapshot rates cannot establish retained growth or drive wear. Storage access adds measured history and saved checks.")
    case .savings,.lab:
      cpu("Runtime CPU","runtimeCPUPercent")
      if let n = shared["runtimeMemoryBytes"] as? Int { add("Runtime memory",bytes(n)) }
      for period in report?.savings?.periods ?? [] {
        add(period.id,period.counts.total.formatted() + " tokens","\(period.records) local requests")
      }
      for t in tools where t.id == "Local AI" || LocalEngine.isLocal(t.id) {
        mix(t.id,t.input,t.cacheLabel,t.output,t.total)
      }
    case .diagnose,.incidents:
      for item in report?.diagnostics(at:now) ?? [] {
        let label = transfer && item.metric == "writeBps" ? "AI transfers" : item.label
        add(label,item.state.replacingOccurrences(of:"-",with:" "),item.action)
      }
      if name == .incidents { notes.append("These are report diagnostics. Incident history requires a detailed read.") }
    case .settings:
      if let report { add("Reporter",report.agentMeterVersion ?? "Version unavailable",report.platform) }
      add("Connection",FleetDashboard.source(FleetDashboard.route(host.route)),"Read-only machine report")
      notes.append("This machine’s monitoring settings require a detailed read. Personal preferences stay on the reporter.")
    default: break
    }
    if rows.isEmpty && notes.isEmpty { notes.append("This reporter has no shared measurements for this page.") }
    return ["title":titles.area == titles.page ? titles.page : titles.area + " · " + titles.page,
            "subtitle":subtitle,"rows":rows,"notes":notes,"partial":!fresh || host.partial || rows.isEmpty]
  }
}
