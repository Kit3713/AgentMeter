import Foundation
import XCTest
@testable import AgentMeterEngine

/// Simulated controller, reporter, inventory and updater. Neither endpoint
/// consults an installed tool, starts a process or uses SSH.
final class FleetToolUpgradeTests:XCTestCase {
  typealias Row = ObjectMap
  typealias Options = FleetControlCommand.Options
  typealias Upgrade = FleetToolUpgrade
  let now = 1_800_000_000

  private final class Pair {
    let remote:EngineContext, actor:String, target:String
    let peer = FleetPeer(host:"studio",windows:FleetInspection.platformName == "Windows",models:false)
    var installed = "2.1.300"
    let offered = FleetInspection.platformName == "Windows" ? "winget" : "claude-update"
    var method = FleetInspection.platformName == "Windows" ? "winget" : "claude-update"
    var versions = ["claude":"2.1.300","grok":"1.2.0","agy":"Unknown"]
    var reads = 0
    var starts = [[String]]()
    var fail = false
    var inspection:FleetInspection?
    var requests = [FleetRequest]()

    init(_ context:EngineContext,_ actor:String,_ target:String) {
      remote = context
      self.actor = actor
      self.target = target
    }

    func direct(_ time:Int,partial:Bool = false,version:String? = nil) throws {
      var report = MachineReport(name:"studio",platform:FleetInspection.platformName,sample:FleetFixtures.impact(time))
      report.machineID = target
      if !partial { report.tools = [FleetTool(id:"Codex",input:2,output:1,records:1)] }
      if let version { report.agentMeterVersion = version }
      try FleetHub.save(report,for:peer)
    }
    func enroll(_ time:Int,role:String = "administrator") throws {
      _ = try FleetControlCommand.run(["enroll","studio","--id",target,"--channel","restricted",
                                       "--role",role,"--apply"],now:time)
    }
    func grant(_ time:Int,scopes:String = "insights,tool-updates") throws {
      try EngineContext.$active.withValue(remote) {
        _ = try FleetControlCommand.run(["grant",actor,"--role","administrator","--allow",scopes,
                                         "--hours","1","--apply"],now:time)
      }
    }

    func send(_ alias:String,_ request:FleetRequest) throws -> FleetResponse {
      XCTAssertEqual(alias,"restricted")
      let packet = try FleetRequest.read(request.command(),actor:actor)
      XCTAssertEqual(packet,request)
      requests.append(packet)
      let updater = Upgrade.Updater(action:{ id in
        XCTAssertEqual(id,"claude")
        self.reads += 1
        return (self.installed,self.method)
      },start:{ id,version,method in
        self.starts.append([id,version,method])
        if self.fail { throw FleetOperator.uncertain }
      })
      return try EngineContext.$active.withValue(remote) {
        var response = try FleetOperator.receive(packet,boundActor:actor,now:packet.at,updater:updater,
                                                 reportWithdrawal:true,uptime:{ 1 })
        if let page = response.inspection, page.query.name == .doctor {
          var body = try XCTUnwrap(JSONSerialization.jsonObject(with:page.data) as? Row)
          var doc = try XCTUnwrap(body["doctor"] as? Row)
          doc["tools"] = versions
          body["doctor"] = doc
          let methods = Upgrade.methods(versions,platform:page.platform) { id,_ in
            XCTAssertNotEqual(id,"agy")
            return id == "claude" ? self.offered : nil
          }
          let additional = try FleetInspection.extractTools(from:&body)
          let data = try JSONSerialization.data(withJSONObject:body,options:.sortedKeys)
          response.inspection = FleetInspection(actor:actor,target:target,query:page.query,grant:page.grant,
            sampledAt:page.sampledAt,expiresAt:page.expiresAt,platform:page.platform,version:page.version,
            data:data,additionalTools:additional,toolUpdates:page.toolUpdates,
            toolMethods:page.toolUpdates == true ? methods:nil)
          inspection = response.inspection
        }
        return try JSONDecoder().decode(FleetResponse.self,from:JSONEncoder().encode(response))
      }
    }
    @discardableResult func inspect(_ time:Int) throws -> Row {
      let args = ["inspect","studio","doctor","--expected-id",target,"--source","live"]
      return try FleetTools.inspect(Options(args),now:time,transport:send)
    }
    func preview(_ time:Int) throws -> FleetTicket {
      try Upgrade.preview(machine:target,tool:"claude",now:time,transport:send)
    }
    func apply(_ ticket:FleetTicket,_ time:Int) throws -> FleetTicket {
      try Upgrade.apply(machine:target,tool:"claude",review:ticket.id,now:time,transport:send)
    }
    func catalog(_ time:Int) throws -> Row {
      let catalog = try FleetTools.catalog(Options(["tools","studio"]),now:time)
      return try XCTUnwrap((catalog["actions"] as? [Row])?.first { $0["name"] as? String == "update-tool" })
    }
  }

