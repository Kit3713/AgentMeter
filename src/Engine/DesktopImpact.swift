import Foundation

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
    let duration = number(snapshot["sampleSeconds"]) ?? 0
    let seconds = (0.1...95).contains(duration) ? duration : 0
    func bytes(_ rate:Any?) -> Int? {
      guard seconds > 0, let value = number(rate) else { return nil }
      return Int(exactly:(value * seconds).rounded())
    }
    func cpu(_ input:Any?) -> Double? {
      guard seconds > 0, let percent = number(input), percent <= 100 else { return nil }
      return percent * Double(coreCount)
    }
    let monitor = snapshot["monitor"] as? ObjectMap
    var load = Load(t:now, seconds:seconds, cores:coreCount, physical:snapshot["physicalBytes"] as? Int ?? 0,
                    systemCPU:number(snapshot["systemCPUPercent"]), swap:nil, thermal:"Unknown",
                    diskRead:bytes(snapshot["diskReadBps"]), diskWrite:bytes(snapshot["diskWriteBps"]),
                    direct:bytes(snapshot["directWriteBps"]), children:bytes(snapshot["childWriteBps"]),
                    other:nil, visible:snapshot["linkedProcesses"] as? Int ?? 0,
                    sampled:snapshot["writeSamples"] as? Int ?? 0)
    load.cpu = cpu(snapshot["cpuPct"])
    load.measuredCPU = snapshot["cpuSamples"] as? Int
    load.memory = snapshot["memoryBytes"] as? Int
    load.availableMemory = snapshot["availableBytes"] as? Int
    load.written = bytes(snapshot["writeBps"])
    load.read = bytes(snapshot["readBps"])
    load.monitorCPU = cpu(monitor?["cpuPct"])
    load.monitorMemory = monitor?["memoryBytes"] as? Int
    load.monitorWrites = bytes(monitor?["writeBps"])
    load.systemGPUPercent = number(snapshot["systemGPUPercent"])
    load.aiGPUMsPerSecond = number(snapshot["aiGPUMsPerSecond"])
    load.runtimeGPUMsPerSecond = number(snapshot["runtimeGPUMsPerSecond"])
    load.runtimeGPUProcesses = snapshot["runtimeGPUProcesses"] as? Int
    load.workerProcesses = snapshot["workerProcesses"] as? Int
    let rows = (snapshot["processes"] as? [ObjectMap] ?? []).compactMap { m -> ImpactRow? in
      guard let pid = m["pid"] as? Int, pid > 0, let name = m["name"] as? String,
            let provider = m["provider"] as? String, !provider.isEmpty else { return nil }
      let child = m["child"] as? Bool == true
      let ancestor = m["parentAI"] as? Int ?? 0
      return ImpactRow(born:(m["born"] as? String).flatMap(UInt64.init), launchedBy:m["launchedBy"] as? String,
        gpuMsPerSecond:number(m["gpuMsPerSecond"]), id:pid, parent:m["parent"] as? Int ?? ancestor,
        root:child ? ancestor : pid, name:name, provider:provider, child:child, cpu:cpu(m["cpuPct"]),
        memory:m["memoryBytes"] as? Int, read:bytes(m["readBps"]), written:bytes(m["writeBps"]))
    }
    load.linked = rows.count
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
    let notes = [snapshot["ioSource"] as? String, snapshot["diskSource"] as? String].compactMap { $0 }
    return Impact(load:load, rows:rows.sorted { $0.id < $1.id }, notes:notes)
  }
}
