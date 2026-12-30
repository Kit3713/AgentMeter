import Foundation
import XCTest
@testable import AgentMeterEngine

/// All inventories and installations are synthetic. No release catalog,
/// hardware discovery, external command or actual SSH channel is used.
final class FleetDoctorTests:XCTestCase {
  typealias Row = ObjectMap
  typealias Options = FleetControlCommand.Options
  let now = 1_800_000_000

  private var noContact:FleetExchange.Transport {
    { _,_ in
      XCTFail("A cached or unsupported inventory must not contact a reporter")
      throw FleetOperator.unavailable
    }
  }

  func testOnlyFixedVersionAndMeasurementFieldsCanCrossTheWire() throws {
    try FleetFixtures.isolated {
      let query = FleetToolQuery(name:.doctor)
      let inventory:Row = ["schema":1,"platform":"Linux","version":"0.9.0","asOf":now,
                           "tools":["claude":"2.1.300","codex":"0.11.1"],
                           "counters":["availableBytes":3_600_000_000,"physicalBytes":8_000_000_000,
                                       "observed":now-20,"systemCPUPercent":62]]
      let wire:Row = ["asOf":now,"doctor":inventory]
      let result = try FleetToolReports.checked(query,wire,at:now)
      XCTAssertEqual((result["doctor"] as? Row)?["tools"] as? [String:String],inventory["tools"] as? [String:String])
      var display = FleetToolDisplay(query:query,result:result)
      let panel = display.render(stale:false,platform:"Linux",at:now)
      XCTAssertNotNil((panel["doctor"] as? Row)?["summary"])
      let rows = try XCTUnwrap(panel["rows"] as? [Row])
      XCTAssertTrue(rows.contains { $0["value"] as? String == "2.1.300" })
      let system = DeveloperSystem(platform:"Linux",architecture:"x86_64",release:"24.04",
                                   distribution:"ubuntu",build:"6.8.0",
                                   drivers:[.init(kind:"nvidia",version:"550.107.02")],cuda:"12.4",fileLimit:1024)
      var detailed = inventory
      detailed["system"] = system.json
      let accepted = try FleetToolReports.checked(query,["asOf":now,"doctor":detailed],at:now)
      XCTAssertEqual(DeveloperSystem.checked((accepted["doctor"] as? Row)?["system"]),system)
      for (key,value) in [("serial","private-serial" as Any),("name","private-device"),("path","private-directory"),
                          ("platform","Windows"),("architecture","private-machine"),
                          ("drivers",[["kind":"nvidia","version":"550.0","path":"private-directory"]]),
                          ("drivers",[["kind":"nvidia","version":"private-version"]])] {
        var altered = system.json
        altered[key] = value
        detailed["system"] = altered
        XCTAssertThrowsError(try FleetToolReports.checked(query,["asOf":now,"doctor":detailed],at:now),key)
      }
      detailed["system"] = DeveloperSystem(platform:"Windows").json
      XCTAssertThrowsError(try FleetToolReports.checked(query,["asOf":now,"doctor":detailed],at:now))
      for (key,value) in [("schema",true as Any),("schema",2),("asOf",now-1),("platform","private-machine"),
                          ("version","0.8.1"),("version","0.9.0-private"),("path","private-command"),
                          ("device",["serial":"private-device"]),("tools",["private-tool":"1.0"]),
                          ("tools",["codex":"/private/path"]),("tools",["claude":"2.1.1 private-name"]),
                          ("counters",["private-machine":7]),("counters",["systemCPUPercent":101]),
                          ("counters",["physicalBytes":5,"availableBytes":6]),("counters",["observed":now-91]),
                          ("counters",["diskAvailable":true]),("rows",[["title":"private-name"]])] {
        var modified = inventory
        modified[key] = value
        XCTAssertThrowsError(try FleetToolReports.checked(query,["asOf":now,"doctor":modified],at:now),key)
      }
      var extra = wire
      extra["display"] = ["title":"private"]
      XCTAssertThrowsError(try FleetToolReports.checked(query,extra,at:now))
    }
  }

