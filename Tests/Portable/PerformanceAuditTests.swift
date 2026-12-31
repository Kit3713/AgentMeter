import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

/// Values, clocks and an isolated archive. These checks never poll a device.
final class PerformanceAuditTests: XCTestCase {
  private let now = 1_800_000_000

  private func reading(_ t:Int, _ seconds:Double, cpu:Double? = nil, host:Double? = nil,
                       watts:Double? = nil, ai:Double? = nil) -> Load {
    var l = Load(t:t,seconds:seconds,cores:4,physical:4096,systemCPU:host,swap:nil,thermal:"Unknown",
                 cpu:cpu,direct:nil,children:nil,other:nil,visible:3,sampled:2)
    if let watts {
      l.power = PowerSample(systemW:watts,source:.modeled,localW:ai,
                            clientW:ai.map { _ in 0 },partial:ai == nil)
    }
    return l
  }

  private func archiveReports(_ loads:[Load]) throws -> [ObjectMap] {
    let db = try Archive(write:true)
    try db.save([],changes:[:],samples:loads)
    let args = ["impact","--since","24h","--details","--json"]
    let local = try EngineRouter.query(args,now:now)
    let selection = try FleetControlCommand.Options(["inspect","studio"]+args)
    let query = try FleetToolQuery(selection,now:now)
    let wire = try FleetToolReports.export(query,now:now,key:[UInt8](repeating:0x11,count:32))
    return [local,try FleetToolReports.checked(query,wire,at:now)]
  }

  func testPowerLinesRequireMatchingHostSecondsAndPreserveSparsePoints() throws {
    let linked = reading(now-60,10,watts:70,ai:60)
    let absent = reading(now-50,10,watts:20)
    let earlier = reading(now-1600,10,watts:30,ai:0)
    let later = reading(now,10,watts:40,ai:10)
    let midpoint = Load.rollup([linked,absent])
    XCTAssertEqual(midpoint.power?.attributed,0.5)
    // The AI mean of the first 10 seconds is 60 W. It cannot be displayed
    // beside 45 W for the whole interval, or treated as zero for the gap.
    for pair in [[linked,absent],[midpoint]] {
      var series = ResourceSeries((now-86_400)..<(now+1))
      for item in pair { series.append(item) }
      XCTAssertEqual(series.rows.first?["systemW"] as? Double,45)
      XCTAssertNil(series.rows.first?["aiW"])
    }
    // Put the partial point between two attributed points, one a true zero.
    var middle = midpoint
    middle.t = now-800
    try FleetFixtures.isolated {
      for report in try archiveReports([earlier,middle,later]) {
        let rows = try XCTUnwrap(report["series"] as? [ObjectMap])
        XCTAssertEqual(rows.compactMap { $0["systemW"] as? Double },[30,45,40])
        XCTAssertEqual(rows.compactMap { $0["aiW"] as? Double },[0,10])
        XCTAssertNil(rows[1]["aiW"])
        let energy = try XCTUnwrap(PowerEnergy.checked(report["powerEnergy"],from:now+1-86_400,until:now+1))
        XCTAssertEqual(energy.seconds,40)
        XCTAssertEqual(energy.localSeconds,30)
        XCTAssertEqual(try XCTUnwrap(energy.aiWh),700.0/3600,accuracy:1e-10)
        let panel = PowerPresentation.history(energy,series:rows)
        let chart = try XCTUnwrap(panel["chart"] as? ObjectMap)
        let points = try XCTUnwrap(chart["points"] as? [ObjectMap])
        XCTAssertEqual(chart["bars"] as? Bool,true)
        XCTAssertEqual(points.compactMap { $0["linked"] as? Double },[0,10])
        XCTAssertNil(points[1]["linked"])
      }
    }
  }

