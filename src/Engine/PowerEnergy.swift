import Foundation

/// A UTC interval with an exclusive end. A poll ending at second t covers
/// [t+1-seconds,t+1), matching resource history. Every covered second can
/// contribute at most once, including on an archive import or clock change.
struct PowerEnergy: Codable, Equatable {
  let from: Int
  let until: Int
  private(set) var sources = [PowerSample.Source]()
  private(set) var firstAt: Int?
  private(set) var lastAt: Int?
  private(set) var lastLocalAt: Int?
  private(set) var samples = 0
  private(set) var seconds = 0.0
  private(set) var localSeconds = 0.0
  private(set) var systemWh: Double?
  private(set) var localDirectWh: Double?
  private(set) var clientWh: Double?
  private(set) var localChildWh: Double?
  private(set) var clientChildWh: Double?
  private(set) var partial = true
  private(set) var limited = false
  private(set) var serviceIncluded = false
  private(set) var gpuLinked = false
  private(set) var systemSensor: PowerSample.SystemSensor?
  private(set) var sensorSeconds: Double?
  private(set) var taskCPUWh: Double?

  init(from: Int, until: Int) { self.from = from; self.until = until }

  var localWh: Double? { localDirectWh.map { $0 + (localChildWh ?? 0) } }
  var childrenWh: Double? { localChildWh.map { $0 + (clientChildWh ?? 0) } }
  var aiWh: Double? { localWh.map { $0 + (clientWh ?? 0) + (clientChildWh ?? 0) } }
  var otherWh: Double? {
    guard let systemWh, let aiWh else { return nil }
    return max(0,systemWh-aiWh)
  }
  var elapsed: Double {
    guard from >= 0, until > from else { return 0 }
    return Double(until - (from == 0 ? firstAt ?? from : from))
  }
  var meanW: Double? { seconds > 0 ? systemWh.map { $0 * 3600 / seconds } : nil }
  var json: ObjectMap { PowerWire.object(self) }

  mutating func add(_ load:Load) {
    guard let power = load.power else { return }
    if let edge = load.powerSlices?.edge(load,from:max(from,(lastAt ?? -1)+1),until:until) {
      guard let clipped = edge.power else { return }
      let previous = samples
      add(clipped,at:load.t,seconds:load.seconds)
      if samples > previous {
        if previous == 0 { firstAt = edge.first }
        lastAt = edge.last
        if let local = edge.local { lastLocalAt = local }
        partial = limited || elapsed-localSeconds > 0.001
      }
      return
    }
    add(power,at:load.t,seconds:load.seconds)
  }

  mutating func add(_ power:PowerSample,at t:Int,seconds duration:Double) {
    guard (0...4_102_444_800).contains(from), until > from, until <= 4_102_444_801,
          (1...4_102_444_800).contains(t), (0.1...160).contains(duration),
          t >= from, power.valid else { return }
    let end = min(until,t+1)
    // Intersect in seconds relative to this sample. Subtracting fractional
    // seconds from a large Unix timestamp first loses subsecond precision.
    let lower = max(from,(lastAt ?? -1)+1)
    let span = min(duration,Double(t+1-lower))
    let dt = (span-Double(t+1-end))*power.coverage
    guard dt > 0 else { return }
    firstAt = firstAt ?? (t+1-Int(span.rounded(.up)))
    lastAt = end-1
    if samples == 0 { systemSensor = power.systemSensor }
    else if power.systemSensor != systemSensor { systemSensor = nil }
    // A legacy mixed sample has no recoverable per-source coverage. Keep
    // it unknown for the entire period. Fractions here weight already
    // covered seconds. Never multiply the energy itself by this fraction.
    if let fraction = power.measuredFraction,
       sensorSeconds != nil || !sources.contains(.mixed) {
      if sensorSeconds != nil || fraction > 0 || power.source == .mixed {
        sensorSeconds = (sensorSeconds ?? 0) + dt * fraction
      }
    } else { sensorSeconds = nil }
    samples += 1
    if !sources.contains(power.source) { sources.append(power.source) }
    seconds += dt
    if power.attributed > 0 {
      localSeconds += dt * power.attributed
      lastLocalAt = end-1
    }
    func increment(_ sum:Double?,_ watts:Double?) -> Double? {
      watts.map { (sum ?? 0) + $0*dt/3600 } ?? sum
    }
    systemWh = increment(systemWh,power.systemW)
    taskCPUWh = increment(taskCPUWh,power.taskCPUW)
    localDirectWh = increment(localDirectWh,power.localW)
    clientWh = increment(clientWh,power.clientW)
    localChildWh = increment(localChildWh,power.localChildW)
    clientChildWh = increment(clientChildWh,power.clientChildW)
    limited = limited || power.partial
    serviceIncluded = serviceIncluded || power.serviceIncluded
    gpuLinked = gpuLinked || power.gpuLinked
    partial = limited || elapsed-localSeconds > 0.001
  }

