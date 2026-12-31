import Foundation

/// The four attributable buckets are mutually exclusive. A compiler is a
/// child of its owner, even when its CPU time dwarfs that of the AI client.
/// Device and service readings are context. They may overlap these buckets.
struct PowerSample: Codable, Equatable {
  enum Source: String, Codable, CaseIterable {
    case battery, calibrated, device, modeled, mixed
  }
  /// Only whole-system meters may set this. Older readers retain the known
  /// `.device` source and ignore this optional, closed discriminator.
  enum SystemSensor: String, Codable, CaseIterable, Sendable {
    case appleSMC, linuxACPI, windowsPMI
  }
  var systemW: Double
  var source: Source
  var localW: Double?
  var clientW: Double?
  var localChildW: Double?
  var clientChildW: Double?
  var packageW: Double?
  var deviceW: Double?
  var deviceType: String?
  var serviceW: Double?
  var serviceOnly = false
  var mixedService: Bool?
  var serviceIncluded: Bool { serviceOnly || mixedService == true }
  var gpuActive = false
  var gpuLinked = false
  var partial = false
  // A minute can include a sensor gap or only a partial process survey.
  // The averages are per covered host second. Missing time does not create
  // observed watt-hours and remains explicit in the attribution coverage.
  var coverage = 1.0
  var attributionCoverage: Double?
  var systemSensor: SystemSensor?
  var averagingMilliseconds: Int?
  /// Fraction of *observed* time with a direct system reading in a mixed rollup.
  var sensorFraction: Double?
  // Portion of linked power drawn from paired OS task energy ledgers.
  // It is already included in the four buckets and must never be added.
  var taskCPUW: Double?
  var measuredFraction:Double? {
    if source == .mixed { return sensorFraction }
    return systemSensor != nil || source == .battery ? 1 : 0
  }
  var systemMeasured:Bool? { measuredFraction.map { $0 == 1 } }
  var attributed: Double { attributionCoverage ?? (localW == nil ? 0 : 1) }
  var childrenW: Double? {
    guard let localChildW, let clientChildW else { return nil }
    return localChildW + clientChildW
  }
  var localTotalW: Double? { localW.map { $0 + (localChildW ?? 0) } }
  var aiW: Double? {
    guard let localW, let clientW else { return nil }
    return localW + clientW + (childrenW ?? 0)
  }
  var otherW: Double? { aiW.map { max(0,systemW-$0) } }
  static let maximum = 250_000.0
  var valid: Bool {
    guard systemW > 0, systemW <= Self.maximum, coverage > 0, coverage <= 1 else { return false }
    for case let watts? in [localW, clientW, localChildW, clientChildW, packageW, deviceW, serviceW] {
      guard (0...Self.maximum).contains(watts) else { return false }
    }
    if let systemSensor {
      guard source == .device, systemSensor != .appleSMC || (Double(Float(0.01))...1000).contains(systemW) else { return false }
    }
    if let averagingMilliseconds {
      guard systemSensor == .linuxACPI || systemSensor == .windowsPMI,
            (1...95_000).contains(averagingMilliseconds) else { return false }
    }
    if let sensorFraction {
      guard source == .mixed, (0...1).contains(sensorFraction) else { return false }
    }
    if let taskCPUW {
      guard let aiW, taskCPUW.isFinite, taskCPUW > 0, taskCPUW <= aiW+0.000001,
            systemSensor == .appleSMC || source == .battery || source == .mixed else { return false }
    }
    return validAttribution() && validDevice() && validService()
  }

  // Keep the independent checks separate. Swift 6.4.4 on Windows crashes
  // in SimplifyCFG on the combined optional-value comparisons at -O.
  @inline(never) private func validAttribution() -> Bool {
    let share = attributed
    guard (0...1).contains(share) else { return false }
    if !partial && (coverage != 1 || share != 1) { return false }
    if share == 0 {
      return localW == nil && clientW == nil && localChildW == nil && clientChildW == nil
    }
    guard let localW, let clientW else { return false }
    let total = localW + clientW
    switch (localChildW,clientChildW) {
    case (nil,nil): return total <= systemW + 0.000001
    case let (local?,client?): return total + (local + client) <= systemW + 0.000001
    default: return false
    }
  }

  @inline(never) private func validDevice() -> Bool {
    if gpuLinked && (!gpuActive || localW == nil) { return false }
    guard let deviceType else { return deviceW == nil }
    guard deviceW != nil else { return false }
    return deviceType == "AMD" || deviceType == "NVIDIA"
  }

  @inline(never) private func validService() -> Bool {
    if let serviceW, serviceW > systemW + 0.000001 { return false }
    if let mixedService {
      return mixedService && !serviceOnly && localW != nil
    }
    guard serviceOnly else { return true }
    guard let serviceW, let localW, let clientW else { return false }
    return localW == serviceW && clientW == 0 && (childrenW ?? 0) == 0
  }

