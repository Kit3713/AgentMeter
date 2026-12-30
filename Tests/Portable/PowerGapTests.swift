import Foundation
import XCTest
@testable import AgentMeterEngine

/// Synthetic clocks, cache files and Qt bridge payloads only.
final class PowerGapTests: XCTestCase {
  private let now = 1_800_000_000

  private func isolated(_ body: () throws -> Void) throws {
    try StorageDevices.$offline.withValue(true) {
      try FleetFixtures.isolated(body)
    }
  }

  private func write(_ sample: Impact) throws {
    try JSONEncoder().encode(sample).write(to: Impact.file, options: .atomic)
  }

  func testAcquisitionTimeSurvivesDelayedProjectionWithoutRelaxingDriftChecks() {
    var clock = ResourceSampleClock()
    XCTAssertEqual(clock.acquire(wall: now, uptime: 100).seconds, 0)
    // Work queued at +21, then delayed by 7 seconds. Both clocks at
    // acquisition must describe +28, including the change in wall time.
    let acquired = clock.acquire(wall: now + 21 + 7, uptime: 128)
    XCTAssertEqual(acquired.time, now + 28)
    XCTAssertEqual(acquired.seconds, 28)
    XCTAssertEqual(clock.acquire(wall: now + 43, uptime: 143).seconds, 15)
    // A real mismatch of 7 seconds, a backward clock step, sleep, and
    // an overly long interval must still break the counter pair.
    XCTAssertEqual(clock.acquire(wall: now + 64, uptime: 171).seconds, 0)
    XCTAssertEqual(clock.acquire(wall: now + 79, uptime: 186).seconds, 15)
    XCTAssertEqual(clock.acquire(wall: now + 70, uptime: 201).seconds, 0)
    XCTAssertEqual(clock.acquire(wall: now + 130, uptime: 202).seconds, 0)
    XCTAssertEqual(clock.acquire(wall: now + 226, uptime: 298).seconds, 0)
    XCTAssertEqual(clock.acquire(wall: now + 242, uptime: 314).seconds, 16)
  }

  func testOnlyAPublishedBaselineArmsOneEarlyCacheSave() throws {
    var recovery = ResourceCacheRecovery()
    var gap = FleetFixtures.impact(now)
    gap.load.seconds = 0
    var next = FleetFixtures.impact(now + 6)
    next.load.power = try XCTUnwrap(PowerEstimator.estimate(next))
    XCTAssertFalse(recovery.shouldPublish(gap.load))
    XCTAssertFalse(recovery.shouldPublish(next.load))
    recovery.didPublish(gap.load)
    XCTAssertFalse(recovery.shouldPublish(gap.load))
    XCTAssertFalse(recovery.shouldPublish(FleetFixtures.impact(now + 3).load))
    recovery.didPublish(FleetFixtures.impact(now + 3).load)
    XCTAssertTrue(recovery.shouldPublish(next.load))
    // A failed write must not consume recovery.
    XCTAssertTrue(recovery.shouldPublish(next.load))
    recovery.didPublish(next.load)
    XCTAssertFalse(recovery.shouldPublish(next.load))
    recovery.didPublish(gap.load)
    recovery.didPublish(nil)
    XCTAssertFalse(recovery.shouldPublish(next.load))
  }

  func testDesktopGapPreservesTheHostAndNeverReportsZeroWatts() throws {
    var impact = FleetFixtures.impact(now)
    impact.load.seconds = 0
    impact.load.systemCPU = nil
    impact.load.power = nil
    for platform in ["macOS", "Windows", "Linux"] {
      let report = try XCTUnwrap(FleetActivityPresentation.local(impact,platform:platform,disk:false,at:now + 7))
      let panel = try XCTUnwrap(report["power"] as? ObjectMap)
      XCTAssertTrue((panel["source"] as? String)?.contains(PowerPresentation.pairingNote) == true)
      XCTAssertNil(panel["watts"])
      XCTAssertNil(panel["energy"])
      XCTAssertNil(panel["chart"])
      XCTAssertEqual(panel["local"] as? String,"—")
      XCTAssertEqual((report["sample"] as? ObjectMap)?["ageSeconds"] as? Int,7)
      let disk = try XCTUnwrap(FleetActivityPresentation.local(impact,platform:platform,disk:true,at:now))
      XCTAssertNil(disk["power"])
    }
    let old: ObjectMap = ["platform":"Linux","timestamp":now-6,"fresh":true,"ageSeconds":6,
                          "sampleSeconds":12,"systemCPUPercent":23,"physicalBytes":1_000_000]
    let remote = try XCTUnwrap(FleetActivityPresentation.shared(.impactLive,report:old))
    let label = try XCTUnwrap((remote["sample"] as? ObjectMap)?["label"] as? String)
    XCTAssertTrue(label.contains("Power unavailable"))
    XCTAssertFalse(label.contains("paired"))
    XCTAssertNil(remote["power"])
    XCTAssertTrue(FleetActivityPresentation.metricRows(remote).contains {
      $0["title"] as? String == "System CPU" && $0["value"] as? String == "23%"
    })
  }

