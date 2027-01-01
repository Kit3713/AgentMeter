import Foundation
import XCTest
@testable import AgentMeterEngine

final class AIObserverCoverageTests:XCTestCase {
  private typealias Row = ObjectMap
  private let now = 1_800_000_000

  private func sensor(_ id:String,in report:Row) throws -> Row {
    let coverage = try XCTUnwrap(report["observerCoverage"] as? Row)
    let rows = try XCTUnwrap(coverage["rows"] as? [Row])
    XCTAssertEqual(rows.compactMap { $0["sensor"] as? String },
                   ["process-tree","tcp","configuration","os-events","hooks","destination-flows"])
    XCTAssertFalse(rows.contains { $0["mode"] as? String == "continuous" })
    return try XCTUnwrap(rows.first { $0["sensor"] as? String == id })
  }

  private func checkPublic(_ report:Row) throws {
    let coverage = try XCTUnwrap(report["observerCoverage"] as? Row)
    let raw = String(decoding:try JSONSerialization.data(withJSONObject:coverage),as:UTF8.self)
    for hidden in ["private-", "codex","claude","passcode","processes\":","tcpChecked","address\":",
                   "pid\":","application\":","activity\":","detections\":"] {
      XCTAssertFalse(raw.contains(hidden),hidden)
    }
  }

  func testSavedProcessSampleAndCapabilitiesStaySeparateFromHealthAndPrivacy() throws {
    try StorageDevices.$offline.withValue(true) {
      try FleetFixtures.isolated {
        let empty = try EngineRouter.query(["doctor","--json"],now:now)
        XCTAssertEqual(try sensor("process-tree",in:empty)["state"] as? String,"unavailable")
        XCTAssertNil(try sensor("process-tree",in:empty)["ageSeconds"])
        XCTAssertEqual(try sensor("hooks",in:empty)["state"] as? String,"off")
        for id in ["os-events","destination-flows"] {
          XCTAssertEqual(try sensor(id,in:empty)["state"] as? String,"unavailable")
        }
        var impact = FleetFixtures.impact(now-21)
        impact.includeChildren = true
        impact.load.processScopeComplete = true
        try JSONEncoder().encode(impact).write(to:Impact.file)
        let result = try EngineRouter.query(["doctor","--json"],now:now)
        let panel = try XCTUnwrap(result["display"] as? Row)
        for entry in [result,panel,try XCTUnwrap(result["privacy"] as? Row)] {
          let tree = try sensor("process-tree",in:entry)
          XCTAssertEqual(tree["state"] as? String,"available")
          XCTAssertEqual(tree["mode"] as? String,"snapshot")
          XCTAssertEqual(tree["ageSeconds"] as? Int,21)
          XCTAssertEqual(try sensor("tcp",in:entry)["state"] as? String,"unknown")
          XCTAssertEqual(try sensor("configuration",in:entry)["state"] as? String,"unknown")
          try checkPublic(entry)
        }
        let rows = try XCTUnwrap(panel["rows"] as? [Row])
        XCTAssertEqual(rows.filter { ($0["id"] as? String)?.hasPrefix("observer-") == true }.count,6)
        XCTAssertTrue(DeveloperDiagnostics.text(result).contains("Process tree"))
        let plugin = try AgentTools.call("developer_checks",[:],now:now)
        XCTAssertNil(plugin["privacy"])
        try checkPublic(XCTUnwrap(plugin["display"] as? Row))
        XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
      }
    }
  }

  func testZeroTCPFlagsAreAValidSnapshotAndAgeFromTheirOwnObservation() throws {
    var evidence = AIPrivacyEvidence()
    evidence.networkAt = now-5
    evidence.observedAt = now-46
    evidence.activity["codex"] = .init(processes:2,children:0,tcp:0,tcpChecked:2)
    evidence.settings = ["codex":["status":"empty"],"claude":["status":"unavailable"]]
    func checked(_ at:Int) throws -> Row {
      let validated = try XCTUnwrap(AIPrivacyEvidence.checked(evidence.json,platform:"Linux",now:now))
      return ["observerCoverage":AIObserverCoverage(sample:.dashboard,observedAt:now-46,asOf:now,
        now:at,historical:at>now+90,review:validated).json]
    }
    let fresh = try checked(now)
    XCTAssertEqual(try sensor("tcp",in:fresh)["state"] as? String,"available")
    XCTAssertEqual(try sensor("tcp",in:fresh)["ageSeconds"] as? Int,5)
    XCTAssertEqual(try sensor("configuration",in:fresh)["state"] as? String,"partial")
    try checkPublic(fresh)
    evidence.activity["codex"]?.tcpPartial = true
    let later = try checked(now+100)
    XCTAssertEqual(try sensor("tcp",in:later)["state"] as? String,"partial")
    XCTAssertEqual(try sensor("tcp",in:later)["historical"] as? Bool,true)
    XCTAssertEqual(try sensor("tcp",in:later)["ageSeconds"] as? Int,105)
    XCTAssertEqual(try sensor("process-tree",in:later)["ageSeconds"] as? Int,146)
  }

