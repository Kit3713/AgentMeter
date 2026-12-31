import Foundation
import XCTest
@testable import AgentMeterEngine

/// Synthetic measurements only. All sensor values are arguments, and the
/// command tests use a temporary profile with its own cache and archive.
final class PowerEstimatorTests: XCTestCase {
  private let now = 1_800_000_000

  private func row(_ id: Int, _ provider: String, _ cpu: Double?, owner: Int? = nil,
                   gpu: Double? = nil) -> ImpactRow {
    ImpactRow(gpuMsPerSecond: gpu, id: id, parent: owner ?? 1, root: owner ?? id,
              name: owner == nil ? provider : "compiler", provider: provider, child: owner != nil,
              cpu: cpu, memory: nil, read: nil, written: nil)
  }

  // Four occupied cores out of eight. Per-process CPU is a percentage of one core.
  private func input(_ rows: [ImpactRow], complete: Bool = true) -> Impact {
    let measured = rows.compactMap(\.cpu).count
    let load = Load(t: now, seconds: 10, cores: 8, physical: 16 * 1_073_741_824, systemCPU: 50,
                    swap: nil, thermal: "Unknown", cpu: cpuSum(rows), direct: nil, children: nil,
                    other: nil, visible: rows.count + 1, sampled: measured, measuredCPU: measured,
                    linked: rows.count, processScopeComplete: complete)
    return Impact(load: load, rows: rows, notes: [], includeChildren: true)
  }

  private var busy: Impact {
    input([row(101, "Ollama", 100), row(102, "Codex", 100),
           row(103, "Ollama", 100, owner: 101), row(104, "Codex", 50, owner: 102)])
  }

  func testPowerValidationKeepsMissingSeparateFromZeroAcrossSources() throws {
    var reading = PowerSample(systemW:25,source:.device)
    XCTAssertFalse(reading.valid)
    reading.partial = true
    XCTAssertTrue(reading.valid)
    reading.gpuLinked = true
    XCTAssertFalse(reading.valid)
    reading.gpuActive = true
    XCTAssertFalse(reading.valid)
    reading.localW = 0
    XCTAssertFalse(reading.valid)
    reading.clientW = 0
    XCTAssertTrue(reading.valid)
    reading.deviceW = 20
    XCTAssertFalse(reading.valid)
    reading.deviceType = "AMD"
    XCTAssertTrue(reading.valid)
    reading.deviceType = "Unknown"
    XCTAssertFalse(reading.valid)
    reading.deviceType = "NVIDIA"
    reading.serviceOnly = true
    XCTAssertFalse(reading.valid)
    reading.serviceW = 0
    XCTAssertTrue(reading.valid)
    reading.mixedService = true
    XCTAssertFalse(reading.valid)
    reading.serviceOnly = false
    XCTAssertTrue(reading.valid)
    reading.localChildW = 25
    XCTAssertFalse(reading.valid)
    reading.clientChildW = 0.01
    XCTAssertFalse(reading.valid)
    reading.clientChildW = 0
    XCTAssertTrue(reading.valid)
    reading.packageW = .nan
    XCTAssertFalse(reading.valid)
  }

  func testModeledCPUSeparatesRuntimesClientsAndTheirChildren() throws {
    let sample = try XCTUnwrap(PowerEstimator.estimate(busy))
    XCTAssertEqual(sample.source, .modeled)
    XCTAssertEqual(sample.systemW, 25) // 9 W idle + 4 occupied cores at 4 W each.
    XCTAssertEqual(sample.localW, 4)
    XCTAssertEqual(sample.clientW, 4)
    XCTAssertEqual(sample.localChildW, 4)
    XCTAssertEqual(sample.clientChildW, 2)
    XCTAssertEqual(sample.childrenW, 6)
    XCTAssertEqual(sample.localTotalW, 8)
    XCTAssertEqual(sample.aiW, 14)
    XCTAssertEqual(sample.otherW, 11)
    XCTAssertFalse(sample.partial)
    var io = busy
    io.load.diskWrite = 1_000_000_000
    io.rows[0].written = 2_000_000_000
    XCTAssertEqual(PowerEstimator.estimate(io), sample, "Transfer bytes provide no independent watts")
  }

