import Foundation
import AgentMeterCore

// Platform adapters provide monotonic, per-process counters. No command arguments or file contents.
struct Counter {
  var pid: Int, parent: Int, born: UInt64, name: String
  var cpu: Double?, memory: Int?, read: Int?, written: Int?
  var taskEnergyNJ:UInt64? = nil // Cumulative. Only differences leave the sampler.
}
func gpuRate(_ current: UInt64, _ previous: UInt64, _ seconds: Double) -> Double? {
  let rate = am_gpu_rate(current, previous, seconds)
  return rate >= 0 ? rate : nil
}
func gpuText(_ n: Double?) -> String {
  guard let n else { return "—" }
  return n > 0 && n < 0.1 ? "<0.1" : String(format:"%.1f",n)
}
struct ImpactRow: Codable, Identifiable {
  var born: UInt64? = nil
  var launchedBy: String? = nil
  var parentAI: Int? = nil
  var gpuMsPerSecond: Double?
  var id: Int, parent: Int, root: Int, name: String, provider: String, child: Bool
  var cpu: Double?, memory: Int?, read: Int?, written: Int?
  // A Linux reading can include stable pairs and verified in-interval thread starts.
  var taskIOPartial: Bool? = nil
  var taskEnergyNJ:Int? = nil // Paired process delta, never a lifetime total.
}
struct Load: Codable {
  var systemGPUPercent: Double?, aiGPUMsPerSecond: Double?, runtimeGPUMsPerSecond: Double?
  var runtimeGPUProcesses: Int?, workerProcesses: Int?
  var t: Int, seconds: Double, cores: Int, physical: Int
  var systemCPU: Double?, swap: Int?, thermal: String
  var diskRead: Int?, diskWrite: Int?
  var cpu: Double?, memory: Int?, read: Int?, written: Int?
  var direct: Int?, children: Int?, other: Int?, visible: Int, sampled: Int
  var directCPU: Double?, childCPU: Double?, peakCPUPercent: Double?, peakMemoryBytes: Int?
  var measuredCPU: Int?, linked: Int?
  // A rollup may contain valid system ticks during a gap in process CPU,
  // or vice versa. Older archives only carried the total sample duration.
  // Emit these overrides solely for a partially observed average.
  var cpuObservedSeconds: Double? = nil
  var systemCPUObservedSeconds: Double? = nil
  // Only a mixed-capacity rollup needs this. The raw CPU field still
  // represents occupied cores and cannot use a single final divisor.
  var meanMachineShare: Double? = nil
  var gpuObservedSeconds: Double? = nil
  var linkedGPUObservedSeconds: Double? = nil
  var runtimeObservedSeconds: Double?
  var runtimeCPU: Double?, runtimeMemory: Int?, runtimeRead: Int?, runtimeWritten: Int?
  var monitorCPU: Double?, monitorMemory: Int?, monitorWrites: Int?
  // True when the observed process and host totals cannot describe one
  // instant. Preserve the measured CPU for history and mark the mismatch.
  var sampleSkew: Bool? = nil
  // Host-reported available bytes. The sum of process footprints cannot supply this.
  var availableMemory: Int? = nil
  // Scope is the user running the collector. A successful scan with no
  // linked processes differs from a sampler that returned no results.
  var processScopeComplete: Bool? = nil
  // Service groups may overlap process measurements. Never add these
  // group totals to the calling user's AI counters.
  var serviceMetrics: [RuntimeServiceReading]? = nil
  // Captured alongside the counters. A saved poll keeps its original
  // calibration and sensor scope even if settings change later.
  var power: PowerSample? = nil
  var powerSlices: PowerSlices? = nil
  // Local archive metadata only. Never attach to live or exported reports.
  var storage: StorageEvidence? = nil
  var ioTiming: StorageTiming? = nil
}
struct ClientLoad: Codable, Identifiable {
  var gpuMsPerSecond: Double?
  var id: String, count: Int, tools: Int, cpu: Double?, memory: Int?, read: Int?, written: Int?,
    direct: Int?, children: Int?
  var directCPU: Double?, childCPU: Double?, measuredCPU: Int
  init(_ name: String, _ rows: [ImpactRow]) {
    let gpu = rows.compactMap { $0.gpuMsPerSecond }
    gpuMsPerSecond = gpu.isEmpty ? nil : gpu.reduce(0,+)
    id = name
    count = rows.count
    let directRows = rows.filter { !$0.child }
    tools = count - directRows.count
    let measured = rows.compactMap { $0.cpu }
    measuredCPU = measured.count
    directCPU = cpuSum(directRows)
    let childRows = rows.filter { $0.child }
    childCPU = cpuSum(childRows)
    cpu = measured.isEmpty ? nil : measured.reduce(0, +)
    memory = measuredSum(rows.map { $0.memory })
    read = measuredSum(rows.map { $0.read })
    written = measuredSum(rows.map { $0.written })
    direct = measuredSum(directRows.map { $0.written })
    children = measuredSum(rows.filter { $0.child }.map { $0.written })
  }
  func rank(_ sort: String) -> Double {
    switch sort.lowercased() {
    case "gpu": return gpuMsPerSecond ?? -1
    case "memory", "ram": return Double(memory ?? -1)
    case "reads", "read": return Double(read ?? -1)
    case "writes", "write": return Double(written ?? -1)
    default: return cpu ?? -1
    }
  }
}
struct Impact: Codable {
  var noAIDetected:Bool? {
    if load.serviceMetrics?.isEmpty == false { return false }
    guard load.processScopeComplete == true, load.visible > 0,
          (0.1...95).contains(load.seconds) else { return nil }
    guard rows.isEmpty, (load.linked ?? 0) == 0, (load.measuredCPU ?? 0) == 0 else { return false }
    guard (load.cpu ?? 0) == 0, (load.memory ?? 0) == 0, (load.read ?? 0) == 0,
          (load.written ?? 0) == 0, (load.direct ?? 0) == 0, (load.children ?? 0) == 0 else { return nil }
    return true
  }
  func clients(_ sort: String) -> [ClientLoad] {
    Dictionary(grouping: rows, by: { $0.provider }).map { ClientLoad($0.key, $0.value) }.sorted {
      let a = $0.rank(sort)
      let b = $1.rank(sort)
      return a == b ? $0.id < $1.id : a > b
    }
  }
  var load: Load, rows: [ImpactRow], notes: [String]
  var thresholds: ResourceThresholds? = nil
  var ioSource: String? = nil, diskSource: String? = nil
  var includeChildren: Bool? = nil
  static var file: URL { support.appendingPathComponent("impact.json") }
}
func cpuSum(_ rows: [ImpactRow]) -> Double? {
  let values = rows.compactMap { $0.cpu }
  return values.isEmpty ? nil : values.reduce(0,+)
}
func measuredSum(_ values: [Int?]) -> Int? {
  var result: Int?
  for case let n? in values {
    let (sum, overflow) = (result ?? 0).addingReportingOverflow(n)
    guard !overflow, n >= 0 else { return nil }
    result = sum
  }
  return result
}
func diffCounter(_ a: Int?, _ b: Int?) -> Int? {
  guard let a, let b, a >= b else { return nil }
  return a - b
}
struct ProcessTracker {
  typealias IntervalIO = (read:Int?, written:Int?, partial:Bool)
  // A direct process has a provider and no parent owner (PID zero).
  // An absent entry was outside the selected scope. Keep those distinct,
  // even when an excluded process had readable counters in the raw graph.
  private struct Owner {
    let pid: Int, born: UInt64, provider: String
  }
  var last = [Int: Counter]()
  private var priorOwners = [Int:Owner]()
  private var priorCores = 0
  // Used by the separate driver sampler only. A GPU queue can outlive a
  // change of attributed owner even while the PID and birth stay fixed.
  private(set) var pairedPIDs = Set<Int>()

