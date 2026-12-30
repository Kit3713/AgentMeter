import Foundation
import XCTest
@testable import AgentMeterEngine

/// Synthetic timer records in two temporary profiles. All report traffic is
/// routed through the in-memory fixture. Never invoke a system notification.
final class FleetTimerTests:XCTestCase {
  typealias Options = FleetControlCommand.Options
  typealias Row = ObjectMap
  let now = 1_800_000_000
  let due = String(repeating:"1",count:32)
  let beat = String(repeating:"2",count:32)
  let rule = String(repeating:"3",count:32)

  private func rows(_ page:Row) throws -> [Row] { try XCTUnwrap(page["rows"] as? [Row]) }
  private func installed(_ reporter:EngineContext,actor:String,grant:String) throws {
    try EngineContext.$active.withValue(reporter) {
      _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow",grant,
                                       "--hours","1","--apply"],now:now)
    }
  }
  private func seed() throws {
    _ = try TimerStore.change("set",id:due,durationSeconds:10,name:"private-call",now:now-30,apply:true)
    _ = try TimerStore.change("set",id:beat,durationSeconds:90,mode:"heartbeat",name:"private-build",
                              now:now-30,apply:true)
    _ = try TimerStore.change("set",id:rule,durationSeconds:240,mode:"condition",
                              watch:TimerWatch(metric:"system-cpu",above:90),name:"private-sensor",
                              now:now-30,apply:true)
  }
  private var noTransport:FleetExchange.Transport {
    { _,_ in
      XCTFail("A local check contacted a remote machine")
      throw FleetOperator.unavailable
    }
  }

  func testOnlyTypedReadFlagsPassAndTheCatalogNamesBothGrants() throws {
    try FleetFixtures.isolated {
      let catalog = try FleetTools.catalog(Options(["tools"]),now:now)
      let item = try XCTUnwrap((catalog["tools"] as? [Row])?.first { $0["name"] as? String == "timers" })
      XCTAssertEqual(item["area"] as? String,"Activity")
      XCTAssertEqual(item["page"] as? String,"Agents")
      XCTAssertEqual(item["permission"] as? String,"timers")
      XCTAssertEqual((item["switchPermissions"] as? [String:[String]])?["--details"],["timers","insights"])
      let base = ["inspect","studio","timers"]
      let regular = try FleetToolQuery(Options(base),now:now)
      let details = try FleetToolQuery(Options(base+["--details","--timer",beat]),now:now)
      XCTAssertNil(regular.combinedScopes)
      XCTAssertEqual(regular.requiredScopes,[.timers])
      XCTAssertEqual(details.requiredScopes,[.timers,.insights])
      XCTAssertEqual(try FleetToolQuery(Options(["inspect","studio"]+details.arguments),now:now),details)
      for flags in [["--account",beat],["--timer","private-name"],["--timer",beat,"--offset","1"],
                    ["--offset","256"],["--since","1h"],["--sample"],["--name","private-title"],
                    ["--timer",String(beat.prefix(8))],["--apply"],["--heartbeat"],["--watch","waiting"],
                    ["--exec","private-command"],["cancel",beat]] {
        XCTAssertThrowsError(try FleetToolQuery(Options(base+flags),now:now),flags.description)
      }
      XCTAssertFalse(fm.fileExists(atPath:TimerStore.file.path))
    }
  }

  func testReadNeverConsumesAnAlertOrRenewsAHeartbeatAndConditionsNeedInsights() throws {
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      let original = try EngineContext.$active.withValue(reporter) {
        try seed()
        return try Data(contentsOf:TimerStore.file)
      }
      let base = ["inspect","studio","timers","--expected-id",target]
      let live = ["--source","live"]
      let regular = try Options(base+live)
      let details = try Options(base+live+["--details"])
      try installed(reporter,actor:actor,grant:"insights")
      XCTAssertThrowsError(try FleetTools.inspect(regular,now:now,transport:send))
      try installed(reporter,actor:actor,grant:"timers")
      let report = try FleetTools.inspect(regular,now:now+1,transport:send)
      XCTAssertEqual(report["includesConditions"] as? Bool,false)
      XCTAssertTrue((report["scopeNote"] as? String)?.contains("insights") == true)
      XCTAssertEqual(try rows(report).compactMap { $0["id"] as? String },[due,beat])
      XCTAssertEqual(try rows(report)[0]["alert"] as? Bool,true)
      XCTAssertEqual(try rows(report)[1]["checkedAt"] as? Int,now-30)
      XCTAssertEqual(try rows(report)[1]["deadline"] as? Int,now+60)
      XCTAssertEqual((report["fleet"] as? Row)?["permission"] as? String,"timers")
      XCTAssertNil((report["fleet"] as? Row)?["permissions"])
      let hidden = try FleetTools.inspect(Options(base+live+["--timer",rule]),now:now+2,transport:send)
      XCTAssertTrue(try rows(hidden).isEmpty)
      XCTAssertEqual((hidden["summary"] as? Row)?["active"] as? Int,0)
      XCTAssertNotNil(hidden["scopeNote"])
      XCTAssertThrowsError(try FleetTools.inspect(details,now:now+3,transport:send))
      try installed(reporter,actor:actor,grant:"timers,insights")
      let conditions = try FleetTools.inspect(details,now:now+4) { alias,request in
        let receipt = try send(alias,request)
        let response = try XCTUnwrap(receipt.inspection)
        XCTAssertEqual(response.permissions,["timers","insights"])
        var wrong = response
        wrong.permissions = nil
        XCTAssertFalse(wrong.valid(at:self.now+4))
        let wire = String(decoding:response.data,as:UTF8.self)
        for label in ["private-","name","command","path","metrics","scopeNote","executable"] {
          XCTAssertFalse(wire.contains(label),label)
        }
        return receipt
      }
      XCTAssertEqual(conditions["includesConditions"] as? Bool,true)
      XCTAssertEqual((conditions["fleet"] as? Row)?["permissions"] as? [String],["timers","insights"])
      let watch = try XCTUnwrap(try rows(conditions).first { $0["id"] as? String == rule })
      XCTAssertEqual((watch["watch"] as? Row)?["metric"] as? String,"system-cpu")
      XCTAssertEqual((watch["watch"] as? Row)?["above"] as? Double,90)
      XCTAssertFalse(String(describing:conditions).contains("private-"))
      let tools = try FleetTools.catalog(Options(["tools","studio"]),now:now+5)
      for scope in ["insights","timers"] {
        let entry = try XCTUnwrap((tools["tools"] as? [Row])?.first { $0["permission"] as? String == scope })
        XCTAssertEqual(entry["access"] as? String,"authorized")
        XCTAssertEqual(entry["expiresAt"] as? Int,now+3600)
      }
      XCTAssertFalse(fm.fileExists(atPath:TimerStore.file.path))
      try EngineContext.$active.withValue(reporter) {
        XCTAssertEqual(try Data(contentsOf:TimerStore.file),original)
        XCTAssertTrue(TimerStore.collect(now:now+6).contains { $0.id == due })
        XCTAssertFalse(TimerStore.collect(now:now+7).contains { $0.id == due })
      }
    }
  }

  func testClockDeadlineOfflineAndWithdrawnSnapshotNeverInventAnAlert() throws {
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      try installed(reporter,actor:actor,grant:"timers")
      try EngineContext.$active.withValue(reporter) { try seed() }
      let base = ["inspect","studio","timers","--timer",beat,"--expected-id",target]
      let live = try Options(base+["--source","live"])
      let cached = try Options(base)
      let first = try FleetTools.inspect(live,now:now,transport:send)
      XCTAssertEqual((first["fleet"] as? Row)?["freshUntil"] as? Int,now+60)
      XCTAssertEqual(try rows(first).count,1)
      let active = try FleetTools.inspect(cached,now:now+15,transport:noTransport)
      XCTAssertEqual(try rows(active).first?["remainingSeconds"] as? Int,45)
      for age in [60,200] {
        let historical = try FleetTools.inspect(cached,now:now+age,transport:noTransport)
        XCTAssertEqual((historical["fleet"] as? Row)?["stale"] as? Bool,true)
        XCTAssertNil(try rows(historical).first?["remainingSeconds"])
        XCTAssertEqual(try rows(historical).first?["alert"] as? Bool,false)
        XCTAssertEqual(try rows(historical).first?["state"] as? String,"active")
      }
      XCTAssertThrowsError(try FleetTools.inspect(cached,now:now+3600,transport:noTransport))
      try FleetDetailFixture.matchReporterPlatform(target,now:now+201)
      try EngineContext.$active.withValue(reporter) {
        _ = try FleetControlCommand.run(["deny",actor,"--apply"],now:now+201)
      }
      XCTAssertThrowsError(try FleetTools.inspect(live,now:now+201,transport:send))
      XCTAssertThrowsError(try FleetTools.inspect(cached,now:now+201,transport:noTransport))
    }
  }

  func testTamperedRowsTotalsOrderingAndOutOfScopeConditionsAreRejected() throws {
    try FleetFixtures.isolated {
      try seed()
      let key = [UInt8](repeating:35,count:32)
      let ordinary = FleetToolQuery(name:.timers)
      let okay = try FleetToolReports.export(ordinary,now:now,key:key)
      XCTAssertNoThrow(try FleetToolReports.checked(ordinary,okay,at:now))
      let original = try rows(okay)
      for (field,value) in ["id":"private-id","name":"private-name","action":"apply","state":"active",
                            "durationSeconds":0,"generation":false,"deadline":now+500,
                            "remainingSeconds":-1,"checkedAt":now+1,"alert":false] as Row {
        var changed = original
        changed[0][field] = value
        var wire = okay
        wire["rows"] = changed
        XCTAssertThrowsError(try FleetToolReports.checked(ordinary,wire,at:now),field)
      }
      for (key,value) in ["summary":["active":true],"matches":42,"asOf":now+1,"metrics":[["name":"bad"]],
                          "rows":[original[1],original[0]]] as Row {
        var wire = okay
        wire[key] = value
        XCTAssertThrowsError(try FleetToolReports.checked(ordinary,wire,at:now),key)
      }
      let detailed = try FleetToolQuery(Options(["inspect","studio","timers","--details"]),now:now)
      let full = try FleetToolReports.export(detailed,now:now,key:key)
      var unauthorized = full
      unauthorized["selections"] = nil
      XCTAssertThrowsError(try FleetToolReports.checked(ordinary,unauthorized,at:now))
      let one = try FleetToolQuery(Options(["inspect","studio","timers","--limit","1"]),now:now)
      let first = try FleetToolReports.export(one,now:now,key:key)
      XCTAssertEqual(try rows(first).first?["id"] as? String,due)
      XCTAssertEqual(first["truncated"] as? Bool,true)
      XCTAssertEqual((first["summary"] as? Row)?["earliestExpired"] as? Int,now-20)
      let offset = try FleetToolQuery(Options(["inspect","studio","timers","--limit","1","--offset","1"]),now:now)
      let second = try FleetToolReports.export(offset,now:now,key:key)
      XCTAssertEqual(try rows(second).first?["id"] as? String,beat)
      XCTAssertEqual(second["matches"] as? Int,2)
    }
  }

  func testOlderTargetAndWrongInstallationAreRejectedBeforeConnecting() throws {
    try FleetDetailFixture.paired(now:now) { _,_,target,_ in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      let peer = try XCTUnwrap(FleetHub.list().first { $0.id == "studio" })
      var report = MachineReport(name:peer.id,platform:FleetInspection.platformName,sample:FleetFixtures.impact(now))
      report.machineID = target
      report.agentMeterVersion = "0.8.1"
      try FleetHub.save(report,for:peer)
      let catalog = try FleetTools.catalog(Options(["tools","studio"]),now:now)
      let entry = try XCTUnwrap((catalog["tools"] as? [Row])?.first { $0["name"] as? String == "timers" })
      XCTAssertEqual(entry["access"] as? String,"blocked")
      XCTAssertEqual(entry["unsupportedReason"] as? String,FleetTools.timerRequirement)
      for item in (catalog["actions"] as? [Row] ?? []) where item["required"] as? String == "timer-control" {
        XCTAssertEqual(item["eligibleRole"] as? Bool,false)
        XCTAssertEqual(item["requiresPreview"] as? Bool,true)
        XCTAssertEqual(item["requiresForConditions"] as? [String],["insights"])
      }
      let request = ["inspect","studio","timers","--source","live"]
      XCTAssertThrowsError(try FleetTools.inspect(Options(request),now:now,transport:noTransport)) {
        XCTAssertEqual(($0 as? EngineFailure)?.message,FleetTools.timerRequirement)
      }
      XCTAssertThrowsError(try FleetTools.inspect(Options(request+["--expected-id",FleetID.make()]),now:now,
                                                 transport:noTransport))
    }
  }

  func testARecentInspectionCannotExtendConditionEvidence() throws {
    var query = FleetToolQuery(name:.timers)
    query.selections = ["--details":""]
    func cutoff(_ watch:TimerWatch,_ source:String,_ through:Int,reset:Int? = nil) throws -> Int {
      let item = WatchdogTimer(id:rule,mode:"condition",watch:watch,createdAt:now-2000,
                               checkedAt:now-2000,durationSeconds:180,generation:1,state:"active",
                               observation:TimerObservation(state:"clear",through:through,value:10,
                                                           source:source,reset:reset))
      let report:Row = ["asOf":now,"matches":1,"rows":[item.json(at:now)],
                         "summary":TimerSummary([item],now:now).json,"selections":query.selections!]
      let checked = try FleetToolReports.checked(query,report,at:now)
      return FleetToolTimers.cutoff(checked,until:now+91)
    }
    XCTAssertEqual(try cutoff(TimerWatch(metric:"system-cpu",above:90),"dashboard",now-85),now+6)
    XCTAssertEqual(try cutoff(TimerWatch(metric:"quota-5h",above:90,provider:"CX"),"quota",now-1795,
                              reset:now+60),now+5)
    XCTAssertEqual(try cutoff(TimerWatch(metric:"quota-7d",above:90,provider:"AGG"),"quota",now-580,
                              reset:now+10),now+10)
  }
}