  func testCalibrationBatteryAndUnavailableHostCPU() throws {
    let calibration = (idle: 10.0, load: 90.0)
    let package = PowerHardware(packageW: 22)
    let calibrated = try XCTUnwrap(PowerEstimator.estimate(busy, hardware: package, calibration: calibration))
    XCTAssertEqual(calibrated.source, .calibrated)
    XCTAssertEqual(calibrated.systemW, 50)
    XCTAssertEqual(calibrated.aiW, 35)
    let battery = try XCTUnwrap(PowerEstimator.estimate(busy, discharge: 25, hardware: package,
                                                        calibration: calibration))
    XCTAssertEqual(battery.source, .battery)
    XCTAssertEqual(battery.systemW, 25)
    // 25 W measured minus 10 W idle leaves 15 W. The linked tasks
    // used 350/400 of the busy CPU time in this interval.
    XCTAssertEqual(battery.aiW, 13.125)
    XCTAssertEqual(battery.otherW, 11.875)
    XCTAssertEqual(PowerEstimator.estimate(busy, discharge: 0, calibration: (90, 10))?.source, .modeled)
    XCTAssertEqual(PowerEstimator.estimate(busy, discharge: .nan, calibration: (10, .infinity))?.source, .modeled)
    var missing = busy
    missing.load.systemCPU = nil
    XCTAssertNil(PowerEstimator.estimate(missing))
    let system = try XCTUnwrap(PowerEstimator.estimate(missing, discharge: 30))
    XCTAssertTrue(system.partial)
    XCTAssertEqual(system.systemW, 30)
    XCTAssertNil(system.aiW)
    XCTAssertNil(system.otherW)
    missing.load.seconds = 0
    XCTAssertNil(PowerEstimator.estimate(missing, discharge: 30))
  }

  func testOverlappingGPUTimeAndSharedPackageConserveHostPower() throws {
    var gpu = input([row(101, "Ollama", 100, gpu: 800), row(102, "Codex", 100, gpu: 800)])
    gpu.load.systemGPUPercent = 50
    let integrated = try XCTUnwrap(PowerEstimator.estimate(gpu))
    XCTAssertEqual(integrated.systemW, 33)
    XCTAssertEqual(integrated.aiW, 16)
    for (kind, total) in [("NVIDIA", 121.0), ("AMD", 90.0)] {
      let hardware = PowerHardware(packageW: 22, deviceW: 90, deviceBusy: 50, deviceType: kind)
      let sample = try XCTUnwrap(PowerEstimator.estimate(gpu, hardware: hardware))
      XCTAssertEqual(sample.source, .device)
      XCTAssertEqual(sample.systemW, total, "An AMD package may include the GPU")
      XCTAssertTrue(sample.gpuLinked && sample.gpuActive)
      // 1,600 ms of overlapping process time can only claim the 45 W active GPU budget once.
      XCTAssertEqual(sample.aiW, 53)
      XCTAssertEqual(sample.localW, 26.5)
      for discharge in [3.0, 50, 200] {
        let capped = try XCTUnwrap(PowerEstimator.estimate(gpu, discharge: discharge, hardware: hardware))
        let ai = try XCTUnwrap(capped.aiW)
        XCTAssertLessThan(ai, discharge)
        XCTAssertEqual(ai + (try XCTUnwrap(capped.otherW)), discharge, accuracy: 1e-8)
      }
    }
    let unlinked = try XCTUnwrap(PowerEstimator.estimate(busy,
      hardware: PowerHardware(deviceW: 20, deviceBusy: 50, deviceType: "NVIDIA")))
    XCTAssertTrue(unlinked.partial && unlinked.gpuActive && !unlinked.gpuLinked)
    XCTAssertEqual(unlinked.aiW, 14)
  }

  func testEmptyIncompleteAndNewlyStartedProcessesHaveDistinctEvidence() throws {
    let empty = try XCTUnwrap(PowerEstimator.estimate(input([])))
    XCTAssertFalse(empty.partial)
    XCTAssertEqual(empty.aiW, 0)
    XCTAssertEqual(empty.otherW, empty.systemW)
    let idle = try XCTUnwrap(PowerEstimator.estimate(input([row(101, "Ollama", 0)])))
    XCTAssertEqual(idle.localW, 0)
    XCTAssertFalse(idle.partial)
    let warming = input([row(101, "Ollama", nil), row(102, "Codex", 100)])
    var skew = busy
    skew.load.sampleSkew = true
    var missingRows = busy
    missingRows.load.linked = 5
    for impact in [warming, input([], complete: false), skew, missingRows] {
      let sample = try XCTUnwrap(PowerEstimator.estimate(impact))
      XCTAssertTrue(sample.partial)
      XCTAssertEqual(sample.systemW, 25)
      XCTAssertNil(sample.localTotalW)
      XCTAssertNil(sample.aiW)
      XCTAssertNil(sample.otherW)
    }
    var direct = input([row(101, "Ollama", 100)])
    direct.includeChildren = false
    let limited = try XCTUnwrap(PowerEstimator.estimate(direct))
    XCTAssertTrue(limited.partial)
    XCTAssertEqual(limited.aiW, 4)
    XCTAssertNil(limited.childrenW)
  }

