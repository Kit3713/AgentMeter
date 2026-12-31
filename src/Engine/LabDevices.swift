import Foundation
import AgentMeterCore

/// Sensors have device-wide semantics. Keep these separate from per-process
/// worker counters and from request evidence even when sampled at the same time.
struct LabDevice {
  let id: String, source: String
  var busy: Double?, usedBytes: Int?, totalBytes: Int?, temperature: Double?, power: Double?
  var powerScope: String?
  var workerMemory: [String:Any]?
  var denied = [String]()
  var json: [String: Any] {
    let known = [busy != nil, usedBytes != nil, totalBytes != nil, temperature != nil, power != nil]
      .filter { $0 }.count
    return [
      "id": id, "source": source, "scope": "device", "availableCounters": known,
      "state": known == 5 ? "reported" : known > 0 ? "partial" : !denied.isEmpty ? "denied" : "unavailable",
      "denied": denied, "busyPct": busy as Any? ?? NSNull(),
      "vramUsedBytes": usedBytes as Any? ?? NSNull(), "vramTotalBytes": totalBytes as Any? ?? NSNull(),
      "temperatureC": temperature as Any? ?? NSNull(), "powerW": power as Any? ?? NSNull(),
      "powerScope": powerScope as Any? ?? NSNull(),
      "workerMemory": workerMemory as Any? ?? NSNull()
    ]
  }
}

enum LabDevices {
  static let limit = Int(AM_LAB_GPU_LIMIT)
  static func nvidia(_ row: AMLabDevice) -> LabDevice {
    var item = LabDevice(id: "nvidia-\(row.index)", source: "NVML")
    if row.denied & 1 == 0, (0...100).contains(row.busyPercent) { item.busy = Double(row.busyPercent) }
    if row.denied & 2 == 0, row.totalBytes > 0, row.usedBytes >= 0, row.usedBytes <= row.totalBytes {
      item.usedBytes = Int(exactly: row.usedBytes)
      item.totalBytes = Int(exactly: row.totalBytes)
    }
    if row.denied & 4 == 0, (0...250).contains(row.temperatureC) { item.temperature = Double(row.temperatureC) }
    if row.denied & 8 == 0, row.powerMilliwatts >= 0, Double(row.powerMilliwatts)/1_000 <= PowerSample.maximum {
      item.power = Double(row.powerMilliwatts) / 1_000
      item.powerScope = "GPU and associated circuitry"
    }
    for (bit, field) in [(1, "busy"), (2, "vram"), (4, "temperature"), (8, "power")] {
      if row.denied & Int32(bit) != 0 { item.denied.append(field) }
    }
    return item
  }

  /// A PID is only a join hint. Require one current, direct worker with a
  /// known birth time and verify it on both sides of the driver's observation.
  struct Workers {
    let eligible: Int
    let rows: [ImpactRow]
    let state: String

    init(_ impact: Impact?, now: Int, verify: (ImpactRow) -> Bool) {
      state = ExecutionSnapshot.state(impact?.load.t, now: now)
      guard state == "fresh", let impact else { eligible = 0; rows = []; return }
      var seen = Set<Int>(), duplicates = Set<Int>()
      for row in impact.rows where !seen.insert(row.id).inserted { duplicates.insert(row.id) }
      let candidates = impact.rows.filter { $0.isLocal && $0.gpuScope == "worker" }
      eligible = candidates.count
      rows = candidates.prefix(Int(AM_LAB_WORKER_LIMIT)).filter {
        $0.id > 0 && UInt32(exactly: $0.id) != nil && ($0.born ?? 0) > 0 &&
          !duplicates.contains($0.id) && verify($0)
      }
    }

    func memory(denied: Bool, samples: [Int64?]) -> [String: Any] {
      var bytes: Int64 = 0, measured = 0
      if !denied && samples.count == rows.count {
        for sample in samples {
          guard let n = sample, n >= 0, n <= Int64.max - bytes else { continue }
          bytes += n
          measured += 1
        }
      }
      let status: String
      if state != "fresh" { status = state }
      else if eligible == 0 { status = "no-workers" }
      else if denied { status = "denied" }
      else if measured == 0 { status = "unavailable" }
      else { status = measured < eligible ? "partial" : "reported" }
      return ["state": status, "scope": "worker processes", "source": "NVML compute contexts",
              "eligible": eligible, "measured": measured, "bytes": measured > 0 ? bytes as Any : NSNull()]
    }
  }