  static func read(_ db:Archive,from:Int,until:Int) throws -> Self {
    var result = Self(from:from,until:until)
    guard from >= 0, until > from, until <= 4_102_444_801 else { return result }
    // A minute that ends after midnight may still cover yesterday.
    try db.visitLoads(from,until+160,storage:.totals) { result.add($0) }
    return result
  }

  static func checked(_ raw:Any?,from:Int,until:Int) -> Self? {
    guard from >= 0, until > from, until <= 4_102_444_801,
          let value:Self = PowerWire.decode(raw), value.from == from, value.until == until,
          let first = value.firstAt, let last = value.lastAt, (from..<until).contains(first),
          (first..<until).contains(last), (1...last-first+1).contains(value.samples),
          !value.sources.isEmpty, Set(value.sources).count == value.sources.count,
          value.sources.count <= min(value.samples,PowerSample.Source.allCases.count),
          value.seconds > 0, value.seconds <= min(Double(last-first+1),Double(value.samples)*160)+0.000001,
          (0...value.seconds).contains(value.localSeconds),
          value.partial == (value.limited || value.elapsed - value.localSeconds > 0.001),
          let system = value.systemWh, system > 0,
          system <= PowerSample.maximum*value.seconds/3600 + 0.000001,
          (value.aiWh ?? 0) <= system+0.000001, value.validAttribution(first...last) else { return nil }
    guard value.validEvidence else { return nil }
    return value
  }

  var validEvidence:Bool {
    if let taskCPUWh {
      guard let aiWh,taskCPUWh.isFinite, taskCPUWh > 0, taskCPUWh <= aiWh+0.000001,
            systemSensor == nil || systemSensor == .appleSMC,
            sources.contains(where:{ [.device,.mixed,.battery].contains($0) }) else { return false }
    }
    if let sensorSeconds {
      guard (0...seconds).contains(sensorSeconds) else { return false }
      if sensorSeconds > 0 && !sources.contains(where:{ [.battery,.device,.mixed].contains($0) }) { return false }
      if sources == [.battery] && abs(seconds-sensorSeconds) > 0.000001 { return false }
    }
    if let systemSensor {
      guard sources == [.device], let sensorSeconds, abs(seconds-sensorSeconds) <= 0.000001 else { return false }
      if systemSensor == .appleSMC {
        guard let watts = meanW, watts >= Double(Float(0.01))-1e-10,watts <= 1000.000001 else { return false }
      }
    }
    return true
  }

  @inline(never) private func validAttribution(_ interval:ClosedRange<Int>) -> Bool {
    if localSeconds == 0 {
      guard !gpuLinked, !serviceIncluded, lastLocalAt == nil else { return false }
      return localDirectWh == nil && clientWh == nil && localChildWh == nil && clientChildWh == nil
    }
    guard let lastLocalAt, interval.contains(lastLocalAt), localDirectWh != nil, clientWh != nil,
          (localChildWh == nil) == (clientChildWh == nil) else { return false }
    for case let energy? in [localDirectWh,clientWh,localChildWh,clientChildWh] {
      guard energy >= 0, energy.isFinite else { return false }
    }
    return true
  }
}
