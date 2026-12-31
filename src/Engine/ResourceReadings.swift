import Foundation
import AgentMeterCore

/// Read the wall stamp and uptime together, at the start of counter acquisition.
/// A rejected pair becomes the new baseline, never a bridge over a clock step.
struct ResourceSampleClock {
  private var previous: (wall: Int, uptime: Double)?

  mutating func acquire(wall: Int = epoch(), uptime: Double = ProcessInfo.processInfo.systemUptime)
    -> (time: Int, seconds: Double) {
    defer { previous = (wall,uptime) }
    guard let previous else { return (wall,0) }
    return (wall,am_process_interval(uptime-previous.uptime,Double(wall)-Double(previous.wall)))
  }
}

/// A published baseline can otherwise hide the first usable power reading for
/// a full low-write interval. Arm once, only after a zero interval reached disk.
struct ResourceCacheRecovery {
  private var waitingForPair = false

  mutating func didPublish(_ load: Load?) {
    guard let load else { waitingForPair = false; return }
    if load.seconds == 0 { waitingForPair = true }
    else if shouldPublish(load) { waitingForPair = false }
  }

  func shouldPublish(_ load: Load?) -> Bool {
    guard waitingForPair, let load, am_process_seconds(load.seconds) else { return false }
    return load.power?.valid == true
  }
}

/// One sample and its coverage. Qt supplies raw OS rates over an interval. The
/// native collector stores byte deltas. Convert once at the adapter boundary.
struct ResourceCapture {
  var impact: Impact?
  var signals: EngineDiagnostics
  var updated: Int
  var liveDashboard: Bool
  var source: String

  static func savedObservation(at now:Int) -> (impact:Impact,source:String)? {
    let dashboard = ExecutionSnapshot.read(Impact.self,Impact.file)
    if let dashboard, ExecutionSnapshot.state(dashboard.load.t,now:now) == "fresh" { return (dashboard,"cache") }
    if let watcher=HeadlessSample.read(now:now) { return (watcher.impact,"history") }
    return dashboard.map { ($0,"cache") }
  }

  static func savedImpact(at now:Int) -> Impact? {
    savedObservation(at:now)?.impact
  }

