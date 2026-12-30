import Foundation

/// Normalize a single observation from the selected machine. The process
/// count is always the full sample, even when its detail table is filtered.
struct FleetResourceSample {
  typealias Row = ObjectMap
  let shared:Bool
  let values:Row
  let timestamp:Int?
  let seconds:Double?
  let linked:Int?
  let measured:Int?
  let source:String

  init(_ report:Row,shared:Bool) {
    self.shared = shared
    let counters = shared ? report : report["impact"] as? Row ?? [:]
    values = counters
    timestamp = Self.integer(report[shared ? "timestamp":"asOf"],range:1...4_102_444_800)
    seconds = Self.value(report["sampleSeconds"]).flatMap { (0.1...95).contains($0) ? $0 : nil }
    linked = Self.integer(counters[shared ? "linked":"linkedProcesses"])
    measured = Self.integer(counters[shared ? "measured":"cpuSamples"])
    switch report[shared ? "collectorState":"sampleSource"] as? String {
    case "desktop": source = "Desktop collector"
    case "history": source = "Recorded history"
    case "sample","on-demand": source = "On-demand sample"
    case "dashboard": source = "Dashboard collector"
    case "cache": source = "Collector snapshot"
    default: source = shared ? "Machine report" : "Reporter"
    }
  }

  static func value(_ item:Any?) -> Double? {
    guard let n = item as? NSNumber, !isBoolean(n), n.doubleValue.isFinite,
          (0...1_000_000_000_000_000).contains(n.doubleValue) else { return nil }
    return n.doubleValue
  }
  private static func integer(_ item:Any?,range:ClosedRange<Int> = 0...10_000_000) -> Int? {
    guard let n = value(item), let i = Int(exactly:n), range.contains(i) else { return nil }
    return i
  }
  var cpu:Double? { MachineReport.cpu(Self.value(values["systemCPUPercent"])) }
  var physical:Double? { Self.value(values["physicalBytes"]).flatMap { $0 > 0 ? $0 : nil } }
  var available:Double? {
    guard let n = Self.value(values["availableBytes"]), physical.map({ n <= $0 }) ?? true else { return nil }
    return n
  }
  var reads:Double? { Self.value(values[shared ? "diskReadBytesPerSecond":"diskReadBps"]) }
  var writes:Double? { Self.value(values[shared ? "diskWriteBytesPerSecond":"diskWriteBps"]) }
  var hasHostMetrics:Bool { cpu != nil || physical != nil || available != nil || reads != nil || writes != nil }

  static func services(_ load:Load) -> [Row]? {
    services(load.serviceMetrics,cores:load.cores,seconds:load.seconds)
  }

  /// A service may contain processes outside the current login, or overlap
  /// a process already measured. Keep it independent of all totals.
  static func services(_ metrics:[RuntimeServiceReading]?,cores:Int,seconds:Double) -> [Row]? {
    guard let metrics, !metrics.isEmpty, metrics.count <= RuntimeServiceReading.ids.count,
          (1...65_536).contains(cores) else { return nil }
    var rows = [Row](), ids = Set<String>()
    for service in metrics {
      guard service.valid, ids.insert(service.id).inserted else { return nil }
      var row:Row = ["id":service.id]
      row["memoryBytes"] = service.memory
      if (0.1...95).contains(seconds) {
        row["cpuPercent"] = service.cpu.map { $0 / Double(cores) }
        if let read = perSecond(service.read,seconds), let write = perSecond(service.written,seconds) {
          row["readBps"] = read
          row["writeBps"] = write
        }
      }
      if row.count > 1 { rows.append(row) }
    }
    return rows.isEmpty ? nil : rows
  }

  static func checkedServices(_ raw:Any?) throws -> [Row]? {
    guard let raw, !(raw is NSNull) else { return nil }
    guard let rows = raw as? [Row], !rows.isEmpty, rows.count <= RuntimeServiceReading.ids.count else {
      throw FleetTools.corrupt
    }
    var seen = Set<String>()
    return try rows.map { row in
      guard let id = row["id"] as? String, RuntimeServiceReading.ids.contains(id),
            seen.insert(id).inserted, (row["readBps"] == nil) == (row["writeBps"] == nil)
      else { throw FleetTools.corrupt }
      var clean:Row = ["id":id]
      if let cpu = row["cpuPercent"] {
        guard let n = value(cpu), n <= 10_000_000 else { throw FleetTools.corrupt }
        clean["cpuPercent"] = n
      }
      for key in ["memoryBytes","readBps","writeBps"] where row[key] != nil {
        guard let n = integer(row[key],range:0...1_000_000_000_000_000) else { throw FleetTools.corrupt }
        clean[key] = n
      }
      guard clean.count > 1 else { throw FleetTools.corrupt }
      return clean
    }
  }

  // Empty tables can result from filters, missing permission, a failed
  // process scan or an old reporter. None of those proves zero usage.
  var noAIDetected:Bool {
    guard let flag = values["noAIDetected"] as? NSNumber, isBoolean(flag), flag.boolValue,
          timestamp != nil, seconds != nil, linked == 0, measured == 0,
          values["services"] == nil else { return false }
    let keys = shared
      ? ["aiCPUPercent","aiMemoryBytes","readBytesPerSecond","writeBytesPerSecond",
         "directWriteBytesPerSecond","childWriteBytesPerSecond"]
      : ["cpuPct","cpuPctRaw","memoryBytes","readBps","writeBps","directWriteBps","childWriteBps",
         "directProcesses","childProcesses","memorySamples","readSamples","writeSamples"]
    return keys.allSatisfy { key in
      guard let item = values[key], !(item is NSNull) else { return true }
      return Self.value(item) == 0
    }
  }