  private func collect(_ session: DesktopSession, at: Int, seconds: Double) throws {
    let input: ObjectMap = ["sampleSeconds":seconds,"systemCPUPercent":40,
      "physicalBytes":16_000_000_000,"processScopeComplete":true,
      "linkedProcesses":0,"visibleProcesses":3,"processes":[ObjectMap]()]
    _ = try session.project(["now":at,"from":midnight(at),"until":at+1,
      "live":true,"unlimited":true,"collect":true,"cores":8,"impact":input],
      owner:nil,visitor:{ _,_ in })
  }

  func testAReusedReaderDoesNotPutPendingHistoryOrCacheTimingInAnotherProfile() throws {
    let session = DesktopSession()
    let start = midnight(now) + 3600
    try isolated {
      try collect(session,at:start,seconds:60)
      XCTAssertTrue(try Archive().loads(start-60,start+1).isEmpty)
      try isolated {
        try collect(session,at:start+6,seconds:6)
        XCTAssertTrue(try Archive().loads(start-60,start+7).isEmpty)
        XCTAssertEqual(ExecutionSnapshot.read(Impact.self,Impact.file)?.load.t,start+6)
        XCTAssertEqual(ExecutionSnapshot.read(Meter.self,cache)?.updated,start+6)
      }
    }
  }

  func testReadOnlyVisitDoesNotDiscardTheCollectorWindow() throws {
    let session = DesktopSession()
    let start = midnight(now) + 3600
    try isolated {
      try collect(session,at:start,seconds:60)
      try isolated {
        let t = start + 2
        // An archive-only visit requires an existing index.
        _ = try Archive(write:true)
        _ = try session.project(["now":t,"from":midnight(t),"until":t+1,"live":false,
                                 "archiveOnly":true,"cores":8],owner:nil,visitor:{ _,_ in })
        XCTAssertTrue(try Archive().loads(start-60,t+1).isEmpty)
        XCTAssertNil(ExecutionSnapshot.read(Impact.self,Impact.file))
      }
      try collect(session,at:start+6,seconds:6)
      let rows = try Archive().loads(start-60,start+7)
      XCTAssertEqual(rows.count,1)
      XCTAssertEqual(rows.first?.t,start)
      XCTAssertEqual(rows.first?.seconds,60)
      XCTAssertNotNil(rows.first?.power)
    }
  }

  func testDesktopBridgePublishesTheFirstValidPairThenReturnsToNormalCadence() throws {
    try isolated {
      let session = DesktopSession()
      let start = midnight(now) + 3600
      func poll(_ offset: Int, seconds: Double) throws -> Impact {
        try collect(session,at:start+offset,seconds:seconds)
        return try XCTUnwrap(ExecutionSnapshot.read(Impact.self,Impact.file))
      }
      let baseline = try poll(0,seconds:0)
      XCTAssertEqual(baseline.load.t,start)
      XCTAssertNil(baseline.load.power)
      let recovered = try poll(6,seconds:6)
      XCTAssertEqual(recovered.load.t,start+6)
      XCTAssertTrue(recovered.load.power?.valid == true)
      XCTAssertEqual(ExecutionSnapshot.read(Meter.self,cache)?.updated,recovered.load.t)
      XCTAssertEqual(try poll(12,seconds:6).load.t,start+6)
      XCTAssertEqual(try poll(21,seconds:9).load.t,start+21)
    }
  }

