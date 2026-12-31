import Foundation

enum ArchiveProcessIO {
  // Linux used to read /proc/PID/io, whose totals can include the same
  // child's work after a wait. Host-only samples carry no process evidence.
  static func inclusive(_ load:Load) -> Bool {
    #if os(Linux)
    guard load.storage?.linuxTaskIO != true else { return false }
    return load.written != nil || load.read != nil || load.direct != nil || load.children != nil ||
      load.runtimeRead != nil || load.runtimeWritten != nil || load.monitorWrites != nil
    #else
    return false
    #endif
  }
  static func markInclusive(_ result:inout ObjectMap) {
    result["ioSource"] = "Linux process counters including legacy inclusive I/O"
    result["legacyProcessIO"] = true
  }
}

/// A fixed number of time buckets, accumulated in the same archive pass as
/// the full-period report. Only polls with a measurement for a given field
/// contribute to its duration. Empty buckets and missing fields stay blank.
struct ResourceSeries {
  static let limit = 120
  private let interval:Range<Int>
  let step:Int
  private var buckets = [Int:Bucket]()

  init(_ range:Range<Int>) {
    interval = range
    step = max(1,(range.count + Self.limit-1)/Self.limit)
  }

  private struct Mean {
    var sum = 0.0, duration = 0.0
    mutating func observe(_ amount:Double?,seconds:Double) {
      guard let amount, amount >= 0, amount.isFinite else { return }
      sum += amount
      duration += seconds
    }
    var value:Double? {
      guard duration > 0, sum.isFinite else { return nil }
      return sum/duration
    }
  }

  private struct Bucket {
    var samples = 0, latest = 0
    var memory:Int?
    var cpu = Mean(), system = Mean(), reads = Mean(), writes = Mean(), direct = Mean(), children = Mean()
    var systemPower = Mean(), aiPower = Mean()
    var fullAttribution = true
    mutating func append(_ l:Load) {
      samples += 1
      latest = max(latest,l.t)
      if let n = l.peakMemoryBytes ?? l.memory, n >= 0 { memory = max(memory ?? 0,n) }
      if let dt = l.processCPUDuration { cpu.observe(l.machineShare.map { $0*dt },seconds:dt) }
      if let dt = l.hostCPUDuration { system.observe(l.systemCPU.map { $0*dt },seconds:dt) }
      if let power = l.power, power.valid {
        let dt = l.seconds*power.coverage
        systemPower.observe(power.systemW*dt,seconds:dt)
        // A point compares two averages over the same host seconds. Do not
        // draw the AI line across an attribution gap, even in a minute that
        // has already been averaged. PowerEnergy keeps the observed Wh.
        if power.attributed == 1, let ai = power.aiW { aiPower.observe(ai*dt,seconds:dt) }
        else { fullAttribution = false }
      }
      // Byte deltas and their observed seconds stay together, even when
      // the end timestamp places the whole reading in a shorter bucket.
      if let dt = l.storageSeconds(\.read) { reads.observe(l.read.map(Double.init),seconds:dt) }
      if let dt = l.storageSeconds(\.written) { writes.observe(l.written.map(Double.init),seconds:dt) }
      if let dt = l.storageSeconds(\.direct) { direct.observe(l.direct.map(Double.init),seconds:dt) }
      if let dt = l.storageSeconds(\.children) { children.observe(l.children.map(Double.init),seconds:dt) }
    }
    var json:ObjectMap {
      var point:ObjectMap = ["sampleEnd":latest,"samples":samples]
      point["cpuPercent"] = cpu.value
      point["systemCPUPercent"] = system.value
      point["systemW"] = systemPower.value
      if fullAttribution { point["aiW"] = aiPower.value }
      point["peakMemoryBytes"] = memory
      point["readBps"] = reads.value
      point["writeBps"] = writes.value
      point["directWriteBps"] = direct.value
      point["childWriteBps"] = children.value
      return point
    }
  }

  mutating func append(_ l:Load) {
    guard ResourceHistory.valid(l), interval.contains(l.t) else { return }
    let index = (l.t-interval.lowerBound)/step
    buckets[index,default:Bucket()].append(l)
  }
  var rows:[ObjectMap] { buckets.keys.sorted().compactMap { buckets[$0]?.json } }

