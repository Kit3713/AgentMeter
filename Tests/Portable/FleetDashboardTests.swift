import Foundation
import XCTest
@testable import AgentMeterEngine

/// Every file belongs to a disposable profile. The dashboard itself never
/// polls a peer, runs a collector, or requests managed detail.
final class FleetDashboardTests:XCTestCase {
  let now = 1_800_000_000
  typealias Options = FleetControlCommand.Options

  private func machines(_ flags:[String] = [], after:Int = 0) throws -> [ObjectMap] {
    let result = try EngineRouter.query(["manage","list","--dashboard","--json"]+flags,now:now+after)
    let data = try JSONSerialization.data(withJSONObject:result)
    XCTAssertLessThan(data.count,EngineBridge.outputLimit)
    let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? ObjectMap)
    let rows = try XCTUnwrap(decoded["dashboard"] as? [ObjectMap])
    XCTAssertEqual(rows.first?["host"] as? String,"@local")
    XCTAssertEqual(rows.first?["local"] as? Bool,true)
    XCTAssertNil(rows.first?["sharedReport"])
    return Array(rows.dropFirst())
  }
  private func page(_ machine:ObjectMap,_ key:String) throws -> ObjectMap {
    let pages = try XCTUnwrap(machine["pages"] as? ObjectMap)
    return try XCTUnwrap(pages[key] as? ObjectMap)
  }
  private func save(_ report:MachineReport, in folder:URL) throws {
    XCTAssertTrue(report.valid)
    try HubRole.write(JSONEncoder().encode(report),folder.appendingPathComponent(report.id+MachineReport.suffix))
  }

  func testAlertVersionSupportDoesNotInferUnknownOrPreviewVersions() {
    for version:String? in [nil,"","old","0.9.4","0.9.7-beta.2","0.10","v1.0.0"] {
      let result = FleetDashboard.alertSupport(version:version)
      XCTAssertFalse(result.manual)
      XCTAssertFalse(result.background)
    }
    for version in ["0.9.5","0.9.6"] {
      let result = FleetDashboard.alertSupport(version:version)
      XCTAssertTrue(result.manual)
      XCTAssertFalse(result.background)
    }
    for version in ["0.9.7","0.9.10","0.10.0","1.0.0"] {
      let result = FleetDashboard.alertSupport(version:version)
      XCTAssertTrue(result.manual)
      XCTAssertTrue(result.background)
    }
  }

  func testDefaultQueriesCoverEverySectionWithoutActionsOrSampling() throws {
    let expected = ["Activity/Agents":"insights","Activity/Execution tree":"insights",
                    "Usage/History":"insights","Usage/Analytics":"insights","Usage/Quotas":"insights",
                    "Usage/Costs":"costs","Performance/Performance":"insights","Storage/Overview":"storage",
                    "Storage/Live I/O":"insights","Local AI/Overview":"costs","Local AI/Model lab":"insights",
                    "Diagnostics/Overview":"insights","Diagnostics/Incidents":"insights","Settings/Settings":"insights"]
    var map = [String:String]()
    for name in FleetDashboard.primary {
      let query = FleetDashboard.query(name)
      let title = name.titles.area + "/" + name.titles.page
      map[title] = query.permission.rawValue
      XCTAssertTrue(query.valid(at:now))
      XCTAssertFalse(query.liveOnly)
      XCTAssertEqual(query.requiredScopes,[query.permission])
      XCTAssertFalse(query.arguments.contains("--sample"))
      XCTAssertFalse(query.arguments.contains("--plan-windows"))
      let args = ["inspect","studio"] + query.arguments + ["--source","live","--expected-id",FleetFixtures.north]
      XCTAssertEqual(try FleetToolQuery(Options(args),now:now),query)
    }
    XCTAssertEqual(map,expected)
    try FleetFixtures.isolated {
      XCTAssertTrue(try machines().isEmpty)
      XCTAssertNil(try FleetControlCommand.run(["list"],now:now)["dashboard"])
      for flags in [["--dashboard","--dashboard"],["--dashboard","--apply"],["--dashboard","extra"]] {
        XCTAssertThrowsError(try FleetControlCommand.run(["list"]+flags,now:now))
      }
      XCTAssertThrowsError(try FleetControlCommand.run(["list","--selected","lab"],now:now))
      XCTAssertThrowsError(try machines(["--selected","../invalid"]))
      XCTAssertThrowsError(try machines(["--selected","studio","--host","other"]))
      // A lightweight card still requires validation of the full input file.
      var invalid = FleetFixtures.report("invalid",now)
      invalid.readings = ["agents":[FleetReading(tool:"Codex",values:["unknown":1])]]
      try HubRole.write(JSONEncoder().encode(invalid),MachineReport.direct.appendingPathComponent("invalid.agentmeter.json"))
      XCTAssertTrue(try machines().isEmpty)
      XCTAssertTrue(try machines(["--selected","invalid"]).isEmpty)
      XCTAssertFalse(fm.fileExists(atPath:FleetPolicy.file.path))
      XCTAssertFalse(fm.fileExists(atPath:FleetToolCache.file.path))
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
    }
  }

  func testRosterOnlyExpandsTheExplicitlySelectedMachine() throws {
    try FleetFixtures.isolated {
      for i in 0..<64 {
        var report = FleetFixtures.report("test-\(i)",now-30,id:nil)
        report.history = (0..<60).reversed().map { [now-30-$0*60,40,10_000,18,-1] }
        try save(report,in:MachineReport.direct)
      }
      let cards = try machines()
      XCTAssertEqual(cards.count,64)
      XCTAssertTrue(cards.allSatisfy { $0["pages"] == nil && $0["sharedReport"] == nil && $0["metrics"] == nil })
      XCTAssertLessThan(try JSONSerialization.data(withJSONObject:cards).count,65_536)
      let selection = try machines(["--selected","TEST-63"])
      XCTAssertEqual(selection.count,64)
      let expanded = selection.filter { $0["pages"] != nil }
      XCTAssertEqual(expanded.count,1)
      let row = try XCTUnwrap(expanded.first)
      XCTAssertEqual(row["host"] as? String,"test-63")
      XCTAssertEqual((row["pages"] as? ObjectMap)?.count,15)
      let choices = try XCTUnwrap(page(row,"Usage/History")["choices"] as? [ObjectMap])
      let scopes = Dictionary(uniqueKeysWithValues:choices.map {
        ($0["tool"] as? String ?? "",$0["permission"] as? String ?? "")
      })
      XCTAssertEqual(scopes["query"],"insights")
      XCTAssertEqual(scopes["query costs"],"costs")
      XCTAssertEqual(try machines(["--host","test-63"]).first?["selectionKey"] as? String,
                     row["selectionKey"] as? String)
      XCTAssertTrue(try machines(["--selected","missing"]).allSatisfy { $0["pages"] == nil })
    }
  }

  func testHeadlessDirectReportIsUsefulWithoutEnrollmentOrLocalData() throws {
    try FleetFixtures.isolated {
      let peer = FleetPeer(host:"studio",windows:false,models:false)
      try FleetHub.add(peer)
      var report = FleetFixtures.report("studio",now-30,id:nil)
      report.agentMeterVersion = nil
      report.readings = [
        "agents":[FleetReading(tool:"Claude",model:"private-model",values:["total":481,"running":1,
                                 "remainingPct":99],account:"PABCDEF")],
        "quotas":[FleetReading(tool:"Codex",values:["sourceIndex":0,"observed":Double(now-37),
           "reset":Double(now+3000),"minutes":300,"usedPct":25,"remainingPct":75],account:"CX")],
        "usage":[FleetReading(tool:"Codex",values:["total":10,"cached":5,"output":1,"input":4],
                                 account:"PABCDEF",cacheKnown:1,records:1)]
      ]
      report.history = [[now-120,30,1024,0,-1],report.point]
      try FleetTimeline.record(.init(items:[FleetFixtures.report("studio",now-300,id:nil)],
                                     connections:["studio":"folder"]),now:now)
      try save(report,in:MachineReport.direct)
      // A different local reading must never patch a missing remote field.
      var local = FleetFixtures.impact(now)
      local.load.diskWrite = 989_123_457
      try JSONEncoder().encode(local).write(to:Impact.file)
      let machine = try XCTUnwrap(machines(["--selected","studio"]).first)
      XCTAssertEqual(machine["mode"] as? String,"report")
      XCTAssertEqual(machine["connection"] as? String,"ssh")
      XCTAssertEqual(machine["ageSeconds"] as? Int,30)
      XCTAssertEqual(machine["fresh"] as? Bool,true)
      XCTAssertEqual(machine["enrolled"] as? Bool,false)
      XCTAssertEqual(machine["controlRoute"] as? Bool,false)
      XCTAssertTrue(machine["machineID"] is NSNull)
      let safe = try XCTUnwrap(machine["sharedReport"] as? ObjectMap)
      XCTAssertEqual(safe["platform"] as? String,"Linux")
      XCTAssertEqual(safe["totalTokens"] as? Int,10)
      XCTAssertEqual(safe["writeBytesPerSecond"] as? Int,30)
      XCTAssertNil(safe["diskWriteBytesPerSecond"])
      XCTAssertEqual((safe["history"] as? [[Int]])?.count,2)
      let readings = try XCTUnwrap(safe["readings"] as? [String:[ObjectMap]])
      XCTAssertEqual(readings["usage"]?.first?["cacheKnown"] as? Int,1)
      XCTAssertNil((readings["agents"]?.first?["values"] as? ObjectMap)?["remainingPct"])
      XCTAssertEqual(readings["quotas"]?.count,1)
      let pages = try XCTUnwrap(machine["pages"] as? [String:ObjectMap])
      XCTAssertEqual(pages.count,15)
      XCTAssertTrue(pages.values.allSatisfy { $0["automatic"] as? Bool == false && $0["access"] as? String == "blocked" })
      XCTAssertFalse(try XCTUnwrap(pages["Storage/Overview"]?["rows"] as? [ObjectMap]).isEmpty)
      let wire = String(decoding:try JSONSerialization.data(withJSONObject:machine),as:UTF8.self)
      for forbidden in ["private-model","PABCDEF","989123457","private-note","private-name",home.path] {
        XCTAssertFalse(wire.contains(forbidden),forbidden)
      }
      let expired = try XCTUnwrap(machines(["--selected","studio"],after:121).first)
      XCTAssertEqual(expired["state"] as? String,"stale")
      XCTAssertEqual(expired["fresh"] as? Bool,false)
      let old = try XCTUnwrap(expired["sharedReport"] as? ObjectMap)
      XCTAssertEqual((old["readings"] as? [String:[ObjectMap]])?["quotas"]?.count,0)
      XCTAssertEqual(old["writeBytesPerSecond"] as? Int,30)
      XCTAssertFalse(fm.fileExists(atPath:FleetToolCache.file.path))
    }
  }

  func testFoldersHubsDeduplicationOfflineAndClockSkew() throws {
    try FleetFixtures.isolated {
      let folder = home.appendingPathComponent("shared")
      let context = EngineContext(home:home,support:support,sources:Source.defaults,fleetFolder:folder,quotasOnly:true)
      try EngineContext.$active.withValue(context) {
        let hub = FleetPeer(host:"relay",windows:false,models:false,hub:true)
        try FleetHub.add(hub)
        let hubOnly = FleetFixtures.report("lab",now-50,id:FleetFixtures.south)
        let mirror = FleetFixtures.report("mirror",now-12)
        let bundle = FleetBundle(generated:now,machines:[hubOnly,mirror])
        try HubRole.write(JSONEncoder().encode(bundle),HubRole.bundle(hub))
        try save(FleetFixtures.report("folder",now-15),in:folder)
        try save(FleetFixtures.report("old",now-31*86_400,id:nil),in:folder)
        try save(FleetFixtures.report("future",now+90,id:nil),in:folder)
        try FleetHub.add(FleetPeer(host:"offline",windows:false,models:false))
        let rows = try machines(["--selected","future"])
        XCTAssertEqual(rows.compactMap { $0["host"] as? String },["folder","future","lab","offline","old"])
        XCTAssertEqual(rows[0]["connection"] as? String,"folder")
        XCTAssertEqual(rows[1]["state"] as? String,"clock-skew")
        XCTAssertTrue((rows[1]["sharedReport"] as? ObjectMap)?.isEmpty == true)
        XCTAssertEqual(rows[2]["connection"] as? String,"hub:relay")
        XCTAssertEqual(rows[3]["state"] as? String,"missing")
        XCTAssertEqual(rows[4]["state"] as? String,"stale")
        XCTAssertTrue(rows.allSatisfy { $0["mode"] as? String == "report" })
        XCTAssertEqual(try machines(["--host","lab"]).count,1)
        XCTAssertEqual(try machines(["--limit","1"]).count,1)
      }
    }
  }

  func testManagedGrantDenialExpiryOfflineCacheAndReplacement() throws {
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      #if os(Windows)
      throw XCTSkip("The paired reporter fixture uses a Unix controller route.")
      #else
      let peer = FleetPeer(host:"studio",windows:false,models:false)
      var source = MachineReport(name:peer.id,platform:FleetInspection.platformName,sample:FleetFixtures.impact(now))
      source.machineID = target
      source.tools = [FleetTool(id:"Codex",input:100)]
      try save(source,in:MachineReport.direct)
      func row(_ elapsed:Int = 0) throws -> ObjectMap {
        try XCTUnwrap(machines(["--selected",peer.id],after:elapsed).first)
      }
      func settings(_ elapsed:Int = 0) throws -> ObjectMap { try page(row(elapsed),"Settings/Settings") }
      let request = ["inspect",peer.id,"settings","--expected-id",target]
      let initial = try row()
      XCTAssertEqual(initial["mode"] as? String,"managed")
      XCTAssertEqual(initial["canPreview"] as? Bool,false)
      XCTAssertEqual(try settings()["access"] as? String,"unknown")
      XCTAssertEqual(try settings()["automatic"] as? Bool,true)
      // History and usage grants do not grant any new dashboard tool.
      XCTAssertThrowsError(try FleetTools.inspect(Options(request+["--source","live"]),now:now,transport:send))
      XCTAssertEqual(try settings()["access"] as? String,"denied")
      XCTAssertEqual(try settings()["automatic"] as? Bool,false)
      try EngineContext.$active.withValue(reporter) {
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights",
                                          "--hours","1","--apply"],now:now)
        var policy = try XCTUnwrap(FleetPolicy.load())
        policy.pollSeconds = 180
        try policy.save()
      }
      let selected = try FleetTools.inspect(Options(request+["--source","live"]),now:now,transport:send)
      XCTAssertEqual(selected["pollSeconds"] as? Int,180)
      XCTAssertEqual(try FleetPolicy.load()?.pollSeconds,60)
      XCTAssertEqual(try settings()["access"] as? String,"authorized")
      XCTAssertEqual(try settings(180)["automatic"] as? Bool,false)
      let cached = try FleetTools.inspect(Options(request),now:now+180,transport:{ _,_ in
        XCTFail("Cached selection must remain offline")
        throw FleetTools.invalid
      })
      XCTAssertEqual((cached["fleet"] as? ObjectMap)?["stale"] as? Bool,true)
      XCTAssertEqual(cached["pollSeconds"] as? Int,180)
      XCTAssertEqual(try settings(3600)["access"] as? String,"expired")
      XCTAssertThrowsError(try FleetTools.inspect(Options(request),now:now+3600))
      try FleetHub.pause(peer,true)
      XCTAssertEqual(try settings()["automatic"] as? Bool,false)
      XCTAssertEqual(try row()["fresh"] as? Bool,false)
      try FleetHub.pause(peer,false)
      XCTAssertEqual(try row()["fresh"] as? Bool,true)
      source.agentMeterVersion = "0.7.0"
      try save(source,in:MachineReport.direct)
      XCTAssertEqual(try settings()["automatic"] as? Bool,false)
      source.agentMeterVersion = "0.8.1"
      source.machineID = FleetID.make()
      try save(source,in:MachineReport.direct)
      XCTAssertTrue(try machines().isEmpty)
      _ = try FleetControlCommand.run(["revoke",peer.id,"--apply"],now:now)
      XCTAssertTrue(try machines().isEmpty)
      #endif
    }
  }

  func testAllDashboardPagesCheckTheReporterGrantAndKeepItsIdentity() throws {
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      try StorageDevices.$offline.withValue(true) {
        for granted in [false,true] {
          if granted {
            try EngineContext.$active.withValue(reporter) {
              _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights,storage,costs",
                                                "--hours","1","--apply"],now:now)
            }
          }
          for name in FleetDashboard.primary {
            let query = FleetDashboard.query(name)
            let packet = FleetRequest(kind:.inspect,id:FleetID.make(),actor:actor,target:target,at:now,tool:query)
            let response = try send("restricted",packet)
            if !granted {
              XCTAssertTrue(response.refusedTool(packet,now:now),name.rawValue)
              XCTAssertNil(response.inspection)
              continue
            }
            XCTAssertTrue(response.matches(packet,now:now),name.rawValue)
            let page = try XCTUnwrap(response.inspection)
            XCTAssertEqual(page.target,target)
            XCTAssertEqual(page.actor,actor)
            XCTAssertEqual(page.query,query)
            XCTAssertEqual(page.query.permission,name.permission)
            // A newly created, empty profile can legitimately lack a source.
            // It must never supply the controller's measurements or actions.
            if page.unavailable != nil { XCTAssertTrue(page.data.isEmpty) }
            XCTAssertNil(response.ticket)
          }
        }
        XCTAssertFalse(fm.fileExists(atPath:reporter.support.appendingPathComponent("StorageHealth").path))
      }
    }
  }
}
