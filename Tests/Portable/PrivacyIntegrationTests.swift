import Foundation
import XCTest
@testable import AgentMeterEngine

final class PrivacyIntegrationTests:XCTestCase {
  typealias E = AIPrivacyEvidence
  typealias Row = ObjectMap
  let now = 1_800_000_000
  func rows(_ app:Row,_ id:String) throws -> [Row] {
    let sections = try XCTUnwrap(app["sections"] as? [Row])
    return try XCTUnwrap(sections.first { $0["id"] as? String == id }?["rows"] as? [Row])
  }
  func text(_ raw:Row) throws -> String {
    String(decoding:try JSONSerialization.data(withJSONObject:raw,options:.sortedKeys),as:UTF8.self)
  }
  func seed(_ folder:URL) throws {
    let d = home.appendingPathComponent(".codex")
    try fm.createDirectory(at:d,withIntermediateDirectories:true)
    let config = """
      sandbox_mode = "workspace-write"
      approval_policy = "on-request"
      [sandbox_workspace_write]
      network_access = true
      writable_roots = ["/never-share-this"]
      [mcp_servers.private_fixture_name]
      command = "never-copy-command"
      """
    try Data(config.utf8).write(to:d.appendingPathComponent("config.toml"))
    var reading = FleetFixtures.impact(now-2)
    reading.rows[0].name = "codex"
    reading.rows[0].born = 555
    reading.rows[0].read = 96
    reading.load.processScopeComplete = true
    reading.rows.append(ImpactRow(born:882,id:20,parent:19,root:19,name:"clang",provider:"Codex",
                                  child:true,cpu:0,memory:42,read:5,written:250))
    try JSONEncoder().encode(reading).write(to:folder.appendingPathComponent("impact.json"))
  }

  func testExplicitLocalReviewDoesNotReturnPathsCommandsOrAutomaticAgentContent() throws {
    try StorageDevices.$offline.withValue(true) {
      try FleetFixtures.isolated {
        try seed(support)
        let overview = try EngineRouter.query(["doctor","--json"],now:now)
        let tile = try XCTUnwrap(overview["privacy"] as? Row)
        XCTAssertEqual(tile["detailed"] as? Bool,false)
        XCTAssertFalse(try text(tile).contains("workspace-write"))
        let output = try EngineRouter.query(["doctor","--privacy","--json"],now:now)
        let report = try XCTUnwrap(output["privacy"] as? Row)
        let app = try XCTUnwrap((report["apps"] as? [Row])?.first { $0["id"] as? String == "codex" })
        XCTAssertEqual(report["detailed"] as? Bool,true)
        XCTAssertEqual(app["active"] as? Bool,true)
        XCTAssertTrue(try rows(app,"settings").count >= 3)
        XCTAssertTrue(try rows(app,"activity").contains { $0["value"] as? String == "Build tool" })
        XCTAssertTrue(try rows(app,"permissions").contains { $0["action"] != nil })
        let raw = try text(output)
        for hidden in ["never-share-this","private_fixture_name","never-copy-command","private-note","private-name",home.path] {
          XCTAssertFalse(raw.contains(hidden),hidden)
        }
        let summary = try XCTUnwrap(report["support"] as? String)
        XCTAssertFalse(summary.contains("Codex"))
        let plugin = try AgentTools.call("developer_checks",[:],now:now)
        XCTAssertNil(plugin["privacy"])
        XCTAssertNil(plugin["updateCenter"])
        let plain = try EngineRouter.output(["doctor","--privacy"],result:output)
        XCTAssertTrue(plain.contains("Observed activity"))
        XCTAssertTrue(plain.contains("OS permissions"))
        XCTAssertFalse(plain.contains("never-copy-command"))
      }
    }
  }

