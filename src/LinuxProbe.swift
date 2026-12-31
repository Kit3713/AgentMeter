#if os(Linux)
import Foundation
import Glibc
import AgentMeterCore

/// Linux host counters. Read only the calling user's process statistics, never command arguments.
final class LinuxProbe {
  private var tracker = ProcessTracker()
  private var clock = ResourceSampleClock()
  private var priorCPU: AMLinuxHostTicks?
  private var priorCores = 0
  private let storage = LinuxLiveStorage()
  private var priorServices = AMLinuxServiceSet()
  private let readServices = ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] == nil
  private let uid = geteuid()
  private let ticks = sysconf(Int32(_SC_CLK_TCK))
  private let page = sysconf(Int32(_SC_PAGESIZE))
  private var buffer = [UInt8](repeating: 0, count: 4096)

  // procfs files commonly advertise a zero length. Only the first few fields are needed.
  private func text(_ path: String, own: Bool = false, excluded:(() -> Void)? = nil) -> String? {
    let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
    guard fd >= 0 else { return nil }
    defer { _ = close(fd) }
    if own {
      var info = stat()
      guard fstat(fd, &info) == 0 else { return nil }
      guard info.st_uid == uid else { excluded?(); return nil }
    }
    let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
    return n > 0 ? String(decoding: buffer.prefix(n), as: UTF8.self) : nil
  }

  static func process(_ raw: String, pid: Int, ticks: Int, page: Int) -> Counter? {
    // Linux stat fields 1 and 2 are PID and (comm). comm may itself contain spaces and ')'.
    let prefix = "\(pid) ("
    guard raw.hasPrefix(prefix), let end = raw.lastIndex(of: ")") else { return nil }
    let name = String(raw[..<end].dropFirst(prefix.count))
    let f = raw[raw.index(after: end)...].split(separator: " ", maxSplits: 22)
    guard !name.isEmpty, name.rangeOfCharacter(from: .controlCharacters) == nil,
      f.count >= 22, f[0] != "Z", f[0] != "X", let parent = Int(f[1]),
      let user = UInt64(f[11]), let system = UInt64(f[12]), let born = UInt64(f[19])
    else { return nil }
    let cpu = ticks > 0 ? (Double(user) + Double(system)) / Double(ticks) : nil
    var rss: Int?
    if let pages = Int(f[21]), pages >= 0, page > 0, pages <= Int.max / page { rss = pages * page }
    return Counter(pid: pid, parent: parent, born: born, name: name, cpu: cpu,
                   memory: rss, read: nil, written: nil)
  }

  static func field(_ name: String, in raw: String) -> Int? {
    for line in raw.split(separator: "\n") where line.hasPrefix(name + ":") {
      guard let value = line.split(whereSeparator: { $0.isWhitespace }).dropFirst().first,
        let n = Int(value), n >= 0 else { return nil }
      return n
    }
    return nil
  }

  // Check both lifetime and the executable again around a driver observation.
  // A cached process ID alone must never identify current GPU usage.
  func current(_ pid: Int) -> Counter? {
    guard pid > 0, let raw = text("/proc/\(pid)/stat", own: true) else { return nil }
    return Self.process(raw, pid: pid, ticks: ticks, page: page)
  }

  private func counters() -> (records:[Int:Counter],complete:Bool) {
    var result = [Int: Counter]()
    guard let entries = try? FileManager.default.contentsOfDirectory(atPath:"/proc") else { return ([:],false) }
    var complete = true
    for item in entries {
      guard let pid = Int(item), pid > 0 else { continue }
      var excluded = false
      guard let raw = text("/proc/\(pid)/stat",own:true,excluded:{ excluded = true }),
            let counter = Self.process(raw,pid:pid,ticks:ticks,page:page) else {
        // An unreadable file of unknown ownership could hide a client.
        if !excluded { complete = false }
        continue
      }
      if counter.born == 0 || counter.parent < 0 { complete = false }
      result[pid] = counter
    }
    return (result,complete && result[Int(getpid())] != nil)
  }

  private func services(seconds:Double,cpuPair:Bool) -> [RuntimeServiceReading]? {
    guard readServices else { return nil }
    var current = AMLinuxServiceSet()
    let disks = storage.sampledDisks
    am_linux_service_capture(&current,disks,Int32(disks.count))
    var metrics = [AMLinuxServiceMetric](repeating:AMLinuxServiceMetric(),count:Int(AM_LINUX_SERVICE_COUNT))
    let count = am_linux_service_metrics(&priorServices,&current,seconds,&metrics,Int32(AM_LINUX_SERVICE_COUNT))
    priorServices = current
    guard count >= 0 else { return nil }
    var result = [RuntimeServiceReading]()
    for row in metrics.prefix(Int(count)) {
      guard let name = am_linux_service_name(row.index) else { return nil }
      let service = RuntimeServiceReading(id:String(cString:name),cpu:cpuPair && row.cpu >= 0 ? row.cpu : nil,
        memory:row.memory >= 0 ? Int(exactly:row.memory) : nil,read:row.read >= 0 ? Int(exactly:row.read) : nil,
        written:row.written >= 0 ? Int(exactly:row.written) : nil)
      guard service.valid else { return nil }
      result.append(service)
    }
    return result
  }

  static func hostTicks(_ raw: String) -> AMLinuxHostTicks? {
    guard !raw.utf8.contains(0) else { return nil }
    let ticks = am_linux_host_ticks(raw)
    return ticks.valid ? ticks : nil
  }

  static func memoryBytes(_ name:String,in raw:String) -> Int? {
    let key = name+":"
    guard let line = raw.split(separator:"\n").first(where:{ $0.hasPrefix(key) }),
          !line.utf8.contains(0) else { return nil }
    let value = am_linux_meminfo_bytes(String(line.dropFirst(key.count)))
    return value < 0 ? nil : Int(exactly:value)
  }

  private func systemCPU() -> Double? {
    let next = text("/proc/stat").flatMap(Self.hostTicks)
    defer { priorCPU = next }
    guard let next, let priorCPU else { return nil }
    let used = am_linux_host_percent(priorCPU,next)
    return used >= 0 ? used : nil
  }

  static func diskBytes(_ raw:String) -> (read:Int,write:Int)? {
    let fields=raw.split(whereSeparator:{ $0.isWhitespace })
    guard fields.count>=7, let read=Int(fields[2]),let write=Int(fields[6]),
          read>=0,write>=0,read<=Int.max/512,write<=Int.max/512 else { return nil }
    return (read*512,write*512)
  }

  func sample(_ stamp: Int = epoch(), children: Bool, extra: Set<String> = []) -> Impact {
    let (now,dt) = clock.acquire(wall:stamp)
    let continuous = dt > 0
    let online = sysconf(Int32(_SC_NPROCESSORS_ONLN))
    let cores = (1...65536).contains(online) ? online : max(1,ProcessInfo.processInfo.activeProcessorCount)
    let cpuPair = continuous && online > 0 && priorCores == online
    priorCores = online
    if !cpuPair { priorCPU = nil }
    let system = systemCPU()
    storage.startPoll()
    let disk = storage.disks(continuous:continuous)
    let serviceMetrics = services(seconds:dt,cpuPair:cpuPair)
    let mem = text("/proc/meminfo") ?? ""
    func bytes(_ key: String) -> Int? {
      Self.memoryBytes(key,in:mem)
    }
    let physical = bytes("MemTotal").flatMap { $0 > 0 ? $0 : nil }
      ?? Int(clamping: ProcessInfo.processInfo.physicalMemory)
    let available = bytes("MemAvailable").flatMap { $0 <= physical ? $0 : nil }
    let (records,complete) = counters()
    let load = Load(t: now, seconds: dt, cores: cores, physical: physical,
      systemCPU: system, swap: diffCounter(bytes("SwapTotal"), bytes("SwapFree")),
      thermal: "Unknown", diskRead: disk.read, diskWrite: disk.write, direct: nil, children: nil, other: nil,
      visible: records.count, sampled: 0, availableMemory: available,
      processScopeComplete:complete,serviceMetrics:serviceMetrics)
    var impact = tracker.update(records, load: load, monitor: Int(getpid()), children: children, extra: extra,
                                pairedIO:storage.tasks)
    impact.ioSource = ResourceSource.io
    impact.includeChildren = children
    PowerEstimator.capture(&impact)
    impact.notes.append("Linux task writes can include dirty pages later discarded. Short-lived tasks may be missed. Summed RSS can include shared pages more than once.")
    if impact.rows.contains(where:{ $0.taskIOPartial == true }) {
      impact.notes.append(LinuxIOCapture.partialNote)
    }
    if records.isEmpty { impact.notes.append("No readable user counters. Check /proc visibility.") }
    return impact
  }
}
#endif
