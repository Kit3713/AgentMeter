import Foundation
import Dispatch
import AgentMeterCore
#if os(Linux)
import Glibc
#elseif os(macOS)
import Darwin
#endif

/// Device and package readings are independent context. An AMD SoC can
/// already include CPU power, so these fields must never be added together.
struct PowerHardware:Equatable {
  var packageW:Double?
  var deviceW:Double?
  var deviceBusy:Double?
  var deviceType:String?

  static func sample(now:Int,expectedSeconds:Double? = nil) -> Self {
    #if os(Linux) || os(Windows)
    let current = epoch()
    guard !StorageDevices.isolated, now >= current-2, now <= current+2 else { return Self() }
    return meter.read(now:now,profile:support.path,expectedSeconds:expectedSeconds)
    #else
    return Self()
    #endif
  }

  /// A change in profile, zone, permissions or clock starts a fresh pair.
  /// Skipping the rollover interval also avoids mistaking a reset for a wrap.
  struct Energy:Equatable {
    let zone:String
    let microjoules:UInt64
    let maximum:UInt64
  }

  struct Package {
    private var before:(profile:String,wall:Int,uptime:Double,reading:Energy)?

    mutating func observe(_ reading:Energy?,now:Int,uptime:Double,profile:String,expectedSeconds:Double? = nil) -> Double? {
      let old = before
      before = nil
      guard let reading, reading.microjoules <= reading.maximum, reading.maximum > 0,
            uptime.isFinite, uptime > 0, now > 0 else { return nil }
      before = (profile,now,uptime,reading)
      guard let old, old.profile == profile, old.wall < now,
            old.reading.zone == reading.zone, old.reading.maximum == reading.maximum,
            old.reading.microjoules <= reading.microjoules else { return nil }
      let seconds = am_process_interval(uptime-old.uptime,Double(now-old.wall))
      guard seconds > 0 else { return nil }
      // The package and process intervals start at different call sites.
      // Accept small scheduling offsets, never stretch a missed device poll
      // across just the final process interval. The current reading still
      // starts a fresh baseline.
      if let expected = expectedSeconds {
        guard am_process_seconds(expected),
              abs(seconds-expected) <= min(0.25,max(0.06,expected*0.05)) else { return nil }
      }
      let watts = Double(reading.microjoules-old.reading.microjoules) / 1_000_000 / seconds
      return (0...PowerSample.maximum).contains(watts) ? watts : nil
    }
  }

  static func nvidia(_ row:AMLabDevice,count:Int) -> Self? {
    guard count == 1, row.index == 0, row.denied & 8 == 0 else { return nil }
    let device = LabDevices.nvidia(row)
    guard let watts = device.power, (0...PowerSample.maximum).contains(watts) else { return nil }
    return Self(deviceW:watts,deviceBusy:row.denied & 1 == 0 ? device.busy : nil,deviceType:"NVIDIA")
  }

  /// Kernel inputs only. Tests supply an in-memory directory and file map.
  struct LinuxReader {
    let entries:(String) -> [String]?
    let text:(String) -> String?

    func package() -> Energy? {
      let root = "/sys/class/powercap"
      // The class also contains core, DRAM and package subzones. Ignore
      // nested counters and MMIO aliases of the same package.
      guard let paths = entries(root) else { return nil }
      var package:(String,String)?
      for zone in paths where Self.numbered(zone,"intel-rapl:") {
        guard let name = text(root+"/"+zone+"/name") else { return nil }
        if name == "psys" { continue }
        guard package == nil, Self.numbered(name,"package-") else { return nil }
        package = (zone,name)
      }
      guard let (zone,name) = package else { return nil }
      let base = root + "/" + zone
      guard let maximum = unsigned(base+"/max_energy_range_uj"), maximum > 0,
            let current = unsigned(base+"/energy_uj"), current <= maximum else { return nil }
      return Energy(zone:zone+"/"+name,microjoules:current,maximum:maximum)
    }

    private func unsigned(_ name:String) -> UInt64? {
      guard let raw = text(name), !raw.isEmpty, raw.utf8.count <= 20,
            raw.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
      return UInt64(raw)
    }
    private static func numbered(_ name:String,_ prefix:String) -> Bool {
      guard name.hasPrefix(prefix) else { return false }
      let suffix = name.utf8.dropFirst(prefix.utf8.count)
      return (1...6).contains(suffix.count) && suffix.allSatisfy { (48...57).contains($0) }
    }
    private static func pci(_ name:String) -> Bool {
      guard name.utf8.count == 12 else { return false }
      for (i,c) in name.utf8.enumerated() {
        if i == 4 || i == 7 { if c != 58 { return false } }
        else if i == 10 { if c != 46 { return false } }
        else if !(48...57).contains(c) && !(97...102).contains(c) { return false }
      }
      return true
    }