  func testBoundedActivityNeverInfersTransferOrSubstitutesUnknownCounters() throws {
    var evidence = E()
    var sample = FleetFixtures.impact(now)
    sample.rows[0].born = 222
    sample.rows[0].name = "codex"
    sample.rows.append(ImpactRow(born:333,id:20,parent:19,root:19,name:"curl",provider:"Codex",
                                  child:true,cpu:0,memory:nil,read:nil,written:nil))
    evidence.add(sample,at:now,network:false)
    let grouped = sample.rows.map { ("codex",$0) }
    evidence.checkConnections(grouped,now:now) { entries in
      XCTAssertEqual(entries.count,2)
      entries[0].flags = 4
      entries[0].coverage = 1
      entries[1].flags = 10
      entries[1].coverage = 2
    }
    let use = try XCTUnwrap(evidence.activity["codex"])
    XCTAssertEqual(use.tcp,14)
    XCTAssertEqual(use.childTCP,10)
    XCTAssertEqual(use.tcpPartial,true)
    XCTAssertEqual(use.helpers,["transfer"])
    XCTAssertNil(use.readBps)
    XCTAssertEqual(use.writeBps,30)
    XCTAssertEqual(use.partialIO,true)
    XCTAssertEqual(E.checked(evidence.json,platform:"Linux",now:now),evidence)
    var raw = evidence.json
    raw["address"] = "redacted.invalid"
    XCTAssertNil(E.checked(raw,platform:"Linux",now:now))
    XCTAssertNil(E.checked(evidence.json,platform:"Linux",now:now+151))
    var injected = evidence
    injected.activity["codex"]?.helpers = ["private account name"]
    XCTAssertNil(E.checked(injected.json,platform:"Linux",now:now))
    injected = evidence
    injected.activity["codex"]?.tcp = 16
    XCTAssertNil(E.checked(injected.json,platform:"Linux",now:now))
    injected = evidence
    injected.activity["codex"]?.tcpChecked = 99
    XCTAssertNil(E.checked(injected.json,platform:"Linux",now:now))
    injected = evidence
    injected.activity["codex"]?.childTCP = 1
    XCTAssertNil(E.checked(injected.json,platform:"Linux",now:now))
    for platform in ["Linux","Windows","macOS"] {
      let doc = AIPrivacyReport(evidence:evidence,platform:platform,scope:"live",asOf:now,now:now,
                                historical:false,detailed:true,tools:[:]).json
      let app = try XCTUnwrap((doc["apps"] as? [Row])?.first)
      XCTAssertEqual(app["state"] as? String,"review")
      XCTAssertTrue(try rows(app,"permissions").allSatisfy { $0["control"] == nil && $0["action"] == nil })
      let values = try XCTUnwrap(app["observations"] as? Row)
      let tcp = try XCTUnwrap(values["tcp"] as? Row)
      XCTAssertEqual(tcp["childSeen"] as? [String],["other","listenerOther"])
      XCTAssertEqual(tcp["partial"] as? Bool,true)
      XCTAssertEqual(values["basis"] as? String,platform == "Windows" ? "transfers":"storage")
      let fields = try rows(app,"activity")
      XCTAssertTrue(fields.contains { $0["title"] as? String == "Child connection" })
      XCTAssertTrue(fields.contains { $0["title"] as? String == "TCP listener" && $0["state"] as? String == "review" })
      XCTAssertTrue(fields.contains { $0["title"] as? String == (platform == "Windows" ? "Process transfers":"Storage activity") })
    }
  }

  func testPerProcessLimitsAndUnknownNetwork() {
    let rows = (1...155).map { id in ImpactRow(born:UInt64(id),id:id,parent:0,root:1,name:"codex",provider:"Codex",
      child:false,cpu:nil,memory:nil,read:nil,written:nil) }
    var evidence = E()
    evidence.activity["codex"] = E.Use(processes:rows.count,children:0)
    let group = rows.map { ("codex",$0) }
    evidence.checkConnections(group,now:now) { entries in
      XCTAssertEqual(entries.count,128)
      entries[0].coverage = 1
    }
    XCTAssertEqual(evidence.activity["codex"]?.tcpPartial,true)
    XCTAssertEqual(evidence.activity["codex"]?.tcpChecked,1)
    var absent = E()
    absent.activity["codex"] = E.Use(processes:1)
    absent.checkConnections(group,now:now) { _ in }
    XCTAssertNil(absent.activity["codex"]?.tcp)
    XCTAssertNil(absent.networkAt)
  }