  func testServiceGroupsAndProcessReadingsNeverAddTheSameWorkTwice() throws {
    let groups = [RuntimeServiceReading(id: "ollama.service", cpu: 120),
                  RuntimeServiceReading(id: "vllm.service", cpu: 80)]
    var service = input([])
    service.load.serviceMetrics = groups
    let only = try XCTUnwrap(PowerEstimator.estimate(service))
    XCTAssertTrue(only.serviceOnly && only.serviceIncluded && only.partial)
    XCTAssertEqual(try XCTUnwrap(only.localW), 4.8, accuracy: 1e-8)
    XCTAssertEqual(only.serviceW, only.aiW)
    XCTAssertNil(only.childrenW)
    var process = input([row(101, "Ollama", 200)])
    process.load.serviceMetrics = groups
    let both = try XCTUnwrap(PowerEstimator.estimate(process))
    XCTAssertFalse(both.serviceIncluded)
    XCTAssertEqual(both.serviceW, only.serviceW)
    XCTAssertEqual(both.aiW, 8)
    XCTAssertTrue(both.partial)

    service.load.t -= 10
    service.load.power = only
    process.load.power = both
    let minute = Load.rollup([service.load, process.load])
    let mixed = try XCTUnwrap(minute.power)
    XCTAssertTrue(mixed.serviceIncluded)
    XCTAssertFalse(mixed.serviceOnly)
    XCTAssertEqual(PowerSample.checked(mixed.json), mixed)
    var total = PowerEnergy(from: now - 19, until: now + 1)
    total.add(minute)
    XCTAssertTrue(total.serviceIncluded)
    XCTAssertEqual(try XCTUnwrap(total.aiWh), (4.8 + 8) * 10 / 3600, accuracy: 1e-8)
  }

  func testUnequalIntervalsAndGapsRetainSeparateCoverage() throws {
    var assigned = busy.load
    assigned.t = now - 45
    assigned.seconds = 15
    assigned.power = PowerSample(systemW: 40, source: .modeled, localW: 4, clientW: 2,
                                 localChildW: 1, clientChildW: 1)
    var host = assigned
    host.t = now - 15
    host.seconds = 30
    host.power = PowerSample(systemW: 80, source: .battery, partial: true)
    var gap = assigned
    gap.t = now
    gap.power = nil
    let minute = Load.rollup([assigned, host, gap])
    let sample = try XCTUnwrap(minute.power)
    XCTAssertTrue(sample.partial)
    XCTAssertEqual(sample.source, .mixed)
    XCTAssertEqual(sample.coverage, 0.75)
    XCTAssertEqual(sample.attributed, 15.0 / 45, accuracy: 1e-8)
    XCTAssertEqual(sample.systemW, 3000.0 / 45, accuracy: 1e-8)
    var energy = PowerEnergy(from: now - 59, until: now + 1)
    energy.add(minute)
    XCTAssertEqual(energy.seconds, 45)
    XCTAssertEqual(energy.localSeconds, 15)
    XCTAssertEqual(try XCTUnwrap(energy.systemWh), 3000.0 / 3600, accuracy: 1e-8)
    XCTAssertEqual(try XCTUnwrap(energy.localWh), 5.0 * 15 / 3600, accuracy: 1e-8)
    XCTAssertNil(PowerSample.rollup([gap]))
  }

  func testIntervalClipsBothEndsAndIgnoresDuplicateSeconds() throws {
    var total = PowerEnergy(from: now - 10, until: now)
    var sample = PowerSample(systemW: 36, source: .battery, localW: 2, clientW: 1)
    total.add(sample, at: now - 6, seconds: 10)
    total.add(sample, at: now - 6, seconds: 10)
    sample.systemW = 72
    total.add(sample, at: now + 4, seconds: 10)
    XCTAssertEqual(total.samples, 2)
    XCTAssertEqual(total.seconds, 10)
    XCTAssertEqual(try XCTUnwrap(total.systemWh), 0.15, accuracy: 1e-8)
    XCTAssertEqual(PowerEnergy.checked(total.json, from: now - 10, until: now), total)
    var invalid = total.json
    invalid["seconds"] = 11
    XCTAssertNil(PowerEnergy.checked(invalid, from: now - 10, until: now))
  }