  func testFleetExplainsMissingLocalPowerAndCountsOnlyCurrentHosts() throws {
    try isolated {
      let absent = PowerCommand.localFleet(now:now)
      XCTAssertEqual(absent["source"] as? String,"unavailable")
      XCTAssertNotNil(absent["reason"])
      XCTAssertNil(absent["asOf"])
      XCTAssertNil(absent["ageSeconds"])
      let peer = FleetPeer(host:"studio",windows:false,models:false)
      try FleetHub.add(peer)
      var report = FleetFixtures.report("studio",now-2)
      report.power = PowerSample(systemW:45,source:.modeled,partial:true)
      try FleetHub.save(report,for:peer)
      var local = FleetFixtures.impact(now-7)
      local.load.seconds = 0
      local.load.systemCPU = nil
      try write(local)
      let args = ["power","--fleet","--json"]
      let result = try EngineRouter.query(args,now:now)
      let hosts = try XCTUnwrap(result["hosts"] as? [ObjectMap])
      let row = try XCTUnwrap(hosts.first)
      XCTAssertEqual(row["source"] as? String,"unavailable")
      XCTAssertEqual(row["observationSource"] as? String,"cache")
      XCTAssertEqual(row["asOf"] as? Int,now-7)
      XCTAssertEqual(row["ageSeconds"] as? Int,7)
      XCTAssertEqual(row["sampleSeconds"] as? Double,0)
      XCTAssertEqual(row["fresh"] as? Bool,false)
      XCTAssertTrue(try XCTUnwrap(row["reason"] as? String).contains("paired"))
      XCTAssertNil(row["systemW"])
      XCTAssertEqual(result["systemW"] as? Double,45)
      XCTAssertEqual(result["reporting"] as? Int,1)
      XCTAssertEqual(result["partial"] as? Bool,true)
      XCTAssertTrue(PowerCommand.text(result).contains("paired"))
      let plugin = try AgentTools.call("power",["fleet":true],now:now)
      let localPlugin = try XCTUnwrap((plugin["hosts"] as? [ObjectMap])?.first)
      XCTAssertEqual(localPlugin["reason"] as? String,PowerPresentation.pairingNote)
      XCTAssertNil(localPlugin["systemW"])
      XCTAssertEqual(plugin["systemW"] as? Double,45)
      XCTAssertThrowsError(try EngineRouter.query(["power","--json"],now:now))
      local = FleetFixtures.impact(now)
      local.load.power = PowerSample(systemW:97,source:.modeled,partial:true)
      try write(local)
      let good = try EngineRouter.query(args,now:now)
      XCTAssertEqual(good["systemW"] as? Double,142)
      XCTAssertEqual(good["reporting"] as? Int,2)
      XCTAssertNil(good["aiW"])
      let stale = try EngineRouter.query(args,now:now+91)
      let old = try XCTUnwrap((stale["hosts"] as? [ObjectMap])?.first)
      XCTAssertEqual(old["ageSeconds"] as? Int,91)
      XCTAssertTrue(try XCTUnwrap(old["reason"] as? String).contains("stale"))
      XCTAssertNil(old["systemW"])
      XCTAssertEqual(stale["systemW"] as? Double,45)
      let expired = try EngineRouter.query(args,now:now+151)
      XCTAssertEqual(expired["reporting"] as? Int,0)
      XCTAssertNil(expired["systemW"])
      report.power = nil
      let unavailable = PowerCommand.current(report,now:now,route:"ssh",paused:false)
      XCTAssertEqual(unavailable["ageSeconds"] as? Int,2)
      XCTAssertNil(unavailable["systemW"])
      let selected = PowerCommand.text(unavailable)
      XCTAssertTrue(selected.contains("studio"))
      XCTAssertTrue(selected.contains("old"))
      XCTAssertTrue(selected.contains("unavailable"))
      XCTAssertTrue(selected.contains("0.9.0"))
      XCTAssertTrue(PowerCommand.text(PowerCommand.combined([unavailable],now:now)).contains(selected))
    }
  }

  func testValidationClockSkewAndHeadlessFallbackRemainDistinct() throws {
    try isolated {
      var invalid = FleetFixtures.impact(now)
      invalid.load.power = PowerSample(systemW:1,source:.modeled,localW:2,clientW:0)
      try write(invalid)
      let bad = PowerCommand.localFleet(now:now)
      XCTAssertTrue(try XCTUnwrap(bad["reason"] as? String).contains("validation"))
      XCTAssertNil(bad["systemW"])
      let future = PowerCommand.localFleet(now:now-6)
      XCTAssertEqual(future["asOf"] as? Int,now)
      XCTAssertTrue(try XCTUnwrap(future["reason"] as? String).contains("ahead"))
      var old = FleetFixtures.impact(now-91)
      old.load.power = PowerSample(systemW:60,source:.modeled,partial:true)
      try write(old)
      var watcher = FleetFixtures.impact(now-2)
      watcher.load.power = PowerSample(systemW:41,source:.modeled,partial:true)
      try HeadlessSample(watcher,meter:nil,partial:false).save(now:now)
      let row = PowerCommand.localFleet(now:now)
      XCTAssertEqual(row["source"] as? String,"history")
      XCTAssertEqual(row["systemW"] as? Double,41)
      XCTAssertEqual(row["ageSeconds"] as? Int,2)
      let fresh = FleetFixtures.impact(now-1)
      try write(fresh)
      let legacy = PowerCommand.localFleet(now:now)
      XCTAssertEqual(legacy["observationSource"] as? String,"cache")
      XCTAssertEqual(legacy["ageSeconds"] as? Int,1)
      XCTAssertNil(legacy["systemW"],"A fresh dashboard observation keeps precedence over a watcher")
      XCTAssertNotNil(legacy["reason"])
    }
  }
}