  static func brand(_ name: String) -> String? {
    guard !name.utf8.contains(0), let provider = am_client(name).provider else { return nil }
    return String(cString:provider)
  }

  mutating func update(
    _ records: [Int: Counter], load: Load, monitor: Int, children: Bool, extra: Set<String> = [],
    trackGPUPairs: Bool = false,
    pairedIO: ((Counter, Bool) -> IntervalIO)? = nil
  ) -> Impact {
    pairedPIDs.removeAll(keepingCapacity:trackGPUPairs)
    var l = load
    let cpuPair = am_cpu_divisor(Int32(clamping:priorCores),Int32(clamping:l.cores)) > 0
    priorCores = l.cores
    var rows = [ImpactRow]()
    var notes = [String]()
    var others = [Int?]()
    var owners = [Int:Owner]()
    // One index and one catalog lookup per observed process. The shared C
    // walker owns ancestry, wrapper and monitor exclusion rules for both UIs.
    var sample: [Counter] = records.compactMap { pid, item in
      pid > 0 && pid == item.pid ? item : nil
    }
    // Under a bounded task budget both Linux clients sample the monitor
    // first, then linked processes in stable PID order.
    if pairedIO != nil {
      sample.sort { ($0.pid == monitor ? 0 : $0.pid) < ($1.pid == monitor ? 0 : $1.pid) }
    }
    var indices = [Int:Int32](minimumCapacity: sample.count)
    for (index, item) in sample.enumerated() { indices[item.pid] = Int32(exactly:index) }
    let nodes = sample.map { item in
      let name = item.name.utf8.contains(0) ? "" : item.name
      return am_process_node(Int64(item.pid), indices[item.parent] ?? -1, item.born, name,
                             !extra.isEmpty && !name.isEmpty && extra.contains(name.lowercased()))
    }
    func delta(_ current: Int?, _ prior: Int?) -> Int? {
      guard let current, let prior else { return nil }
      let n = am_process_bytes(Int64(prior),Int64(current))
      return n >= 0 ? Int(n) : nil
    }
    nodes.withUnsafeBufferPointer { graph in
      for (i,r) in sample.enumerated() {
        guard let index = Int32(exactly:i) else { continue }
        let route = am_process_route(graph.baseAddress,graph.count,index,Int64(monitor),children)
        let child = route.owner >= 0 && route.owner != index
        var owner: Owner?
        if route.owner >= 0 {
          let origin = sample[Int(route.owner)]
          let label = graph[Int(route.owner)].provider.map { String(cString:$0) } ?? origin.name
          owner = Owner(pid:child ? origin.pid : 0,born:child ? origin.born : 0,provider:label)
          owners[r.pid] = owner
        }
        let previous = priorOwners[r.pid]
        let old = last[r.pid]
        let paired = am_process_pair(l.seconds,old?.born ?? 0,r.born,old?.name == r.name,
          Int64(previous?.pid ?? 0),Int64(owner?.pid ?? 0),previous?.born ?? 0,owner?.born ?? 0,
          previous?.provider == owner?.provider)
        // Only read task files after ownership has been established. A
        // missing task pair must never fall back to inclusive process I/O.
        let io = (route.owner >= 0 || r.pid == monitor) ? pairedIO?(r,paired) : nil
        let writes = paired ? (io == nil ? delta(r.written,old?.written) : io?.written) : nil
        let reads = paired ? (io == nil ? delta(r.read,old?.read) : io?.read) : nil
        if writes != nil { l.sampled += 1 }
        var percent: Double?
        if paired, cpuPair, let current = r.cpu, let prior = old?.cpu {
          let value = am_process_cpu(prior,current,l.seconds)
          if value >= 0 { percent = value }
        }
        if r.pid == monitor {
          l.monitorMemory = r.memory
          l.monitorCPU = percent
          l.monitorWrites = writes
        }
        guard let owner else {
          others.append(writes)
          continue
        }
        if trackGPUPairs && paired { pairedPIDs.insert(r.pid) }
        let brand = owner.provider
        let launcher = route.nested ? graph[Int(route.ancestor)].provider.map { String(cString:$0) } : nil
        let energy = paired ? am_mac_energy_delta(old?.taskEnergyNJ ?? 0,r.taskEnergyNJ ?? 0,l.seconds) : -1
        rows.append(ImpactRow(
          born:r.born == 0 ? nil : r.born, launchedBy:launcher,
          parentAI:route.ancestor < 0 ? nil : sample[Int(route.ancestor)].pid, id:r.pid, parent:r.parent,
          root:child ? owner.pid : r.pid, name:r.name, provider:brand, child:child, cpu:percent,
          memory:r.memory, read:reads, written:writes, taskIOPartial:io?.partial == true ? true : nil,
          taskEnergyNJ:energy >= 0 ? Int(exactly:energy) : nil))
      }
    }
    priorOwners = owners
    last = records
    let pc = rows.compactMap { $0.cpu }
    l.cpu = pc.isEmpty ? nil : pc.reduce(0, +)
    l.cpuObservedSeconds = nil
    l.meanMachineShare = nil
    l.memory = measuredSum(rows.map { $0.memory })
    l.read = measuredSum(rows.map { $0.read })
    l.written = measuredSum(rows.map { $0.written })
    let direct = rows.filter { !$0.child }
    let tools = rows.filter { $0.child }
    l.direct = measuredSum(direct.map { $0.written })
    l.children = children ? measuredSum(tools.map { $0.written }) : nil
    // The selective task reader does not observe unrelated process I/O.
    l.other = pairedIO == nil ? measuredSum(others) : nil
    l.directCPU = cpuSum(direct)
    l.childCPU = cpuSum(tools)
    l.linked = rows.count
    l.measuredCPU = pc.count
    let local = rows.filter { $0.isLocal }
    l.runtimeCPU = cpuSum(local)
    l.runtimeObservedSeconds = l.runtimeCPU == nil ? 0 : l.seconds
    l.runtimeMemory = measuredSum(local.map { $0.memory })
    l.runtimeRead = measuredSum(local.map { $0.read })
    l.runtimeWritten = measuredSum(local.map { $0.written })
    l.peakCPUPercent = l.machineShare
    l.peakMemoryBytes = l.memory
    l.checkSampleSkew(&notes)
    if rows.isEmpty {
      notes.append("No recognized client process. Session logs may still be active.")
    }
    if !rows.isEmpty && rows.filter({ $0.written == nil || $0.taskIOPartial == true }).count * 5 > rows.count {
      notes.append(
        "Some counters are warming up or unavailable. Totals include measured processes only.")
    }
    return Impact(load: l, rows: rows.sorted { $0.id < $1.id }, notes: notes)
  }
}

