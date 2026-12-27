import Foundation
import AgentMeterCore

// Platform adapters provide monotonic, per-process counters. No command arguments or file contents.
struct Counter {
  var pid: Int, parent: Int, born: UInt64, name: String
  var cpu: Double?, memory: Int?, read: Int?, written: Int?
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
  var gpuMsPerSecond: Double?
  var id: Int, parent: Int, root: Int, name: String, provider: String, child: Bool
  var cpu: Double?, memory: Int?, read: Int?, written: Int?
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
  var runtimeObservedSeconds: Double?
  var runtimeCPU: Double?, runtimeMemory: Int?, runtimeRead: Int?, runtimeWritten: Int?
  var monitorCPU: Double?, monitorMemory: Int?, monitorWrites: Int?
  // Host-reported available bytes. The sum of process footprints cannot supply this.
  var availableMemory: Int? = nil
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
  func clients(_ sort: String) -> [ClientLoad] {
    Dictionary(grouping: rows, by: { $0.provider }).map { ClientLoad($0.key, $0.value) }.sorted {
      let a = $0.rank(sort)
      let b = $1.rank(sort)
      return a == b ? $0.id < $1.id : a > b
    }
  }
  var load: Load, rows: [ImpactRow], notes: [String]
  static var file: URL { support.appendingPathComponent("impact.json") }
}
func cpuSum(_ rows: [ImpactRow]) -> Double? {
  let values = rows.compactMap { $0.cpu }
  return values.isEmpty ? nil : values.reduce(0,+)
}
func measuredSum(_ values: [Int?]) -> Int? {
  let known = values.compactMap { $0 }
  return known.isEmpty ? nil : known.reduce(0, +)
}
func diffCounter(_ a: Int?, _ b: Int?) -> Int? {
  guard let a, let b, a >= b else { return nil }
  return a - b
}
struct ProcessTracker {
  // PID and the OS's raw birth stamp identify one lifetime. A child can
  // outlive its owner, so keep that lifetime as well for interval accounting.
  private struct Owner {
    let pid: Int, born: UInt64, provider: String
  }
  var last = [Int: Counter]()
  private var priorOwners = [Int:Owner]()

  static func brand(_ name: String) -> String? {
    guard !name.utf8.contains(0), let provider = am_client(name).provider else { return nil }
    return String(cString:provider)
  }

