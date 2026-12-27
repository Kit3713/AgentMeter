#if os(Linux)
import Foundation
import Glibc
import AgentMeterCore

/// Linux host counters. Read only the calling user's process statistics, never command arguments.
final class LinuxProbe {
  private var tracker = ProcessTracker()
  private var priorTime: Double?, priorWall: Int?
  private var priorCPU: (busy: Double, total: Double)?
  private var priorDisk = [String: (read: Int, write: Int)]()
  private let uid = geteuid()
  private let ticks = sysconf(Int32(_SC_CLK_TCK))
  private let page = sysconf(Int32(_SC_PAGESIZE))
  private let cores = max(1, sysconf(Int32(_SC_NPROCESSORS_ONLN)))
  private var buffer = [UInt8](repeating: 0, count: 4096)

  // procfs files commonly advertise a zero length. Only the first few fields are needed.
  private func text(_ path: String, own: Bool = false) -> String? {
    let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
    guard fd >= 0 else { return nil }
    defer { _ = close(fd) }
    if own {
      var info = stat()
      guard fstat(fd, &info) == 0, info.st_uid == uid else { return nil }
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

  private func counters() -> [Int: Counter] {
    var result = [Int: Counter]()
    for item in (try? FileManager.default.contentsOfDirectory(atPath: "/proc")) ?? [] {
      guard let pid = Int(item), pid > 0 else { continue }
      let dir = "/proc/\(pid)"
      guard var counter = current(pid) else { continue }
      if let io = text(dir + "/io", own: true) {
        // Check the uid again through the opened stat descriptor. A PID can
        // exit, be reassigned, change parent or exec between these reads.
        guard let checked = current(pid), checked.born == counter.born,
              checked.parent == counter.parent, checked.name == counter.name else { continue }
        counter.read = Self.field("read_bytes", in: io)
        counter.written = Self.field("write_bytes", in: io)
      }
      result[pid] = counter
    }
    return result
  }

  static func hostTicks(_ raw: String) -> (busy: Double, total: Double)? {
    guard let line = raw.split(separator: "\n", maxSplits: 1).first, line.hasPrefix("cpu ")
    else { return nil }
    // guest and guest_nice are included in user and nice. Treat iowait as idle.
    let fields = line.split(separator: " ").dropFirst().prefix(8).compactMap { UInt64($0) }
    guard fields.count == 8 else { return nil }
    let total = fields.reduce(0.0) { $0 + Double($1) }
    return (total - Double(fields[3]) - Double(fields[4]), total)
  }

  private func systemCPU() -> Double? {
    let next = text("/proc/stat").flatMap(Self.hostTicks)
    defer { priorCPU = next }
    guard let next, let priorCPU, next.total > priorCPU.total, next.busy >= priorCPU.busy else {
      return nil
    }
    return min(100, 100 * (next.busy - priorCPU.busy) / (next.total - priorCPU.total))
  }

  static func diskBytes(_ raw:String) -> (read:Int,write:Int)? {
    let fields=raw.split(whereSeparator:{ $0.isWhitespace })
    guard fields.count>=7, let read=Int(fields[2]),let write=Int(fields[6]),
          read>=0,write>=0,read<=Int.max/512,write<=Int.max/512 else { return nil }
    return (read*512,write*512)
  }

  private func diskDelta(continuous:Bool) -> (read:Int?,write:Int?) {
    var next=[String:(read:Int,write:Int)]()
    defer { priorDisk=next }
    // Whole device-backed disks only. Summing partitions or virtual volumes
    // would count the same underlying I/O several times.
    for name in (try? FileManager.default.contentsOfDirectory(atPath:"/sys/block")) ?? [] {
      let root="/sys/block/"+name
      guard !name.hasPrefix("sr"), FileManager.default.fileExists(atPath:root+"/device"),
            let stat=text(root+"/stat"), let values=Self.diskBytes(stat) else { continue }
      next[name]=values
    }
    guard continuous,!next.isEmpty,next.count==priorDisk.count else { return (nil,nil) }
    var read=0,write=0
    for (name,v) in next {
      guard let old=priorDisk[name],v.read>=old.read,v.write>=old.write,
            v.read-old.read<=Int.max-read,v.write-old.write<=Int.max-write else { return (nil,nil) }
      read+=v.read-old.read
      write+=v.write-old.write
    }
    return (read,write)
  }

  func sample(_ now: Int, children: Bool, extra: Set<String> = []) -> Impact {
    let time = ProcessInfo.processInfo.systemUptime
    let dt = am_process_interval(time - (priorTime ?? time), Double(now) - Double(priorWall ?? now))
    let continuous = dt > 0
    if !continuous { priorCPU = nil }
    priorWall = now
    priorTime = time
    let mem = text("/proc/meminfo") ?? ""
    func bytes(_ key: String) -> Int? {
      guard let kb = Self.field(key, in: mem), kb <= Int.max / 1024 else { return nil }
      return kb * 1024
    }
    let physical = bytes("MemTotal") ?? Int(clamping: ProcessInfo.processInfo.physicalMemory)
    let records = counters()
    let disk = diskDelta(continuous:continuous)
    let load = Load(t: now, seconds: dt, cores: cores, physical: physical,
      systemCPU: systemCPU(), swap: diffCounter(bytes("SwapTotal"), bytes("SwapFree")),
      thermal: "Unknown", diskRead: disk.read, diskWrite: disk.write, direct: nil, children: nil, other: nil,
      visible: records.count, sampled: 0, availableMemory: bytes("MemAvailable"))
    var impact = tracker.update(records, load: load, monitor: Int(getpid()), children: children, extra: extra)
    impact.notes.append("Linux host capacity. Summed RSS may include shared pages more than once. Process I/O can include completed children.")
    if records.isEmpty { impact.notes.append("No readable user counters. Check /proc visibility.") }
    return impact
  }
}
#endif
