import Foundation
import XCTest
@testable import AgentMeterEngine

final class FleetManagementTests: XCTestCase {
  typealias Options = FleetControlCommand.Options
  typealias Fields = [String: Any]

  private func run(_ args: [String], _ now: Int) throws -> Fields {
    try FleetControlCommand.run(args, now:now)
  }

  @discardableResult
  private func identity(_ now: Int) throws -> String {
    try XCTUnwrap(run(["identity","--apply"], now)["machineID"] as? String)
  }

  private func grant(_ actor: String, _ names: String, now: Int) throws {
    _ = try run(["grant",actor,"--role","operator","--allow",names,"--apply"],now)
  }

  private func paired(_ now: Int, role: String = "operator",
                      _ test: (EngineContext, String, String, @escaping FleetExchange.Transport) throws -> Void) throws {
    try FleetFixtures.isolated {
      let controller = try identity(now)
      let second = home.appendingPathComponent("separate-host")
      let remote = EngineContext(home:second, support:EngineContext.location(second), sources:Source.defaults)
      let target = try EngineContext.$active.withValue(remote) { try identity(now) }
      let peer = FleetPeer(host:"studio",windows:false,models:false)
      try FleetHub.add(peer)
      try FleetHub.save(FleetFixtures.report("studio",now,id:target),for:peer)
      let enrollment = ["enroll","studio","--role",role,"--id",target,"--channel","restricted",
                        "--group","lab","--tags","east,gpu"]
      XCTAssertEqual(try run(enrollment, now)["applied"] as? Bool, false)
      XCTAssertTrue(try XCTUnwrap(FleetPolicy.load()).devices.isEmpty)
      _ = try run(enrollment + ["--apply"], now)
      let transport: FleetExchange.Transport = { channel, request in
        XCTAssertEqual(channel,"restricted")
        let packet = try FleetRequest.read(request.command(), actor:controller)
        return try EngineContext.$active.withValue(remote) {
          try FleetOperator.receive(packet, boundActor:controller, now:request.at)
        }
      }
      try test(remote, controller, target, transport)
    }
  }

  func testManagementPinsAllPreviewsAndSynchronizationToTheSelectedInstallation() throws {
    let now = epoch()
    try paired(now) { _,actor,target,_ in
      let panel = try FleetDisplay.panel(now:now)
      let sections = try XCTUnwrap(panel["sections"] as? [Fields])
      let machines = try XCTUnwrap(sections.first?["rows"] as? [Fields])
      let row = try XCTUnwrap(machines.first { $0["id"] as? String == "studio" })
      let forms = try XCTUnwrap(row["actions"] as? [Fields])
      let previews = forms.filter { ($0["arguments"] as? [String])?.first == "preview" }
      XCTAssertGreaterThan(previews.count,1)
      XCTAssertTrue(previews.allSatisfy { $0["expectedTarget"] as? String == target })
      let args = forms.compactMap { $0["arguments"] as? [String] }
      XCTAssertTrue(args.contains(["sync","studio","--expected-id",target]))
      XCTAssertTrue(args.contains(["history",target]))
      let blocked:FleetExchange.Transport = { _,_ in
        XCTFail("A changed installation must be rejected before making a connection")
        throw FleetOperator.denied
      }
      XCTAssertThrowsError(try FleetSync.run(Options(["sync","studio","--expected-id",actor]),now:now,transport:blocked)) {
        XCTAssertEqual(($0 as? EngineFailure)?.message,FleetOperator.changed.message)
      }
      XCTAssertThrowsError(try FleetExchange.execute(Options(["preview","studio","suspend","--expected-id",actor]),
                                                       now:now,transport:blocked))
    }
  }

