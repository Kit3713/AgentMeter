#if os(macOS)
import Darwin
import Foundation
import AgentMeterCore
import IOKit

final class MacProbe {
  var tracker = ProcessTracker()
  private let diskOnly: Bool
  private let gpu: GPUProbe?
  private var priorAuditTick: UInt64?
  private(set) var finalReadings = Set<Int>()
  init(diskOnly: Bool = false) {
    self.diskOnly = diskOnly
    gpu = diskOnly ? nil : GPUProbe()
  }
  private var clock = ResourceSampleClock()
  private var priorCPU: (UInt64, UInt64)?
  private var priorIO: (read:Int, write:Int, identity:UInt64)?
  private var previousCores = 0
  private let physical = Int(ProcessInfo.processInfo.physicalMemory)
  private let multiplier: Double = {
    var time = mach_timebase_info_data_t()
    mach_timebase_info(&time)
    return Double(time.numer) / Double(time.denom) / 1e9
  }()
  /// XNU can briefly retain an exited process's counters before its parent
  /// reaps it. Accept the final delta once, from a previously seen lifetime.
  static func isFinalReading(_ item:Counter, prior:Counter?, start:UInt64, exit:UInt64,
                             after:UInt64?, through:UInt64) -> Bool {
    guard let prior, let after, start > 0, start <= after, after < exit, exit <= through,
          item.born > 0, item.pid == prior.pid, item.born == prior.born,
          item.parent == prior.parent, item.name == prior.name else { return false }
    return true
  }
  static func inventoryComplete(bytes:Int, capacity:Int, accepted:Int, monitorBorn:UInt64?) -> Bool {
    let stride = MemoryLayout<Int32>.stride
    return bytes > 0 && bytes % stride == 0 && bytes / stride < capacity &&
      accepted == bytes / stride && (monitorBorn ?? 0) > 0
  }
  private func counters() -> (records:[Int:Counter],complete:Bool) {
    let previous = priorAuditTick
    let tick = diskOnly ? mach_absolute_time() : 0
    priorAuditTick = tick
    finalReadings.removeAll(keepingCapacity:true)
    let uid = getuid()
    guard uid == geteuid() else { return ([:],false) }
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    // Filter in the kernel before reading any identities. A truncated
    // inventory could hide a monitor ancestor, so discard that poll.
    let stride = MemoryLayout<Int32>.stride
    let estimate = Int(proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)) / stride
    let cap = min(diskOnly ? 8192 : 65536, max(2048, estimate + 512))
    var ids = [Int32](repeating: 0, count: cap)
    let bytes = Int(proc_listpids(UInt32(PROC_UID_ONLY), uid, &ids, Int32(cap * stride)))
    let n = bytes / stride
    guard n > 0, n < cap, bytes % stride == 0 else { return ([:],false) }
    var records = [Int: Counter]()
    func basename(_ info: proc_bsdinfo) -> String {
      var name = withUnsafeBytes(of: info.pbi_name) {
        String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
      }
      if name.isEmpty {
        name = withUnsafeBytes(of: info.pbi_comm) {
          String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
      }
      return name
    }
    func identity(_ pid: Int32) -> proc_bsdinfo? {
      var value = proc_bsdinfo()
      guard proc_pidinfo(pid, PROC_PIDTBSDINFO, diskOnly ? 1 : 0, &value, size) == size,
            value.pbi_pid == UInt32(pid), value.pbi_uid == uid,
            value.pbi_status != SZOMB || (diskOnly && tracker.last[Int(pid)] != nil) else { return nil }
      return value
    }
    for pid in ids.prefix(n) where pid > 0 {
      guard let info = identity(pid), info.pbi_start_tvsec > 0 else { continue }
      let name = basename(info)
      guard !name.isEmpty, name.rangeOfCharacter(from: .controlCharacters) == nil else { continue }
      var r = AMMacTaskCounters()
      let ok = am_mac_task_counters(pid,!diskOnly,&r)
      // A PID may have been reused, reparented or exec'd while rusage was
      // being read. Accept only the same user and exact process lifetime.
      guard let checked = identity(pid),
            info.pbi_start_tvsec == checked.pbi_start_tvsec,
            info.pbi_start_tvusec == checked.pbi_start_tvusec,
            info.pbi_ppid == checked.pbi_ppid, name == basename(checked) else { continue }
      let id = Int(pid)
      let item = Counter(
        pid: id, parent: Int(info.pbi_ppid),
        born: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec, name: name,
        cpu: ok && !diskOnly ? (Double(r.ri_user_time) + Double(r.ri_system_time)) * multiplier : nil,
        memory: ok && !diskOnly ? Int(exactly: r.ri_phys_footprint) : nil,
        read: ok ? Int(exactly: r.ri_diskio_bytesread) : nil,
        written: ok ? Int(exactly: r.ri_diskio_byteswritten) : nil,
        taskEnergyNJ: ok && !diskOnly && r.ri_energy_nj > 0 ? r.ri_energy_nj : nil)
      if checked.pbi_status == SZOMB || r.ri_proc_exit_abstime != 0 {
        guard diskOnly, ok, Self.isFinalReading(item, prior:tracker.last[id], start:r.ri_proc_start_abstime,
          exit:r.ri_proc_exit_abstime, after:previous, through:tick) else { continue }
        finalReadings.insert(id)
      }
      records[id] = item
    }
    let complete = Self.inventoryComplete(bytes:bytes,capacity:cap,accepted:records.count,
                                          monitorBorn:records[Int(getpid())]?.born)
    return (records,complete)
  }
  /// A host-wide estimate. Inactive pages can require work before reuse.
  private func availableMemory() -> Int? {
    let host = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_,host) }
    var pageSize:vm_size_t = 0
    guard host_page_size(host,&pageSize) == KERN_SUCCESS else { return nil }
    var memory = vm_statistics64_data_t()
    let words = MemoryLayout.size(ofValue:memory) / MemoryLayout<integer_t>.size
    var count = mach_msg_type_number_t(words)
    let result = withUnsafeMutablePointer(to:&memory) { pointer in
      pointer.withMemoryRebound(to:integer_t.self,capacity:words) {
        host_statistics64(host,HOST_VM_INFO64,$0,&count)
      }
    }
    guard result == KERN_SUCCESS, Int(count) == words else { return nil }
    let value = am_mac_vm_available(UInt64(memory.free_count),UInt64(memory.inactive_count),
                                    UInt64(memory.wire_count),UInt64(memory.compressor_page_count),
                                    UInt64(pageSize),Int64(physical))
    return value >= 0 ? Int(exactly:value) : nil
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
    guard result == KERN_SUCCESS, count == mach_msg_type_number_t(MemoryLayout.size(ofValue:info)/4) else {
      priorCPU = nil
      return nil
    }
    let v = info.cpu_ticks
    let busy = UInt64(v.0) + UInt64(v.1) + UInt64(v.3)
    let total = busy + UInt64(v.2)
    defer { priorCPU = (busy, total) }
    guard let (b, t) = priorCPU else { return nil }
    let used = am_host_cpu_percent(Double(b),Double(t),Double(busy),Double(total))
    return used >= 0 ? used : nil
  }
  func sample(_ stamp: Int = epoch(), children: Bool, extra: Set<String> = []) -> Impact {
    let (now,dt) = clock.acquire(wall:stamp)
    if dt == 0 { priorIO = nil; priorCPU = nil }
    let cores = ProcessInfo.processInfo.activeProcessorCount
    if previousCores != cores { priorCPU = nil }
    previousCores = cores
    // Take the whole-machine deltas before the variable-length process walk.
    let system = diskOnly ? nil : cpu()
    let power = !diskOnly && dt > 0 ? PowerSensor.capture(at:now) : nil
    let io = Drive.counters()
    if io?.identity != priorIO?.identity { priorIO = nil }
    var swap = xsw_usage()
    var size = MemoryLayout<xsw_usage>.size
    let hasSwap = !diskOnly && sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0
    let heat: String
    if diskOnly { heat = "Unknown" }
    else {
      switch ProcessInfo.processInfo.thermalState {
      case .nominal: heat = "Nominal"
      case .fair: heat = "Fair"
      case .serious: heat = "Serious"
      case .critical: heat = "Critical"
      @unknown default: heat = "Unknown"
      }
    }
    let available = diskOnly ? nil : availableMemory()
    let (records,complete) = counters()
    let l = Load(
      t: now, seconds: dt, cores: cores, physical: physical, systemCPU: system,
      swap: hasSwap ? Int(swap.xsu_used) : nil, thermal: heat,
      diskRead: diffCounter(io?.read, priorIO?.read), diskWrite: diffCounter(io?.write, priorIO?.write),
      direct: nil, children: nil, other: nil, visible: records.count, sampled: 0,
      availableMemory:available,processScopeComplete:complete)
    priorIO = io
    var result = tracker.update(
      records, load: l, monitor: Int(getpid()), children: children, extra: extra, trackGPUPairs:gpu != nil)
    gpu?.sample(&result,records,paired:tracker.pairedPIDs)
    result.includeChildren = children
    if !diskOnly { PowerEstimator.capture(&result,observed:power) }
    return result
  }
}
// One shared IOKit sampler per observer. Qt uses this same adapter on macOS.
private final class GPUProbe {
  private let state = am_gpu_create()
  deinit { am_gpu_free(state) }
  func sample(_ impact: inout Impact, _ records: [Int:Counter], paired:Set<Int>) {
    var clients = impact.rows.map {
      AMGPUProcess(pid:Int32($0.id),born:records[$0.id]!.born,rate:-1)
    }
    let count = clients.count
    let busy = am_gpu_sample(state,&clients,count,impact.load.seconds)
    impact.load.systemGPUPercent = busy >= 0 ? busy : nil
    for i in clients.indices {
      // Always refresh the queue baseline, but never attribute an interval
      // that crosses a changed executable or parent AI lifetime.
      impact.rows[i].gpuMsPerSecond = clients[i].rate >= 0 && paired.contains(Int(clients[i].pid))
        ? clients[i].rate : nil
    }
    impact.aggregateGPU()
  }
}
#endif
