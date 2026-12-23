#if os(macOS)
import Darwin
import Foundation
import IOKit

final class MacProbe {
  var tracker = ProcessTracker()
  private let gpu = GPUProbe()
  private var priorTime: Double?, priorWall: Int?
  private var priorCPU: (UInt64, UInt64)?
  private var priorIO: (Int, Int)?
  private let cores = ProcessInfo.processInfo.activeProcessorCount
  private let physical = Int(ProcessInfo.processInfo.physicalMemory)
  private let multiplier: Double = {
    var time = mach_timebase_info_data_t()
    mach_timebase_info(&time)
    return Double(time.numer) / Double(time.denom) / 1e9
  }()
  private func counters() -> [Int: Counter] {
    let uid = getuid()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    let cap = max(2048, Int(proc_listallpids(nil, 0)) + 512)
    var ids = [Int32](repeating: 0, count: cap)
    let n = proc_listallpids(&ids, Int32(ids.count * 4))
    var records = [Int: Counter]()
    for pid in ids.prefix(max(0, Int(n))) where pid > 0 {
      var info = proc_bsdinfo()
      guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == uid else {
        continue
      }
      var name = withUnsafeBytes(of: info.pbi_name) {
        String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
      }
      if name.isEmpty {
        name = withUnsafeBytes(of: info.pbi_comm) {
          String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
      }
      name = String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
      var r = rusage_info_v2()
      let ok =
        withUnsafeMutablePointer(to: &r) { ptr in
          ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
          }
        } == 0
      let id = Int(pid)
      records[id] = Counter(
        pid: id, parent: Int(info.pbi_ppid),
        born: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec, name: name,
        cpu: ok ? Double(r.ri_user_time + r.ri_system_time) * multiplier : nil,
        memory: ok ? Int(clamping: r.ri_phys_footprint) : nil,
        read: ok ? Int(clamping: r.ri_diskio_bytesread) : nil,
        written: ok ? Int(clamping: r.ri_diskio_byteswritten) : nil)
    }
    return records
  }
  private func cpu() -> Double? {
    var info = host_cpu_load_info()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
    let host = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_, host) }
    let result = withUnsafeMutablePointer(to: &info) { p in
      p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
      }
    }
    guard result == KERN_SUCCESS else { return nil }
    let v = info.cpu_ticks
    let busy = UInt64(v.0) + UInt64(v.1) + UInt64(v.3)
    let total = busy + UInt64(v.2)
    defer { priorCPU = (busy, total) }
    guard let (b, t) = priorCPU, total > t, busy >= b else { return nil }
    return min(100, 100 * Double(busy - b) / Double(total - t))
  }
  func sample(_ now: Int, children: Bool, extra: Set<String> = []) -> Impact {
    let time = ProcessInfo.processInfo.systemUptime
    let elapsed = time - (priorTime ?? time)
    // Sleep and clock changes break the relationship between process and disk counters.
    let continuous = elapsed > 0 && elapsed <= 95 && abs(Double(now - (priorWall ?? now)) - elapsed) <= 2
    let dt = continuous ? elapsed : 0
    priorWall = now
    if !continuous { priorIO = nil; priorCPU = nil }
    priorTime = time
    var swap = xsw_usage()
    var size = MemoryLayout<xsw_usage>.size
    let hasSwap = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0
    let heat: String
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: heat = "Nominal"
    case .fair: heat = "Fair"
    case .serious: heat = "Serious"
    case .critical: heat = "Critical"
    @unknown default: heat = "Unknown"
    }
    let io = Drive.counters()
    let records = counters()
    let l = Load(
      t: now, seconds: dt, cores: cores, physical: physical, systemCPU: cpu(),
      swap: hasSwap ? Int(swap.xsu_used) : nil, thermal: heat,
      diskRead: diffCounter(io?.0, priorIO?.0), diskWrite: diffCounter(io?.1, priorIO?.1),
      direct: nil, children: nil, other: nil, visible: records.count, sampled: 0)
    priorIO = io
    var result = tracker.update(
      records, load: l, monitor: Int(getpid()), children: children, extra: extra)
    gpu.sample(&result,records)
    return result
  }
}
// Optional Apple GPU driver counters. One registry walk without launching helper processes.
// Only keep entries for recognized processes and match both device client and PID lifetime.
private final class GPUProbe {
  private var prior = [UInt64: (pid:Int, born:UInt64, queues:Int, counter:UInt64)]()
  private func value(_ object: io_object_t, _ key: String) -> Any? {
    IORegistryEntryCreateCFProperty(object,key as CFString,kCFAllocatorDefault,0)?.takeRetainedValue()
  }
  func sample(_ impact: inout Impact, _ records: [Int:Counter]) {
    var next = [UInt64: (pid:Int, born:UInt64, queues:Int, counter:UInt64)]()
    defer { prior = next }
    let device = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
    guard device != 0 else { return }
    defer { IOObjectRelease(device) }
    if let stats = value(device,"PerformanceStatistics") as? [String:Any],
      let busy = stats["Device Utilization %"] as? Double, (0...100).contains(busy) {
      impact.load.systemGPUPercent = busy
    }
    let linked = Set(impact.rows.map { $0.id })
    var iterator: io_iterator_t = 0
    guard !linked.isEmpty, IORegistryEntryGetChildIterator(device,kIOServicePlane,&iterator) == KERN_SUCCESS else { return }
    defer { IOObjectRelease(iterator) }
    var rates = [Int:Double]()
    let dt = impact.load.seconds
    while true {
      let client = IOIteratorNext(iterator)
      if client == 0 { break }
      defer { IOObjectRelease(client) }
      var id: UInt64 = 0
      guard let creator = value(client,"IOUserClientCreator") as? String, creator.hasPrefix("pid "),
        let pid = Int(creator.dropFirst(4).prefix(while: { $0.isNumber })),
        linked.contains(pid), let process = records[pid],
        let stats = value(client,"AppUsage") as? [[String:Any]], !stats.isEmpty,
        IORegistryEntryGetRegistryEntryID(client,&id) == KERN_SUCCESS else { continue }
      let counters = stats.compactMap { $0["accumulatedGPUTime"] as? UInt64 }
      guard counters.count == stats.count else { continue }
      let raw = counters.reduce(UInt64(0), &+)
      next[id] = (pid,process.born,counters.count,raw)
      guard let old = prior[id], old.pid == pid, old.born == process.born, old.queues == counters.count,
        let rate = gpuRate(raw,old.counter,dt) else { continue }
      rates[pid,default:0] += rate
    }
    for i in impact.rows.indices { impact.rows[i].gpuMsPerSecond = rates[impact.rows[i].id] }
    let local = impact.localRows.compactMap { $0.gpuMsPerSecond }
    impact.load.runtimeGPUProcesses = local.count
    impact.load.runtimeGPUMsPerSecond = local.isEmpty ? nil : local.reduce(0,+)
    impact.load.aiGPUMsPerSecond = rates.isEmpty ? nil : rates.values.reduce(0,+)
  }
}
#endif
