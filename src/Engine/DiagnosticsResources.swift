import Foundation

/// Keep one sample per distinct minute per host. A parallel route or a faster
/// polling interval must not turn one reading into a sustained incident.
struct IncidentResources {
  enum Signal {
    case cpu, cpuCores, runtimeCPU, runtimeCores, memory, available, swap, writes, children
    case monitorCPU, monitorCores, monitorMemory, monitorWrites
  }

  let period: IncidentPeriod, host: String, identity: String, windows: Bool
  private var minutes = [Int: (time: Int, values: [Signal: Double])]()
  private var writeScope: String {
    windows ? "Process I/O includes network and device transfers on Windows."
      : "Process writes and physical disk writes can differ."
  }

  init(_ period: IncidentPeriod, host: String = "local", identity: String = "local",
       windows: Bool = {
         #if os(Windows)
         return true
         #else
         return false
         #endif
       }()) {
    self.period = period
    self.host = host
    self.identity = identity
    self.windows = windows
  }

  mutating func local(_ load: Load) {
    guard (0.1...160).contains(load.seconds) else { return }
    var values: [Signal: Double] = [:]
    func cpu(_ raw: Double?) -> Double? {
      guard let n = load.share(raw), (0...101).contains(n) else { return nil }
      return n
    }
    func bytes(_ raw: Int?) -> Double? {
      guard let raw, raw >= 0 else { return nil }
      return Double(raw)
    }
    // Keep skewed counters in the raw archive. A disagreement with system
    // capacity cannot establish sustained load or its recovery.
    if load.sampleSkew != true {
      values[.cpu] = cpu(load.cpu)
      values[.runtimeCPU] = cpu(load.runtimeCPU)
    }
    values[.memory] = bytes(load.memory)
    if values[.cpu] != nil { values[.cpuCores] = load.cpu.map { $0 / 100 } }
    if values[.runtimeCPU] != nil { values[.runtimeCores] = load.runtimeCPU.map { $0 / 100 } }
    values[.swap] = bytes(load.swap)
    if let available = bytes(load.availableMemory), load.physical > 0, available <= Double(load.physical) {
      values[.available] = available * 100 / Double(load.physical)
    }
    values[.writes] = bytes(load.written).map { $0 / load.seconds }
    values[.children] = bytes(load.children).map { $0 / load.seconds }
    values[.monitorCPU] = cpu(load.monitorCPU)
    if values[.monitorCPU] != nil { values[.monitorCores] = load.monitorCPU.map { $0 / 100 } }
    values[.monitorMemory] = bytes(load.monitorMemory)
    values[.monitorWrites] = bytes(load.monitorWrites).map { $0 / load.seconds }
    insert(load.t, values)
  }

  /// Fleet v1 = [time, tenths of AI CPU %, memory bytes, write B/s, tenths of runtime CPU %].
  mutating func remote(_ point: [Int]) {
    guard point.count == 5 else { return }
    var values: [Signal: Double] = [:]
    for (index, signal) in [(1, Signal.cpu), (4, Signal.runtimeCPU)] where (0...1010).contains(point[index]) {
      values[signal] = Double(point[index]) / 10
    }
    for (index, signal) in [(2, Signal.memory), (3, Signal.writes)] where (0...1_000_000_000_000_000).contains(point[index]) {
      values[signal] = Double(point[index])
    }
    insert(point[0], values)
  }

  private mutating func insert(_ t: Int, _ values: [Signal: Double]) {
    guard t > 0, period.index(t) != nil, (minutes[t / 60]?.time ?? -1) < t else { return }
    minutes[t / 60] = (t, values.filter { $0.value.isFinite && $0.value >= 0 })
  }

  /// The recent window needs 10 independent minutes and a fresh final sample.
  /// Compare with the median of earlier 15-minute medians, never fill gaps with zeros.
  private func series(_ signal: Signal) -> (values: [Double], latest: Int?, baseline: IncidentBaseline?, windows: Int) {
    var windows = [Int: [Double]]()
    var latest: Int?
    for row in minutes.values {
      guard let index = period.index(row.time), let value = row.values[signal] else { continue }
      windows[index, default: []].append(value)
      latest = max(latest ?? 0, row.time)
    }
    let recent = windows.removeValue(forKey: 0) ?? []
    let medians: [Double] = windows.values.compactMap {
      $0.count >= 10 ? IncidentBaseline.median($0) : nil
    }
    return (recent, latest, IncidentBaseline(medians, minimum: 2), medians.count)
  }

  func overhead() -> [String: Any] {
    var result: [String: Any] = ["from": period.from, "until": period.until,
                                 "statistic": "median of sampled minutes", "writeScope": writeScope]
    for (signal, key) in [(Signal.monitorCPU, "cpuPercent"), (.monitorCores, "cpuCores"),
                          (.monitorMemory, "memoryBytes"), (.monitorWrites, "writeBytesPerSecond")] {
      let samples = series(signal)
      let fresh = samples.latest.map { $0 >= period.at - 150 } == true
      let value = fresh ? IncidentBaseline.median(samples.values) : nil
      result[key] = value as Any? ?? NSNull()
      result[key + "Samples"] = samples.values.count
      result[key + "LastAt"] = samples.latest as Any? ?? NSNull()
    }
    return result
  }