  var json: ObjectMap { PowerWire.object(self) }
  static func checked(_ raw: Any?) -> Self? {
    guard let sample: Self = PowerWire.decode(raw), sample.valid else { return nil }
    return sample
  }

  /// Aggregate the same intervals as the machine archive. Averaging the final
  /// poll and stretching it to a minute would hide short, expensive builds.
  static func rollup(_ items:[Load]) -> Self? {
    guard items.allSatisfy({ $0.seconds.isFinite && $0.seconds >= 0 }) else { return nil }
    let duration = items.reduce(0.0) { $0 + $1.seconds }
    guard duration.isFinite, duration > 0 else { return nil }
    let inputs = items.compactMap { item -> (Self,Double)? in
      guard let row = item.power, row.valid, item.seconds > 0 else { return nil }
      return (row,item.seconds * row.coverage)
    }
    guard let (first,_) = inputs.first else { return nil }
    let observed = inputs.reduce(0.0) { $0 + $1.1 }
    guard observed > 0,observed.isFinite else { return nil }
    let linked = inputs.reduce(0.0) { $0 + $1.0.attributed * $1.1 }
    func mean(_ key: KeyPath<Self, Double?>, requireAll: Bool = false) -> Double? {
      var sum = 0.0, any = false
      for (sample,dt) in inputs {
        if let value = sample[keyPath:key] { sum += value * dt; any = true }
        else if requireAll { return nil }
      }
      return any ? sum / observed : nil
    }
    // An ACPI total and a package-based estimate can both use the legacy
    // device tag. Preserve their distinct evidence when rolling up.
    let sameSource = inputs.allSatisfy {
      $0.0.source == first.source && $0.0.systemSensor == first.systemSensor
    }
    let device = inputs.allSatisfy { $0.0.deviceType == first.deviceType } ? first.deviceType : nil
    let watts = inputs.reduce(0.0) { $0 + $1.0.systemW * $1.1 } / observed
    var sample = Self(systemW:watts,source:sameSource ? first.source : .mixed,
                      localW:mean(\.localW),clientW:mean(\.clientW),
                      localChildW:mean(\.localChildW),clientChildW:mean(\.clientChildW))
    if sameSource {
      sample.systemSensor = first.systemSensor
      if inputs.allSatisfy({ $0.0.averagingMilliseconds == first.averagingMilliseconds }) {
        sample.averagingMilliseconds = first.averagingMilliseconds
      }
    }
    if sample.source == .mixed && inputs.allSatisfy({ $0.0.measuredFraction != nil }) {
      let measured = inputs.reduce(0.0) { $0 + ($1.0.measuredFraction ?? 0) * $1.1 }
      sample.sensorFraction = min(1,measured/observed)
    }
    sample.coverage = min(1,observed/duration)
    sample.attributionCoverage = min(1,linked/observed)
    sample.taskCPUW = mean(\.taskCPUW)
    sample.packageW = mean(\.packageW,requireAll:true)
    sample.deviceW = device == nil ? nil : mean(\.deviceW,requireAll:true)
    sample.deviceType = sample.deviceW == nil ? nil : device
    sample.serviceW = mean(\.serviceW,requireAll:true)
    sample.serviceOnly = inputs.allSatisfy { $0.0.serviceOnly }
    if !sample.serviceOnly && inputs.contains(where:{ $0.0.serviceIncluded }) { sample.mixedService = true }
    sample.gpuActive = inputs.contains { $0.0.gpuActive }
    sample.gpuLinked = inputs.contains { $0.0.gpuLinked }
    sample.partial = sample.coverage < 1 || sample.attributed < 1 || inputs.contains { $0.0.partial }
    return sample.valid ? sample : nil
  }
}

/// Only exact, typed, small numeric documents can cross the Fleet boundary.
/// In particular, optional fields cannot carry arbitrary labels or identity.
enum PowerWire {
  static func object<T:Encodable>(_ value:T) -> ObjectMap {
    guard let bytes = try? JSONEncoder().encode(value),
          let row = try? JSONSerialization.jsonObject(with:bytes) as? ObjectMap else { return [:] }
    return row
  }
  static func decode<T:Codable>(_ raw:Any?) -> T? {
    guard let row = raw as? ObjectMap, row.count <= 32,
          JSONSerialization.isValidJSONObject(row),
          let bytes = try? JSONSerialization.data(withJSONObject:row), bytes.count <= 2048,
          let value = try? JSONDecoder().decode(T.self,from:bytes),
          Set(object(value).keys) == Set(row.keys) else { return nil }
    return value
  }
}
