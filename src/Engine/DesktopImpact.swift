import Foundation
import AgentMeterCore

/// Convert Qt's OS-specific sampler output to the same interval quantities
/// archived by the native collector. Process transfers and device counters
/// have independent fields. A missing pair never becomes a zero delta.
extension Impact {
  static func desktop(_ snapshot:ObjectMap, at now:Int, cores:Int) -> Impact {
    let coreCount = max(1,cores)
    func number(_ value: Any?) -> Double? {
      guard let n = value as? NSNumber, !isBoolean(n),
            n.doubleValue.isFinite, n.doubleValue >= 0 else { return nil }
      return n.doubleValue
    }
    func count(_ value: Any?) -> Int? {
      guard let n = QuotaPolicy.number(value) as? Int, n >= 0 else { return nil }
      return n
    }
    let duration = number(snapshot["sampleSeconds"]) ?? 0
    let seconds = am_process_seconds(duration) ? duration : 0
    func paired(_ value:Any?) -> Double? { seconds > 0 ? number(value) : nil }
    func bytes(_ rate:Any?) -> Int? {
      guard seconds > 0, let value = number(rate) else { return nil }
      return Int(exactly:(value * seconds).rounded())
    }
    func cpu(_ row:ObjectMap?) -> Double? {
      guard seconds > 0, let row, let shown = number(row["cpuPct"]), shown <= 100 else { return nil }
      // New adapters also supply the sum before the 100% display cap.
      // Older adapters provide only the displayed reading.
      let percent: Double
      if let measured = row["cpuPctRaw"] {
        guard let raw = number(measured), min(100,raw) == shown else { return nil }
        percent = raw
      } else { percent = shown }
      let value = percent * Double(coreCount)
      return value.isFinite ? value : nil
    }
    let monitor = snapshot["monitor"] as? ObjectMap
    var load = Load(t:now, seconds:seconds, cores:coreCount, physical:count(snapshot["physicalBytes"]) ?? 0,
                    systemCPU:paired(snapshot["systemCPUPercent"]).flatMap { $0 <= 100 ? $0 : nil },
                    swap:nil, thermal:"Unknown",
                    diskRead:bytes(snapshot["diskReadBps"]), diskWrite:bytes(snapshot["diskWriteBps"]),
                    direct:bytes(snapshot["directWriteBps"]), children:bytes(snapshot["childWriteBps"]),
                    other:nil, visible:count(snapshot["linkedProcesses"]) ?? 0,
                    sampled:count(snapshot["writeSamples"]) ?? 0)
    load.cpu = cpu(snapshot)
    load.measuredCPU = count(snapshot["cpuSamples"])
    load.memory = count(snapshot["memoryBytes"])
    if let available = count(snapshot["availableBytes"]), load.physical == 0 || available <= load.physical {
      load.availableMemory = available
    }
    load.written = bytes(snapshot["writeBps"])
    load.read = bytes(snapshot["readBps"])
    load.monitorCPU = cpu(monitor)
    load.monitorMemory = count(monitor?["memoryBytes"])
    load.monitorWrites = bytes(monitor?["writeBps"])
    load.systemGPUPercent = number(snapshot["systemGPUPercent"]).flatMap { $0 <= 100 ? $0 : nil }
    load.aiGPUMsPerSecond = paired(snapshot["aiGPUMsPerSecond"])
    load.runtimeGPUMsPerSecond = paired(snapshot["runtimeGPUMsPerSecond"])
    load.runtimeGPUProcesses = seconds > 0 ? count(snapshot["runtimeGPUProcesses"]) : nil
    load.workerProcesses = count(snapshot["workerProcesses"])
    let inventory = snapshot["processes"] as? [ObjectMap] ?? []
    let rows = inventory.compactMap { m -> ImpactRow? in
      guard let pid = count(m["pid"]), pid > 0, let name = m["name"] as? String,
            let provider = m["provider"] as? String, !provider.isEmpty else { return nil }
      let child = m["child"] as? Bool == true
      var energy:Int?
      #if os(macOS)
      if seconds > 0, let value = count(m["taskEnergyNJ"]), Double(value) <= 1e12*seconds { energy = value }
      #endif
      let ancestor = count(m["parentAI"]) ?? 0
      return ImpactRow(born:(m["born"] as? String).flatMap(UInt64.init), launchedBy:m["launchedBy"] as? String,
        parentAI:ancestor > 0 ? ancestor : nil, gpuMsPerSecond:paired(m["gpuMsPerSecond"]), id:pid, parent:count(m["parent"]) ?? ancestor,
        root:child ? ancestor : pid, name:name, provider:provider, child:child, cpu:cpu(m),
        memory:count(m["memoryBytes"]), read:bytes(m["readBps"]), written:bytes(m["writeBps"]),
        taskIOPartial:m["taskIOPartial"] as? Bool, taskEnergyNJ:energy)
    }
    // An unreadable detail row still counts toward the adapter's inventory.
    // Otherwise its absence could be mistaken for a verified exit.
    load.linked = max(load.visible,inventory.count)
    load.serviceMetrics = RuntimeServiceReading.desktop(snapshot["serviceMetrics"],seconds:seconds)
    load.power = seconds > 0 ? PowerSample.checked(snapshot["power"]) : nil
    // linkedProcesses is a subset of the user inventory. Legacy adapters
    // lack the explicit survey result and cannot establish an empty scope.
    if let complete = snapshot["processScopeComplete"] as? NSNumber, isBoolean(complete) {
      load.processScopeComplete = false
      if complete.boolValue, let visible = count(snapshot["visibleProcesses"]),
         (1...10_000_000).contains(visible), visible > rows.count,
         snapshot["serviceMetrics"] == nil || load.serviceMetrics != nil,
         let linked = count(snapshot["linkedProcesses"]), linked == rows.count,
         snapshot["processes"] is [ObjectMap], inventory.count == rows.count,
         let measured = load.measuredCPU, measured <= linked {
        load.processScopeComplete = true
        load.visible = visible
      }
    }
    load.directCPU = cpuSum(rows.filter { !$0.child })
    load.childCPU = cpuSum(rows.filter { $0.child })
    let local = rows.filter { $0.isLocal }
    load.runtimeCPU = cpuSum(local)
    load.runtimeMemory = measuredSum(local.map(\.memory))
    load.runtimeRead = measuredSum(local.map(\.read))
    load.runtimeWritten = measuredSum(local.map(\.written))
    load.runtimeObservedSeconds = load.runtimeCPU == nil ? 0 : seconds
    load.peakCPUPercent = load.machineShare
    load.peakMemoryBytes = load.memory
    var notes = [snapshot["ioSource"] as? String, snapshot["diskSource"] as? String].compactMap { $0 }
    if rows.contains(where:{ $0.taskIOPartial == true }) {
      notes.append(LinuxIOCapture.partialNote)
    }
    load.checkSampleSkew(&notes)
    return Impact(load:load, rows:rows.sorted { $0.id < $1.id }, notes:notes,
                  thresholds:ResourceThresholds(snapshot["thresholds"] as? ObjectMap),
                  ioSource:snapshot["ioSource"] as? String, diskSource:snapshot["diskSource"] as? String,
                  includeChildren:snapshot["includeChildren"] as? Bool)
  }
}