  private func paired(_ test:(Pair) throws -> Void) throws {
    try FleetDetailFixture.paired(now:now) { context,actor,target,_ in
      let pair = Pair(context,actor,target)
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      try pair.direct(now)
      try pair.enroll(now)
      try pair.grant(now)
      try test(pair)
    }
  }
  private var blocked:FleetExchange.Transport {
    { _,_ in XCTFail("Ineligible updater request contacted a reporter"); throw FleetOperator.denied }
  }

  func testOptInRequiresAdministratorAndInsightsAndLegacyGrantsStayUnchanged() throws {
    let grant = FleetGrant(role:.administrator,allow:[.insights,.aiPrivacy,.toolUpdates,.update],
                           revision:FleetID.make(),expires:now+120)
    XCTAssertTrue(grant.valid)
    let bytes = try JSONEncoder().encode(grant)
    XCTAssertEqual(try JSONDecoder().decode(FleetGrant.self,from:bytes),grant)
    var value = try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? Row)
    XCTAssertEqual(value["toolUpdates"] as? Bool,true)
    XCTAssertEqual(Set(value["allow"] as? [String] ?? []),["insights","update"])
    value["toolUpdates"] = nil
    let old = try JSONDecoder().decode(FleetGrant.self,from:JSONSerialization.data(withJSONObject:value))
    XCTAssertTrue(old.permits(.update,now:now))
    XCTAssertFalse(old.permits(.toolUpdates,now:now))
    XCTAssertTrue(old.permits(.aiPrivacy,now:now))
    value["allow"] = ["insights","tool-updates"]
    XCTAssertThrowsError(try JSONDecoder().decode(FleetGrant.self,from:JSONSerialization.data(withJSONObject:value)))
    try FleetFixtures.isolated {
      _ = try FleetControlCommand.run(["identity","--apply"],now:now)
      for (id,role,scopes) in [("self","administrator","insights,tool-updates"),
          (FleetFixtures.north,"operator","insights,tool-updates"),(FleetFixtures.north,"observer","insights,tool-updates"),
          (FleetFixtures.north,"administrator","tool-updates")] {
        XCTAssertThrowsError(try FleetControlCommand.run(["grant",id,"--role",role,"--allow",scopes,"--apply"],now:now))
      }
    }
    for name in ["","claude update","private-path/tool","claude;id","unknown","--apply","CLAUDE"] {
      XCTAssertFalse(FleetChange(operation:.updateTool,value:name).valid)
    }
    let change = FleetChange(operation:.updateTool,value:"claude")
    XCTAssertFalse(FleetEffect(before:"2.1",after:"grok-update").valid(for:change))
    XCTAssertFalse(FleetEffect(before:"Unknown",after:"claude-update").valid(for:change))
    XCTAssertFalse(FleetEffect(before:"2.1",after:"private/action").valid(for:change))
    XCTAssertFalse(FleetEffect(before:"2.1",after:"claude-update",recovery:.init(operation:.resume)).valid(for:change))
  }

  func testDoctorAddsOnlyApprovedNewVersionFieldsAndKeepsOriginalStrictPayload() throws {
    try paired { pair in
      try pair.grant(now,scopes:"insights,update")
      let result = try pair.inspect(now)
      let page = try XCTUnwrap(pair.inspection)
      XCTAssertNil(page.toolUpdates)
      XCTAssertNil(page.toolMethods)
      XCTAssertEqual(page.additionalTools,["grok":"1.2.0","agy":"Unknown"])
      let old = try XCTUnwrap(JSONSerialization.jsonObject(with:page.data) as? Row)
      let legacy = try FleetToolReports.checked(page.query,old,at:now)
      XCTAssertEqual((legacy["doctor"] as? Row)?["tools"] as? [String:String],["claude":"2.1.300"])
      XCTAssertEqual((result["doctor"] as? Row)?["tools"] as? [String:String],pair.versions)
      XCTAssertFalse(Upgrade.available(machine:pair.target,now:now))
      XCTAssertThrowsError(try Upgrade.preview(machine:pair.target,tool:"claude",now:now,transport:blocked))
      let binding = try FleetTools.Binding("studio",expected:pair.target)
      for extra in [[:],["private-tool":"1.0"],["claude":"2.0"],["chatgpt":"Unknown"],["grok":"private/version"]] {
        var bad = page
        bad.additionalTools = extra
        XCTAssertFalse(bad.valid(at:now))
        XCTAssertThrowsError(try bad.result(binding:binding,source:"cached",now:now))
      }
      var older = page
      older.additionalTools = nil
      let historical = try older.result(binding:binding,source:"cached",now:now+200)
      XCTAssertEqual((historical["doctor"] as? Row)?["tools"] as? [String:String],["claude":"2.1.300"])
      XCTAssertEqual((historical["fleet"] as? Row)?["stale"] as? Bool,true)
      XCTAssertEqual(pair.reads,0)
      XCTAssertTrue(pair.starts.isEmpty)
    }
  }

  func testApprovalIsSingleUseAndBindsMachineToolMethodGrantAndExactVersion() throws {
    try paired { pair in
      let machine = pair.target
      XCTAssertFalse(Upgrade.available(machine:machine,now:now))
      try pair.inspect(now)
      XCTAssertEqual(pair.inspection?.toolUpdates,true)
      XCTAssertEqual(pair.inspection?.toolMethods,["claude":pair.offered])
      XCTAssertTrue(Upgrade.available(machine:machine,now:now+1))
      XCTAssertFalse(Upgrade.available(machine:"studio",now:now+1))
      let entry = try pair.catalog(now+1)
      XCTAssertEqual(entry["requiresAll"] as? [String],["insights","tool-updates"])
      XCTAssertEqual(entry["available"] as? Bool,true)
      XCTAssertEqual(entry["toolIDs"] as? [String],["claude"])
      XCTAssertTrue(pair.starts.isEmpty)
      XCTAssertEqual(pair.reads,0)
      let first = try pair.preview(now+1)
      XCTAssertEqual(first.change.value,"claude")
      XCTAssertEqual(first.target,machine)
      XCTAssertEqual(first.effect.before,"2.1.300")
      XCTAssertEqual(first.effect.after,pair.offered)
      XCTAssertEqual(first.phase,.prepared)
      XCTAssertEqual(first.expires,now+91)
      XCTAssertNil(first.recovery)
      XCTAssertTrue(pair.starts.isEmpty)
      for (host,id) in [(machine,"grok"),("studio","claude"),(FleetFixtures.north,"claude")] {
        XCTAssertThrowsError(try Upgrade.apply(machine:host,tool:id,review:first.id,now:now+2,transport:blocked))
      }
      let result = try pair.apply(first,now+2)
      XCTAssertEqual(result.phase,.verified)
      XCTAssertEqual(pair.requests.last?.toolReview,first)
      XCTAssertEqual(pair.starts,[["claude","2.1.300",pair.offered]])
      XCTAssertEqual(result.json["launched"] as? Bool,true)
      XCTAssertEqual(result.json["installationVerified"] as? Bool,false)
      XCTAssertNil(result.recovery)
      XCTAssertTrue(FleetDisplay.description(result.json,action:"apply").contains("Updater started"))
      XCTAssertThrowsError(try Upgrade.apply(machine:machine,tool:"claude",review:first.id,now:now+3,transport:blocked))
      XCTAssertThrowsError(try FleetExchange.execute(Options(["recover","studio",first.id]),now:now+3,transport:blocked))
      let history = try FleetJournal(write:false).entries(limit:4,request:first.id)
      XCTAssertEqual(history.compactMap { $0["outcome"] as? String },["verified","executing","prepared"])
      XCTAssertTrue(history.allSatisfy { $0["operation"] as? String == "update-tool" })
    }
  }

  func testStalePausedSwappedPartialOldAndRevokedHostsCannotStart() throws {
    try paired { pair in
      let machine = pair.target
      try pair.inspect(now)
      let ticket = try pair.preview(now+1)
      func rejected(_ time:Int) {
        XCTAssertFalse(Upgrade.available(machine:machine,now:time))
        XCTAssertThrowsError(try Upgrade.apply(machine:machine,tool:"claude",review:ticket.id,now:time,transport:blocked))
        XCTAssertThrowsError(try Upgrade.preview(machine:machine,tool:"claude",now:time,transport:blocked))
      }
      rejected(now+91)
      rejected(now+151)
      try FleetHub.pause(pair.peer,true)
      rejected(now+2)
      try FleetHub.pause(pair.peer,false)
      try pair.direct(now,partial:true)
      rejected(now+3)
      try pair.direct(now,version:"0.9.2")
      rejected(now+4)
      XCTAssertEqual(try pair.catalog(now+4)["eligibleRole"] as? Bool,false)
      let original = try XCTUnwrap(MachineReport.read(FleetHub.file(pair.peer)))
      var swapped = original
      swapped.machineID = FleetFixtures.south
      try JSONEncoder().encode(swapped).write(to:FleetHub.file(pair.peer))
      rejected(now+5)
      try pair.direct(now)
      XCTAssertTrue(Upgrade.available(machine:machine,now:now+6))
      _ = try FleetControlCommand.run(["revoke","studio","--apply"],now:now+7)
      rejected(now+8)
      XCTAssertTrue(pair.starts.isEmpty)
    }
  }

  func testGrantExpiryCanShortenReviewAndLocalEnrollmentCannotElevateItself() throws {
    try paired { pair in
      try pair.enroll(now,role:"operator")
      try pair.inspect(now)
      XCTAssertFalse(Upgrade.available(machine:pair.target,now:now))
      XCTAssertThrowsError(try Upgrade.preview(machine:pair.target,tool:"claude",now:now+1,transport:blocked))
      try pair.enroll(now+2)
      XCTAssertFalse(Upgrade.available(machine:pair.target,now:now+2))
      try pair.direct(now+3_575)
      try pair.inspect(now+3_575)
      let short = try pair.preview(now+3_576)
      XCTAssertEqual(short.expires,now+3_600)
      XCTAssertTrue(Upgrade.available(machine:pair.target,now:now+3_599))
      XCTAssertFalse(Upgrade.available(machine:pair.target,now:now+3_600))
      XCTAssertThrowsError(try Upgrade.apply(machine:pair.target,tool:"claude",review:short.id,
                                              now:now+3_600,transport:blocked))
      XCTAssertTrue(pair.starts.isEmpty)
    }
  }

  func testTargetRechecksApprovalBeforeAnyLaunchAndRefusesAnotherRequest() throws {
    try paired { pair in
      try pair.inspect(now)
      let ticket = try pair.preview(now+1)
      let approval = try XCTUnwrap(pair.requests.last?.toolApproval)
      var packet = FleetRequest(kind:.apply,id:ticket.id,actor:pair.actor,target:pair.target,at:now+2)
      XCTAssertThrowsError(try pair.send("restricted",packet))
      packet.toolApproval = approval
      XCTAssertFalse(packet.valid)
      packet.toolReview = ticket
      XCTAssertTrue(packet.valid)
      let other = FleetTicket(id:ticket.id,actor:ticket.actor,target:ticket.target,issued:ticket.issued,expires:ticket.expires,
          grant:ticket.grant,revision:ticket.revision,nextRevision:ticket.nextRevision,
          change:FleetChange(operation:.updateTool,value:"grok"),effect:FleetEffect(before:"2.1.300",after:"grok-update"))
      var substitute = packet
      substitute.toolReview = other
      XCTAssertThrowsError(try pair.send("restricted",substitute))
      pair.method = "grok-update"
      XCTAssertThrowsError(try pair.send("restricted",packet))
      pair.method = pair.offered
      pair.installed = "2.1.301"
      XCTAssertThrowsError(try pair.send("restricted",packet))
      pair.installed = "2.1.300"
      try pair.grant(now+2)
      XCTAssertThrowsError(try pair.send("restricted",packet))
      try pair.inspect(now+3)
      XCTAssertThrowsError(try Upgrade.apply(machine:pair.target,tool:"claude",review:ticket.id,now:now+4,transport:blocked))
      let newer = try pair.preview(now+5)
      try EngineContext.$active.withValue(pair.remote) {
        _ = try FleetControlCommand.run(["deny",pair.actor,"--apply"],now:now+6)
      }
      XCTAssertThrowsError(try pair.apply(newer,now+7))
      XCTAssertThrowsError(try pair.inspect(now+8))
      XCTAssertFalse(Upgrade.available(machine:pair.target,now:now+9))
      XCTAssertTrue(pair.starts.isEmpty)
    }
  }

  func testUncertainOutcomeIsRecordedAndNeverRetried() throws {
    try paired { pair in
      try pair.inspect(now)
      let ticket = try pair.preview(now+1)
      pair.fail = true
      let result = try pair.apply(ticket,now+2)
      XCTAssertEqual(result.phase,.uncertain)
      XCTAssertNil(result.json["launched"])
      XCTAssertThrowsError(try Upgrade.apply(machine:pair.target,tool:"claude",review:ticket.id,now:now+3,transport:blocked))
      let status = try FleetExchange.execute(Options(["status","studio",ticket.id]),now:now+3,transport:pair.send)
      XCTAssertEqual(status["phase"] as? String,"uncertain")
      XCTAssertEqual(pair.starts.count,1)
    }
  }

  func testOnlyRequestedAndBoundUpdaterMethodsEnterTheActionList() throws {
    try paired { pair in
      try pair.inspect(now)
      let page = try XCTUnwrap(pair.inspection)
      let binding = try FleetTools.Binding("studio",expected:pair.target)
      let packet = try XCTUnwrap(pair.requests.first)
      XCTAssertEqual(packet.toolUpdates,true)
      XCTAssertTrue(page.matches(packet,at:now,now:now))
      var older = packet
      older.toolUpdates = nil
      XCTAssertFalse(page.matches(older,at:now,now:now))
      var oldPage = page
      oldPage.toolUpdates = nil
      oldPage.toolMethods = nil
      oldPage.additionalTools = nil
      XCTAssertTrue(oldPage.matches(packet,at:now,now:now))
      let noMethods = try oldPage.result(binding:binding,source:"cached",now:now)
      XCTAssertEqual((noMethods["doctor"] as? Row)?["tools"] as? [String:String],["claude":"2.1.300"])
      XCTAssertFalse(String(decoding:page.data,as:UTF8.self).contains(pair.offered))
      var bad = page
      bad.toolUpdates = nil
      XCTAssertFalse(bad.valid(at:now))
      let wrongPlatform = page.platform == "Windows" ? "claude-update":"winget"
      for values in [[:],["claude":"private/path"],["claude":"grok-update"],["claude":wrongPlatform],
                     ["private-name":"winget"],["agy":page.platform == "Windows" ? "winget":"agy-update"]] {
        var malformed = page
        malformed.toolMethods = values
        XCTAssertThrowsError(try malformed.result(binding:binding,source:"cached",now:now))
      }
      XCTAssertThrowsError(try Upgrade.preview(machine:pair.target,tool:"grok",now:now+1,transport:blocked))
      XCTAssertThrowsError(try Upgrade.preview(machine:pair.target,tool:"agy",now:now+1,transport:blocked))
      XCTAssertEqual(pair.reads,0)
      XCTAssertTrue(pair.starts.isEmpty)
      let known = ["claude":"2.1.300","grok":"Unknown","agy":"Unknown","outside":"1.0"]
      for system in ["Linux","macOS","Windows"] {
        let method = system == "Windows" ? "winget":"claude-update"
        let methods = Upgrade.methods(known,platform:system) { id,_ in
          XCTAssertEqual(id,"claude")
          return method
        }
        XCTAssertEqual(methods,["claude":method])
        XCTAssertNil(Upgrade.methods(known,platform:system) { _,_ in "private-command" })
      }
    }
  }
}