  /// Keep one actual capture per minute. Missing counters in the most
  /// recent capture stay missing, even if an earlier reading was available.
  static func recent(_ candidates:[[Int]],through at:Int) -> [[Int]] {
    var minutes = [Int:[Int]]()
    for point in candidates where point.count == 5 {
      let t = point[0]
      guard t > 0, t > at-3600, t <= at, minutes[t/60]?[0] ?? 0 <= t else { continue }
      minutes[t/60] = point
    }
    return minutes.keys.sorted().suffix(60).compactMap { minutes[$0] }
  }
}

extension FleetActivityPresentation {
  static func local(_ sample:Impact,platform:String,disk:Bool,at now:Int,history:[Load] = []) -> Row? {
    var load = sample.load
    // Compact desktop snapshots can include full aggregate coverage while
    // withholding most or all process detail rows.
    load.linked = max(load.linked ?? 0,sample.rows.count)
    if load.measuredCPU == nil, load.linked == sample.rows.count {
      load.measuredCPU = sample.rows.filter { $0.cpu != nil }.count
    }
    return local(load,platform:platform,disk:disk,at:now,history:history,noAIDetected:sample.noAIDetected)
  }

  /// The native process list stays in its normal view. Only the aggregate
  /// values and the last hour of supplied local history enter this panel.
  static func local(_ load:Load,platform:String,disk:Bool,at now:Int,history:[Load] = [],
                    noAIDetected:Bool? = nil) -> Row? {
    guard (1...4_102_444_800).contains(load.t), load.t <= now+10, load.cores > 0 else { return nil }
    let t = load.t
    var data:Row = ["timestamp":t,"fresh":(now-t < 91),"ageSeconds":max(0,now-t),"platform":platform,
                    "freshUntil":t+91,"sampleSeconds":load.seconds,"collectorState":now-t < 91 ? "desktop" : "history"]
    data["noAIDetected"] = noAIDetected
    data["services"] = FleetResourceSample.services(load)
    data["linked"] = load.linked
    data["measured"] = load.measuredCPU
    data["physicalBytes"] = load.physical
    data["availableBytes"] = load.availableMemory
    data["systemCPUPercent"] = load.systemCPU
    data["aiMemoryBytes"] = load.memory
    data["runtimeMemoryBytes"] = load.runtimeMemory
    data["systemGPUPercent"] = load.systemGPUPercent
    data["aiGPUMsPerSecond"] = load.aiGPUMsPerSecond
    data["runtimeGPUMsPerSecond"] = load.runtimeGPUMsPerSecond
    data["sampleSkew"] = load.sampleSkew
    if !disk, let power = load.power, power.valid {
      data["power"] = power.json
      var timeline = [Int:[Int]]()
      var energy = PowerEnergy(from:max(0,t+1-3600),until:t+1)
      for reading in Array(history.suffix(3600)) + [load] where reading.t > t-3600 && reading.t <= t {
        if let point = MachineReport.powerPoint(reading.power,at:reading.t) {
          timeline[reading.t/60] = point
          energy.add(reading)
        }
      }
      data["powerHistory"] = timeline.keys.sorted().suffix(60).compactMap { timeline[$0] }
      if energy.samples > 1 { data["powerEnergy"] = energy.json }
    }
    if (0.1...95).contains(load.seconds) {
      data["aiCPUPercent"] = load.machineShare
      data["diskReadBytesPerSecond"] = perSecond(load.diskRead,load.seconds)
      data["diskWriteBytesPerSecond"] = perSecond(load.diskWrite,load.seconds)
      data["readBytesPerSecond"] = perSecond(load.read,load.seconds)
      data["writeBytesPerSecond"] = perSecond(load.written,load.seconds)
      data["directWriteBytesPerSecond"] = perSecond(load.direct,load.seconds)
      data["childWriteBytesPerSecond"] = perSecond(load.children,load.seconds)
    }
    func tenths(_ value:Double?) -> Int {
      MachineReport.cpu(value).map { Int(($0 * 10).rounded()) } ?? -1
    }
    var host = [[Int]](), ai = [[Int]]()
    for sample in Array(history.suffix(3600)) + [load]
      where sample.t > t-3600 && sample.t <= t && (0.1...95).contains(sample.seconds) {
      host.append([sample.t,tenths(sample.systemCPU),sample.availableMemory ?? -1,
                   perSecond(sample.diskRead,sample.seconds) ?? -1,perSecond(sample.diskWrite,sample.seconds) ?? -1])
      ai.append([sample.t,tenths(sample.machineShare),sample.memory ?? -1,
                 perSecond(sample.written,sample.seconds) ?? -1,tenths(sample.share(sample.runtimeCPU))])
    }
    data["systemHistory"] = FleetResourceSample.recent(host,through:t)
    data["history"] = FleetResourceSample.recent(ai,through:t)
    var panel = shared(disk ? .diskLive : .impactLive,report:data)
    panel?["chartSource"] = "Local observations · Latest sample per minute"
    return panel
  }
}