  func testDoctorHasNoReporterRefreshInstallerOrFreeformSelectors() throws {
    try FleetFixtures.isolated {
      let base = ["inspect","studio","doctor"]
      let query = try FleetToolQuery(Options(base),now:now)
      XCTAssertEqual(query.requiredScopes,[.insights])
      XCTAssertEqual(query.arguments,["doctor"])
      XCTAssertFalse(query.liveOnly)
      let catalog = try FleetTools.catalog(Options(["tools"]),now:now)
      let tools = try XCTUnwrap(catalog["tools"] as? [Row])
      let entry = try XCTUnwrap(tools.first { $0["name"] as? String == "doctor" })
      XCTAssertEqual(entry["permission"] as? String,"insights")
      XCTAssertEqual(entry["switches"] as? [String],[])
      XCTAssertNil(tools.first { $0["name"] as? String == "update" })
      for flags in [["--refresh"],["--machine","other"],["--sample"],["--version","0.9.0"],
                    ["--sha256","invalid"],["--apply"],["--details"],["--account",FleetID.make()],
                    ["--path","private"],["--tool","private-command"]] {
        XCTAssertThrowsError(try FleetToolQuery(Options(base+flags),now:now),flags.description)
      }
      XCTAssertThrowsError(try FleetToolQuery(Options(["inspect","studio","update"]),now:now))
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
    }
  }

