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

/// Stream the index, even for --since all. Missing rates never add a zero to
/// an average, and a gap in collection does not become observed wall time.
private struct ResourceHistory {
  let interval: Range<Int>
  var samples = 0, invalid = 0, skewed = 0
  var observed = 0.0, cpuSeconds = 0.0, coreSeconds = 0.0, machineSeconds = 0.0
  var runtimeSeconds = 0.0, runtimeCoreSeconds = 0.0, runtimeUnknown = false
  var peakCPU: Double?, peakAt: Int?, peakMemory: Int?
  var totals = [String: Int](), reported = [String: Int]()
  var first: Int?, last: Int?, coveredSeconds = 0
  var legacyProcessIO = false

  static let metrics: [(String, KeyPath<Load, Int?>)] = [
    ("read", \.read), ("written", \.written), ("direct", \.direct), ("children", \.children),
    ("diskRead", \.diskRead), ("diskWrite", \.diskWrite),
    ("runtimeRead", \.runtimeRead), ("runtimeWritten", \.runtimeWritten), ("monitorWrites", \.monitorWrites),
  ]

  static func valid(_ load: Load) -> Bool {
    load.t > 0 && (0.1...160).contains(load.seconds) && load.cores > 0
  }

  mutating func append(_ load: Load) throws {
    guard Self.valid(load), interval.contains(load.t) else { invalid += 1; return }
    samples += 1
    if ArchiveProcessIO.inclusive(load) { legacyProcessIO = true }
    if load.sampleSkew == true { skewed += 1 }
    observed += load.seconds
    let start = max(interval.lowerBound, load.t + 1 - max(1, Int(load.seconds.rounded())))
    coveredSeconds += max(0, load.t + 1 - max(start, (last ?? -1) + 1))
    first = min(first ?? start, start)
    last = load.t
    if let value = load.machineShare, value >= 0, let cpu = load.cpu {
      cpuSeconds += load.seconds
      machineSeconds += value * load.seconds
      coreSeconds += (cpu / 100) * load.seconds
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
  }

  var json: ObjectMap {
    let start = interval.lowerBound == 0 ? first : interval.lowerBound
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
          ]
          if ArchiveProcessIO.inclusive(l) { ArchiveProcessIO.markInclusive(&result) }
          if !options.compact { result["tokensByModel"] = traffic.byModel }
          return result
        }
        guard let interval = options.interval else { throw EngineFailure(guide) }
        var summary = ResourceHistory(interval: interval)
        try db.visitLoads(interval.lowerBound, interval.upperBound, storage:.totals) { try summary.append($0) }
        return summary.json
      }
    } catch let error as EngineFailure { throw error }
    catch { throw EngineFailure("Resource history unavailable. Check the selected archive.", 2) }
  }
}