  func testPausedReporterKeepsHistoricalWattsOutsideCurrentTotals() throws {
    try FleetFixtures.isolated {
      let peer = FleetPeer(host:"studio",windows:false,models:false)
      try FleetHub.add(peer)
      var report = FleetFixtures.report("studio",now-1)
      report.power = try XCTUnwrap(PowerEstimator.estimate(busy,discharge:36))
      try FleetHub.save(report,for:peer)
      let query = ["power","--machine","studio","--json"]
      XCTAssertEqual(try PowerCommand.run(query,now:now)["fresh"] as? Bool,true)
      try FleetHub.pause(peer,true)
      let clock = FleetHub.Pauses()
      XCTAssertFalse(clock.contains("studio",via:"folder"))
      XCTAssertTrue(clock.contains("child",via:"hub:studio"))
      let saved = try PowerCommand.run(query,now:now)
      XCTAssertEqual(saved["fresh"] as? Bool,false)
      XCTAssertEqual(saved["systemW"] as? Double,36)
      XCTAssertEqual(saved["connection"] as? String,"ssh")
      XCTAssertEqual(saved["ageSeconds"] as? Int,1)
      let combined = try PowerCommand.run(["power","--fleet"],now:now)
      XCTAssertEqual(combined["reporting"] as? Int,0)
      XCTAssertNil(combined["systemW"])
      try FleetHub.pause(peer,false)
      XCTAssertEqual(try PowerCommand.run(query,now:now)["fresh"] as? Bool,true)
      XCTAssertEqual(try PowerCommand.run(query,now:now+151)["fresh"] as? Bool,false)
    }
  }

  func testPowerCommandReusesSavedSamplesAndRejectsLiveFilters() throws {
    try FleetFixtures.isolated {
      let stamp = epoch()
      var cached = busy
      cached.load.t = stamp - 5
      cached.load.power = try XCTUnwrap(PowerEstimator.estimate(cached, discharge: 36))
      try JSONEncoder().encode(cached).write(to: Impact.file)
      let current = try EngineRouter.query(["power", "--json"], now: stamp)
      XCTAssertEqual(current["source"] as? String, "cache")
      XCTAssertEqual(current["systemW"] as? Double, 36)
      XCTAssertEqual(current["fresh"] as? Bool, true)
      XCTAssertThrowsError(try EngineRouter.query(["power", "--json"], now: stamp + 100))
      for flag in ["--tree", "--details", "--scope=direct", "--pid=101"] {
        XCTAssertThrowsError(try EngineRouter.query(["power", flag], now: stamp))
      }

      var older = cached.load
      older.t -= 60
      older.power = try XCTUnwrap(PowerEstimator.estimate(cached, discharge: 72))
      let db = try Archive(write: true)
      try db.save([], changes: [:], samples: [older, cached.load])
      let exact = try EngineRouter.query(["power", "--at", String(older.t), "--json"], now: stamp)
      XCTAssertEqual(exact["source"] as? String, "archive")
      XCTAssertEqual(exact["fresh"] as? Bool, false)
      XCTAssertEqual(exact["systemW"] as? Double, 72)
      let args = ["--since", "1h", "--details", "--json"]
      let history = try EngineRouter.query(["power"] + args, now: stamp)
      let impact = try EngineRouter.query(["impact"] + args, now: stamp)
      let start = stamp + 1 - 3600
      let energy = try XCTUnwrap(PowerEnergy.checked(history["powerEnergy"], from: start, until: stamp + 1))
      XCTAssertEqual(energy, PowerEnergy.checked(impact["powerEnergy"], from: start, until: stamp + 1))
      XCTAssertEqual(energy.seconds, 20)
      XCTAssertEqual(try XCTUnwrap(history["systemWh"] as? Double), 0.3, accuracy: 1e-8)
      let series = try XCTUnwrap(history["series"] as? [ObjectMap])
      XCTAssertEqual(series.compactMap { $0["systemW"] as? Double }, [72, 36])
      XCTAssertTrue(series.allSatisfy { Set($0.keys) == ["sampleEnd", "systemW", "aiW"] })
      let fleet = PowerCommand.combined([current, exact, ["fresh": false]], now: stamp)
      XCTAssertEqual(fleet["reporting"] as? Int, 1)
      XCTAssertEqual(fleet["systemW"] as? Double, 36)
      XCTAssertEqual(fleet["partial"] as? Bool, true)
    }
  }
}