  func testDefaultReadOnlyExplicitGrantExpiryAndRecovery() throws {
    try FleetFixtures.isolated {
      let now = epoch()
      XCTAssertThrowsError(try run(["preview","@local","suspend"], now))
      let actor = try identity(now)
      XCTAssertEqual(try identity(now),actor)
      XCTAssertThrowsError(try run(["preview","@local","suspend"], now))
      XCTAssertThrowsError(try run(["grant","self","--role","observer","--allow","maintenance","--apply"],now))
      XCTAssertThrowsError(try run(["grant","self","--role","operator","--allow","update","--apply"],now))
      XCTAssertThrowsError(try run(["grant","self","--role","administrator","--allow","runtime,anything","--apply"],now))
      let flags = ["grant","self","--role","operator","--allow","configuration,maintenance","--hours","1"]
      _ = try run(flags,now)
      XCTAssertThrowsError(try run(["preview","@local","suspend"],now))
      _ = try run(flags + ["--apply"],now)
      XCTAssertThrowsError(try run(["preview","@local","interval","45"],now))
      XCTAssertThrowsError(try run(["preview","@local","suspend","--apply"],now))
      XCTAssertThrowsError(try run(["preview","@local","suspend"],now + 3600))
      let expired = try XCTUnwrap(run(["preview","@local","suspend"],now)["request"] as? String)
      XCTAssertThrowsError(try run(["apply","@local",expired,"--apply"],now + 120))
      XCTAssertEqual(try FleetPolicy.load()?.suspended,false)
      let ticket = try run(["preview","@local","interval","180"],now)
      XCTAssertEqual(ticket["phase"] as? String,"prepared")
      XCTAssertEqual(ticket["before"] as? String,"60")
      let id = try XCTUnwrap(ticket["request"] as? String)
      XCTAssertThrowsError(try run(["apply","@local",id],now))
      XCTAssertEqual(try FleetPolicy.load()?.pollSeconds,60)
      let result = try run(["apply","@local",id,"--apply"],now + 1)
      XCTAssertEqual(result["phase"] as? String,"verified")
      XCTAssertEqual(try FleetPolicy.load()?.pollSeconds,180)
      XCTAssertThrowsError(try run(["apply","@local",id,"--apply"],now + 2))
      let inverse = try run(["recover","@local",id],now + 3)
      XCTAssertEqual(inverse["after"] as? String,"60")
      XCTAssertEqual(try FleetPolicy.load()?.pollSeconds,180)
      let reverse = try XCTUnwrap(inverse["request"] as? String)
      _ = try run(["apply","@local",reverse,"--apply"],now + 4)
      XCTAssertEqual(try FleetPolicy.load()?.pollSeconds,60)
      let audit = try XCTUnwrap(run(["audit","--request",reverse],now + 4)["rows"] as? [Fields])
      XCTAssertEqual(audit.compactMap { $0["outcome"] as? String },["verified","executing","prepared"])
    }
  }

  func testCompetingOperatorsAndRevocationInvalidatePreviews() throws {
    try FleetFixtures.isolated {
      let now = epoch()
      try identity(now)
      try grant("self","maintenance",now:now)
      let first = try XCTUnwrap(run(["preview","@local","suspend"],now)["request"] as? String)
      let second = try XCTUnwrap(run(["preview","@local","suspend"],now)["request"] as? String)
      _ = try run(["apply","@local",first,"--apply"],now + 1)
      XCTAssertThrowsError(try run(["apply","@local",second,"--apply"],now + 2))
      let resume = try XCTUnwrap(run(["preview","@local","resume"],now + 3)["request"] as? String)
      _ = try run(["deny","self","--apply"],now + 4)
      XCTAssertThrowsError(try run(["apply","@local",resume,"--apply"],now + 5))
      try grant("self","maintenance",now:now + 6)
      XCTAssertThrowsError(try run(["apply","@local",resume,"--apply"],now + 7))
      XCTAssertEqual(try FleetPolicy.load()?.suspended,true)
      XCTAssertThrowsError(try run(["preview","@local","resume","--unknown","yes"],now))
    }
  }

  func testRemoteChannelBindsMachineAndControllerAndKeepsAuditOnLoss() throws {
    let now = epoch()
    try paired(now) { remote, actor, target, call in
      let rows = try XCTUnwrap(run(["list","--group","lab","--tag","gpu"],now)["rows"] as? [Fields])
      XCTAssertEqual(rows.count,1)
      let preview = try Options(["preview","studio","suspend"])
      XCTAssertThrowsError(try FleetExchange.execute(preview,now:now,transport:call))
      try EngineContext.$active.withValue(remote) { try grant(actor,"maintenance",now:now) }
      var touched = false
      let blocked: FleetExchange.Transport = { _,_ in touched = true; throw FleetOperator.denied }
      XCTAssertThrowsError(try FleetExchange.execute(preview,now:now + 151,transport:blocked))
      XCTAssertFalse(touched)
      let ticket = try FleetExchange.execute(preview,now:now,transport:call)
      let id = try XCTUnwrap(ticket["request"] as? String)
      XCTAssertEqual(ticket["target"] as? String,target)
      let apply = try Options(["apply","studio",id,"--apply"])
      let interrupted: FleetExchange.Transport = { channel, request in
        _ = try call(channel, request)
        throw FleetOperator.uncertain
      }
      XCTAssertThrowsError(try FleetExchange.execute(apply,now:now + 1,transport:interrupted))
      XCTAssertThrowsError(try FleetExchange.execute(apply,now:now + 2,transport:blocked))
      XCTAssertFalse(touched)
      let audit = try XCTUnwrap(run(["audit","--request",id],now + 3)["rows"] as? [Fields])
      XCTAssertEqual(audit.first?["outcome"] as? String,"uncertain")
      let status = try FleetExchange.execute(Options(["status","studio",id]),now:now + 4,transport:call)
      XCTAssertEqual(status["phase"] as? String,"verified")
      let recovered = try FleetExchange.execute(Options(["recover","studio",id]),now:now + 5,transport:call)
      let inverse = try XCTUnwrap(recovered["request"] as? String)
      _ = try FleetExchange.execute(Options(["apply","studio",inverse,"--apply"]),now:now + 6,transport:call)
      XCTAssertEqual(try EngineContext.$active.withValue(remote) { try FleetPolicy.load()?.suspended },false)
      _ = try run(["revoke","studio","--apply"],now + 7)
      XCTAssertThrowsError(try FleetExchange.execute(preview,now:now + 8,transport:blocked))
      XCTAssertFalse(touched)
      XCTAssertEqual(MachineReport.combined(nil).items.count,0)
    }
  }

