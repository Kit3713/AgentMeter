import AgentMeterCore
import Dispatch
import Foundation

/// Take a single host observation on the reporter. No display, history
/// query or controller can sample hardware on behalf of another machine.
enum PowerSensor {
  struct Reading: Equatable, Sendable {
    var watts: Double?
    var sensor: PowerSample.SystemSensor?
    var averagingMilliseconds: Int?

    init(_ value: Double? = nil, sensor: PowerSample.SystemSensor? = nil,
         averagingMilliseconds: Int? = nil) {
      guard let value, value > 0, value <= PowerSample.maximum,
            sensor != .appleSMC || (Double(Float(0.01))...1000).contains(value),
            averagingMilliseconds.map({ (1...95_000).contains($0) &&
              (sensor == .linuxACPI || sensor == .windowsPMI) }) ?? true else { return }
      watts = value
      self.sensor = sensor
      self.averagingMilliseconds = averagingMilliseconds
    }
  }

  /// At most one in-flight lookup. If a device call outlives this poll,
  /// leave the reading absent and discard the reply when it arrives.
  final class Reader: @unchecked Sendable {
    private final class Result: @unchecked Sendable {
      let done = DispatchSemaphore(value:0)
      var reading = Reading()
    }
    private let slot = DispatchSemaphore(value:1)
    private let probe: () -> Reading
    init(_ probe: @escaping () -> Reading) { self.probe = probe }

    func read(budget: DispatchTimeInterval) -> Reading {
      guard slot.wait(timeout:.now()) == .success else { return Reading() }
      let result = Result()
      let expires = DispatchTime.now() + budget
      DispatchQueue.global(qos:.userInitiated).async { [self] in
        defer { slot.signal(); result.done.signal() }
        if DispatchTime.now() < expires { result.reading = probe() }
      }
      guard result.done.wait(timeout:expires) == .success, DispatchTime.now() <= expires else {
        return Reading()
      }
      return result.reading
    }
  }

  #if os(macOS) || os(Windows)
  private static let reader = Reader {
    #if os(macOS)
    // PSTR is the Mac's system load. USB-C input also includes charging.
    let load = am_mac_system_watts()
    if load > 0 { return Reading(load,sensor:.appleSMC) }
    return Reading(am_system_battery_watts())
    #else
    let battery = am_system_battery_watts()
    if battery > 0 { return Reading(battery) }
    var interval: UInt32 = 0
    let load = am_windows_system_watts(&interval)
    return Reading(load,sensor:.windowsPMI,averagingMilliseconds:interval == 0 ? nil : Int(interval))
    #endif
  }
  #endif

  static func capture(at t:Int) -> Reading {
    let now = epoch()
    guard (now-2...now+2).contains(t), !StorageDevices.isolated else { return Reading() }
    #if os(macOS)
    return reader.read(budget:.milliseconds(50))
    #elseif os(Windows)
    return reader.read(budget:.milliseconds(150))
    #elseif os(Linux)
    let battery = am_system_battery_watts()
    if battery > 0 { return Reading(battery) }
    let meter = LinuxSystemPower.sample(now:t)
    return Reading(meter.systemW,sensor:.linuxACPI,averagingMilliseconds:meter.averagingMilliseconds)
    #else
    return Reading()
    #endif
  }
}