  func testOldPoliciesNeverInferAIPrivacyAndOlderReadersKeepExistingScopes() throws {
    let basic = FleetGrant(role:.observer,allow:[.insights,.storage],revision:FleetID.make(),expires:now+300)
    let detail = FleetGrant(role:.observer,allow:[.insights,.storage,.aiPrivacy],revision:basic.revision,expires:basic.expires)
    let data = try JSONEncoder().encode(detail)
    var raw = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? Row)
    XCTAssertEqual(raw.removeValue(forKey:"aiPrivacy") as? Bool,true)
    XCTAssertEqual(Set(try XCTUnwrap(raw["allow"] as? [String])),["insights","storage"])
    XCTAssertEqual(try JSONDecoder().decode(FleetGrant.self,from:data),detail)
    let legacy = try JSONDecoder().decode(FleetGrant.self,from:JSONSerialization.data(withJSONObject:raw))
    XCTAssertEqual(legacy,basic)
    XCTAssertFalse(legacy.permits(.aiPrivacy,now:now))
    XCTAssertTrue(detail.permits(.aiPrivacy,now:now))
    XCTAssertFalse(detail.permits(.aiPrivacy,now:now+300))
    raw["allow"] = ["insights","ai-privacy"]
    XCTAssertThrowsError(try JSONDecoder().decode(FleetGrant.self,from:JSONSerialization.data(withJSONObject:raw)))
  }

  func testPrivacyInspectionRequiresInsightsAndExplicitNegotiationThenHonorsRevocation() throws {
    try StorageDevices.$offline.withValue(true) {
      try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
        try FleetDetailFixture.matchReporterPlatform(target,now:now)
        let request = try FleetControlCommand.Options(["inspect","studio","doctor","--expected-id",target,"--source","live"])
        func ask(_ value:Bool,_ time:Int) throws -> Row {
          try FleetTools.inspect(request,now:time,includePrivacy:value,transport:send)
        }
        XCTAssertThrowsError(try ask(true,now))
        try EngineContext.$active.withValue(reporter) {
          _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights","--hours","1","--apply"],now:now)
          try seed(support)
        }
        let ordinary = try ask(false,now+1)
        XCTAssertNil(ordinary["aiPrivacy"])
        let basicOnly = try ask(true,now+1)
        XCTAssertNil(basicOnly["aiPrivacy"])
        try EngineContext.$active.withValue(reporter) {
          XCTAssertThrowsError(try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","ai-privacy","--hours","1","--apply"],now:now+1))
          _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights,ai-privacy","--hours","1","--apply"],now:now+1)
        }
        let detail = try ask(true,now+2)
        XCTAssertEqual((detail["fleet"] as? Row)?["permissions"] as? [String],["insights","ai-privacy"])
        let facts = try XCTUnwrap(detail["aiPrivacy"] as? Row)
        XCTAssertNotNil(E.checked(facts,platform:FleetInspection.platformName,now:now+2))
        for hidden in ["private-name","private_fixture_name","never-copy-command","never-share-this",reporter.home.path,"clang"] {
          XCTAssertFalse(try text(facts).contains(hidden),hidden)
        }
        let cached = try FleetControlCommand.Options(["inspect","studio","doctor","--source","cached"])
        let basic = try FleetTools.inspect(cached,now:now+3)
        XCTAssertNil(basic["aiPrivacy"])
        let privileged = ["doctor","--privacy","--machine","studio","--json"]
        let selection = try EngineRouter.query(privileged,now:now+3)
        XCTAssertEqual(selection["source"] as? String,"cached")
        let expiry = try XCTUnwrap(selection["expiresAt"] as? Int)
        XCTAssertLessThanOrEqual(expiry,now+902)
        let report = try XCTUnwrap(selection["privacy"] as? Row)
        let selected = try XCTUnwrap((report["apps"] as? [Row])?.first { $0["id"] as? String == "codex" })
        XCTAssertTrue(try rows(selected,"permissions").allSatisfy { $0["action"] == nil })
        XCTAssertTrue(try rows(selected,"activity").contains { $0["value"] as? String == "Build tool" })
        let later = try EngineRouter.query(privileged,now:now+180)
        let older = try XCTUnwrap(later["privacy"] as? Row)
        XCTAssertEqual(older["historical"] as? Bool,true)
        XCTAssertNil((older["apps"] as? [Row])?.first?["active"])
        let expired = try EngineRouter.query(privileged,now:expiry)
        XCTAssertEqual(expired["source"] as? String,"shared")
        XCTAssertFalse(try text(expired).contains("Build tool"))
        try EngineContext.$active.withValue(reporter) {
          _ = try FleetControlCommand.run(["deny",actor,"--apply"],now:now+4)
        }
        XCTAssertThrowsError(try ask(true,now+5))
        XCTAssertThrowsError(try FleetTools.inspect(cached,now:now+6,includePrivacy:true))
        let denied = try EngineRouter.query(privileged,now:now+6)
        XCTAssertEqual(denied["source"] as? String,"shared")
        XCTAssertNil(denied["expiresAt"])
        XCTAssertFalse(try text(denied).contains("Build tool"))
        let coverage = try XCTUnwrap(denied["observerCoverage"] as? Row)
        let sensors = try XCTUnwrap(coverage["rows"] as? [Row])
        XCTAssertEqual(sensors.count,6)
        XCTAssertNil(coverage["sample"])
        XCTAssertTrue(sensors.allSatisfy { $0["state"] as? String == "unknown" && $0["observedAt"] == nil })
      }
    }
  }

  func testSharedAndOlderReportsStaySeparateFromViewer() throws {
    try StorageDevices.$offline.withValue(true) {
      try FleetFixtures.isolated {
        try seed(support)
        let peer = FleetPeer(host:"studio",windows:false,models:false)
        try FleetHub.add(peer)
        var sample = FleetFixtures.report(peer.id,now)
        sample.agentMeterVersion = "0.9.1"
        sample.tools = [FleetTool(id:"Ollama",processes:2,children:1,writeBps:100)]
        try FleetHub.save(sample,for:peer)
        let args = ["doctor","--machine","studio","--privacy","--json"]
        let selected = try EngineRouter.query(args,now:now)
        let privacy = try XCTUnwrap(selected["privacy"] as? Row)
        let entries = try XCTUnwrap(privacy["apps"] as? [Row])
        XCTAssertEqual(entries.compactMap { $0["id"] as? String },["ollama"])
        XCTAssertTrue(try rows(entries[0],"permissions").allSatisfy { $0["action"] == nil })
        XCTAssertNil(selected["aiPrivacy"])
        XCTAssertNil(selected["_activity"])
        XCTAssertFalse(FleetTools.supportsPrivacy("0.9.1"))
        XCTAssertFalse(FleetTools.supportsPrivacy(nil))
        XCTAssertTrue(FleetTools.supportsPrivacy("0.9.2"))
        let stale = try EngineRouter.query(args,now:now+180)
        XCTAssertEqual((stale["privacy"] as? Row)?["historical"] as? Bool,true)
        XCTAssertFalse(try text(stale).contains("never-copy-command"))
      }
    }
  }

  func testFlatpakDeclarationsDoNotIncludeUserPathsOrImplyOSGrants() throws {
    let body = """
    [Application]
    name=io.gpt4all.gpt4all
    [Context]
    shared=network;ipc;
    sockets=pulseaudio;wayland;
    filesystems=host:ro;/home/personal-private/path;
    """
    let doc = try XCTUnwrap(LinuxAppPrivacy.project("gpt4all",Data(body.utf8)))
    XCTAssertEqual(doc,["metadata":"flatpak","network":"requested","sound":"requested","host":"read","shared":"writable"])
    XCTAssertNil(LinuxAppPrivacy.project("alpaca",Data(body.utf8)))
    XCTAssertNil(LinuxAppPrivacy.project("gpt4all",Data((body+"\n[Context]\n").utf8)))
    XCTAssertNil(LinuxAppPrivacy.project("gpt4all",Data(repeating:32,count:65537)))
    XCTAssertTrue(LinuxAppPrivacy.allowed("gpt4all",doc))
    XCTAssertFalse(LinuxAppPrivacy.allowed("gpt4all",["metadata":"flatpak","host":"granted"]))
    var data = E()
    data.apps["gpt4all"] = doc
    XCTAssertEqual(E.checked(data.json,platform:"Linux",now:now),data)
    XCTAssertNil(E.checked(data.json,platform:"Windows",now:now))
    XCTAssertFalse(try text(data.json).contains("personal-private"))
  }
}