  /// A reporter sends no free-form graph labels or process identity. Require
  /// ordered, distinct buckets inside the exact requested window.
  static func checked(_ rows:[ObjectMap],range:Range<Int>,samples:Int) throws -> [ObjectMap] {
    let series = ResourceSeries(range)
    guard rows.count <= limit, samples >= 0 else { throw FleetTools.corrupt }
    let keys:Set<String> = ["cpuPercent","systemCPUPercent","peakMemoryBytes","readBps",
                            "writeBps","directWriteBps","childWriteBps","systemW","aiW"]
    var previous = -1, remaining = samples
    for row in rows {
      guard let t = row["sampleEnd"] as? Int, range.contains(t),
            let count = row["samples"] as? Int, count > 0, count <= remaining,
            let time = row["sampleEnd"] as? NSNumber, !isBoolean(time),
            let n = row["samples"] as? NSNumber, !isBoolean(n) else { throw FleetTools.corrupt }
      let index = (t-range.lowerBound)/series.step
      guard index > previous else { throw FleetTools.corrupt }
      previous = index
      remaining -= count
      for (key,value) in row where key != "samples" && key != "sampleEnd" {
        guard keys.contains(key), let number = value as? NSNumber, !isBoolean(number),
              number.doubleValue.isFinite, number.doubleValue >= 0, number.doubleValue < Double(Int.max),
              key != "systemCPUPercent" || number.doubleValue <= 100,
              key != "peakMemoryBytes" || number as? Int != nil else { throw FleetTools.corrupt }
      }
      if let w = row["systemW"] as? NSNumber {
        guard w.doubleValue > 0, w.doubleValue <= PowerSample.maximum,
              (row["aiW"] as? NSNumber)?.doubleValue ?? 0 <= PowerSample.maximum else { throw FleetTools.corrupt }
      } else if row["aiW"] != nil { throw FleetTools.corrupt }
    }
    guard remaining == 0 else { throw FleetTools.corrupt }
    return rows
  }
}

/// Stream the index, even for --since all. Missing rates never add a zero to
/// an average, and a gap in collection does not become observed wall time.
private struct ResourceHistory {
  let interval: Range<Int>
  var samples = 0, invalid = 0, skewed = 0
  var observed = 0.0, cpuSeconds = 0.0, coreSeconds = 0.0, machineSeconds = 0.0
  var runtimeSeconds = 0.0, runtimeCoreSeconds = 0.0, runtimeUnknown = false
  var peakCPU: Double?, peakAt: Int?, peakMemory: Int?
  var totals = [String: Int](), reported = [String: Int]()
  var first: Int?, last: Int?
  var timeline = StorageSpan.Timeline(), coverage = StorageSpan()
  var legacyProcessIO = false

  static let metrics: [(String, KeyPath<Load, Int?>)] = [
    ("read", \.read), ("written", \.written), ("direct", \.direct), ("children", \.children),
    ("diskRead", \.diskRead), ("diskWrite", \.diskWrite),
    ("runtimeRead", \.runtimeRead), ("runtimeWritten", \.runtimeWritten), ("monitorWrites", \.monitorWrites),
  ]

  static func valid(_ load: Load) -> Bool {
    load.t > 0 && (0.1...160).contains(load.seconds) && load.cores > 0
  }

  mutating func append(_ load: Load) throws -> Bool {
    guard Self.valid(load), interval.contains(load.t),
          timeline.accept(end:load.t,seconds:load.seconds) else { invalid += 1; return false }
    samples += 1
    if ArchiveProcessIO.inclusive(load) { legacyProcessIO = true }
    if load.sampleSkew == true { skewed += 1 }
    observed += load.seconds
    let start = max(interval.lowerBound, load.t + 1 - max(1, Int(load.seconds.rounded())))
    coverage.observe(load.seconds,through:load.t,in:interval)
    first = min(first ?? start, start)
    last = load.t
    if let value = load.machineShare, let cpu = load.cpu, let dt = load.processCPUDuration {
      cpuSeconds += dt
      machineSeconds += value * dt
      coreSeconds += (cpu / 100) * dt
    }
    if let peak = load.peakCPUPercent ?? load.machineShare, peak > (peakCPU ?? -1) {
      peakCPU = peak
      peakAt = load.t
    }
    if let memory = load.peakMemoryBytes ?? load.memory, memory >= 0 {
      peakMemory = max(peakMemory ?? 0, memory)
    }
    if let cpu = load.runtimeCPU, cpu >= 0, let seconds = load.runtimeObservedSeconds,
       seconds > 0, seconds <= load.seconds + 0.001 {
      runtimeSeconds += seconds
      runtimeCoreSeconds += (cpu / 100) * seconds
    } else if load.runtimeCPU != nil || (load.runtimeMemory != nil && load.runtimeObservedSeconds == nil) {
      runtimeUnknown = true
    }
    for (field, key) in Self.metrics {
      guard let bytes = load[keyPath: key], bytes >= 0 else { continue }
      let (sum, overflow) = totals[field, default: 0].addingReportingOverflow(bytes)
      guard !overflow else { throw EngineFailure("Byte total is too large. Narrow the requested range.", 2) }
      totals[field] = sum
      reported[field, default: 0] += 1
    }
    return true
  }