  mutating func update(
    _ records: [Int: Counter], load: Load, monitor: Int, children: Bool, extra: Set<String> = []
  ) -> Impact {
    var l = load
    var rows = [ImpactRow]()
    var notes = [String]()
    var others = [Int?]()
    var owners = [Int:Owner]()
    // One index and one catalog lookup per observed process. The shared C
    // walker owns ancestry, wrapper and monitor exclusion rules for both UIs.
    let sample: [Counter] = records.compactMap { pid, item in
      pid > 0 && pid == item.pid ? item : nil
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
        if child {
          let origin = sample[Int(route.owner)]
          let label = graph[Int(route.owner)].provider.map { String(cString:$0) } ?? origin.name
          owner = Owner(pid:origin.pid,born:origin.born,provider:label)
          owners[r.pid] = owner
        }
        let previous = priorOwners[r.pid]
        let old = last[r.pid]
        let paired = am_process_pair(l.seconds,old?.born ?? 0,r.born,old?.name == r.name,
          Int64(previous?.pid ?? 0),Int64(owner?.pid ?? 0),previous?.born ?? 0,owner?.born ?? 0,
          previous?.provider == owner?.provider)
        let writes = paired ? delta(r.written,old?.written) : nil
        if writes != nil { l.sampled += 1 }
        var percent: Double?
        if paired, let current = r.cpu, let prior = old?.cpu {
          let value = am_process_cpu(prior,current,l.seconds)
          if value >= 0 { percent = value }
        }
        if r.pid == monitor {
          l.monitorMemory = r.memory
          l.monitorCPU = percent
          l.monitorWrites = writes
        }
        guard route.owner >= 0 else {
          others.append(writes)
          continue
        }
        let brand = owner?.provider ?? graph[i].provider.map { String(cString:$0) } ?? r.name
        let launcher = route.nested ? graph[Int(route.ancestor)].provider.map { String(cString:$0) } : nil
        rows.append(ImpactRow(
          born:r.born == 0 ? nil : r.born, launchedBy:launcher, id:r.pid, parent:r.parent,
          root:owner?.pid ?? r.pid, name:r.name, provider:brand, child:child, cpu:percent,
          memory:r.memory, read:paired ? delta(r.read,old?.read) : nil, written:writes))
      }
    }
    priorOwners = owners
    last = records
    let pc = rows.compactMap { $0.cpu }
    if !pc.isEmpty { l.cpu = pc.reduce(0, +) }
    l.memory = measuredSum(rows.map { $0.memory })
    l.read = measuredSum(rows.map { $0.read })
    l.written = measuredSum(rows.map { $0.written })
    let direct = rows.filter { !$0.child }
    let tools = rows.filter { $0.child }
    l.direct = measuredSum(direct.map { $0.written })
    l.children = children ? measuredSum(tools.map { $0.written }) : nil
    l.other = measuredSum(others)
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
    if let ai = l.machineShare, let system = l.systemCPU, ai > system + 3 {
      notes.append("AI CPU exceeds system load. Counters were sampled at different instants. Check the next reading.")
    }
    if rows.isEmpty {
      notes.append("No recognized client process. Session logs may still be active.")
    }
    if !rows.isEmpty && rows.filter({ $0.written == nil }).count * 5 > rows.count {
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
  guard seconds > 0, let value else { return nil }
  return Int(Double(value) / seconds)
}
extension Load {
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
  var machineShare: Double? { share(cpu) }
  func coreLabel(_ raw: Double?) -> String {
    raw.map { String(format: "%.2f", $0 / 100) } ?? "—"
  }
  var coreDetail: String { coreLabel(cpu) + " of " + String(cores) + " cores" }
  static func averageCPU(_ items: [Load]) -> Double? {
    var seconds = 0.0, used = 0.0
    for l in items where l.seconds > 0 {
      if let x = l.machineShare { seconds += l.seconds; used += x * l.seconds }
    }
    return seconds > 0 ? used / seconds : nil
  }
  var ramShare: Double? { memory.map { 100 * Double($0) / Double(max(1, physical)) } }
}
extension Impact {
  func warnings(cpu: Int, memory: Int, writes: Int) -> [String] {
    var result = [String]()
    if let n = load.machineShare, n >= Double(cpu) {
      result.append(
        "AI CPU reached " + pct(n) + " of this Mac. Sort processes by CPU to find the busiest tool."
      )
    }
    if let n = load.ramShare, n >= Double(memory) {
      result.append(
        "AI process footprints total " + bytes(load.memory) + " against " + bytes(load.physical)
          + " installed RAM. Footprints can include compressed or swapped memory. Check process trees.")
    }
    if let n = perSecond(load.written, load.seconds), n >= writes * 1_000_000 {
      result.append(
        "AI writes reached " + bytes(n) + "/s. Inspect the top writer and its parent PID.")
    }
    if ["Serious", "Critical"].contains(load.thermal) {
      result.append(
        "System thermal state is " + load.thermal.lowercased() + ". Check sustained CPU use.")
    }
    return result
  }
}

extension Meter {
  var signals: [String] {
    var notices = problems
    let flagged = (recent + (quietReview ?? [])).filter { $0.review?.flagged == true }
    if !flagged.isEmpty {
      notices.append("Needs attention · \(flagged.count) sessions with recent stop, cache or duration signals.")
    }
    for a in recent where a.running && updated - a.last > 300 {
      notices.append(
        a.id + " has a busy signal but no usage for " + duration(updated - a.last)
          + ". Check for a prompt or long tool call.")
    }
    return notices + alarms(updated)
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
      if let p = lookup[r.parent], p.id != r.id, (p.born ?? 0) <= (r.born ?? UInt64.max) {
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
struct ProcessReport {
  static let guide = """
    agentmeter impact [--provider name] [--sort cpu|ram|read|write|gpu] [--limit 1..100] [--json]
    agentmeter impact --tree [--pid ROOT] [--limit 1..100] [--json]
    agentmeter impact --at UNIX [--json]     nearest archived interval ending at or after UNIX
    agentmeter impact --by provider [--sort write] [--limit 5] [--json]
    agentmeter impact --since 1h|today|7d|month|all [--until YYYY-MM-DD] [--json]
    agentmeter disk [--json]
    agentmeter diagnose [--json]
    Live impact filters: --scope all|direct|children|local, --pid N (one process).
    GPU-ms/s estimates driver time, which can overlap. A dash means unavailable.
    CPU% is share of machine capacity. Cores are average logical cores in use.
    JSON cpuPercent is machine share, cpuCores is cores used, cpu is legacy % per core.
    load is global. matched includes all filtered rows before --limit.
    Read and write are byte deltas over seconds. Memory is footprint.
    Direct matches use client names. Child matches follow process parents. Unknown values are omitted.
    """
  static func run(_ args: [String], _ meter: Meter) {
    let cmd = args[0]
    let impact = (try? JSONDecoder().decode(Impact.self, from: Data(contentsOf: Impact.file)))
    let json = args.contains("--json")
    if cmd == "diagnose" {
      guard args.dropFirst().allSatisfy({$0 == "--json"}) else { Report.fail(guide) }
      let fresh = impact.flatMap { (epoch()-90...epoch()+10).contains($0.load.t) ? $0 : nil }
      let notices = meter.signals + (fresh?.notes ?? ["Resource counters disabled, stale or unavailable"])
      if json {
        Report.json(["updated": meter.updated, "notes": notices])
      } else {
        print(notices.isEmpty ? "No current warnings" : notices.joined(separator: "\n"))
      }
      return
    }
    var tree = false
    var at: Int?
    var scope = "all"
    var pid: Int?
    var liveOptions = false
    var sort = "cpu"
    var limit = 5
    var provider = ""
    var grouped = false
    var since: String?
    var until: String?
    var seen = Set<String>()
    var it = args.dropFirst().makeIterator()
    while let a = it.next() {
      guard seen.insert(a).inserted else { Report.fail(guide) }
      if a == "--json" { continue }
      if cmd == "impact" && a == "--tree" { tree = true; liveOptions = true; continue }
      guard cmd == "impact", let v = it.next(), !v.hasPrefix("--"), !v.isEmpty else { Report.fail(guide) }
      if a == "--at", let t = Int(v), t > 0, t <= epoch() { at = t; continue }
      if a != "--since" && a != "--until" { liveOptions = true }
      if a == "--scope", ["direct","children","all","local"].contains(v) {
        scope = v
      } else if a == "--pid", let i = Int(v), i > 0 {
        pid = i
      } else if a == "--sort", ["cpu", "ram", "read", "write", "gpu"].contains(v) {
        sort = v
      } else if a == "--limit", let i = Int(v), (1...100).contains(i) {
        limit = i
      } else if a == "--by" && v == "provider" {
        grouped = true
      } else if a == "--since" {
        since = v
      } else if a == "--until" {
        until = v
      } else if a == "--provider" {
        provider = (ProcessTracker.brand(v) ?? v).lowercased()
      } else {
        Report.fail(guide)
      }
    }
    if tree && grouped { Report.fail(guide) }
    if let at {
      guard !liveOptions, since == nil, until == nil else { Report.fail(guide) }
      guard let db = try? Archive(resolveSessions:false),
        let l = try? db.loads(at,at+161).first, l.t-at < max(1,Int(l.seconds.rounded())),
        let traffic = try? SampleUsage(l,db:db) else { Report.fail("No archived measurement covers that second.",2) }
      if json {
        Report.json(["from":traffic.from,"until":traffic.until,"sampleEnd":l.t,"seconds":l.seconds,
          "cpuPercent":l.machineShare as Any,"memoryBytes":l.memory as Any,"read":l.read as Any,
          "written":l.written as Any,"tokens":traffic.tokens,"records":traffic.records,
          "tokensByModel":traffic.byModel,"attribution":"time overlap only"])
      } else {
        print("Sample ending",l.t,pct(l.machineShare),"CPU",bytes(l.memory),"RAM",bytes(l.written),"written")
        print(traffic.tokens,"tokens in",traffic.records,"records · time overlap only")
        for key in traffic.ranked { print(key,traffic.byModel[key] ?? 0) }
      }
      return
    }
    if since != nil || until != nil {
      guard let since, !liveOptions, let start = Report.moment(since, meter.updated),
        let end = until.map({ Report.moment($0, meter.updated) })
          ?? (since == "yesterday" ? Report.moment("today", meter.updated) : meter.updated + 1),
        end > start, end <= meter.updated + 1
      else { Report.fail(guide) }
      guard let s = try? Archive(resolveSessions:false).loads(start, end) else { Report.fail("History unavailable", 2) }
      let cpu = s.compactMap { $0.peakCPUPercent ?? $0.machineShare }
      let seconds = s.reduce(0.0) { $0 + $1.seconds }
      let peak = cpu.max()
      let ram = s.compactMap { $0.peakMemoryBytes ?? $0.memory }.max()
      let read = measuredSum(s.map { $0.read })
      let direct = measuredSum(s.map { $0.direct })
      let child = measuredSum(s.map { $0.children })
      let written = measuredSum(s.map { $0.written })
      let runtime = s.filter { $0.runtimeCPU != nil || $0.runtimeMemory != nil }
      let runtimeSeconds = runtime.reduce(0.0) { $0 + ($1.runtimeObservedSeconds ?? 0) }
      let coreSeconds = runtime.reduce(0.0) { $0 + ($1.runtimeCPU ?? 0) * ($1.runtimeObservedSeconds ?? 0) / 100 }
      let runtimeWrites = measuredSum(runtime.map { $0.runtimeWritten })
      if json {
        let answer: [String: Any] = [
          "runtimeCoverageUnknown": runtime.contains { $0.runtimeObservedSeconds == nil },
          "runtimeObservedSeconds": runtimeSeconds, "runtimeCoreSeconds": coreSeconds,
          "runtimeRead": measuredSum(runtime.map { $0.runtimeRead }) as Any,
          "runtimeWritten": runtimeWrites as Any,
          "peakCPUSampleEnd": s.max(by:{ ($0.peakCPUPercent ?? $0.machineShare ?? -1) < ($1.peakCPUPercent ?? $1.machineShare ?? -1) }).flatMap { peak == nil ? nil : $0.t } as Any,
          "from": start, "until": end, "observedSeconds": seconds, "samples": s.count,
          "averageCPUPercent": Load.averageCPU(s) as Any, "peakCPUPercent": peak as Any, "peakMemoryBytes": ram as Any, "read": read as Any,
          "written": written as Any, "direct": direct as Any, "children": child as Any,
        ]
        Report.json(answer)
      } else {
        print(
          "Observed", duration(Int(seconds)), "avg AI CPU", pct(Load.averageCPU(s)), "peak AI CPU", pct(peak), "peak memory", bytes(ram),
          "read", bytes(read), "written", bytes(written), "clients", bytes(direct), "children",
          bytes(child))
        if runtimeSeconds > 0 {
          print("Local runtime subset",String(format:"%.1f",coreSeconds),"core-seconds over",duration(Int(runtimeSeconds)),"written",bytes(runtimeWrites))
        }
      }
      return
    }
    guard let impact, (epoch()-90...epoch()+10).contains(impact.load.t) else {
      Report.fail("Resource sampling disabled, unavailable or stale.", 2)
    }
    var current = impact
    current.aggregateGPU()
    let l = current.load
    let age = epoch() - l.t
    let filtered = impact.rows.filter { row in
      (provider.isEmpty || row.provider.lowercased() == provider) &&
        (scope == "all" || (scope == "local" ? row.isLocal : (scope == "children") == row.child)) && (tree || pid == nil || pid == row.id)
    }
    let matched = ClientLoad("matched", tree ? ProcessTree(filtered,root:pid).rows : filtered)
    func object<T: Encodable>(_ item: T, _ cpu: Double?) -> [String:Any] {
      guard let encoded = try? JSONEncoder().encode(item),
        var obj = try? JSONSerialization.jsonObject(with: encoded) as? [String:Any]
      else { Report.fail("Cannot encode impact metrics", 2) }
      if let row = item as? ImpactRow { obj["gpuScope"] = row.gpuScope }
      obj["cpuPercent"] = l.share(cpu)
      obj["cpuCores"] = cpu.map { $0 / 100 }
      obj["directCPUPercent"] = l.share(obj["directCPU"] as? Double)
      obj["childCPUPercent"] = l.share(obj["childCPU"] as? Double)
      return obj
    }
    if grouped {
      let list = Array(Impact(load:l, rows:filtered, notes:[]).clients(sort).prefix(limit))
      if json {
        Report.json(["timestamp": l.t, "ageSeconds":age, "returnedCount":list.count, "seconds": l.seconds, "cores": l.cores,
          "matched":object(matched,matched.cpu), "clients":list.map { object($0,$0.cpu) }])
      } else {
        print("client processes children CPU% cores RAM read written GPU-ms/s •", Int(l.seconds.rounded()), "s")
        for r in list {
          print(
            r.id, r.count, r.tools, pct(l.share(r.cpu)), l.coreLabel(r.cpu), bytes(r.memory), bytes(r.read), bytes(r.written), gpuText(r.gpuMsPerSecond))
        }
      }
      return
    }
    func value(_ row: ImpactRow) -> Double {
      switch sort {
      case "gpu": return row.gpuMsPerSecond ?? -1
      case "ram": return Double(row.memory ?? -1)
      case "read": return Double(row.read ?? -1)
      case "write": return Double(row.written ?? -1)
      default: return row.cpu ?? -1
      }
    }
    let ordered = filtered.sorted { value($0) == value($1) ? $0.id < $1.id : value($0) > value($1) }
    let hierarchy = tree ? ProcessTree(ordered,root:pid) : nil
    let rows = hierarchy?.rows ?? ordered
    if json {
      let list = cmd == "disk" ? [] : Array(rows.prefix(limit))
      Report.json(["ageSeconds":age, "returnedCount":list.count, "load":object(l,l.cpu), "rows":list.map { row -> [String:Any] in
          var result = object(row,row.cpu)
          if let hierarchy { result["depth"] = hierarchy.depth[row.id] }
          return result
        },
        "matched":object(matched,matched.cpu), "notes":impact.notes])
      return
    }
    if cmd == "disk" {
      print(
        "seconds=\(Int(l.seconds.rounded())) hostDisk=\(bytes(l.diskWrite)) clients=\(bytes(l.direct)) children=\(bytes(l.children)) other_sampled=\(bytes(l.other))"
      )
      return
    }
    print(
      "AI total CPU \(pct(l.machineShare)) of machine • RAM \(bytes(l.memory)) • read \(bytes(l.read)) • wrote \(bytes(l.written)) in \(Int(l.seconds.rounded()))s"
    )
    if matched.count != impact.rows.count {
      print("Matched",matched.count,"CPU",pct(l.share(matched.cpu)),"RAM",bytes(matched.memory))
    }
    print("Linked GPU",gpuText(l.aiGPUMsPerSecond),"ms/s • local workers",l.workerStatus)
    print("PID parent provider process link CPU% cores RAM read write GPU-ms/s scope")
    for row in rows.prefix(limit) {
      print(
        String(repeating:"  ",count:min(32,hierarchy?.depth[row.id] ?? 0)) + String(row.id), row.parent, row.provider, row.name, row.child ? "child" : "direct", pct(l.share(row.cpu)), l.coreLabel(row.cpu),
        bytes(row.memory), bytes(row.read), bytes(row.written), gpuText(row.gpuMsPerSecond), row.gpuScope)
    }
  }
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