  // Companion to Tests/fleet_pair.py. Use the actual controller and target
  // state machines, replacing only SSH with the typed in-memory transport.
  func testPairedIntervalRecoverySyncAndRevocation() throws {
    let now = epoch() / 60 * 60
    try paired(now) { remote, actor, target, relay in
      let transport: FleetExchange.Transport = { channel, packet in
        XCTAssertEqual(packet.actor,actor)
        XCTAssertEqual(packet.target,target)
        let reply = try relay(channel,packet)
        let wire = try JSONEncoder().encode(reply)
        XCTAssertFalse(String(decoding:wire,as:UTF8.self).contains("private-test"))
        return try JSONDecoder().decode(FleetResponse.self,from:wire)
      }
      func change(_ args:[String]) throws -> Fields {
        try FleetExchange.execute(Options(args),now:now,transport:transport)
      }
      func sync(_ mode:String) throws -> Fields {
        try FleetSync.run(Options(["sync","studio","--sync",mode,"--since",String(now-300)]),
                          now:now,transport:transport)
      }
      func audit(_ id:String) throws -> [String] {
        let rows = try XCTUnwrap(run(["audit","--request",id],now)["rows"] as? [Fields])
        return rows.compactMap { $0["outcome"] as? String }
      }
      func interval() throws -> Int {
        try EngineContext.$active.withValue(remote) { try XCTUnwrap(FleetPolicy.load()?.pollSeconds) }
      }
      try EngineContext.$active.withValue(remote) {
        _ = try run(["grant",actor,"--role","observer","--allow","history","--apply"],now)
        let index = try Archive(write:true)
        let fact = Fact(time:now-70,source:0,model:"private-test-model",session:"CX-private-test",
                        counts:Counts(fresh:20,cached:10,output:5))
        try index.save([("private-test-1",fact),("private-test-1",fact)],changes:[:],
                       samples:[FleetFixtures.impact(now-180).load,FleetFixtures.impact(now-60).load])
        try index.saveCoverage(IndexResult(now:now-60),changed:true)
      }
      let preview = ["preview","studio","interval","120"]
      XCTAssertThrowsError(try change(preview))
      XCTAssertThrowsError(try sync("usage"))
      let resources = try sync("history")
      XCTAssertEqual(resources["minutes"] as? Int,5)
      XCTAssertEqual(resources["points"] as? Int,2)
      XCTAssertEqual(resources["missingMinutes"] as? Int,3)
      XCTAssertEqual(resources["usageRows"] as? Int,0)
      try EngineContext.$active.withValue(remote) { try grant(actor,"history,usage,configuration",now:now) }
      for _ in 0..<2 {
        let data = try sync("usage")
        XCTAssertEqual(data["usageRows"] as? Int,1)
        let id = try XCTUnwrap(data["request"] as? String)
        XCTAssertEqual(try audit(id),["received"])
        XCTAssertEqual(try EngineContext.$active.withValue(remote) { try audit(id) },["exported"])
      }
      let traffic = try FleetTimeline.usage(key:target,since:now-300,until:now)
      XCTAssertEqual(traffic.count,1)
      XCTAssertEqual(traffic.first?.fresh,20)
      XCTAssertEqual(traffic.first?.cached,10)
      XCTAssertEqual(traffic.first?.output,5)
      XCTAssertEqual(traffic.first?.records,1)
      XCTAssertEqual(try FleetSync.cursor(key:target,usage:true),now)
      let prepared = try change(preview)
      let first = try XCTUnwrap(prepared["request"] as? String)
      XCTAssertEqual(try interval(),60)
      let verified = ["verified","executing","prepared"]
      XCTAssertEqual(try change(["apply","studio",first,"--apply"])["phase"] as? String,"verified")
      XCTAssertEqual(try interval(),120)
      XCTAssertThrowsError(try change(["apply","studio",first,"--apply"]))
      XCTAssertEqual(try change(["status","studio",first])["phase"] as? String,"verified")
      let reverse = try change(["recover","studio",first])
      XCTAssertEqual(reverse["after"] as? String,"60")
      let recovery = try XCTUnwrap(reverse["request"] as? String)
      XCTAssertNotEqual(first,recovery)
      XCTAssertEqual(try interval(),120)
      _ = try change(["apply","studio",recovery,"--apply"])
      XCTAssertEqual(try interval(),60)
      for request in [first,recovery] {
        XCTAssertEqual(try audit(request),verified)
        XCTAssertEqual(try EngineContext.$active.withValue(remote) { try audit(request) },verified)
      }
      let pending = try XCTUnwrap(change(preview)["request"] as? String)
      _ = try EngineContext.$active.withValue(remote) { try run(["deny",actor,"--apply"],now) }
      XCTAssertThrowsError(try change(["apply","studio",pending,"--apply"]))
      XCTAssertEqual(try interval(),60)
      XCTAssertEqual(try audit(pending).first,"uncertain")
      XCTAssertEqual(try EngineContext.$active.withValue(remote) { try audit(pending) }.first,"rejected")
      XCTAssertThrowsError(try sync("history"))
      _ = try run(["revoke","studio","--apply"],now)
      let blocked: FleetExchange.Transport = { _,_ in
        XCTFail("Revoked device reached transport")
        throw FleetOperator.denied
      }
      XCTAssertThrowsError(try FleetExchange.execute(Options(preview),now:now,transport:blocked))
      XCTAssertThrowsError(try FleetSync.run(Options(["sync","studio"]),now:now,transport:blocked))
    }
  }

