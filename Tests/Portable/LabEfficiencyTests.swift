import Foundation
import XCTest
@testable import AgentMeterEngine

/// Fixed request counters in two isolated archives. No inference or sensor calls.
final class LabEfficiencyTests:XCTestCase {
  private let now = 1_800_000_000
  private typealias Row = ObjectMap
  private struct PreviousInspection:Decodable { let data:Data }

  private func request(_ id:String,_ output:Int,_ wh:Double?,version:String = "1.0",
                       model:String = "private-model",failed:Bool = false) -> Row {
    var meta:Row = ["runtime":"vllm","platform":"linux","host_id":"0123456789abcdef",
                    "runtime_version":version,"model_revision":"m1","quantization":"Q4",
                    "context_tokens":4096,"concurrency":1,"queue_depth":0,"state":"warm"]
    meta["request_energy_wh"] = wh
    if failed { meta["event"] = "failed" }
    let metrics:Row = ["time_to_first_token_ms":100,"generation_time_ms":250,
                       "mean_itl_ms":2.5,"queue_time_ms":10]
    return ["id":id,"created":now-(version == "1.0" ? 300:100),"model":model,
            "agentmeter":meta,"usage":["prompt_tokens":20,"completion_tokens":output],"metrics":metrics]
  }

  private func seed() throws {
    let h = History()
    h.tick(now)
    let reader = LogReader(h)
    let events = [
      request("private-first",100,0.01),request("private-second",900,0.04),
      request("private-failure",10,0.01,failed:true),request("private-missing",100,nil)
    ]
    for row in events + [events[0]] { reader.local(row,sources.count-1) }
    let archive = try Archive(write:true)
    try archive.save(h.pending,changes:[:],samples:[],labEvents:h.labEvents,index:IndexResult(now:now))
  }

  private func check(_ report:Row) throws {
    let rows = try XCTUnwrap(report["rows"] as? [Row])
    XCTAssertEqual(rows.count,1)
    let row = try XCTUnwrap(rows.first)
    XCTAssertEqual(row["requests"] as? Int,4)
    XCTAssertEqual(row["failures"] as? Int,1)
    XCTAssertEqual(try XCTUnwrap(row["energyWh"] as? Double),0.06,accuracy:1e-12)
    let e = try XCTUnwrap(row["efficiency"] as? Row)
    XCTAssertEqual(e["scope"] as? String,"request")
    XCTAssertEqual(e["requests"] as? Int,4)
    XCTAssertEqual(e["eligible"] as? Int,2)
    XCTAssertEqual(e["outputTokens"] as? Int,1_000)
    XCTAssertEqual(e["eligibleWh"] as? Double,0.05)
    XCTAssertEqual(e["joules"] as? Double,180)
    XCTAssertEqual(e["tokensPerJoule"] as? Double,1_000.0/180)
    XCTAssertEqual(e["value"] as? String,"5.56")
    XCTAssertNotNil((row["metrics"] as? [String:Row])?["ttft-ms"])
    XCTAssertNotNil((row["metrics"] as? [String:Row])?["decode-tps"])
  }