    func device(nvidia:() -> PowerHardware?) -> PowerHardware? {
      // PCI driver directories include headless adapters without a DRM
      // card. Require one supported device and an active runtime PM state
      // before touching either hardware monitor or loading a driver.
      let root = "/sys/bus/pci/drivers/"
      let amdRoot = root+"amdgpu", nvRoot = root+"nvidia"
      guard let amdNodes = entries(amdRoot), let nvNodes = entries(nvRoot) else { return nil }
      let amd = amdNodes.filter(Self.pci)
      let nv = nvNodes.filter(Self.pci)
      guard amd.count + nv.count == 1 else { return nil }
      if let gpu = nv.first {
        let status = nvRoot+"/"+gpu+"/power/runtime_status"
        guard text(status) == "active", let value = nvidia(), text(status) == "active" else { return nil }
        return value
      }
      guard let gpu = amd.first else { return nil }
      let base = amdRoot+"/"+gpu, monitor = base+"/hwmon", status = base+"/power/runtime_status"
      guard text(status) == "active", let channels = entries(monitor) else { return nil }
      let sensors = channels.filter { Self.numbered($0,"hwmon") && text(monitor+"/"+$0+"/name") == "amdgpu" }
      guard sensors.count == 1, let channel = sensors.first,
            let power = unsigned(monitor+"/"+channel+"/power1_average"),
            Double(power)/1e6 <= PowerSample.maximum else { return nil }
      let busy = unsigned(base+"/gpu_busy_percent").flatMap { $0 <= 100 ? Double($0) : nil }
      guard text(status) == "active" else { return nil }
      return PowerHardware(deviceW:Double(power)/1e6,deviceBusy:busy,deviceType:"AMD")
    }
  }

  #if os(Linux) || os(macOS)
  // Fixed sysfs leaf names, small reads and bounded directory traversal.
  // Only the synthetic tests use this adapter on macOS.
  static let files = LinuxReader(entries:{ path in
    guard let stream = opendir(path) else { return errno == ENOENT ? [] : nil }
    defer { closedir(stream) }
    var names = [String]()
    for _ in 0..<96 {
      errno = 0
      guard let entry = readdir(stream) else { return errno == 0 ? names : nil }
      let name = withUnsafeBytes(of:entry.pointee.d_name) { bytes in
        String(decoding:bytes.prefix { $0 != 0 },as:UTF8.self)
      }
      if name != "." && name != ".." { names.append(name) }
    }
    return nil
  },text:{ path in
    let fd = open(path,O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var bytes = [UInt8](repeating:0,count:65)
    let count = read(fd,&bytes,65)
    guard (1...64).contains(count), bytes[count-1] == 10 else { return nil }
    return String(bytes:bytes.prefix(count-1),encoding:.ascii)
  })
  #endif

  /// A slow driver must never queue work behind a sample, suspend the
  /// collector indefinitely, or supply a late result to a later interval.
  final class Meter:@unchecked Sendable {
    private final class Poll:@unchecked Sendable {
      let packageReady = DispatchSemaphore(value:0)
      let complete = DispatchSemaphore(value:0)
      var energy:Energy?
      var uptime = 0.0
      var device:PowerHardware?
    }
    private let gate = DispatchSemaphore(value:1)
    private let lock = NSLock()
    private let package:() -> Energy?
    private let device:() -> PowerHardware?
    private var baseline = Package()
    private var last:Int?

    init(package:@escaping () -> Energy?,device:@escaping () -> PowerHardware?) {
      self.package = package
      self.device = device
    }

    func read(now:Int,profile:String,budget:DispatchTimeInterval = .milliseconds(30),expectedSeconds:Double? = nil) -> PowerHardware {
      guard lock.try() else { return PowerHardware() }
      defer { lock.unlock() }
      guard last != now, gate.wait(timeout:.now()) == .success else { return PowerHardware() }
      last = now
      let poll = Poll(), deadline = DispatchTime.now()+budget
      DispatchQueue.global(qos:.utility).async { [self] in
        defer { gate.signal(); poll.complete.signal() }
        guard DispatchTime.now() < deadline else { return }
        poll.energy = package()
        poll.uptime = ProcessInfo.processInfo.systemUptime
        poll.packageReady.signal()
        if DispatchTime.now() < deadline { poll.device = device() }
      }
      guard poll.packageReady.wait(timeout:deadline) == .success, DispatchTime.now() <= deadline else {
        baseline = Package()
        return PowerHardware()
      }
      let watts = baseline.observe(poll.energy,now:now,uptime:poll.uptime,profile:profile,expectedSeconds:expectedSeconds)
      guard poll.complete.wait(timeout:deadline) == .success, DispatchTime.now() <= deadline else {
        return PowerHardware(packageW:watts)
      }
      var result = poll.device ?? PowerHardware()
      result.packageW = watts
      return result
    }
  }

  #if os(Linux) || os(Windows)
  private static func board() -> Self? {
    var row = AMLabDevice(), count:Int32 = 0
    guard am_lab_nvidia(&row,1,&count,nil,0) == 1 else { return nil }
    return nvidia(row,count:Int(count))
  }
  #endif
  #if os(Linux)
  private static let meter = Meter(package:files.package,device:{ files.device(nvidia:board) })
  #elseif os(Windows)
  private static let meter = Meter(package:{ nil },device:{
    guard am_lab_nvidia_active() == 1, let value = board(), am_lab_nvidia_active() == 1 else { return nil }
    return value
  })
  #endif
}