  static func local(now: Int, options: ResourceOptions) throws -> ResourceCapture {
    let meter = options.topic == "diagnose" ? ExecutionSnapshot.read(Meter.self, cache) : nil
    let active = meter.flatMap { $0.matchesProfiles && ExecutionSnapshot.state($0.updated, now: now) == "fresh" ? $0 : nil }
    let measurements: Impact?
    var watcher = false
    if options.sample {
      guard EngineContext.active == nil, ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] == nil else {
        throw EngineFailure("Live sampling is unavailable in an isolated profile.", 2)
      }
      #if os(macOS) || os(Linux)
      #if os(macOS)
      let probe = MacProbe()
      #else
      let probe = LinuxProbe()
      #endif
      _ = probe.sample(epoch(), children: true)
      Thread.sleep(forTimeInterval: 0.7)
      var reading = probe.sample(epoch(), children: true)
      reading.includeChildren = true
      measurements = reading
      #else
      throw EngineFailure("This host must supply a native sample.", 2)
      #endif
    } else {
      let saved = savedObservation(at:now)
      measurements = saved.flatMap { ExecutionSnapshot.state($0.impact.load.t,now:now) == "fresh" ? $0.impact : nil }
      watcher = saved?.source == "history"
    }
    guard measurements != nil || (options.topic == "diagnose" && active != nil) else {
      throw EngineFailure("Resource sampling is disabled, stale or unavailable. Check the collector or use --sample.", 2)
    }
    var signals = EngineDiagnostics(active)
    if options.topic == "diagnose", active == nil {
      signals.partial = true
      signals.problems.append("Usage snapshot unavailable. Check collection before comparing agents and quotas.")
    }
    return ResourceCapture(impact: measurements, signals: signals,
      updated: measurements?.load.t ?? active?.updated ?? now, liveDashboard: false,
      source: options.sample ? "sample" : watcher ? "history" : "cache")
  }

  static func desktop(_ payload: ObjectMap, now: Int, topic: String) throws -> ResourceCapture {
    guard let raw = payload["impact"] as? ObjectMap, let stamp = payload["asOf"] as? Int,
          ExecutionSnapshot.state(stamp, now: now) == "fresh",
          let cores = payload["cores"] as? Int, (1...65536).contains(cores) else {
      throw EngineFailure("The desktop sample is stale or incomplete.", 2)
    }
    let impact = Impact.desktop(raw, at: stamp, cores: cores)
    let live = payload["liveDashboard"] as? Bool == true
    var signals = EngineDiagnostics(desktop: payload, now: now)
    if !live && topic == "diagnose" {
      // One-shot counters have no authority to clear collection errors. Never
      // re-import provider files or start a second collector for a diagnosis.
      if let meter = ExecutionSnapshot.read(Meter.self, cache), meter.matchesProfiles,
         ExecutionSnapshot.state(meter.updated, now: now) == "fresh" {
        signals = EngineDiagnostics(meter)
      } else {
        signals.partial = true
        signals.problems.append("Usage snapshot unavailable. Check collection before comparing agents and quotas.")
      }
    }
    return ResourceCapture(impact: impact, signals: signals, updated: stamp, liveDashboard: live,
                           source: live ? "dashboard" : "sample")
  }

  private var thresholds: ResourceThresholds { impact?.thresholds ?? ResourceThresholds() }
  private var seconds: Double { impact?.load.seconds ?? 0 }
  private func rate(_ n: Int?) -> Any {
    guard (0.1...95).contains(seconds), let n, n >= 0 else { return NSNull() }
    return Double(n) / seconds
  }
  private func counters(cpu: Double?, memory: Int?, read: Int?, written: Int?) -> ObjectMap {
    let used = (0.1...95).contains(seconds) ? cpu.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } : nil
    let share = impact?.load.share(used)
    // Keep the legacy Qt gauge bounded, retaining the actual measurement for
    // comparison with the host and the native CPU% field.
    return ["cpuPct": share.map { min(100,$0) } as Any? ?? NSNull(),
            "cpuPctRaw": share as Any? ?? NSNull(), "cpuPercent": share as Any? ?? NSNull(),
            "sampleSkew": share.map { $0 > 100 } as Any? ?? NSNull(),
            "cpuCores": used.map { $0 / 100 } as Any? ?? NSNull(),
            "memoryBytes": memory as Any? ?? NSNull(), "readBps": rate(read), "writeBps": rate(written)]
  }
  private var monitor: ObjectMap {
    let l = impact?.load
    return counters(cpu:l?.monitorCPU, memory:l?.monitorMemory, read:nil, written:l?.monitorWrites)
  }
  private func metadata(_ now: Int) -> ObjectMap {
    ["schema": 1, "asOf": updated, "updated": updated, "timestamp": updated, "ageSeconds": max(0, now - updated),
     "source": source, "liveDashboard": liveDashboard, "seconds": seconds, "sampleSeconds": seconds,
     "sampleSkew": impact?.load.sampleSkew as Any? ?? NSNull(),
     "partial": signals.partial || impact?.load.processScopeComplete == false ||
       impact?.rows.contains(where:{ $0.taskIOPartial == true }) == true]
  }

  // The managed diagnose query already grants this aggregate field set.
  // Keep process identities and all unrequested sample fields outside it.
  static let diagnosticCounters = "linkedProcesses directProcesses childProcesses cpuPct memoryBytes readBps writeBps directWriteBps childWriteBps diskWriteBps"

  func diagnostics(now: Int) -> ObjectMap {
    let observations = signals.evaluate(impact, now: now)
    var result = metadata(now)
    result["diagnostics"] = observations.map(\.json)
    result["notes"] = observations.map(\.summary)
    result["thresholds"] = thresholds.json
    result["monitor"] = monitor
    result["readErrors"] = signals.unreadable
    if let impact {
      let values = totals(impact)
      for field in Self.diagnosticCounters.split(separator:" ") {
        result[String(field)] = values[String(field)]
      }
    }
    return result
  }

  private func totals(_ data: Impact) -> ObjectMap {
    let l = data.load, rows = data.rows
    var result = counters(cpu:l.cpu, memory:l.memory, read:l.read, written:l.written)
    let childCount = rows.filter(\.child).count
    let linked = max(rows.count,l.linked ?? 0)
    result["linkedProcesses"] = linked
    result["noAIDetected"] = data.noAIDetected
    result["services"] = FleetResourceSample.services(l)
    if let power = l.power, power.valid { result["power"] = power.json }
    if linked == rows.count {
      result["directProcesses"] = rows.count - childCount
      result["childProcesses"] = childCount
    }
    result["cpuSamples"] = max(rows.filter { $0.cpu != nil }.count,l.measuredCPU ?? 0)
    result["memorySamples"] = rows.filter { $0.memory != nil }.count
    result["readSamples"] = rows.filter { $0.read != nil }.count
    result["writeSamples"] = rows.filter { $0.written != nil }.count
    result["sampleSeconds"] = l.seconds
    result["sampleSkew"] = l.sampleSkew as Any? ?? NSNull()
    result["systemCPUPercent"] = l.systemCPU as Any? ?? NSNull()
    result["systemGPUPercent"] = l.systemGPUPercent as Any? ?? NSNull()
    result["aiGPUMsPerSecond"] = l.aiGPUMsPerSecond as Any? ?? NSNull()
    result["runtimeGPUMsPerSecond"] = l.runtimeGPUMsPerSecond as Any? ?? NSNull()
    result["runtimeGPUProcesses"] = l.runtimeGPUProcesses as Any? ?? NSNull()
    result["workerProcesses"] = l.workerProcesses as Any? ?? NSNull()
    result["physicalBytes"] = l.physical > 0 ? l.physical as Any : NSNull()
    result["availableBytes"] = l.availableMemory as Any? ?? NSNull()
    result["memoryBasis"] = ResourceMemoryBasis.current.rawValue
    result["availableBasis"] = ResourceMemoryBasis.current.available
    result["directWriteBps"] = rate(l.direct)
    result["childWriteBps"] = rate(l.children)
    result["diskReadBps"] = rate(l.diskRead)
    result["diskWriteBps"] = rate(l.diskWrite)
    result["monitor"] = monitor
    result["thresholds"] = thresholds.json
    result["includeChildren"] = data.includeChildren as Any? ?? NSNull()
    result["ioSource"] = data.ioSource ?? ResourceSource.io
    result["diskSource"] = data.diskSource ?? ResourceSource.disk
    return result
  }

  /// Raw native fields keep their old meanings. Paired rate names always use
  /// normalized machine CPU, bytes/second and explicit nulls on missing data.
  private func object<T: Encodable>(_ value: T, cpu: Double?) throws -> ObjectMap {
    guard var row = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? ObjectMap else {
      throw EngineFailure("Cannot represent the resource sample.", 2)
    }
    let extra = counters(cpu:cpu, memory:row["memory"] as? Int, read:row["read"] as? Int, written:row["written"] as? Int)
    row.merge(extra) { _, new in new }
    if let load = value as? Load { row["sampleSkew"] = load.sampleSkew as Any? ?? NSNull() }
    row["directCPUPercent"] = impact?.load.share(row["directCPU"] as? Double)
    row["childCPUPercent"] = impact?.load.share(row["childCPU"] as? Double)
    return row
  }

  private func client(_ value: ClientLoad) throws -> ObjectMap {
    var row = try object(value, cpu:value.cpu)
    row["provider"] = value.id
    row["processes"] = value.count
    return row
  }

  private func process(_ value: ImpactRow, depth: Int?) throws -> ObjectMap {
    var row = try object(value, cpu: value.cpu)
    row["pid"] = value.id
    row["gpuScope"] = value.gpuScope
    row["local"] = value.isLocal
    row["depth"] = depth
    if value.child, value.root > 0 { row["parentAI"] = value.parentAI ?? value.root }
    row["linkedProcesses"] = 1
    row["childProcesses"] = value.child ? 1 : 0
    row["directProcesses"] = value.child ? 0 : 1
    row["directWriteBps"] = rate(value.child ? nil : value.written)
    row["childWriteBps"] = rate(value.child ? value.written : nil)
    row["cpuSamples"] = value.cpu == nil ? 0 : 1
    row["memorySamples"] = value.memory == nil ? 0 : 1
    row["readSamples"] = value.read == nil ? 0 : 1
    row["writeSamples"] = value.written == nil ? 0 : 1
    return row
  }

  func output(_ options: ResourceOptions, now: Int) throws -> ObjectMap {
    if options.topic == "power" { return try PowerCommand.live(self,now:now) }
    if options.topic == "diagnose" { return diagnostics(now: now) }
    guard var current = impact, current.load.cores > 0, current.load.seconds.isFinite,
          current.rows.allSatisfy({ $0.id > 0 }), Set(current.rows.map(\.id)).count == current.rows.count else {
      throw EngineFailure("Cannot use a missing or ambiguous process sample.", 2)
    }
    current.aggregateGPU()
    let l = current.load
    let subset = current.rows.filter { row in
      (options.provider.isEmpty || row.provider.lowercased() == options.provider) &&
        (options.scope == "all" || (options.scope == "local" ? row.isLocal : (options.scope == "children") == row.child))
        && (options.tree || options.pid == nil || options.pid == row.id)
    }
    func value(_ row: ImpactRow) -> Double {
      switch options.sort {
      case "ram": return Double(row.memory ?? -1)
      case "read": return Double(row.read ?? -1)
      case "write": return Double(row.written ?? -1)
      case "gpu": return row.gpuMsPerSecond ?? -1
      default: return row.cpu ?? -1
      }
    }
    let ranked = subset.sorted {
      value($0) == value($1) ? $0.id < $1.id : value($0) > value($1)
    }
    let tree = options.tree ? ProcessTree(ranked, root: options.pid) : nil
    let ordered = tree?.rows ?? ranked
    let matched = ClientLoad("matched", ordered)
    var result = metadata(now)
    result["cores"] = l.cores
    result["load"] = try object(l, cpu:l.cpu)
    result["impact"] = totals(current)
    result["matched"] = try client(matched)
    result["notes"] = current.notes + EngineDiagnostics.resources(current).filter { $0.severity == "warning" }.map(\.summary)
    result["gpuStatus"] = "Linked GPU " + gpuText(l.aiGPUMsPerSecond) + " ms/s · " + l.workerStatus
    if options.grouped {
      let clients = Impact(load:l, rows:ordered, notes:[]).clients(options.sort)
      let rows = options.compact ? [] : try clients.prefix(options.limit).map(client)
      result["matches"] = clients.count
      result["returnedCount"] = rows.count
      if !options.compact { result["clients"] = rows; result["providers"] = rows }
    } else {
      let rows = options.compact ? [] : try ordered.prefix(options.limit).map { try process($0, depth:tree?.depth[$0.id]) }
      result["matches"] = ordered.count
      result["returnedCount"] = rows.count
      if !options.compact {
        result["rows"] = rows
        result["processes"] = rows.map { row -> ObjectMap in
          var alias = row
          if let born = row["born"] as? NSNumber { alias["born"] = born.stringValue }
          return alias
        }
      }
    }
    return result
  }
}