  func testCPUWeightsSurviveMinuteRollupAndArchiveProjection() throws {
    let a = Load.rollup([reading(now-115,5,cpu:200,host:80),reading(now-60,55)])
    let b = Load.rollup([reading(now-45,15,cpu:0,host:20),reading(now,45)])
    let both = Load.rollup([a,b])
    XCTAssertEqual(both.cpuObservedSeconds,20)
    XCTAssertEqual(both.systemCPUObservedSeconds,20)
    XCTAssertEqual(both.machineShare,12.5)
    XCTAssertEqual(both.systemCPU,35)
    XCTAssertEqual(Load.averageCPU([a,b]),12.5)
    try FleetFixtures.isolated {
      for report in try archiveReports([a,b]) {
        XCTAssertEqual(report["observedSeconds"] as? Double,120)
        XCTAssertEqual(report["cpuObservedSeconds"] as? Double,20)
        XCTAssertEqual(report["averageCPUPercent"] as? Double,12.5)
        XCTAssertEqual(report["averageCPUCores"] as? Double,0.5)
        let series = try XCTUnwrap(report["series"] as? [ObjectMap])
        XCTAssertEqual(series.first?["cpuPercent"] as? Double,12.5)
        XCTAssertEqual(series.first?["systemCPUPercent"] as? Double,35)
      }
    }
  }