  func testGrantAndInstallationBindHistoricalInventoryUntilExpiryOrRevocation() throws {
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      let base = ["inspect","studio","doctor","--expected-id",target]
      let live = try Options(base+["--source","live"])
      let cached = try Options(base+["--source","cached"])
      XCTAssertThrowsError(try FleetTools.inspect(cached,now:now,transport:noContact))
      XCTAssertThrowsError(try FleetTools.inspect(live,now:now,transport:send))
      try EngineContext.$active.withValue(reporter) {
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights",
                                          "--hours","1","--apply"],now:now)
        var sample = FleetFixtures.impact(now-60)
        sample.load.systemCPU = 71
        sample.load.availableMemory = 456
        try JSONEncoder().encode(sample).write(to:Impact.file)
      }
      let current = try FleetTools.inspect(live,now:now+2) { channel,request in
        XCTAssertEqual(request.tool?.name,.doctor)
        XCTAssertNil(request.tool?.selections)
        let result = try send(channel,request)
        let page = try XCTUnwrap(result.inspection)
        let wire = String(decoding:page.data,as:UTF8.self)
        for forbidden in ["private-","model","display","hostname","command","executable","serial","credential",home.path] {
          XCTAssertFalse(wire.contains(forbidden),forbidden)
        }
        return result
      }
      let info = try XCTUnwrap(current["fleet"] as? Row)
      XCTAssertEqual(info["host"] as? String,"studio")
      XCTAssertEqual(info["machineID"] as? String,target)
      XCTAssertEqual(info["observedAt"] as? Int,now+2)
      XCTAssertEqual(info["resourceObservedAt"] as? Int,now-60)
      XCTAssertEqual(info["resourceAgeSeconds"] as? Int,62 + (info["ageSeconds"] as? Int ?? 0))
      XCTAssertEqual(info["sampledAt"] as? Int,now+2)
      XCTAssertEqual(info["freshUntil"] as? Int,now+31)
      XCTAssertEqual(info["expiresAt"] as? Int,now+3600)
      XCTAssertEqual(info["permission"] as? String,"insights")
      let body = try XCTUnwrap(current["doctor"] as? Row)
      XCTAssertEqual(body["platform"] as? String,FleetInspection.platformName)
      XCTAssertEqual((body["counters"] as? Row)?["systemCPUPercent"] as? Double,71)
      XCTAssertTrue((body["tools"] as? [String:String])?.isEmpty == true)
      let reused = try FleetTools.inspect(cached,now:now+20,transport:noContact)
      XCTAssertEqual((reused["fleet"] as? Row)?["stale"] as? Bool,false)
      for name in ["studio",target] {
        let selected = try DeveloperDiagnostics.observation(machine:name,refresh:false,now:now+20)
        XCTAssertEqual(selected["source"] as? String,"cached")
        XCTAssertEqual(selected["machineID"] as? String,target)
        XCTAssertEqual(selected["freshUntil"] as? Int,now+31)
        XCTAssertEqual(selected["expiresAt"] as? Int,now+3600)
      }
      for delay in [31,180] {
        let saved = try FleetTools.inspect(cached,now:now+delay,transport:noContact)
        XCTAssertEqual((saved["fleet"] as? Row)?["stale"] as? Bool,true)
        let historical = try XCTUnwrap(saved["doctor"] as? Row)
        XCTAssertEqual(historical["asOf"] as? Int,now+2)
        let shared = try DeveloperDiagnostics.observation(machine:target,refresh:false,now:now+delay)
        XCTAssertEqual(shared["source"] as? String,"shared")
        XCTAssertNil((shared["doctor"] as? Row)?["tools"])
        XCTAssertNotNil(shared["requirement"])
      }
      XCTAssertThrowsError(try FleetTools.inspect(cached,now:now+3600,transport:noContact))
      let another = try Options(["inspect","studio","doctor","--expected-id",FleetID.make()])
      XCTAssertThrowsError(try FleetTools.inspect(another,now:now+22,transport:noContact))
      try EngineContext.$active.withValue(reporter) {
        _ = try FleetControlCommand.run(["deny",actor,"--apply"],now:now+23)
      }
      XCTAssertThrowsError(try FleetTools.inspect(live,now:now+23,transport:send))
      XCTAssertThrowsError(try FleetTools.inspect(cached,now:now+24,transport:noContact))
      let fallback = try DeveloperDiagnostics.observation(machine:target,refresh:false,now:now+24)
      XCTAssertEqual(fallback["source"] as? String,"shared")
      XCTAssertNil((fallback["doctor"] as? Row)?["tools"])
      XCTAssertNil(fallback["expiresAt"])
    }
  }

  func testOldReporterAndMismatchedPlatformCannotReplaceTheCache() throws {
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      let peer = try XCTUnwrap(FleetHub.list().first { $0.id == "studio" })
      var old = MachineReport(name:peer.id,platform:FleetInspection.platformName,sample:FleetFixtures.impact(now))
      old.machineID = target
      old.agentMeterVersion = "0.8.1"
      try FleetHub.save(old,for:peer)
      let options = try Options(["inspect","studio","doctor","--source","live"])
      let catalog = try FleetTools.catalog(Options(["tools","studio"]),now:now)
      let item = try XCTUnwrap((catalog["tools"] as? [Row])?.first { $0["name"] as? String == "doctor" })
      XCTAssertEqual(item["access"] as? String,"blocked")
      XCTAssertEqual(item["unsupportedReason"] as? String,FleetTools.doctorRequirement)
      XCTAssertThrowsError(try FleetTools.inspect(options,now:now,transport:noContact))
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      try EngineContext.$active.withValue(reporter) {
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights",
                                          "--hours","1","--apply"],now:now)
      }
      for field in ["platform","version"] {
        XCTAssertThrowsError(try FleetTools.inspect(options,now:now+1) { channel,packet in
          var result = try send(channel,packet)
          let receipt = try XCTUnwrap(result.inspection)
          var wire = try XCTUnwrap(JSONSerialization.jsonObject(with:receipt.data) as? Row)
          var doctor = try XCTUnwrap(wire["doctor"] as? Row)
          doctor[field] = field == "platform" ? (receipt.platform == "Linux" ? "macOS" : "Linux") : "9.9.9"
          wire["doctor"] = doctor
          result.inspection = FleetInspection(actor:actor,target:target,query:receipt.query,grant:receipt.grant,
                                              sampledAt:receipt.sampledAt,expiresAt:receipt.expiresAt,
                                              platform:receipt.platform,version:receipt.version,
                                              data:try JSONSerialization.data(withJSONObject:wire))
          return result
        })
      }
      XCTAssertThrowsError(try FleetTools.inspect(Options(["inspect","studio","doctor"]),now:now+2,transport:noContact))
    }
  }
}
