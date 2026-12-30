import Foundation
import XCTest
@testable import AgentMeterEngine

/// No SSH, provider checks or user profiles. The typed exchange stays within
/// two temporary contexts and a small archive of invented response counts.
final class FleetQuotaExplanationTests:XCTestCase {
  typealias Options = FleetControlCommand.Options
  typealias Row = ObjectMap
  let now = 1_800_000_000

  private func seed(_ reporter:EngineContext,_ actor:String) throws {
    try EngineContext.$active.withValue(reporter) {
      _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights",
                                        "--hours","1","--apply"],now:now)
      let db = try Archive(write:true)
      func event(_ time:Int,source:Int = 0) -> Fact {
        Fact(time:time,source:source,model:"private-local-model",session:"private-local-session",
             counts:Counts(fresh:10,cached:3,output:7))
      }
      let facts = [("before",event(now-1800)),("within",event(now-600)),("through",event(now)),
                   ("after",event(now+1)),("other",event(now-60,source:1))]
      func quota(_ used:Double,_ time:Int) -> Sample {
        Sample(provider:0,minutes:300,used:used,reset:now+9000,time:time,feed:"Codex session")
      }
      try db.save(facts,changes:[:],samples:[],quotas:[quota(30,now-1800),quota(40,now-900),quota(50,now)])
      try db.saveCoverage(IndexResult(now:now),changed:true)
    }
  }

  private func first(_ report:Row) throws -> Row {
    try XCTUnwrap((report["windows"] as? [Row])?.first)
  }

  func testMatchingIndexIntervalIsReadOnlyOnRequestAndFollowsTheGrant() throws {
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      try seed(reporter,actor)
      let base = ["inspect","studio","quotas","--latest","--expected-id",target]
      let live = ["--source","live"]
      let ordinary = try FleetTools.inspect(Options(base+live),now:now,transport:send)
      XCTAssertNil(ordinary["days"])
      let current = try first(ordinary)
      XCTAssertNil(current["explanation"])
      let token = try XCTUnwrap(current["account"] as? String)
      let selected = base + ["--account",token,"--explain"]
      let noContact:FleetExchange.Transport = { _,_ in
        XCTFail("A cached or unavailable report must not initiate a live request")
        throw FleetTools.invalid
      }
      XCTAssertThrowsError(try FleetTools.inspect(Options(selected),now:now+1,transport:noContact))
      var requests = 0
      let report = try FleetTools.inspect(Options(selected+live),now:now+2) { channel,packet in
        requests += 1
        XCTAssertTrue(packet.tool?.explainQuota == true)
        XCTAssertEqual(packet.quotaPace,true)
        let response = try send(channel,packet)
        let page = try XCTUnwrap(response.inspection)
        let projected = try XCTUnwrap(JSONSerialization.jsonObject(with:page.data) as? Row)
        let history = try XCTUnwrap(projected["days"] as? Row)
        XCTAssertEqual(history["asOf"] as? Int,self.now)
        for field in ["title","detail","weekdays","dates","profile","provider","account"] {
          XCTAssertNil(history[field],field)
        }
        let wire = String(decoding:page.data,as:UTF8.self)
        for privateValue in ["private-local","explanationDisplay","planGuidance","paceDisplay","sustainablePointsPerHour"] {
          XCTAssertFalse(wire.contains(privateValue),privateValue)
        }
        return response
      }
      XCTAssertEqual(requests,1)
      let row = try first(report)
      let explanation = try XCTUnwrap(row["explanation"] as? Row)
      let totals = try XCTUnwrap(explanation["totals"] as? Row)
      XCTAssertEqual(explanation["state"] as? String,"observed")
      XCTAssertEqual(explanation["from"] as? Int,now-1800)
      XCTAssertEqual(explanation["asOf"] as? Int,now)
      XCTAssertEqual(totals["responses"] as? Int,2)
      XCTAssertEqual(totals["total"] as? Int,40)
      XCTAssertEqual((explanation["sessions"] as? [Row])?.first?["rank"] as? Int,1)
      XCTAssertEqual((explanation["models"] as? [Row])?.first?["rank"] as? Int,1)
      let display = try XCTUnwrap(report["display"] as? Row)
      let panel = try XCTUnwrap(display["usage"] as? Row)
      XCTAssertEqual((report["days"] as? Row)?["minutes"] as? Int,300)
      XCTAssertEqual((report["days"] as? Row)?["validUntil"] as? Int,now+153)
      XCTAssertEqual(((panel["days"] as? Row)?["weekdays"] as? [Row])?.count,7)
      let presentation = try XCTUnwrap(((panel["sections"] as? [Row])?.first?["paceRows"] as? [Row])?.first)
      XCTAssertEqual(presentation["account"] as? String,token)
      XCTAssertEqual((presentation["explanationDisplay"] as? Row)?["validUntil"] as? Int,now+153)
      XCTAssertNotNil(presentation["planGuidance"])
      let offline = try FleetTools.inspect(Options(selected),now:now+15,transport:noContact)
      XCTAssertNotNil(try first(offline)["explanationDisplay"])
      let stale = try FleetTools.inspect(Options(selected),now:now+200,transport:noContact)
      XCTAssertNil(try first(stale)["explanation"])
      XCTAssertNil(try first(stale)["explanationDisplay"])
      XCTAssertNil(try first(stale)["planGuidance"])
      XCTAssertNil(stale["plans"])
      XCTAssertEqual((stale["days"] as? Row)?["historical"] as? Bool,true)
      XCTAssertNil((stale["days"] as? Row)?["validUntil"])
      XCTAssertNil((stale["days"] as? Row)?["reset"])
      XCTAssertEqual(try first(stale)["usedPct"] as? Double,50)
      try EngineContext.$active.withValue(reporter) {
        _ = try FleetControlCommand.run(["deny",actor,"--apply"],now:now+201)
      }
      try FleetDetailFixture.matchReporterPlatform(target,now:now+201)
      XCTAssertThrowsError(try FleetTools.inspect(Options(selected+live),now:now+201,transport:send))
      XCTAssertThrowsError(try FleetTools.inspect(Options(selected),now:now+201,transport:noContact))
    }
  }

  func testOldReporterKeepsOrdinaryReadAndExplainsTheVersionFloorBeforeContact() throws {
    try FleetDetailFixture.paired(now:now) { _,_,target,_ in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      let peer = try XCTUnwrap(FleetHub.list().first { $0.id == "studio" })
      var report = MachineReport(name:peer.id,platform:FleetInspection.platformName,sample:FleetFixtures.impact(now))
      report.machineID = target
      report.agentMeterVersion = "0.8.1"
      try FleetHub.save(report,for:peer)
      let catalog = try FleetTools.catalog(Options(["tools","studio"]),now:now)
      let quotas = try XCTUnwrap((catalog["tools"] as? [Row])?.first { $0["name"] as? String == "quotas" })
      let flags = try XCTUnwrap(quotas["unavailableSwitches"] as? [String:String])
      XCTAssertEqual(flags["--explain"],FleetTools.explanationRequirement)
      XCTAssertNil(flags["--latest"])
      let operations = try XCTUnwrap(catalog["actions"] as? [Row])
      for name in ["kwh-budget","electricity-budget","local-budget","power-calibration"] {
        let action = try XCTUnwrap(operations.first { $0["name"] as? String == name })
        XCTAssertEqual(action["eligibleRole"] as? Bool,false)
        XCTAssertTrue((action["unsupportedReason"] as? String)?.contains("0.9.0") == true)
      }
      let options = try Options(["inspect","studio","quotas","--explain","--source","live"])
      XCTAssertThrowsError(try FleetTools.inspect(options,now:now) { _,_ in
        XCTFail("The older reporter cannot validate this selector")
        throw FleetTools.invalid
      }) { error in
        XCTAssertEqual((error as? EngineFailure)?.message,FleetTools.explanationRequirement)
      }
    }
  }

  func testNewerRoutineReadClearsAnOldExplanationAfterARefillOrPushedReset() throws {
    for sameDeadline in [true,false] {
      try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
        try FleetDetailFixture.matchReporterPlatform(target,now:now)
        try seed(reporter,actor)
        let base = ["inspect","studio","quotas","--latest","--expected-id",target]
        let live = ["--source","live"]
        let old = try FleetTools.inspect(Options(base+["--explain"]+live),now:now,transport:send)
        let row = try first(old)
        let account = try XCTUnwrap(row["account"] as? String)
        XCTAssertNotNil(row["explanationDisplay"])
        XCTAssertEqual((row["pace"] as? Row)?["state"] as? String,"projected")
        let reset = now + (sameDeadline ? 9000 : 8900)
        let used = sameDeadline ? 12.0 : 50.0
        try EngineContext.$active.withValue(reporter) {
          let fresh = Sample(provider:0,minutes:300,used:used,reset:reset,time:now+10,feed:"Codex session")
          try Archive(write:true).save([],changes:[:],samples:[],quotas:[fresh])
        }
        let recent = try FleetTools.inspect(Options(base+["--account",account,"--by","5h"]+live),
                                            now:now+10,transport:send)
        let changed = try first(recent)
        XCTAssertEqual(changed["reset"] as? Int,reset)
        XCTAssertEqual(changed["usedPct"] as? Double,used)
        XCTAssertNil((changed["pace"] as? Row)?["remainingSeconds"])
        let previous = try FleetTools.inspect(Options(base+["--explain"]),now:now+12) { _,_ in
          XCTFail("Revalidating a cached explanation cannot start a remote read")
          throw FleetTools.invalid
        }
        XCTAssertEqual((previous["fleet"] as? Row)?["quotaSuperseded"] as? Bool,true)
        let older = try first(previous)
        XCTAssertEqual(older["superseded"] as? Bool,true)
        XCTAssertEqual(older["remainingPct"] as? Int,50)
        for field in ["pace","paceDisplay","paceValidUntil","explanation","explanationDisplay","planGuidance"] {
          XCTAssertNil(older[field],field)
        }
      }
    }
  }

  func testDeliveredSummaryRevisionFollowsQuotaChangesOnlyAndInvalidatesLiveForecasts() throws {
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      try seed(reporter,actor)
      let peer = try XCTUnwrap(FleetHub.list().first { $0.id == "studio" })
      func delivered(_ stamp:Int,used:Double,reset:Int) throws -> String {
        var report = MachineReport(name:"studio",platform:FleetInspection.platformName,
                                  sample:FleetFixtures.impact(stamp))
        report.machineID = target
        let values = ["sourceIndex":0.0,"minutes":300.0,"observed":Double(stamp),"reset":Double(reset),
                      "usedPct":used,"remainingPct":100-used]
        report.readings = ["quotas":[FleetReading(tool:"Codex",values:values,account:"PABCDEF")]]
        try FleetHub.save(report,for:peer)
        let catalog = try FleetTools.catalog(Options(["tools","studio"]),now:stamp)
        let revision = try XCTUnwrap(catalog["quotaRevision"] as? String)
        let root = try FleetControlCommand.run(["list","--dashboard","--selected","studio"],now:stamp)
        let computer = try XCTUnwrap((root["dashboard"] as? [Row])?.first { $0["machineID"] as? String == target })
        XCTAssertEqual(computer["quotaRevision"] as? String,revision)
        XCTAssertFalse(revision.contains("PABCDEF"))
        return revision
      }
      let revision = try delivered(now,used:50,reset:now+9000)
      let base = ["inspect","studio","quotas","--latest","--explain"]
      let live = try FleetTools.inspect(Options(base+["--source","live"]),now:now,transport:send)
      XCTAssertEqual((live["fleet"] as? Row)?["quotaRevision"] as? String,revision)
      XCTAssertNotNil(try first(live)["explanation"])
      XCTAssertEqual(try delivered(now+5,used:50,reset:now+9000),revision)
      let same = try FleetTools.inspect(Options(base),now:now+6,transport:send)
      XCTAssertNotNil(try first(same)["explanation"])
      let refill = try delivered(now+10,used:12,reset:now+9000)
      XCTAssertNotEqual(refill,revision)
      let changed = try FleetTools.inspect(Options(base),now:now+11,transport:send)
      XCTAssertEqual((changed["fleet"] as? Row)?["quotaRevision"] as? String,refill)
      XCTAssertNil(try first(changed)["explanation"])
      XCTAssertNil(try first(changed)["pace"])
      XCTAssertNotEqual(try delivered(now+12,used:12,reset:now+8100),refill)
    }
  }
}