  func testHeadlessReceiptLegacyFallbackAndNoPrivateOrControllerSubstitution() throws {
    try StorageDevices.$offline.withValue(true) {
      try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
        try FleetDetailFixture.matchReporterPlatform(target,now:now)
        let live = try FleetControlCommand.Options(["inspect","studio","doctor","--source","live"])
        let cached = try FleetControlCommand.Options(["inspect","studio","doctor","--source","cached"])
        try JSONEncoder().encode(FleetFixtures.impact(now)).write(to:Impact.file)
        XCTAssertThrowsError(try FleetTools.inspect(live,now:now,transport:send))
        try EngineContext.$active.withValue(reporter) {
          _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights,ai-privacy",
                                           "--hours","1","--apply"],now:now)
          var sample = FleetFixtures.impact(now-25)
          sample.includeChildren = false
          try HeadlessSample(sample,meter:nil,partial:false).save(now:now)
          let folder = home.appendingPathComponent(".codex")
          try fm.createDirectory(at:folder,withIntermediateDirectories:true)
          try Data("sandbox_mode = \"read-only\"\n".utf8).write(to:folder.appendingPathComponent("config.toml"))
        }
        let detail = try FleetTools.inspect(live,now:now+1,includePrivacy:true,transport:send)
        let panel = try XCTUnwrap((detail["display"] as? Row)?["doctor"] as? Row)
        XCTAssertEqual(try sensor("configuration",in:panel)["state"] as? String,"available")
        try checkPublic(panel)
        let saved = try FleetTools.inspect(cached,now:now+10)
        let sample = try sensor("process-tree",in:saved)
        XCTAssertEqual(sample["ageSeconds"] as? Int,35)
        XCTAssertEqual(sample["state"] as? String,"partial")
        XCTAssertTrue((sample["note"] as? String)?.contains("headless") == true)
        XCTAssertEqual(try sensor("configuration",in:saved)["state"] as? String,"unknown")
        XCTAssertNil(saved["aiPrivacy"])
        let binding = try FleetTools.Binding("studio",expected:target)
        let receipt = try FleetToolCache.read(binding,query:FleetToolQuery(name:.doctor),now:now+10)
        XCTAssertEqual(receipt.observerSample,.headlessPartial)
        let data = try XCTUnwrap(JSONSerialization.jsonObject(with:receipt.data) as? Row)
        XCTAssertNil(data["observerCoverage"])
        XCTAssertNil((data["doctor"] as? Row)?["observerSample"])
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(receipt)) as? Row)
        legacy["observerSample"] = nil
        func decode() throws -> FleetInspection {
          try JSONDecoder().decode(FleetInspection.self,from:JSONSerialization.data(withJSONObject:legacy))
        }
        let old = try decode().result(binding:binding,source:"cached",now:now+15)
        XCTAssertEqual(try sensor("process-tree",in:old)["state"] as? String,"unknown")
        XCTAssertEqual(try sensor("hooks",in:old)["state"] as? String,"unknown")
        legacy["observerSample"] = "private-label"
        XCTAssertThrowsError(try decode())
        legacy["observerSample"] = "unavailable"
        XCTAssertThrowsError(try decode().result(binding:binding,source:"cached",now:now+15))
        let flags = ["doctor","--privacy","--machine","studio","--json"]
        let selected = try EngineRouter.query(flags,now:now+15)
        XCTAssertEqual(try sensor("process-tree",in:selected)["ageSeconds"] as? Int,40)
        XCTAssertTrue(DeveloperDiagnostics.text(selected).contains("Observation coverage"))
        let historical = try EngineRouter.query(flags,now:now+180)
        XCTAssertEqual(try sensor("process-tree",in:historical)["historical"] as? Bool,true)
        let expired = try EngineRouter.query(flags,now:now+901)
        XCTAssertEqual(expired["source"] as? String,"shared")
        XCTAssertEqual(try sensor("process-tree",in:expired)["state"] as? String,"unknown")
        XCTAssertNil(try sensor("process-tree",in:expired)["observedAt"])
      }
    }
  }
}