func bytes(_ n: Int?) -> String {
  guard let n else { return "—" }
  for (size, label) in [(1_000_000_000, "GB"), (1_000_000, "MB"), (1_000, "KB")] where n >= size {
    return String(format: "%.1f %@", Double(n) / Double(size), label)
  }
  return "\(n) B"
}
func pct(_ x: Double?) -> String { x.map { String(format: "%.1f%%", $0) } ?? "—" }
func perSecond(_ value: Int?, _ seconds: Double) -> Int? {
  guard seconds.isFinite, seconds > 0, let value, value >= 0 else { return nil }
  return Int(exactly: (Double(value) / seconds).rounded(.towardZero))
}
extension Load {
  private func duration(_ observed: Double?, for value: Double?) -> Double? {
    guard let value, value.isFinite, value >= 0, seconds.isFinite, seconds > 0 else { return nil }
    guard let observed else { return seconds }
    return observed > 0 && observed <= seconds ? observed : nil
  }
  var processCPUDuration: Double? { duration(cpuObservedSeconds,for:cpu) }
  var hostCPUDuration: Double? {
    guard let systemCPU, systemCPU <= 100 else { return nil }
    return duration(systemCPUObservedSeconds,for:systemCPU)
  }
  var hostGPUDuration:Double? {
    guard let systemGPUPercent, systemGPUPercent <= 100 else { return nil }
    return duration(gpuObservedSeconds,for:systemGPUPercent)
  }
  var linkedGPUDuration:Double? { duration(linkedGPUObservedSeconds,for:aiGPUMsPerSecond) }
  mutating func checkSampleSkew(_ notes: inout [String]) {
    sampleSkew = machineShare.map { am_process_skew($0, systemCPU ?? -1) }
    if sampleSkew == true {
      notes.append("AI CPU exceeds system load. Counters were sampled at different instants. Check the next reading.")
    }
  }
  var workerStatus: String {
    guard let workers = workerProcesses else { return "Worker detection unavailable" }
    if workers == 0 { return "No recognized local worker" }
    guard let rate = runtimeGPUMsPerSecond else { return "Worker GPU counters unavailable" }
    return (rate == 0 ? "No measured GPU activity" : gpuText(rate) + " ms/s") +
      " · \(runtimeGPUProcesses ?? 0)/\(workers) workers measured"
  }
  func share(_ raw: Double?) -> Double? {
    guard cores > 0 else { return nil }
    return raw.map { $0 / Double(cores) }
  }
  var machineShare: Double? {
    guard let raw = share(cpu), raw.isFinite, raw >= 0 else { return nil }
    if let meanMachineShare { return meanMachineShare.isFinite && meanMachineShare >= 0 ? meanMachineShare : nil }
    return raw
  }
  func coreLabel(_ raw: Double?) -> String {
    raw.map { String(format: "%.2f", $0 / 100) } ?? "—"
  }
  var coreDetail: String { coreLabel(cpu) + " of " + String(cores) + " cores" }
  static func averageCPU(_ items: [Load]) -> Double? {
    var seconds = 0.0, used = 0.0
    for l in items {
      if let x = l.machineShare, let dt = l.processCPUDuration { seconds += dt; used += x * dt }
    }
    return seconds > 0 ? used / seconds : nil
  }
  var ramShare: Double? {
    guard physical > 0, let memory, memory >= 0 else { return nil }
    return 100 * Double(memory) / Double(physical)
  }
}
// Preorder traversal preserves caller ranking among siblings. Filtered parents,
// missing processes and PID reuse all create roots. Never emit a PID twice.
struct ProcessTree {
  var rows = [ImpactRow]()
  var depth = [Int:Int]()
  init(_ ranked:[ImpactRow], root:Int? = nil) {
    let lookup = Dictionary(ranked.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
    var children = [Int:[ImpactRow]](), roots = [ImpactRow]()
    for r in ranked {
      let parent = lookup[r.parent] ?? r.parentAI.flatMap { lookup[$0] }
      if let p = parent, p.id != r.id, (p.born ?? 0) <= (r.born ?? UInt64.max) {
        children[p.id,default:[]].append(r)
      } else { roots.append(r) }
    }
    let starts = root.map { lookup[$0].map { [$0] } ?? [] } ?? (roots + ranked)
    for first in starts where depth[first.id] == nil {
      var stack = [(first,0)]
      while let (r,level) = stack.popLast() {
        guard depth[r.id] == nil else { continue }
        depth[r.id] = level
        rows.append(r)
        for child in (children[r.id] ?? []).reversed() { stack.append((child,level+1)) }
      }
    }
  }
  func branch(_ pid:Int) -> [ImpactRow] {
    guard let i = rows.firstIndex(where: { $0.id == pid }), let level = depth[pid] else { return [] }
    return [rows[i]] + rows.dropFirst(i+1).prefix { (depth[$0.id] ?? 0) > level }
  }
}

// Tokens are timestamped events near a resource reading. They cannot identify which process caused it.
struct SampleUsage {
  let from:Int, until:Int
  var tokens = 0, records = 0, byModel = [String:Int]()
  init(_ sample:Load, db:Archive) throws {
    until = sample.t + 1
    from = until - max(1,Int(sample.seconds.rounded()))
    try db.visit(from,until) { _,f in
      tokens += f.counts.total
      records += 1
      byModel[keys[f.source] + " · " + f.model,default:0] += f.counts.total
    }
  }
  var ranked:[String] { byModel.keys.sorted {
    let a=byModel[$0] ?? 0, b=byModel[$1] ?? 0
    return a == b ? $0 < $1 : a > b
  } }
}
// Local-capable runtimes. A process may be idle or using a remote model.
// Match exact executable basenames only. Never inspect command arguments.
enum LocalEngine {
  static func isLocal(_ provider: String) -> Bool { am_local_provider(provider) }
}

extension ImpactRow {
  var gpuScope: String {
    if child { return "child" }
    let client = am_client(name)
    guard let brand = client.provider, String(cString:brand) == provider else { return "other" }
    return String(cString:client.role)
  }
  var isLocal: Bool { LocalEngine.isLocal(provider) }
}

extension Impact {
  // Recompute on older snapshots too. Historical runtime totals used to include UI rendering.
  mutating func aggregateGPU() {
    var stats = AMGPUStats()
    for row in rows { am_gpu_add(&stats, row.gpuScope, row.gpuMsPerSecond ?? -1) }
    load.aiGPUMsPerSecond = stats.measured == 0 ? nil : stats.linked
    load.runtimeGPUMsPerSecond = stats.measuredWorkers == 0 ? nil : stats.workers
    load.runtimeGPUProcesses = Int(stats.measuredWorkers)
    load.workerProcesses = Int(stats.workerCount)
  }

  // This subset is already included in the global totals.
  var localRows: [ImpactRow] { rows.filter(\.isLocal) }
  func localClients(_ sort: String) -> [ClientLoad] {
    clients(sort).filter { LocalEngine.isLocal($0.id) }
  }
}