  static func readNVIDIA(impact: Impact?, now: Int, verify: (ImpactRow) -> Bool)
    -> (devices: [LabDevice], status: String, truncated: Bool) {
    let workers = Workers(impact, now: now, verify: verify)
    var ids: [AMLabWorker] = workers.rows.map {
      var w = AMLabWorker()
      w.pid = UInt32($0.id)
      return w
    }
    var devices = Array(repeating: AMLabDevice(), count: limit)
    var reported: Int32 = 0
    let workerCount = Int32(ids.count)
    let result = am_lab_nvidia(&devices, Int32(limit), &reported, &ids, workerCount)
    guard result > 0 else {
      let status = result == -2 ? "denied" : result == -3 ? "driver-error" : "unavailable"
      return ([], status, false)
    }
    let current = workers.rows.map(verify)
    let output = devices.prefix(Int(result)).map { raw -> LabDevice in
      var device = nvidia(raw)
      let samples: [Int64?] = ids.indices.map { i in
        current[i] ? am_lab_worker_bytes(&ids[i], raw.index) : nil
      }
      device.workerMemory = workers.memory(denied: raw.denied & 16 != 0, samples: samples)
      return device
    }
    return (output, "reported", reported > result || workers.eligible > Int(AM_LAB_WORKER_LIMIT))
  }

  // Read-only Linux amdgpu sysfs. The root argument lets tests provide synthetic
  // kernel files. It is never a CLI option or a path supplied by usage logs.
  static func amd(root: URL) -> [LabDevice] { amdReadings(root:root).devices }

