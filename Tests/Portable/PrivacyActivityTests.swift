import Foundation
import XCTest
@testable import AgentMeterEngine

final class PrivacyActivityTests:XCTestCase {
  let now = 1_800_000_000
  typealias Reading = AIPrivacyActivity

  private func seed(_ id:String,age:Int,fields:[String:Int]?,source:Int = 1) -> (String,Fact) {
    (id,Fact(time:now-age,source:source,model:"private-model",session:"CC-private-thread",
             counts:Counts(fresh:75,cached:4,output:5,telemetry:fields)))
  }
  func testOnlyExplicitPrivacyReadsBoundedNumericResponses() throws {
    try FleetFixtures.isolated {
      let archive = try Archive(write:true)
      let first = seed("private-id",age:1,fields:["tool-calls":4,"searches":2,"fetches":1,"private-key":8124])
      try archive.save([first,first,
        seed("b",age:60,fields:nil),
        seed("c",age:86399,fields:["tool-calls":3,"searches":0,"fetches":0,"audio-input":17,"remote-execution":1]),
        seed("d",age:86400,fields:["searches":800]),
        seed("e",age:-1,fields:["fetches":900])],changes:[:],samples:[])
      let facts = try Reading.read(at:now)
      let report = try XCTUnwrap(facts["claude"])
      XCTAssertEqual(report.sums,["tool-calls":7,"searches":2,"fetches":1,"audio-input":17])
      XCTAssertEqual(report.known,["tool-calls":2,"searches":2,"fetches":2,"audio-input":1])
      XCTAssertEqual(report.records,3)
      XCTAssertEqual(report.latest,now-1)
      let ordinary = AIPrivacyEvidence.capture(now:now,details:false)
      XCTAssertNil(ordinary.activity["claude"]?.recorded)
      let explicit = AIPrivacyEvidence.capture(now:now,details:true)
      XCTAssertEqual(explicit.activity["claude"]?.recorded,report)
      XCTAssertEqual(AIPrivacyEvidence.checked(explicit.json,platform:FleetInspection.platformName,now:now),explicit)
      let raw = try EngineRouter.query(["doctor","--privacy","--json"],now:now)
      let reportData = try XCTUnwrap(raw["privacy"] as? ObjectMap)
      let app = try XCTUnwrap((reportData["apps"] as? [ObjectMap])?.first { $0["id"] as? String == "claude" })
      let signals = try XCTUnwrap(app["observations"] as? ObjectMap)
      let requests = try XCTUnwrap(signals["requests"] as? ObjectMap)
      XCTAssertEqual(requests["from"] as? Int,now-86_399)
      XCTAssertEqual(requests["until"] as? Int,now+1)
      XCTAssertEqual(requests["records"] as? Int,3)
      XCTAssertEqual(requests["counts"] as? [String:Int],report.sums)
      XCTAssertEqual(requests["known"] as? [String:Int],report.known)
      XCTAssertNil(signals["tcp"])
      let rendered = try EngineRouter.output(["doctor","--privacy"],result:raw)
      XCTAssertTrue(rendered.contains("Web searches"))
      XCTAssertTrue(rendered.contains("2 of 3"))
      XCTAssertTrue(rendered.contains("1 of 3"))
      XCTAssertTrue(rendered.contains("Audio input tokens"))
      XCTAssertFalse(rendered.contains("Remote execution"))
      let bytes = try JSONSerialization.data(withJSONObject:[explicit.json,raw])
      for word in ["private-id","private-thread","private-model","private-key",home.path] {
        XCTAssertFalse(String(decoding:bytes,as:UTF8.self).contains(word))
      }
    }
  }

  func testPartialShowsNewestResponsesAndNeverHidesAnExplicitZero() throws {
    try FleetFixtures.isolated {
      let archive = try Archive(write:true)
      let rows = (1...Reading.perProfile+2).map { index in
        seed(String(index),age:index,fields:["searches":index <= Reading.perProfile ? 0:87])
      }
      try archive.save(rows,changes:[:],samples:[])
      let result = try XCTUnwrap(Reading.read(at:now)["claude"])
      XCTAssertTrue(result.limited)
      let expected = min(Reading.perProfile,Reading.maxRecords/Source.defaults.count)
      XCTAssertEqual(result.records,expected)
      XCTAssertEqual(result.sums["searches"],0)
      XCTAssertEqual(result.known["searches"],expected)
      XCTAssertNil(result.sums["fetches"])
      XCTAssertEqual(result.rows.first?["value"] as? String,"0")
      XCTAssertTrue((result.rows.first?["note"] as? String)?.contains("Partial sample") == true)
    }
  }

  func testFleetReviewAcceptsOnlyFixedAggregatesAndReportedRemoteExecution() throws {
    var r = Reading()
    r.add(["remote-execution":1,"audio-output":4,"unknown-value":1234],at:now,family:"local")
    r.add(["tool-calls":-1,"fetches":2_000_000_000],at:now,family:"local")
    XCTAssertTrue(r.valid("local",at:now))
    XCTAssertEqual(r.rows.first?["state"] as? String,"review")
    XCTAssertEqual(r.sums,["remote-execution":1,"audio-output":4])
    XCTAssertFalse(r.valid("claude",at:now))
    var sample = AIPrivacyEvidence()
    sample.activity["local"] = .init(recorded:r)
    for os in ["macOS","Windows","Linux"] {
      XCTAssertEqual(AIPrivacyEvidence.checked(sample.json,platform:os,now:now),sample)
    }
    var tampered = sample
    tampered.activity["local"]?.recorded?.sums["secret"] = 12
    tampered.activity["local"]?.recorded?.known["secret"] = 1
    XCTAssertNil(AIPrivacyEvidence.checked(tampered.json,platform:"macOS",now:now))
    tampered = sample
    tampered.activity["local"]?.recorded?.known["audio-output"] = 5
    XCTAssertNil(AIPrivacyEvidence.checked(tampered.json,platform:"Windows",now:now))
    tampered = sample
    tampered.activity["local"]?.recorded?.latest = now-86_400
    XCTAssertNil(AIPrivacyEvidence.checked(tampered.json,platform:"Linux",now:now))
  }

  func testOlderAndSharedObservationsUseTheirOwnActivityInOverview() throws {
    try FleetFixtures.isolated {
      let peer = FleetPeer(host:"studio",windows:true,models:false)
      try FleetHub.add(peer)
      var sample = FleetFixtures.report(peer.id,now)
      sample.agentMeterVersion = "0.9.1"
      sample.tools = [FleetTool(id:"Gemini",processes:2,children:1,writeBps:251)]
      try FleetHub.save(sample,for:peer)
      let raw = try DeveloperDiagnostics.run(["--machine","studio"],now:now)
      let doc = try XCTUnwrap(raw["privacy"] as? ObjectMap)
      XCTAssertEqual(doc["detected"] as? Int,1)
      XCTAssertEqual(doc["detailed"] as? Bool,false)
      XCTAssertEqual((doc["apps"] as? [ObjectMap])?.first?["id"] as? String,"gemini")
      XCTAssertTrue(JSONSerialization.isValidJSONObject(raw))
      XCTAssertNil((doc["apps"] as? [ObjectMap])?.first?["observations"])
    }
  }
}
