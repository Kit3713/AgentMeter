import Foundation
import Dispatch
#if os(Linux)
import Glibc
#endif

/// One OS-reported ACPI system meter. Component readings never enter this
/// result. The caller records it once during collection, before presentation.
struct LinuxSystemPower:Equatable,Sendable {
  var systemW:Double?
  var averagingMilliseconds:Int?

  static func sample(now:Int) -> Self {
    #if os(Linux)
    let current = epoch()
    guard !StorageDevices.isolated, home.standardizedFileURL == EngineContext.defaultHome.standardizedFileURL,
          geteuid() != 0, getuid() == geteuid(), (current-2...current+2).contains(now) else { return Self() }
    return meter.read(now:now)
    #else
    return Self()
    #endif
  }

  #if os(Linux)
  private static let meter = Meter { read(PowerHardware.files,deadline:$0) }
  #endif

  private static func numbered(_ value:String,_ prefix:String,hex:Bool) -> Bool {
    guard value.hasPrefix(prefix) else { return false }
    let suffix = value.utf8.dropFirst(prefix.utf8.count)
    return (hex ? 2...4 : 1...6).contains(suffix.count) &&
      suffix.allSatisfy { (48...57).contains($0) || (hex && (97...102).contains($0)) }
  }

  // ACPI 6.6 §10.4.8 defines the whole system by its sole _PMD reference
  // to \_SB. The LNXSYBUS ID alone could also refer to the thermal zone.
  private static func channel(_ files:PowerHardware.LinuxReader,deadline:DispatchTime) -> String? {
    var found:String?, count = 0
    for (root,platform) in [("/sys/bus/acpi/drivers/power_meter",false),
                            ("/sys/bus/platform/drivers/acpi-power-meter",true)] {
      guard DispatchTime.now() < deadline, let names = files.entries(root) else { return nil }
      for name in names where numbered(name,"ACPI000D:",hex:true) {
        count += 1
        let device = root+"/"+name, acpi = platform ? device+"/firmware_node" : device
        let domain = acpi+"/measures"
        guard count <= 8, DispatchTime.now() < deadline, files.text(acpi+"/hid") == "ACPI000D",
              let members = files.entries(domain) else { return nil }
        guard members.count == 1, let bus = members.first, numbered(bus,"LNXSYBUS:",hex:true),
              let path = files.text(domain+"/"+bus+"/path"), path == "\\_SB" || path == "\\_SB_" else { continue }
        guard found == nil else { return nil }

        // Older kernels publish the attributes on the ACPI device itself.
        // Newer versions register a distinct hwmon child.
        if !platform, let driver = files.text(device+"/name") {
          guard driver == "power_meter" else { return nil }
          found = device
        } else {
          let root = device+"/hwmon"
          guard let paths = files.entries(root), paths.count == 1, let child = paths.first,
                numbered(child,"hwmon",hex:false), files.text(root+"/"+child+"/name") == "power_meter" else { return nil }
          found = root+"/"+child
        }
      }
    }
    guard let found, files.text(found+"/power1_is_battery") == "0" else { return nil }
    return found
  }

  static func read(_ files:PowerHardware.LinuxReader,deadline:DispatchTime = .distantFuture) -> Self {
    func number(_ text:String) -> UInt64? {
      guard (1...20).contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
      return UInt64(text)
    }
    guard let base = channel(files,deadline:deadline), DispatchTime.now() < deadline else { return Self() }
    var interval:Int?
    if let raw = files.text(base+"/power1_average_interval") {
      guard let ms = number(raw), (1...95_000).contains(ms) else { return Self() }
      interval = Int(ms)
    }
    // Linux converts firmware milliwatts to hwmon microwatts. Verify the
    // original resolution and recheck identity and scope after the read.
    guard DispatchTime.now() < deadline, let raw = files.text(base+"/power1_average"),
          let microwatts = number(raw), microwatts > 0, microwatts.isMultiple(of:1_000),
          Double(microwatts)/1e6 <= PowerSample.maximum,
          channel(files,deadline:deadline) == base, DispatchTime.now() < deadline else { return Self() }
    return Self(systemW:Double(microwatts)/1e6,averagingMilliseconds:interval)
  }

  /// A blocked firmware read may outlive the poll. Allow one worker, never
  /// enqueue retries behind it, and keep each result bound to its own poll.
  final class Meter:@unchecked Sendable {
    private final class Poll:@unchecked Sendable {
      let done = DispatchSemaphore(value:0)
      var result = LinuxSystemPower()
    }
    private let gate = DispatchSemaphore(value:1)
    private let work:(DispatchTime) -> LinuxSystemPower
    private var last:Int?

    init(_ work:@escaping (DispatchTime) -> LinuxSystemPower) { self.work = work }

    func read(now:Int,budget:DispatchTimeInterval = .milliseconds(30)) -> LinuxSystemPower {
      guard gate.wait(timeout:.now()) == .success else { return LinuxSystemPower() }
      guard last != now else { gate.signal(); return LinuxSystemPower() }
      last = now
      let poll = Poll(), deadline = DispatchTime.now()+budget
      DispatchQueue.global(qos:.utility).async { [self] in
        if DispatchTime.now() < deadline { poll.result = work(deadline) }
        gate.signal()
        poll.done.signal()
      }
      guard poll.done.wait(timeout:deadline) == .success, DispatchTime.now() <= deadline else { return LinuxSystemPower() }
      return poll.result
    }
  }
}