  static func amdReadings(root: URL) -> (devices:[LabDevice],truncated:Bool) {
    func children(_ parent: URL, matching pattern: String) -> [String] {
      let files = (try? fm.contentsOfDirectory(atPath: parent.path)) ?? []
      return files.filter { $0.range(of: pattern, options: .regularExpression) != nil }.sorted()
    }
    func text(_ file: URL) throws -> String? {
      let handle = try FileHandle(forReadingFrom: file)
      defer { try? handle.close() }
      guard let data = try handle.read(upToCount: 65), data.count <= 64 else { return nil }
      return String(data: data, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var results = [LabDevice]()
    let cards = children(root, matching: #"\Acard[0-9]+\z"#)
    var truncated = cards.count > limit
    for card in cards.prefix(limit) {
      let folder = root.appendingPathComponent(card).appendingPathComponent("device")
      guard (try? text(folder.appendingPathComponent("vendor"))) == "0x1002" else { continue }
      var item = LabDevice(id: "amd-" + card, source: "amdgpu sysfs")
      func value(_ name: String, in directory: URL, field: String) -> Int? {
        do {
          guard let raw = try text(directory.appendingPathComponent(name)) else { return nil }
          return Int(raw)
        } catch {
          let error = error as NSError
          if error.domain == NSCocoaErrorDomain && error.code == CocoaError.fileReadNoPermission.rawValue,
             !item.denied.contains(field) { item.denied.append(field) }
          return nil
        }
      }
      if let n = value("gpu_busy_percent", in: folder, field: "busy"), (0...100).contains(n) {
        item.busy = Double(n)
      }
      if let n = value("mem_info_vram_total", in: folder, field: "vram"), n > 0 { item.totalBytes = n }
      if let n = value("mem_info_vram_used", in: folder, field: "vram"), n >= 0, n <= (item.totalBytes ?? Int.max) {
        item.usedBytes = n
      }
      let sensors = folder.appendingPathComponent("hwmon")
      let channels = children(sensors, matching: #"\Ahwmon[0-9]+\z"#)
      if channels.count > limit { truncated = true }
      let matched = channels.prefix(limit).filter {
        (try? text(sensors.appendingPathComponent($0).appendingPathComponent("name"))) == "amdgpu"
      }
      if channels.count <= limit, matched.count == 1, let channel = matched.first {
        let dir = sensors.appendingPathComponent(channel)
        if let n = value("temp1_input", in: dir, field: "temperature"), (-100_000...250_000).contains(n) {
          item.temperature = Double(n) / 1_000
        }
        let average = value("power1_average",in:dir,field:"power")
        if let n = average ?? value("power1_input", in: dir, field: "power"),
           n >= 0, Double(n)/1_000_000 <= PowerSample.maximum {
          item.power = Double(n) / 1_000_000
          item.powerScope = (average == nil ? "Instantaneous" : "Average") + " SoC power, includes CPU on APUs"
        }
      }
      results.append(item)
    }
    return (results,truncated)
  }

  static func runtime(_ impact: Impact?, now: Int) -> [String: Any] {
    guard let impact else { return ["state": "missing"] }
    let l = impact.load
    let state = ExecutionSnapshot.state(l.t, now: now)
    guard state == "fresh" else { return ["state": state, "sampledAt": l.t] }
    let validInterval = am_process_seconds(l.seconds)
    let observed = l.runtimeObservedSeconds ?? l.seconds
    let cpu = l.runtimeCPU.flatMap { raw -> Double? in
      guard validInterval, observed > 0, observed <= l.seconds, l.cores > 0,
            (0...100*Double(l.cores)).contains(raw) else { return nil }
      return raw
    }
    let workers = l.workerProcesses.flatMap { $0 >= 0 ? $0 : nil }
    let measured = l.runtimeGPUProcesses.flatMap { count -> Int? in
      guard let workers, (0...workers).contains(count) else { return nil }
      return count
    }
    let gpu = l.runtimeGPUMsPerSecond.flatMap {
      validInterval && (measured ?? 0) > 0 && $0.isFinite && $0 >= 0 ? $0 : nil
    }
    let memory = l.runtimeMemory.flatMap { $0 >= 0 ? $0 : nil }
    return [
      "state": "fresh", "sampledAt": l.t, "intervalSeconds": validInterval ? (l.seconds as Any) : NSNull(),
      "scope": "recognized local runtimes and linked processes",
      "runtimeCPUPct": l.share(cpu) as Any? ?? NSNull(),
      "runtimeCPUCores": cpu.map { $0 / 100 } as Any? ?? NSNull(),
      "runtimeMemoryBytes": memory as Any? ?? NSNull(),
      "workers": workers as Any? ?? NSNull(),
      "workersWithGPUCounters": measured as Any? ?? NSNull(),
      "workerGPUMsPerSecond": gpu as Any? ?? NSNull()
    ]
  }

  /// Only a user-requested device query calls the OS adapters. No driver load,
  /// polling loop, probe process or inference call on an ordinary history query.
  static func query(now: Int) -> [String: Any] {
    var devices = [LabDevice]()
    var adapters = [String: String]()
    var truncated = false
    let impact = ResourceCapture.savedImpact(at:now)
    #if os(macOS)
    if let state = am_gpu_create() {
      defer { am_gpu_free(state) }
      let n = am_gpu_sample(state, nil, 0, 0)
      if (0...100).contains(n) {
        devices.append(LabDevice(id: "accelerator-0", source: "IOKit", busy: n))
      }
    }
    adapters["IOKit"] = devices.isEmpty ? "unavailable" : "reported"
    #elseif os(Linux) || os(Windows)
    #if os(Linux)
    let probe = LinuxProbe()
    #endif
    let result = readNVIDIA(impact: impact, now: now) { row in
      #if os(Linux)
      guard let counter = probe.current(row.id) else { return false }
      return counter.born == row.born && counter.name == row.name
      #else
      return am_lab_process_start(UInt32(row.id)) == row.born
      #endif
    }
    devices += result.devices
    adapters["NVML"] = result.status
    truncated = result.truncated
    #if os(Linux)
    let amdRows = amdReadings(root: URL(fileURLWithPath: "/sys/class/drm", isDirectory: true))
    devices += amdRows.devices
    truncated = truncated || amdRows.truncated
    adapters["amdgpu"] = amdRows.devices.isEmpty ? "unavailable" : "reported"
    #endif
    #endif
    return [
      "schema": 1, "sampledAt": now, "scope": "device", "adapters": adapters,
      "devices": devices.map(\.json), "truncated": truncated,
      "processes": runtime(impact, now: now),
      "note": "Device readings include other workloads. Processor activity alone cannot establish inference. Memory counters cannot predict model fit."
    ]
  }
}