  func testObserverAndMissingDirectRouteFailBeforeTransport() throws {
    let now = epoch()
    try paired(now,role:"observer") { _,_,target,_ in
      let preview = try Options(["preview","studio","suspend"])
      let denied: FleetExchange.Transport = { _,_ in XCTFail("Unexpected transport"); throw FleetOperator.denied }
      XCTAssertThrowsError(try FleetExchange.execute(preview,now:now,transport:denied))
      let registered = try XCTUnwrap(FleetHub.list().first)
      try FleetHub.pause(registered,true)
      XCTAssertThrowsError(try FleetExchange.Destination("studio",now:now,mutation:true))
      try FleetHub.pause(registered,false)
      let wrong = FleetFixtures.report("studio",now,id:FleetID.make())
      try HubRole.write(JSONEncoder().encode(wrong),FleetHub.file(registered))
      XCTAssertThrowsError(try FleetExchange.Destination("studio",now:now,mutation:true))
      XCTAssertThrowsError(try run(["enroll","studio","--id",target,"--channel","another","--apply"],now))
      try fm.removeItem(at:FleetHub.file(registered))
      try HubRole.write(JSONEncoder().encode(FleetFixtures.report("studio",now,id:target)),
                        home.appendingPathComponent("studio.agentmeter.json"))
      XCTAssertEqual(MachineReport.combined(home).items.count,1)
      XCTAssertThrowsError(try FleetExchange.Destination("studio",now:now,mutation:false))
    }
  }

  func testEndpointAcceptsOnlyRestrictedActorAndTypedData() throws {
    try FleetFixtures.isolated {
      let now = epoch()
      let packet = FleetRequest(kind:.preview,id:FleetID.make(),actor:FleetFixtures.north,
                                target:FleetFixtures.south,at:now,change:.init(operation:.interval,value:"120"))
      let wire = try packet.command()
      XCTAssertEqual(try FleetRequest.read(wire,actor:FleetFixtures.north),packet)
      XCTAssertThrowsError(try FleetRequest.read(wire,actor:FleetFixtures.south))
      XCTAssertThrowsError(try FleetRequest.read(wire+" ",actor:FleetFixtures.north))
      XCTAssertThrowsError(try FleetRequest.read("wrong prefix",actor:FleetFixtures.north))
      XCTAssertThrowsError(try FleetOperator.receive(packet,boundActor:FleetFixtures.north,now:now + 31))
      XCTAssertThrowsError(try run(["exchange",wire],now))
      var invalid = packet
      invalid.change = FleetChange(operation:.load,value:"bad/../model")
      XCTAssertThrowsError(try invalid.command())
      invalid = packet
      invalid.schema = 99
      XCTAssertThrowsError(try invalid.command())
    }
  }
}

