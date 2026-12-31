import Foundation
import AgentMeterCore

/// Estimate power only at the counter boundary. The controller never adds
/// a sensor reading or its own idle/load calibration to someone else's data.
enum PowerEstimator {
  typealias Calibration = (idle:Double,load:Double)

  static func capture(_ impact: inout Impact, observed:PowerSensor.Reading? = nil) {
    let t = impact.load.t
    guard impact.load.power == nil, am_process_seconds(impact.load.seconds) else { return }
    let offline = StorageDevices.isolated
    let hardware = offline ? PowerHardware() : PowerHardware.sample(now:t,expectedSeconds:impact.load.seconds)
    let reading = offline ? PowerSensor.Reading() : (observed ?? PowerSensor.capture(at:t))
    impact.load.power = estimate(impact,discharge:reading.sensor == nil ? reading.watts : nil,
                                 hardware:hardware,calibration:FinanceStore().powerCalibration(),
                                 measured:reading)
  }

  /// System energy and attributed energy have different evidence. The
  /// reporter can read a system sensor or battery discharge. Process
  /// attribution remains an estimate even with a measured host total.
  static func estimate(_ impact: Impact, discharge:Double? = nil,
                       hardware:PowerHardware = .init(), calibration:Calibration? = nil,
                       measured:PowerSensor.Reading = .init()) -> PowerSample? {
    let l = impact.load
    guard (1...65_536).contains(l.cores), l.physical >= 0, (0.1...95).contains(l.seconds) else { return nil }
    func watts(_ n:Double?) -> Double? { n.flatMap { (0...PowerSample.maximum).contains($0) ? $0 : nil } }
    func fraction(_ percent:Double?) -> Double? {
      percent.flatMap { (0...100).contains($0) ? $0/100 : nil }
    }
    let calibrated = calibration.flatMap {
      (0.1...100_000).contains($0.idle) && $0.load > $0.idle && $0.load <= 100_000 ? $0 : nil
    }
    let cpu = fraction(l.systemCPU)
    let battery = watts(discharge).flatMap { $0 > 0 ? $0 : nil }
    let meter = measured.sensor == nil ? nil : watts(measured.watts).flatMap { $0 > 0 ? $0 : nil }
    guard cpu != nil || battery != nil || meter != nil else { return nil }
    let pkg = watts(hardware.packageW)
    let type = hardware.deviceType.flatMap { ["AMD","NVIDIA"].contains($0) ? $0 : nil }
    let board = type == nil ? nil : watts(hardware.deviceW)
    let gpu = board == nil ? fraction(l.systemGPUPercent) : fraction(hardware.deviceBusy)
    // Generic fallback is deliberately low-confidence. The anchors, assumptions
    // and excluded domains are documented in METRICS.md. No model curve can
    // recover display brightness, fan draw or an unobserved accelerator.
    let idle = calibrated?.idle ?? (5 + min(128,Double(l.physical)/1_073_741_824*0.25))
    let span = calibrated.map { $0.load - $0.idle } ?? (4 * Double(min(1024,l.cores)))
    let cpuEstimate = span * (cpu ?? 0)
    // RAPL package watts can include uncore and integrated GPU activity.
    // Keep that reading intact, assigning at most the modeled active share.
    let cpuActive = calibrated != nil ? cpuEstimate : min(pkg ?? cpuEstimate,cpuEstimate)
    let machine = idle + (calibrated == nil ? (pkg ?? cpuEstimate) : cpuEstimate)
    let gpuActive = (board ?? min(120,span*0.5)) * (gpu ?? 0)
    let modeled:Double
    if let board, type == "AMD" {
      // A single APU sensor can cover BOTH the CPU and GPU. Use an envelope.
      modeled = max(machine,board)
    } else if let board, calibrated == nil {
      modeled = machine + board
    } else if pkg != nil && calibrated == nil {
      modeled = machine
    } else {
      modeled = machine + gpuActive
    }
    let system = meter ?? battery ?? modeled
    guard system.isFinite, system > 0, system <= PowerSample.maximum else { return nil }
    let source:PowerSample.Source = meter != nil ? .device : battery != nil ? .battery :
      (calibrated != nil ? .calibrated : (board != nil || pkg != nil ? .device : .modeled))
    var sample = PowerSample(systemW:system,source:source,packageW:pkg,deviceW:board,
                             deviceType:board == nil ? nil : type,gpuActive:gpuActive > 0,partial:true)
    if meter != nil {
      sample.systemSensor = measured.sensor
      sample.averagingMilliseconds = measured.averagingMilliseconds
    }
    // Reserve a baseline for the system. Do not apportion the battery's full
    // discharge, every watt on a GPU board, or any cloud server consumption.
    let dynamic = cpuActive + gpuActive
    // A hardware reading fixes the host total. The model provides only
    // allocation weights. Never inflate them to consume unexplained power.
    let anchored = (meter != nil || battery != nil) && calibrated != nil
    let allowed = anchored ? min(modeled,system) : modeled
    let shrink = anchored ? 1 : min(1,system/modeled)
    let scale = min(1, max(0,allowed-idle)/max(0.000001,dynamic)) * shrink
    if anchored && system <= idle && dynamic > 0 &&
       impact.noAIDetected != true { return sample }
    let cpuBudget = cpuActive * scale
    let gpuBudget = gpuActive * scale
    let serviceRows = l.serviceMetrics ?? []
    let serviceCPU = serviceRows.filter(\.valid).compactMap(\.cpu)
    let hostCPU = (cpu ?? 0) * Double(l.cores)*100
    // The service scope may include descendant groups. Use the largest single
    // group, never the sum of overlapping services and linked processes.
    if let busiest = serviceCPU.max(), cpu != nil, hostCPU > 0 || busiest == 0 {
      sample.serviceW = cpuBudget * min(1,busiest/max(0.000001,hostCPU))
    }
    if impact.rows.isEmpty {
      guard (l.linked ?? 0) == 0 else { return sample }
      if let service = sample.serviceW {
        sample.serviceOnly = true
        sample.localW = service
        sample.clientW = 0
        // Cgroup CPU already includes service children. No separate split.
      } else if impact.noAIDetected == true {
        sample.localW = 0
        sample.clientW = 0
        if impact.includeChildren != false { sample.localChildW = 0; sample.clientChildW = 0 }
        sample.partial = impact.includeChildren == false
      }
      return sample.valid ? sample : nil
    }
    guard cpu != nil, l.sampleSkew != true else { return sample }
    var byCPU = [Double](repeating:0,count:4), byGPU = byCPU
    var measured = 0, unknown = [Bool](repeating:false,count:4)
    // Disjoint task CPU energy is a different source than process time.
    // A positive per-task ledger delta replaces (never supplements) the
    // matching row's CPU estimate. Graphics time is independent.
    let useTaskLedger = sample.systemSensor == .appleSMC || source == .battery
    var task = byCPU, fallback = byCPU
    var gpuRows = 0
    for row in impact.rows {
      let bucket = (row.isLocal ? 0 : 1) + (row.child ? 2 : 0)
      if let used = row.cpu, (0...Double(l.cores)*110).contains(used) {
        byCPU[bucket] += used
        if useTaskLedger,let nj = row.taskEnergyNJ,nj > 0,Double(nj) <= 1e12*l.seconds {
          task[bucket] += Double(nj) / 1_000_000_000 / l.seconds
        } else { fallback[bucket] += used }
        measured += 1
      } else { unknown[bucket] = true }
      if let ms = row.gpuMsPerSecond, (0...1_000_000).contains(ms) { byGPU[bucket] += ms; gpuRows += 1 }
    }
    let rawCPU = byCPU.reduce(0,+), rawGPU = byGPU.reduce(0,+)
    let linkedGPU = rawGPU > 0 && gpuBudget > 0
    guard measured > 0 || linkedGPU, hostCPU > 0 || rawCPU == 0 else { return sample }
    // Withhold the coupled allocation if we cannot distinguish a missing
    // category from a measured zero. Keep the independent host reading.
    guard (l.linked ?? impact.rows.count) <= impact.rows.count,
          !byCPU.indices.contains(where:{ unknown[$0] && byCPU[$0] == 0 &&
            (byGPU[$0] == 0 || gpuBudget == 0) }) else { return sample }
    // Driver time can overlap across engines. Normalize to the larger of
    // observed busy time and all linked time to enforce conservation.
    let cpuBase = max(0.000001,hostCPU,rawCPU)
    let gpuBase = max(0.000001,(gpu ?? 0)*1000,rawGPU)
    let accounted = task.reduce(0,+)
    // Avoid mixing a physically incompatible interval with a spot reading.
    // Retain the host and abstain from AI attribution in that case.
    guard accounted <= (anchored ? max(0,system-idle) : system) else { return sample }
    let remaining = cpuBudget * (fallback.reduce(0,+)/cpuBase) + gpuBudget * (rawGPU/gpuBase)
    let factor = accounted > 0 && remaining > 0
      ? min(1,max(0,cpuBudget + gpuBudget - accounted)/remaining) : 1
    func cost(_ i:Int) -> Double {
      task[i] + factor*(cpuBudget * (fallback[i]/cpuBase) + gpuBudget * (byGPU[i]/gpuBase))
    }
    if accounted > 0 { sample.taskCPUW = accounted }
    sample.localW = cost(0)
    sample.clientW = cost(1)
    if impact.includeChildren != false { sample.localChildW = cost(2); sample.clientChildW = cost(3) }
    sample.gpuLinked = linkedGPU
    sample.partial = measured != max(l.linked ?? 0,impact.rows.count) || l.processScopeComplete != true ||
      impact.includeChildren == false || !serviceRows.isEmpty || (sample.gpuActive && !linkedGPU) ||
      (rawGPU > 0 && !linkedGPU) || ((board ?? 0) > 0 && gpu == nil) ||
      (linkedGPU && gpuRows < impact.rows.count) || factor < 1 ||
      (accounted > 0 && fallback.contains(where:{ $0 > 0 }))
    return sample.valid ? sample : nil
  }
}