/// A process figure and an OS estimate of available memory have different
/// scopes. A controller must use the selected machine's platform here.
enum ResourceMemoryBasis:String {
  case footprint, rss, workingSet, unknown

  init(platform:String) {
    switch platform {
    case "macOS": self = .footprint
    case "Linux": self = .rss
    case "Windows": self = .workingSet
    default: self = .unknown
    }
  }
  static var current:Self {
    #if os(macOS)
    .footprint
    #elseif os(Linux)
    .rss
    #elseif os(Windows)
    .workingSet
    #else
    .unknown
    #endif
  }
  var processes:String {
    switch self {
    case .footprint: return "Process footprints"
    case .rss: return "Process RSS"
    case .workingSet: return "Working sets"
    case .unknown: return "Process sum"
    }
  }
  var available:String {
    switch self {
    case .footprint: return "Free + inactive pages"
    case .rss: return "MemAvailable estimate"
    case .workingSet: return "Available physical RAM"
    case .unknown: return "Reported available"
    }
  }
  var explanation:String {
    switch self {
    case .footprint: return "AI memory sums process footprints, which can include compressed memory."
    case .rss: return "AI memory sums resident process pages. Shared pages can count more than once."
    case .workingSet: return "AI memory sums process working sets. Shared pages can count more than once."
    case .unknown: return "AI memory adds the reported process values. Shared memory can overlap."
    }
  }
}

enum ResourceSource {
  #if os(Windows)
  static let io = "Windows process transfers (file, network and device)"
  static let disk = "Windows PhysicalDisk total"
  #elseif os(Linux)
  static let io = "Linux paired task storage counters"
  static let disk = "Linux whole block devices"
  #else
  static let io = "macOS process storage counters"
  static let disk = "macOS disk0"
  #endif
}
