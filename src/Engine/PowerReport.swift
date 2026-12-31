import Foundation

extension PowerSample.SystemSensor {
  /// Match the reporter's platform even when a different OS renders it.
  func matches(platform:String) -> Bool {
    switch self {
    case .appleSMC: return platform == "macOS"
    case .linuxACPI: return platform == "Linux"
    case .windowsPMI: return platform == "Windows"
    }
  }
}

extension MachineReport {
  /// The compact trend is a set of spot readings. Watt-hours must come
  /// from the collector's covered intervals, never from this downsampling.
  static func powerPoint(_ value:PowerSample?,at t:Int) -> [Int]? {
    guard let value, value.valid else { return nil }
    func mw(_ n:Double?) -> Int { n.map { Int(($0*1000).rounded()) } ?? -1 }
    return [t,mw(value.systemW),mw(value.localW),mw(value.clientW),mw(value.childrenW)]
  }
  static func validPowerPoint(_ p:[Int],at t:Int) -> Bool {
    guard p.count == 5, (1...4_102_444_800).contains(t), p[0] <= t,
          p[0] > max(0,t-3600), p[1] >= 0,
          p.dropFirst().allSatisfy({ (-1...250_000_000).contains($0) }),
          (p[2] == -1) == (p[3] == -1), p[2] >= 0 || p[4] == -1 else { return false }
    return max(0,p[2])+max(0,p[3])+max(0,p[4]) <= p[1]+2
  }
  mutating func includePowerHistory(_ prior:inout [[Int]]) {
    guard let current = Self.powerPoint(power,at:timestamp) else {
      prior = []
      powerHistory = nil
      return
    }
    var latest = [Int:[Int]]()
    for point in prior.suffix(60) where Self.validPowerPoint(point,at:timestamp) {
      latest[point[0]/60] = point
    }
    latest[timestamp/60] = current
    prior = latest.keys.sorted().suffix(60).compactMap { latest[$0] }
    powerHistory = prior
  }
  var validPower:Bool {
    if let power {
      guard power.valid, power.systemSensor?.matches(platform:platform) != false,
            power.taskCPUW == nil || platform == "macOS",
            noAIDetected != true || (power.aiW ?? 0) == 0 else { return false }
    }
    if let hour = powerEnergy {
      guard power != nil, hour.systemSensor?.matches(platform:platform) != false,
            hour.taskCPUWh == nil || platform == "macOS",
            hour.from == max(0,timestamp+1-3600), hour.until == timestamp+1,
            PowerEnergy.checked(hour.json,from:hour.from,until:hour.until) != nil else { return false }
    }
    if let points = powerHistory {
      guard let current = Self.powerPoint(power,at:timestamp), (1...60).contains(points.count),
            points.last == current else { return false }
      var previous = -1
      for p in points {
        guard Self.validPowerPoint(p,at:timestamp), p[0]/60 > previous else { return false }
        previous = p[0]/60
      }
    }
    return true
  }

  /// Called only by the reporter on a requested local snapshot. An old or
  /// unavailable archive leaves energy blank while a current poll remains usable.
  mutating func includeHourEnergy() {
    guard power != nil, (1...4_102_444_800).contains(timestamp),
          let db = try? Archive(resolveSessions:false),
          let summary = try? PowerEnergy.read(db,from:max(0,timestamp+1-3600),until:timestamp+1),
          summary.samples > 0 else { return }
    powerEnergy = summary
  }
}