  func testSummaryAndAuthorizedHistoryStayPairedAcrossReporterVersions() throws {
    let local = Source(label:"private-feed",key:"LOC",kind:6,path:"~/local",enabled:true)
    try FleetDetailFixture.paired(now:now,profiles:Source.defaults+[local]) { remote,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      let binding = try FleetTools.Binding("studio",expected:target)
      var query = FleetToolQuery(name:.lab)
      query.selections = ["--details":""]
      XCTAssertThrowsError(try FleetTools.inspect(binding,query:query,source:"live",now:now,transport:send))
      try EngineContext.$active.withValue(remote) {
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights",
                                         "--hours","1","--apply"],now:now)
        try seed()
        let direct = try EngineRouter.query(["lab","--details","--json"],now:now)
        try check(direct)
        XCTAssertTrue(LabCommand.table(direct).contains("Output tokens/J  5.56"))
      }
      let live = try FleetTools.inspect(binding,query:query,source:"live",now:now+1) { channel,packet in
        let response = try send(channel,packet)
        let page = try XCTUnwrap(response.inspection)
        let bytes = try JSONEncoder().encode(page)
        XCTAssertFalse(String(decoding:bytes,as:UTF8.self).contains("private-"))
        let legacy = try JSONDecoder().decode(PreviousInspection.self,from:bytes)
        XCTAssertEqual(legacy.data,page.data)
        XCTAssertFalse(String(decoding:page.data,as:UTF8.self).contains("efficiency"))
        let old = FleetInspection(actor:actor,target:target,query:query,grant:page.grant,sampledAt:page.sampledAt,
          expiresAt:page.expiresAt,platform:page.platform,version:"0.9.2",data:legacy.data)
        let reply = try old.result(binding:binding,source:"live",now:now+2)
        let row = try XCTUnwrap((reply["rows"] as? [Row])?.first)
        let efficiency = try XCTUnwrap(row["efficiency"] as? Row)
        XCTAssertEqual(efficiency["value"] as? String,"Unavailable")
        XCTAssertNil(efficiency["tokensPerJoule"])
        let evidence = try XCTUnwrap(page.labEnergy?.first)
        var wrong = page
        wrong.labEnergy = [LabEnergyReceipt(rowID:FleetID.make(),before:nil,current:evidence.current,blocked:false)]
        XCTAssertThrowsError(try wrong.result(binding:binding,source:"live",now:now+2))
        var excess = evidence.current
        excess.eligible = 4
        wrong.labEnergy = [LabEnergyReceipt(rowID:evidence.rowID,before:nil,current:excess,blocked:false)]
        XCTAssertThrowsError(try wrong.result(binding:binding,source:"live",now:now+2))
        return response
      }
      let noContact:FleetExchange.Transport = { _,_ in XCTFail("Unexpected transport"); throw FleetTools.invalid }
      let cached = try FleetTools.inspect(binding,query:query,source:"cached",now:now+180,transport:noContact)
      XCTAssertEqual((cached["fleet"] as? Row)?["stale"] as? Bool,true)
      for result in [live,cached] {
        try check(result)
        let display = try XCTUnwrap(result["display"] as? Row)
        for field in ["rows","system"] {
          let data = try JSONSerialization.data(withJSONObject:XCTUnwrap(display[field]))
          let text = String(decoding:data,as:UTF8.self)
          XCTAssertTrue(text.contains("5.56"))
          XCTAssertTrue(text.contains("2 of 4 requests"))
          XCTAssertFalse(text.contains("private-"))
        }
      }
      // Only the 100-token rows share an output band with this later build.
      try EngineContext.$active.withValue(remote) {
        let h = History()
        h.tick(now)
        LogReader(h).local(request("private-upgrade",100,0.02,version:"2.0"),sources.count-1)
        try Archive(write:true).save(h.pending,changes:[:],samples:[],index:IndexResult(now:now))
      }
      var compare = FleetToolQuery(name:.compare)
      compare.before = "1.0"
      compare.after = "2.0"
      compare.selections = ["--details":""]
      let pair = try FleetTools.inspect(binding,query:compare,source:"live",now:now+3,transport:send)
      let group = try XCTUnwrap((pair["rows"] as? [Row])?.first)
      let efficiency = try XCTUnwrap(group["efficiency"] as? Row)
      XCTAssertEqual(efficiency["value"] as? String,"2.78 → 1.39")
      XCTAssertEqual((efficiency["before"] as? Row)?["eligible"] as? Int,1)
      XCTAssertEqual((efficiency["before"] as? Row)?["requests"] as? Int,2)
      XCTAssertEqual((efficiency["after"] as? Row)?["outputTokens"] as? Int,100)
      XCTAssertEqual(pair["unmatchedRequests"] as? Int,2)
      XCTAssertThrowsError(try FleetTools.inspect(binding,query:query,source:"cached",now:now+3601,transport:noContact))
      _ = try EngineContext.$active.withValue(remote) {
        try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","history",
                                     "--hours","1","--apply"],now:now+5)
      }
      XCTAssertThrowsError(try FleetTools.inspect(binding,query:query,source:"live",now:now+6,transport:send))
      XCTAssertThrowsError(try FleetTools.inspect(binding,query:query,source:"cached",now:now+7,transport:noContact))
    }
  }

  func testMatchedBuildsUseSameScopeOnlyAndNeverTriggerTimingFindings() throws {
    let pair = LabPair()
    func add(_ side:LabStatistics,_ wh:Double,_ time:Int,_ scope:String = "request") throws {
      var row = request("a",100,wh)
      var meta = try XCTUnwrap(row["agentmeter"] as? Row)
      meta["request_energy_scope"] = scope
      row["agentmeter"] = meta
      let evidence = try XCTUnwrap(LabEvidence.parse(row))
      side.add(time:time,evidence:evidence,counts:Counts(fresh:20,output:100,lab:evidence))
    }
    try add(pair.before,0.01,now-30)
    try add(pair.after,0.02,now-10)
    let evidence = try XCTUnwrap(LabEvidence.parse(request("a",100,0.01)))
    let fact = Fact(time:now-30,source:0,model:"demo",session:"x",counts:Counts(fresh:20,output:100,lab:evidence))
    let cohort = try XCTUnwrap(LabCohort.match(fact,varying:"runtime"))
    let row = pair.json(cohort:cohort,partial:false)
    XCTAssertEqual((row["efficiency"] as? Row)?["value"] as? String,"2.78 → 1.39")
    XCTAssertEqual(row["assessed"] as? Int,0)
    XCTAssertEqual((pair.json(cohort:cohort,partial:true)["efficiency"] as? Row)?["value"] as? String,"Unavailable")
    try add(pair.after,3,now-5,"gpu")
    let mixed = try XCTUnwrap(pair.json(cohort:cohort,partial:false)["efficiency"] as? Row)
    XCTAssertEqual(mixed["value"] as? String,"Unavailable")
    XCTAssertTrue((mixed["after"] as? Row)?["tokensPerJoule"] is NSNull)
    XCTAssertTrue((mixed["before"] as? Row)?["tokensPerJoule"] is NSNull)
  }

  func testUnknownOutputAndIneligibleRequestsCannotSupplyEfficiency() throws {
    var energy = LabOutputEnergy()
    let evidence = LabEvidence(runtime:"vllm",energyWh:0.01)
    energy.add(Counts(fresh:1),evidence:evidence)
    for code in 2...6 { energy.add(Counts(output:3,telemetry:["finish-code":code]),evidence:evidence) }
    for flag in ["remote-execution","timing-conflict"] { energy.add(Counts(output:3,telemetry:[flag:1]),evidence:evidence) }
    for item in [LabEvidence(runtime:"vllm",energyWh:0),LabEvidence(runtime:"vllm",energyWh:0.1,multipleStreams:true),
                 LabEvidence(runtime:"vllm",kind:.failed,energyWh:0.1),LabEvidence(runtime:"vllm",kind:.restart)] {
      energy.add(Counts(output:10),evidence:item)
    }
    var incomplete = request("partial",2,0.01)
    incomplete["status"] = "incomplete"
    energy.add(Counts(output:2),evidence:LabEvidence.parse(incomplete))
    let proxies:Row = ["runtime":"vllm","system_watts":300,"gpu_wh":2,"power":200]
    energy.add(Counts(output:100),evidence:LabEvidence.parse(["agentmeter":proxies]))
    XCTAssertEqual(energy.eligible,0)
    XCTAssertNil(energy.tokensPerJoule)
    energy.add(Counts(fresh:1,output:0),evidence:LabEvidence.parse(request("explicit-zero",0,0.05)))
    XCTAssertEqual(energy.tokensPerJoule,0)
    XCTAssertEqual(energy.eligible,1)
  }
}