  func testInvalidCPUWeightsAreNeverExpandedIntoAFullWindow() throws {
    let old = reading(now,10,cpu:0,host:0)
    let data = try JSONEncoder().encode(old)
    let raw = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? ObjectMap)
    XCTAssertNil(raw["cpuObservedSeconds"])
    XCTAssertNil(raw["systemCPUObservedSeconds"])
    let copy = try JSONDecoder().decode(Load.self,from:data)
    XCTAssertEqual(copy.processCPUDuration,10)
    XCTAssertEqual(copy.hostCPUDuration,10)
    for duration in [-1,0,10.01,Double.nan,Double.infinity] {
      var invalid = old
      invalid.cpuObservedSeconds = duration
      invalid.systemCPUObservedSeconds = duration
      var series = ResourceSeries((now-20)..<(now+1))
      series.append(invalid)
      XCTAssertNil(series.rows.first?["cpuPercent"])
      XCTAssertNil(series.rows.first?["systemCPUPercent"])
      XCTAssertNil(Load.averageCPU([invalid]))
    }
  }

  func testProcessPairsRejectChangedGPUOwnerAndPreserveCurrentMemory() throws {
    var counters = [
      1:Counter(pid:1,parent:0,born:10,name:"codex",cpu:1,memory:40),
      2:Counter(pid:2,parent:0,born:11,name:"claude",cpu:2,memory:80),
      3:Counter(pid:3,parent:1,born:20,name:"helper",cpu:3,memory:60)
    ]
    var tracker = ProcessTracker()
    @discardableResult func update() -> Impact {
      tracker.update(counters,load:reading(now,2),monitor:500,children:true,trackGPUPairs:true)
    }
    update()
    XCTAssertTrue(tracker.pairedPIDs.isEmpty)
    update()
    XCTAssertEqual(tracker.pairedPIDs,[1,2,3])
    counters[3]?.parent = 2
    let moved = update()
    XCTAssertEqual(tracker.pairedPIDs,[1,2])
    XCTAssertEqual(moved.load.memory,180)
    XCTAssertNil(moved.rows.first { $0.id == 3 }?.cpu)
    update()
    XCTAssertTrue(tracker.pairedPIDs.contains(3))
    counters[2]?.born = 12
    update()
    XCTAssertEqual(tracker.pairedPIDs,[1])
    counters[1]?.name = "ollama"
    update()
    XCTAssertFalse(tracker.pairedPIDs.contains(1))
    XCTAssertNil(gpuRate(50,5,0.099))
    XCTAssertEqual(gpuRate(110_000_000,10_000_000,2),50)
  }

  func testHostTicksRejectCounterResetAndMemoryRetainsItsOwnScope() throws {
    XCTAssertEqual(am_process_interval(0.5,0),0.5)
    XCTAssertEqual(am_process_interval(0.5,-1),0)
    XCTAssertEqual(am_host_cpu_percent(200,400,250,600),25)
    XCTAssertEqual(am_host_cpu_percent(200,400,200,600),0)
    XCTAssertEqual(am_host_cpu_percent(200,400,400,600),100)
    XCTAssertEqual(am_host_cpu_percent(200,400,401,600),-1)
    XCTAssertEqual(am_host_cpu_percent(200,400,199,600),-1)
    XCTAssertEqual(am_host_cpu_percent(200,400,300,300),-1)
    XCTAssertEqual(am_host_cpu_percent(200,400,300,.infinity),-1)
    XCTAssertEqual(am_mac_available_memory(20,40,4096,80*4096),60*4096)
    XCTAssertEqual(am_mac_available_memory(60,40,4096,80*4096),-1)
    XCTAssertEqual(am_mac_vm_available(10,20,20,10,16384,80*16384),30*16384)
    XCTAssertEqual(am_mac_vm_available(10,20,UInt64.max,10,16384,80*16384),-1)
    XCTAssertEqual(am_mac_vm_available(10,20,20,UInt64.max,16384,80*16384),-1)
    XCTAssertEqual(am_mac_vm_available(UInt64.max,0,0,0,4096,Int64.max),-1)
    XCTAssertEqual(am_mac_vm_available(0,0,0,0,0,4096),-1)
    let process:ObjectMap = ["pid":8,"name":"codex","provider":"Codex","gpuMsPerSecond":30,
                             "memoryBytes":100,"cpuPct":4,"born":"5"]
    for duration in [0.099,96] {
      let raw:ObjectMap = ["sampleSeconds":duration,"processes":[process],"linkedProcesses":1,
        "systemCPUPercent":35,"systemGPUPercent":102,"aiGPUMsPerSecond":30,
        "memoryBytes":100,"availableBytes":8192,"physicalBytes":4096,"cpuPct":4]
      let current = Impact.desktop(raw,at:now,cores:4)
      XCTAssertNil(current.load.cpu)
      XCTAssertNil(current.load.systemCPU)
      XCTAssertNil(current.load.availableMemory)
      XCTAssertNil(current.load.systemGPUPercent)
      XCTAssertNil(current.load.aiGPUMsPerSecond)
      XCTAssertNil(current.rows.first?.gpuMsPerSecond)
      XCTAssertEqual(current.load.memory,100)
      var malformed = current
      malformed.load.seconds = duration
      malformed.rows[0].cpu = 5
      malformed.rows[0].gpuMsPerSecond = 30
      let tree = try ExecutionTree(ExecutionOptions(["--since","1h","--details"],now:now),
                                   archive:nil,snapshot:ExecutionSnapshot(now:now,impact:malformed)).report()
      let totals = try XCTUnwrap(tree["overall"] as? ObjectMap)
      XCTAssertTrue(totals["cpuPercent"] is NSNull)
      XCTAssertTrue(totals["gpuMsPerSecond"] is NSNull)
      XCTAssertEqual(totals["memoryBytes"] as? Int,100)
    }
  }

  func testMemoryNotesUseReportingPlatformEvenOnForeignController() throws {
    var point = reading(now,10,cpu:120,host:50)
    point.availableMemory = 512
    point.memory = 4800
    point.linked = 3
    XCTAssertEqual(try XCTUnwrap(point.ramShare),117.1875,accuracy:0.001)
    point.physical = 32 * 1_073_741_824
    point.availableMemory = 5_000_000_000
    for (platform,basis,available) in [("Linux","Process RSS","MemAvailable"),
                                       ("macOS","Process footprints","Free + inactive pages"),
                                       ("Windows","Working sets","Available physical")] {
      let panel = try XCTUnwrap(FleetActivityPresentation.local(point,platform:platform,disk:false,at:now))
      let rows = FleetActivityPresentation.metricRows(panel)
      let ai = try XCTUnwrap(rows.first { $0["title"] as? String == "AI memory" })
      XCTAssertTrue((ai["note"] as? String)?.contains(basis) == true,platform)
      XCTAssertTrue(rows.contains { ($0["note"] as? String)?.contains(available) == true },platform)
      XCTAssertTrue(rows.contains {
        ($0["note"] as? String)?.contains("32 GiB") == true && ($0["value"] as? String) == "5 GB"
      },platform)
      let report:ObjectMap = ["sampleSeconds":10,"asOf":now,
        "impact":["memoryBytes":4800,"availableBytes":512,"physicalBytes":4096] as ObjectMap]
      let managed = try XCTUnwrap(FleetActivityPresentation.managed(FleetToolQuery(name:.impactLive),
        report:report,platform:platform,stale:false,at:now))
      let selected = FleetActivityPresentation.metricRows(managed)
      XCTAssertTrue(selected.contains { ($0["note"] as? String)?.contains(basis) == true },platform)
    }
  }

  func testVerifiedWaitRequiresOneCurrentSessionAndOneKnownLifetime() throws {
    try FleetFixtures.isolated {
      var current = FleetFixtures.impact(now)
      current.rows[0].name = "claude"
      current.rows[0].provider = "Claude"
      current.rows[0].born = 50
      var meter = History().snapshot().meter
      meter.updated = now
      let wait = Agent(processBorn:50,signal:"Waiting for permission",processID:19,
                       id:"CC-test",provider:1,model:"fixture",last:now-25,running:false)
      meter.waiting = [wait]
      let options = try ExecutionOptions(["--since","1h","--state","waiting"],now:now)
      func waits() throws -> [ObjectMap] {
        let snapshot = ExecutionSnapshot(now:now,meter:meter,impact:current)
        let tree = try ExecutionTree(options,archive:nil,snapshot:snapshot).report()
        return try XCTUnwrap(tree["rows"] as? [ObjectMap])
      }
      XCTAssertEqual(try waits().first?["idleSeconds"] as? Int,25)
      var resumed = wait
      resumed.running = true
      meter.recent = [resumed]
      XCTAssertTrue(try waits().isEmpty)
      meter.recent = []
      meter.waiting?[0].signal = "idle"
      XCTAssertTrue(try waits().isEmpty)
      meter.waiting = [wait]
      current.rows[0].born = 51
      XCTAssertTrue(try waits().isEmpty)
    }
  }

  func testGroupMemoryIsSeparateFromProcessFootprintsAndRatesNeedPairs() throws {
    let group = RuntimeServiceReading(id:"ollama.service",cpu:200,memory:4096,read:0,written:20)
    let rows = try XCTUnwrap(FleetResourceSample.services([group],cores:8,seconds:2))
    XCTAssertEqual(rows.first?["cpuPercent"] as? Double,25)
    XCTAssertEqual(rows.first?["memoryBytes"] as? Int,4096)
    XCTAssertEqual(rows.first?["readBps"] as? Int,0)
    XCTAssertEqual(rows.first?["writeBps"] as? Int,10)
    let unpaired = try XCTUnwrap(FleetResourceSample.services([group],cores:8,seconds:0))
    XCTAssertNil(unpaired.first?["cpuPercent"])
    XCTAssertNil(unpaired.first?["writeBps"])
    XCTAssertEqual(unpaired.first?["memoryBytes"] as? Int,4096)
    XCTAssertNil(FleetResourceSample.services([group,group],cores:8,seconds:2))
    var load = reading(now,2,cpu:100,host:50)
    load.memory = 512
    load.serviceMetrics = [group]
    let panel = try XCTUnwrap(FleetActivityPresentation.local(load,platform:"Linux",disk:false,at:now))
    let metrics = FleetActivityPresentation.metricRows(panel)
    XCTAssertEqual(metrics.first { $0["title"] as? String == "AI memory" }?["value"] as? String,"512 B")
    XCTAssertEqual((panel["services"] as? [ObjectMap])?.count,1)
  }

  func testReportCannotReplaceDurationOrCPUCountOnAnExistingPair() throws {
    try FleetFixtures.isolated {
      var sample = FleetFixtures.impact(now)
      var query:ObjectMap = ["fleetAction":"report","name":"fixture","platform":"Linux",
        "timestamp":now,"cores":8,"sampleSeconds":5.0]
      query["impact"] = try JSONSerialization.jsonObject(with:JSONEncoder().encode(sample))
      XCTAssertNoThrow(try FleetBridge.respond(query,now:now))
      query["cores"] = 4
      XCTAssertThrowsError(try FleetBridge.respond(query,now:now))
      query["cores"] = 8
      query["sampleSeconds"] = 1.0
      XCTAssertThrowsError(try FleetBridge.respond(query,now:now))
      sample.load.seconds = 0
      query["impact"] = try JSONSerialization.jsonObject(with:JSONEncoder().encode(sample))
      XCTAssertThrowsError(try FleetBridge.respond(query,now:now))
      query["impact"] = nil
      XCTAssertNoThrow(try FleetBridge.respond(query,now:now))
    }
  }
}
