import Foundation
import XCTest
@testable import AgentMeterEngine

final class FleetToolDetailTests:XCTestCase {
  private let now = 1_798_761_900
  private let key = [UInt8](repeating:0x32,count:32)

  private func query(_ options:[String]) throws -> FleetToolQuery {
    try FleetToolQuery(FleetControlCommand.Options(["inspect","studio"]+options),now:now)
  }
  private func inspect(_ args:[String]) throws -> ObjectMap {
    let q = try query(args)
    XCTAssertEqual(try query(q.arguments),q)
    let report = try FleetToolReports.export(q,now:now,key:key)
    let wire = try JSONSerialization.data(withJSONObject:report)
    XCTAssertLessThanOrEqual(wire.count,FleetInspection.maximum)
    let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with:wire) as? ObjectMap)
    let verified = try FleetToolReports.checked(q,decoded,at:now)
    var ui = FleetToolDisplay(query:q,result:verified)
    let page = ui.render(stale:false,platform:"Linux")
    let payload = try JSONSerialization.data(withJSONObject:[verified,page])
    XCTAssertFalse(String(decoding:payload,as:UTF8.self).contains("private-"))
    return verified
  }
  private func rows(_ document:ObjectMap,_ source:String = "rows") throws -> [ObjectMap] {
    try XCTUnwrap(document[source] as? [ObjectMap])
  }
  private func seed() throws {
    let db = try Archive(write:true)
    func item(_ seconds:Int,_ fresh:Int,_ label:String) -> Fact {
      let counts = Counts(fresh:fresh,cached:2,output:3,telemetry:["ttft-ms":seconds == 65 ? 0 : 321])
      return Fact(time:now-seconds,source:0,model:"private-"+label,session:"CX-private-"+label,counts:counts)
    }
    try db.save([("a",item(65,20,"alpha")),("b",item(66,10,"alpha")),("c",item(40,5,"beta")),
                 ("old",item(3_661,4,"alpha")),("other",item(7_231,19,"alpha"))],
                changes:[:],samples:[FleetFixtures.impact(now-64).load])
    try db.saveCoverage(IndexResult(now:now),changed:true)
  }
  func testDetailsPreserveRealBinsZeroTimingAndMaskedAccountModels() throws {
    try FleetFixtures.isolated {
      try seed()
      for command in [["query"],["analytics"]] {
        let raw = try inspect(command + ["--details","--by","model","--since","1h"])
        let first = try XCTUnwrap(rows(raw).first)
        let shapes = try XCTUnwrap(first["distributions"] as? ObjectMap)
        let timing = try XCTUnwrap(shapes["ttft-ms"] as? ObjectMap)
        XCTAssertEqual(timing["samples"] as? Int,2)
        XCTAssertEqual(timing["min"] as? Int,0)
        XCTAssertEqual(timing["max"] as? Int,321)
        XCTAssertEqual(timing["p95Bin"] as? Int,1)
        XCTAssertEqual(timing["unit"] as? String,"ms")
        XCTAssertEqual(timing["counts"] as? [Int],[1,1,0,0,0,0])
        XCTAssertNil(first["estimatedUSD"])
        XCTAssertEqual((first["observedOutput"] as? ObjectMap)?["until"] as? Int,now-now%60)
        var bad = first
        bad["distributions"] = ["ttft-ms":["counts":[Int.max,8,1,0,0,0],"samples":1]]
        var document = raw
        document["rows"] = [bad]
        XCTAssertThrowsError(try FleetToolReports.checked(query(command+["--details","--by","model","--since","1h"]),document,at:now))
      }
      let accounts = try inspect(["accounts","--models","--provider","codex"])
      let first = try XCTUnwrap(rows(accounts,"accounts").first)
      let models = try rows(first,"models")
      XCTAssertEqual(models.count,2)
      XCTAssertTrue(models.allSatisfy { FleetID.valid($0["key"] as? String ?? "") })
      XCTAssertEqual(try rows(first,"windows").count,2)
    }
  }

  func testCustomPeriodOffsetAndComparisonKeepOverallAndPriorEvidence() throws {
    try FleetFixtures.isolated {
      try seed()
      let args = ["--since","1h","--by","model","--metric","total"]
      let compare = try inspect(["query","--compare"]+args)
      let total = try XCTUnwrap(compare["overall"] as? ObjectMap)
      XCTAssertEqual(total["value"] as? Int,50)
      XCTAssertEqual(total["previous"] as? Int,9)
      XCTAssertEqual(total["delta"] as? Int,41)
      XCTAssertEqual(total["previousKnown"] as? Int,1)
      let custom = ["--compare-since",String(now-7300),"--compare-until",String(now-7200)]
      let result = try inspect(["analytics","--timezone","UTC","--offset","1","--unassigned-project"]+args+custom)
      let overall = try XCTUnwrap(result["overall"] as? ObjectMap)
      XCTAssertEqual(overall["value"] as? Int,50)
      XCTAssertEqual((overall["previous"] as? ObjectMap)?["value"] as? Int,24)
      XCTAssertEqual(result["offset"] as? Int,1)
      XCTAssertEqual(try rows(result).count,1)
      XCTAssertEqual(try rows(result).first?["total"] as? Int,10)
      let branch = try inspect(["tree","--offset","1","--limit","1"])
      XCTAssertEqual((branch["overall"] as? ObjectMap)?["total"] as? Int,50)
      XCTAssertEqual(branch["offset"] as? Int,1)
    }
  }

  func testProcessLifetimeIDsDoNotFollowReusedPIDsAndTimeOverlapIsExplicit() throws {
    try FleetFixtures.isolated {
      try seed()
      var impact = FleetFixtures.impact(now)
      impact.rows[0].born = 3333
      try JSONEncoder().encode(impact).write(to:Impact.file)
      let first = try XCTUnwrap(rows(inspect(["disk","live"])).first)
      let identity = try XCTUnwrap(first["processID"] as? String)
      XCTAssertTrue(FleetID.valid(identity))
      XCTAssertNil(first["pid"])
      XCTAssertNil(first["born"])
      let args = ["impact","live","--by","tree","--pid",identity]
      XCTAssertEqual(try rows(inspect(args)).count,1)
      impact.rows[0].born = 3334
      try JSONEncoder().encode(impact).write(to:Impact.file)
      XCTAssertEqual(try rows(inspect(args)).count,0)
      let raw = try inspect(["disk","--at",String(now-65)])
      XCTAssertEqual(raw["sampleEnd"] as? Int,now-64)
      XCTAssertEqual(raw["tokens"] as? Int,40)
      let entries = try rows(raw,"tokensByModel")
      XCTAssertEqual(entries.first?["tokens"] as? Int,40)
      XCTAssertTrue(FleetID.valid(entries.first?["key"] as? String ?? ""))
      XCTAssertThrowsError(try inspect(["impact","--at",String(now-45)]))
    }
  }

  func testStorageCustomBucketsUseLocalLimits() throws {
    try FleetFixtures.isolated {
      try seed()
      for command in [["storage"],["storage","writers"]] {
        let hourly = try inspect(command + ["--timezone","UTC","--since","31d","--bucket","hour"])
        XCTAssertEqual(hourly["bucket"] as? String,"hour")
        XCTAssertGreaterThanOrEqual(try rows(hourly,"series").count,31*24)
        let daily = try inspect(command + ["--timezone","UTC","--since","24h","--bucket","day"])
        XCTAssertEqual(daily["bucket"] as? String,"day")
        XCTAssertLessThanOrEqual(try rows(daily,"series").count,2)
      }
    }
  }

  func testReplayOmitsActionsAndCostRulesRequireCostGrant() throws {
    try FleetFixtures.isolated {
      try seed()
      let current = ["incidents","--details","--at",String(now-60)]
      let report = try inspect(current+["--rule","child-writes","--severity","review"])
      XCTAssertEqual(report["replay"] as? Bool,true)
      XCTAssertEqual(report["at"] as? Int,now-60)
      let projected:[ObjectMap] = ["child-writes","cost-spike"].map { rule in
        ["rule":rule,"id":"private-"+rule,"state":"open","evidence":["pid":777,"model":"private-model","lastAt":now-62] as ObjectMap]
      }
      for costs in [true,false] {
        let q = try query(costs ? ["incidents","costs"]+Array(current.dropFirst()) : current)
        let input:ObjectMap = ["rows":projected,"at":now-60,"replay":true]
        let clean = try FleetProjection(query:q,key:key).project(input)
        let verified = try FleetToolReports.checked(q,clean,at:now)
        let entries = try rows(verified)
        XCTAssertEqual(entries.count,1)
        XCTAssertEqual(entries.first?["rule"] as? String,costs ? "cost-spike" : "child-writes")
        let evidence = try XCTUnwrap(entries.first?["evidence"] as? ObjectMap)
        XCTAssertNil(evidence["pid"])
        XCTAssertTrue(FleetID.valid(evidence["model"] as? String ?? ""))
        var ui = FleetToolDisplay(query:q,result:verified)
        let page = ui.render(stale:false,platform:"Linux")
        XCTAssertTrue(try rows(page).allSatisfy { $0["actionID"] == nil })
      }
    }
  }

  func testUnsupportedCombinationsFailBeforeAnyTransport() throws {
    for args in [
      ["analytics","--timezone","/private-data"], ["analytics","--offset","1000001"],
      ["analytics","--compare-since","1"], ["analytics","--compare-until","50"],
      ["analytics","--compare-since","100","--compare-until","99"],
      ["analytics","--compare-since","1","--compare-until",String(now)],
      ["analytics","--unassigned-task","--task",FleetFixtures.north],
      ["query","--details","--compare"], ["query","--details","--details"],
      ["query","--compare","--by","model","--left",FleetFixtures.north,"--right",FleetFixtures.south],
      ["storage","--since","32d","--bucket","hour"], ["tree","--offset","-1"],
      ["impact","--at",String(now),"--since","1d"], ["disk","--at",String(now+1)],
      ["incidents","--rule","cost-spike"], ["incidents","costs","--rule","high-cpu"],
      ["summary","--sample"], ["storage","--sample"], ["accounts","--models","yes"]
    ] { XCTAssertThrowsError(try query(args),args.description) }
    try FleetFixtures.isolated {
      for tool in [["diagnose"],["impact","live"],["disk","live"]] {
        let q = try query(tool + ["--sample"])
        XCTAssertTrue(q.liveOnly)
        // The normal local adapter always rejects an isolated fixture before sampling.
        XCTAssertThrowsError(try FleetToolReports.export(q,now:now,key:key))
      }
    }
  }

  func testActivityDetailsMatchLocalEvidenceAndRejectConflictingJobLifetimes() throws {
    try FleetFixtures.isolated {
      let now = self.now
      let owner = ImpactRow(born:201,id:55,parent:1,root:55,name:"claude",provider:"Claude",
                            child:false,cpu:25,memory:200,read:3,written:32)
      var worker = ImpactRow(born:210,id:56,parent:55,root:55,name:"private-helper",provider:"Claude",
                             child:true,cpu:45,memory:300,read:8,written:512)
      var impact = FleetFixtures.impact(now)
      impact.rows = [owner,worker]
      try JSONEncoder().encode(impact).write(to:Impact.file)
      let counts = Counts(fresh:18,cached:4,output:6)
      let job = TerminalJob(id:"private-job",pid:56,start:now-101,tools:["Codex","private-path"],processBorn:210)
      let review = AgentReview(failed:2,blocked:1,limited:3,reported:6,longRun:true,cacheBeforePct:90,cacheAfterPct:32)
      let child = ChildActivity(id:"private-helper",time:now-11,model:"private-model")
      let agent = Agent(review:review,jobs:[job],processBorn:201,jobsPartial:true,children:[child],
        signal:"Live Claude terminal jobs",busySince:now-930,processID:55,contextCapacity:16_384,
        last15m:counts,previous15m:Counts(fresh:5),records15m:7,models15m:["private-model":counts],
        id:"CC-private-session",provider:1,model:"private-model",last:now-9,counts:counts,running:true)
      var usage = Array(repeating:Counts(),count:sources.count)
      usage[1] = counts
      let meter = Meter(updated:now,today:usage,week:usage,recent:[agent],perMinute:1,projectedHour:60,
                        limits:[],exhaust:[:],days:[:],models:[:],problems:[])
      try JSONEncoder().encode(meter).write(to:cache)
      let db = try Archive(write:true)
      try db.save([("a",Fact(time:agent.last,source:1,model:agent.model,session:agent.id,counts:counts))],
                  changes:[:],samples:[],names:[agent.id:"private-name"])
      let raw = try MonitorCommand.run("agents",["--json"],now:now)
      let original = try XCTUnwrap(rows(raw,"sessions").first)
      let compact = try XCTUnwrap(rows(inspect(["agents"]),"sessions").first)
      XCTAssertNil(compact["jobs"])
      XCTAssertNil(compact["processID"])
      let args = ["agents","--details","--session",try XCTUnwrap(compact["id"] as? String)]
      let record = try XCTUnwrap(rows(inspect(args),"sessions").first)
      for field in ["busySince","contextCapacity","records15m","last"] {
        XCTAssertEqual(record[field] as? Int,original[field] as? Int,field)
      }
      XCTAssertEqual((record["last15m"] as? ObjectMap)?["total"] as? Int,counts.total)
      XCTAssertEqual((record["previous15m"] as? ObjectMap)?["total"] as? Int,5)
      XCTAssertEqual((record["review"] as? ObjectMap)?["blocked"] as? Int,review.blocked)
      XCTAssertEqual((record["review"] as? ObjectMap)?["cacheAfterPct"] as? Int,review.cacheAfterPct)
      XCTAssertEqual(record["jobsPartial"] as? Bool,true)
      XCTAssertEqual(record["writtenBytes"] as? Int,owner.written)
      let models = try rows(record,"models15m")
      XCTAssertEqual(models.first?["key"] as? String,compact["model"] as? String)
      let jobs = try rows(record,"jobs")
      XCTAssertEqual(jobs.first?["tools"] as? [String],["Codex"])
      XCTAssertEqual(jobs.first?["writtenBytes"] as? Int,worker.written)
      let process = try XCTUnwrap(jobs.first?["processID"] as? String)
      let selected = try rows(inspect(["disk","live","--pid",process]))
      XCTAssertEqual(selected.first?["written"] as? Int,worker.written)
      let jobRoot = try XCTUnwrap(jobs.first?["root"] as? String)
      XCTAssertEqual(try rows(inspect(["tree","--root",jobRoot])).first?["kind"] as? String,"job")
      let helpers = try rows(record,"children")
      XCTAssertTrue(FleetID.valid(try XCTUnwrap(helpers.first?["key"] as? String)))
      let history = try inspect(["history","--details","--by","1m"])
      XCTAssertTrue((history["keys"] as? [String] ?? []).allSatisfy(FleetID.valid))
      let timeline = try rows(history)
      XCTAssertTrue(timeline.contains { ($0["counts"] as? [Int] ?? []).contains(counts.total) })
      let localHistory = try rows(MonitorCommand.run("history",["1m","--json"],now:now))
      let compactHistory = try rows(inspect(["history","--by","1m","--limit","2"]))
      XCTAssertEqual(timeline.compactMap { $0["start"] as? Int },localHistory.prefix(20).compactMap { $0["start"] as? Int })
      XCTAssertEqual(compactHistory.compactMap { $0["total"] as? Int },localHistory.prefix(2).compactMap { $0["total"] as? Int })
      worker.born = 220
      impact.rows[1] = worker
      try JSONEncoder().encode(impact).write(to:Impact.file)
      let changed = try XCTUnwrap(rows(inspect(args),"sessions").first)
      let jobAfterReuse = try XCTUnwrap(rows(changed,"jobs").first)
      XCTAssertNil(jobAfterReuse["processID"])
      XCTAssertNil(jobAfterReuse["writtenBytes"])
    }
  }

  func testRateDetailsAndCalendarUseOnlyBoundedCounterData() throws {
    try FleetFixtures.isolated {
      let report = try inspect(["prices","--details","--limit","1","--offset","1"])
      XCTAssertEqual(report["fields"] as? [String],PriceBook.fields)
      XCTAssertEqual(report["offset"] as? Int,1)
      let entry = try XCTUnwrap(rows(report).first)
      let id = try XCTUnwrap(entry["model"] as? String)
      let selected = try inspect(["prices","--model",id,"--details"])
      XCTAssertEqual(selected["matches"] as? Int,1)
      XCTAssertEqual(try rows(selected).first?["rates"] as? [Double],entry["rates"] as? [Double])
      let local = Source(label:"private-local",key:"LOC",kind:6,path:"~/local",enabled:true)
      let context = EngineContext(home:home,support:support,sources:Source.defaults+[local])
      try EngineContext.$active.withValue(context) {
        let db = try Archive(write:true)
        let usage = Fact(time:now-60,source:sources.count-1,model:"private-model",session:"",counts:Counts(fresh:8))
        try db.save([("a",usage)],changes:[:],samples:[])
        let report = try inspect(["savings","--calendar"])
        XCTAssertEqual(try rows(report,"periods").compactMap { $0["period"] as? String },["Today","Week","Month","All"])
      }
    }
  }

  func testLiveOnlySamplesAreNeverCachedAndHostReadsAreSerialized() throws {
    try FleetDetailFixture.paired(now:now) { _,owner,target,_ in
      let binding = try FleetTools.Binding("studio",expected:target)
      let selector = try query(["diagnose","--sample"])
      let sample:ObjectMap = ["asOf":now,"sampleSource":"sample","diagnostics":[],"selections":["--sample":""]]
      let data = try JSONSerialization.data(withJSONObject:sample)
      let send:FleetExchange.Transport = { _,packet in
        // No probe, subprocess or network. A concurrent request must not
        // receive an earlier response after a subsequent denial.
        XCTAssertThrowsError(try FleetTools.inspect(binding,query:selector,source:"live",now:self.now,
          transport:{ _,_ in XCTFail("Concurrent request escaped the host lock"); throw FleetTools.invalid }))
        var response = FleetResponse(packet,now:self.now)
        response.inspection = FleetInspection(actor:owner,target:target,query:selector,grant:FleetID.make(),
          sampledAt:self.now,expiresAt:self.now+120,platform:"Linux",version:"0.8.0",data:data)
        return response
      }
      let report = try FleetTools.inspect(binding,query:selector,source:"live",now:now,transport:send)
      XCTAssertEqual(report["sampleSource"] as? String,"sample")
      XCTAssertFalse(fm.fileExists(atPath:FleetToolCache.file.path))
      XCTAssertThrowsError(try FleetTools.inspect(binding,query:selector,source:"cached",now:now,
        transport:{ _,_ in XCTFail("Cached sample contacted a machine"); throw FleetTools.invalid }))
    }
  }
}