  var json: ObjectMap {
    let start = interval.lowerBound == 0 ? first : interval.lowerBound
    let coveredSeconds = coverage.count
    let gaps = start.map { max(0, interval.upperBound - $0 - coveredSeconds) }
    var result: ObjectMap = [
      "schema": 1, "from": interval.lowerBound, "until": interval.upperBound, "source": "archive",
      "samples": samples, "observedSeconds": observed, "cpuObservedSeconds": cpuSeconds,
      "averageCPUPercent": cpuSeconds > 0 ? machineSeconds / cpuSeconds as Any : NSNull(),
      "averageCPUCores": cpuSeconds > 0 ? coreSeconds / cpuSeconds as Any : NSNull(),
      "peakCPUPercent": peakCPU as Any? ?? NSNull(), "peakCPUSampleEnd": peakAt as Any? ?? NSNull(),
      "peakMemoryBytes": peakMemory as Any? ?? NSNull(), "runtimeCoverageUnknown": runtimeUnknown,
      "runtimeObservedSeconds": runtimeSeconds,
      "runtimeCoreSeconds": runtimeSeconds > 0 ? runtimeCoreSeconds as Any : NSNull(),
      "ioSource": ResourceSource.io, "diskSource": ResourceSource.disk,
      "memoryBasis":ResourceMemoryBasis.current.rawValue,
      "coverage": ["first": first as Any? ?? NSNull(), "last": last as Any? ?? NSNull(),
                   "measuredSeconds": coveredSeconds, "invalidSamples": invalid, "skewedSamples": skewed,
                   "gapSeconds": gaps as Any? ?? NSNull()] as ObjectMap,
    ]
    for (name, _) in Self.metrics {
      result[name] = totals[name] as Any? ?? NSNull()
      result[name + "Samples"] = reported[name] ?? 0
    }
    if legacyProcessIO { ArchiveProcessIO.markInclusive(&result) }
    return result
  }
}

extension ProcessReport {
  static func history(_ options: ResourceOptions, now: Int) throws -> ObjectMap {
    do {
      let db = try Archive(resolveSessions: false)
      return try db.withSnapshot {
        if let at = options.at {
          guard let l = try db.loads(at, min(at + 161, now + 1)).first(where: {
            ResourceHistory.valid($0) && $0.t >= at && $0.t - at < max(1, Int($0.seconds.rounded()))
          }) else { throw EngineFailure("No archived measurement covers that second.", 2) }
          let traffic = try SampleUsage(l, db: db)
          var result: ObjectMap = [
            "schema": 1, "source": "archive", "from": traffic.from, "until": traffic.until,
            "sampleEnd": l.t, "seconds": l.seconds, "cpuPercent": l.machineShare as Any? ?? NSNull(),
            "sampleSkew": l.sampleSkew as Any? ?? NSNull(),
            "cpuCores": l.cpu.map { $0 / 100 } as Any? ?? NSNull(), "memoryBytes": l.memory as Any? ?? NSNull(),
            "read": l.read as Any? ?? NSNull(), "written": l.written as Any? ?? NSNull(),
            "diskRead": l.diskRead as Any? ?? NSNull(), "diskWrite": l.diskWrite as Any? ?? NSNull(),
            "tokens": traffic.tokens, "records": traffic.records, "attribution": "time overlap only",
            "ioSource": ResourceSource.io, "diskSource": ResourceSource.disk,
            "memoryBasis":ResourceMemoryBasis.current.rawValue,
          ]
          if ArchiveProcessIO.inclusive(l) { ArchiveProcessIO.markInclusive(&result) }
          if options.topic != "disk", let power = l.power, power.valid {
            result["power"] = power.json
          }
          if !options.compact { result["tokensByModel"] = traffic.byModel }
          return result
        }
        guard let interval = options.interval else { throw EngineFailure(guide) }
        var summary = ResourceHistory(interval: interval)
        var series = options.details ? ResourceSeries(interval) : nil
        var energy = PowerEnergy(from:interval.lowerBound,until:interval.upperBound)
        let tail = options.topic == "disk" ? 0 : 160
        try db.visitLoads(interval.lowerBound, min(now+1,interval.upperBound+tail), storage:.totals) { load in
          if options.topic != "disk" { energy.add(load) }
          guard load.t < interval.upperBound else { return }
          if try summary.append(load) { series?.append(load) }
        }
        var result = summary.json
        result["series"] = series?.rows
        if energy.samples > 0 {
          result["powerEnergy"] = energy.json
          if let series { result["powerPanel"] = PowerPresentation.history(energy,series:series.rows) }
        }
        return result
      }
    } catch let error as EngineFailure { throw error }
    catch { throw EngineFailure("Resource history unavailable. Check the selected archive.", 2) }
  }
}