  @discardableResult
  func evaluate(_ scan: inout IncidentScan) -> [String: Any] {
    var coverage = [String: Any]()
    func measure(_ signal: Signal, _ rule: IncidentObservation.Rule, _ title: String, _ unit: String,
                 delta: Double? = nil, factor: Double = 1, threshold: Double? = nil, lower: Bool = false,
                 warning: Bool = false, cause: String, action: String) {
      let (recent, latest, baseline, windows) = series(signal)
      let fresh = latest.map { $0 >= period.at - 150 } == true
      let eligible = fresh && recent.count >= 10 && (threshold != nil || baseline != nil)
      coverage[rule.rawValue] = [
        "samples": recent.count, "lastAt": latest as Any? ?? NSNull(),
        "baselineWindows": windows, "eligible": eligible,
      ] as [String: Any]
      guard eligible, let value = IncidentBaseline.median(recent) else { return }
      let triggered: Bool
      var evidence: [String: Any] = ["basis": "median per 15 min", "baselineBasis": "earlier window medians",
                                     "lastAt": latest as Any? ?? NSNull()]
      if identity == "local" && (signal == .cpu || signal == .runtimeCPU) {
        let cores = series(signal == .cpu ? .cpuCores : .runtimeCores)
        evidence["cpuCores"] = IncidentBaseline.median(cores.values)
        evidence["baselineCores"] = cores.baseline?.median
      }
      if let threshold {
        triggered = lower ? value <= threshold : value >= threshold
        evidence[lower ? "atMost" : "atLeast"] = threshold
      } else if let baseline, let delta {
        triggered = baseline.rose(value, by: delta, factor: factor)
        evidence["minimumIncrease"] = max(delta, 4 * baseline.deviation)
        evidence["minimumFactor"] = factor
        evidence["medianAbsoluteDeviation"] = baseline.deviation
      } else { return }
      if rule == .cpuIncrease && value >= 80 {
        // Keep sustained saturation as the primary alert without claiming recovery
        // from a previously reported rise.
        return
      }
      scan.add(IncidentObservation(rule, host: host, identity: identity, scope: "machine",
        title: title, triggered: triggered, severity: warning ? "warning" : "review",
        confidence: recent.count >= 13 && (threshold != nil || (baseline?.count ?? 0) >= 6) ? "high" : "medium",
        observed: value, baseline: baseline?.median, unit: unit, samples: recent.count,
        baselineSamples: baseline?.count ?? 0, cause: cause, action: action, evidence: evidence))
    }

    measure(.cpu, .cpu, "Sustained AI CPU load", "% of machine", threshold: 80, warning: true,
      cause: "Several concurrent jobs or a CPU-bound workload may be intentional.",
      action: "Sort AI processes by CPU and compare direct and child usage.")
    measure(.cpu, .cpuIncrease, "AI CPU increased", "% of machine", delta: 20,
      cause: "More agents or a different mix of tools can change CPU use.",
      action: "Compare provider and child-process CPU across these intervals.")
    measure(.runtimeCPU, .runtimeCPU, "Local runtime CPU increased", "% of machine", delta: 20,
      cause: "A model may be loading or serving requests. CPU alone cannot establish inference.",
      action: "Check model residency and measured requests in Local AI.")
    measure(.memory, .memory, "AI process memory increased", "bytes", delta: 536_870_912, factor: 1.5,
      cause: "Model residency, more workers or shared pages can raise process totals.",
      action: "Compare worker counts and available host memory before attributing pressure.")
    measure(.writes, .writes, "AI process writes increased", "bytes/s", delta: 1_048_576, factor: 3,
      cause: "Builds and caches can cause bursts. " + writeScope,
      action: "Compare direct and child rates alongside independent device counters.")
    if identity == "local" {
      measure(.children, .children, "Child-process writes increased", "bytes/s", delta: 1_048_576, factor: 3,
        cause: "Compilers or tests launched by an agent may be writing. " + writeScope,
        action: "Expand process ancestry and check the busiest child. Child writes already count in AI writes.")
      measure(.available, .pressure, "Little host memory available", "% of installed memory", threshold: 10,
        lower: true, warning: true, cause: "All applications draw on available physical memory.",
        action: "Review system memory pressure and swap alongside the largest resident applications.")
      measure(.swap, .swap, "Host swap use increased", "bytes", delta: 536_870_912,
        cause: "Swap can remain allocated after earlier memory pressure. This is a system-wide reading.",
        action: "Check current memory pressure and available RAM before changing any workloads.")
    }
    return coverage
  }
}