extension FleetManagementTests {
  func testLostBeforeDispatchKeepsControllerUncertaintyAndNoRetry() throws {
    let now = epoch()
    try paired(now) { remote, actor, _, call in
      try EngineContext.$active.withValue(remote) { try grant(actor,"maintenance",now:now) }
      let preview = try FleetExchange.execute(Options(["preview","studio","suspend"]),now:now,transport:call)
      let id = try XCTUnwrap(preview["request"] as? String)
      let apply = try Options(["apply","studio",id,"--apply"])
      var submitted = 0
      let lost: FleetExchange.Transport = { _,_ in submitted += 1; throw FleetOperator.unavailable }
      XCTAssertThrowsError(try FleetExchange.execute(apply,now:now+1,transport:lost))
      let status = try FleetExchange.execute(Options(["status","studio",id]),now:now+2,transport:call)
      XCTAssertEqual(status["phase"] as? String,"uncertain")
      XCTAssertEqual(status["targetPhase"] as? String,"prepared")
      XCTAssertNotNil(status["warning"])
      XCTAssertThrowsError(try FleetExchange.execute(apply,now:now+3,transport:lost))
      XCTAssertEqual(submitted,1)
      XCTAssertEqual(try EngineContext.$active.withValue(remote) { try FleetPolicy.load()?.suspended },false)
    }
  }

  func testStaleGrantReviewAndOptOut() throws {
    let now = epoch()
    try paired(now) { _, actor, target, _ in
      XCTAssertThrowsError(try run(["grant","self","--role","observer","--allow","usage"],now))
      XCTAssertThrowsError(try run(["enroll","studio","--id",target,"--channel","STUDIO"],now))
      let flags = ["grant","self","--role","operator","--allow","maintenance"]
      let old = try XCTUnwrap(run(flags,now)["revision"] as? String)
      _ = try run(["label","studio","--group","other","--apply"],now)
      XCTAssertThrowsError(try run(flags+["--apply","--expected",old],now))
      _ = try run(flags+["--apply"],now)
      XCTAssertEqual(MachineReport(name:"example",platform:"Linux",sample:FleetFixtures.impact(now)).machineID,actor)
      _ = try run(["disable","--apply"],now)
      XCTAssertNil(MachineReport(name:"example",platform:"Linux",sample:FleetFixtures.impact(now)).machineID)
      XCTAssertTrue(try XCTUnwrap(FleetPolicy.load()).grants.isEmpty)
      XCTAssertTrue(try XCTUnwrap(FleetPolicy.load()?.devices["studio"]?.revoked))
      XCTAssertThrowsError(try run(flags+["--apply"],now))
      XCTAssertEqual(try identity(now),actor)
      let peer = try XCTUnwrap(FleetHub.list().first)
      XCTAssertThrowsError(try run(["forget","studio","--apply"],now))
      try FleetHub.remove(peer)
      _ = try run(["forget","studio","--apply"],now)
      XCTAssertTrue(try XCTUnwrap(FleetPolicy.load()).devices.isEmpty)
      XCTAssertTrue(try XCTUnwrap(FleetPolicy.load()).grants.isEmpty)
    }
  }

  func testLegacyAuditSchemaAndGrantSubject() throws {
    try FleetFixtures.isolated {
      do {
        let db = try IndexDatabase(url:FleetJournal.file,write:true,create:true)
        try db.run("""
          CREATE TABLE audit(seq INTEGER PRIMARY KEY AUTOINCREMENT, observed INTEGER NOT NULL,
            actor TEXT NOT NULL, target TEXT NOT NULL, request TEXT NOT NULL, operation TEXT NOT NULL, outcome TEXT NOT NULL);
          INSERT INTO audit(observed,actor,target,request,operation,outcome) VALUES(1,'a','b','c','grant','verified');
          PRAGMA user_version=1;
          """)
      }
      let now = epoch()
      XCTAssertEqual(try FleetJournal(write:false).entries(limit:1).first?["timestamp"] as? Int,1)
      let owner = try identity(now)
      try grant(FleetFixtures.north,"maintenance",now:now)
      let events = try FleetJournal(write:false).entries(limit:6)
      XCTAssertEqual(events.first?["subject"] as? String,FleetFixtures.north)
      XCTAssertEqual(events.first?["actor"] as? String,owner)
      XCTAssertEqual(events.first?["target"] as? String,owner)
      XCTAssertEqual(events.last?["timestamp"] as? Int,1)
    }
  }
}
