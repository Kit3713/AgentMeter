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

  func testIncidentGuidanceUsesControllerRulesAndObservedEvidence() throws {
    let item:ObjectMap = [
      "rule":"child-writes","state":"acknowledged","severity":"review","confidence":"high",
      "observed":3_000_000,"baseline":250_000,"unit":"bytes/s","samples":14,"baselineSamples":7,
      "from":now-900,"until":now,"baselineFrom":now-7200,"acknowledgedUntil":now+60,
      "id":"private-id","scope":"private-path","cause":"private-cause","action":"private-instruction",
      "evidence":["basis":"median per 15 min","minimumFactor":3,"minimumIncrease":1_048_576,
                  "lastAt":now-5,"pid":456,"message":"private-message"] as ObjectMap
    ]
    for details in [true,false] {
      let q = try query(details ? ["incidents","--details"] : ["incidents"])
      let clean = try FleetProjection(query:q,key:key).project(["rows":[item]])
      let verified = try FleetToolReports.checked(q,clean,at:now)
      let entry = try XCTUnwrap(rows(verified).first)
      XCTAssertNil(entry["cause"])
      XCTAssertNil(entry["action"])
      XCTAssertEqual(entry["evidence"] != nil,details)
      for platform in ["Linux","Windows","macOS"] {
        var ui = FleetToolDisplay(query:q,result:verified)
        let page = ui.render(stale:false,platform:platform)
        let rendered = try XCTUnwrap(rows(page).first { $0["actionKind"] as? String == "incident" })
        XCTAssertEqual(rendered["value"] as? String,IncidentDisplay.measurement(3_000_000,"bytes/s"))
        let note = try XCTUnwrap(rendered["note"] as? String)
        for term in ["acknowledged","high confidence","Baseline since","7 earlier samples","Write attribution",
                     IncidentDisplay.measurement(250_000,"bytes/s")] {
          XCTAssertTrue(note.contains(term),note)
        }
        XCTAssertEqual(note.contains("network and device I/O"),platform == "Windows")
        XCTAssertEqual(note.contains("physical drive writes"),platform != "Windows")
        for term in ["Compilers","Minimum increase","Minimum factor","Latest sample"] {
          XCTAssertEqual(note.contains(term),details,note)
        }
        let content = try JSONSerialization.data(withJSONObject:[verified,page])
        XCTAssertFalse(String(decoding:content,as:UTF8.self).contains("private-"))
      }
    }
  }

  func testManagedCostGuidanceKeepsUnknownBaselineAndSuppressesStaleActions() throws {
    let q = try query(["incidents","costs","--details"])
    let item:ObjectMap = ["id":"private-id","rule":"cost-spike","unit":"estimated USD / 15 min",
                          "state":"recovered","confidence":"medium","observed":0,"baseline":NSNull(),
                          "evidence":["assumedRecords":2]]
    let clean = try FleetProjection(query:q,key:key).project(["rows":[item]])
    let verified = try FleetToolReports.checked(q,clean,at:now)
    var display = FleetToolDisplay(query:q,result:verified)
    let page = display.render(stale:true,platform:"Linux")
    let row = try XCTUnwrap(rows(page).last)
    XCTAssertNil(row["actionID"])
    XCTAssertEqual(row["value"] as? String,IncidentDisplay.measurement(0,"estimated USD / 15 min"))
    let note = try XCTUnwrap(row["note"] as? String)
    XCTAssertTrue(note.contains("recovered"))
    XCTAssertTrue(note.contains("Assumed prices"))
    XCTAssertTrue(note.contains("Check actual billing separately"))
    XCTAssertFalse(note.contains("Baseline"))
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
      let compiler = ImpactRow(born:230,id:57,parent:56,root:55,name:"rustc",provider:"Claude",
                               child:true,cpu:67,memory:400,read:12,written:1024)
      var impact = FleetFixtures.impact(now)
      impact.rows = [owner,worker,compiler]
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
      let branch = try inspect(["tree","--root",jobRoot,"--details"])
      let lineage = try rows(branch)
      XCTAssertEqual(lineage.first?["kind"] as? String,"job")
      XCTAssertEqual(lineage.first?["evidence"] as? String,"terminal-process")
      XCTAssertEqual(lineage.last?["tool"] as? String,"rustc")
      XCTAssertEqual((lineage.last?["direct"] as? ObjectMap)?["writtenBytes"] as? Int,1024)
      XCTAssertEqual((lineage.first?["inclusive"] as? ObjectMap)?["writtenBytes"] as? Int,1536)
      XCTAssertEqual((branch["overall"] as? ObjectMap)?["writtenBytes"] as? Int,1536)
      XCTAssertEqual(lineage.compactMap { $0["processID"] as? String }.first,process)
      let originalTree = try rows(ExecutionCommand.run(["--since","1h","--details","--json"],now:now))
      let originalCompiler = try XCTUnwrap(originalTree.first { $0["pid"] as? Int == compiler.id })
      XCTAssertEqual((originalCompiler["direct"] as? ObjectMap)?["writtenBytes"] as? Int,
                     (lineage.last?["direct"] as? ObjectMap)?["writtenBytes"] as? Int)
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

  func testFinanceMatchesLocalHardwareEnergyFeeAndBudgetMeasurements() throws {
    try FleetFixtures.isolated {
      let profile = Source(label:"private-local",key:"LOC",kind:6,path:"~/private-source",enabled:true)
      let context = EngineContext(home:home,support:support,sources:Source.defaults+[profile])
      try EngineContext.$active.withValue(context) {
        let period = try FinancePeriod(month:"2026-11",now:now)
        let settings = FinanceSettings(
          allocations:["CX-s":FinanceAllocation(project:"private-project",task:"private-task")],
          plans:[.init(id:"private-plan",accounts:["CX","CC"],monthlyCents:2000)],
          bills:[.init(id:"private-bill",month:period.month,cents:1250)],
          local:.init(usdPerKWh:0.125,kWhByMonth:[period.month:12],
                      hardware:.init(purchaseCents:120000,months:36,from:"2026-10",allocationPct:60),
                      alternatives:["gpt-4.1","private-alternative"]),
          budgets:[.init(basis:"billing",limitCents:1500),.init(basis:"subscriptions",limitCents:2000),
                   .init(basis:"api",limitCents:5600,warnPct:65.5),.init(basis:"api",limitCents:1200,project:"private-project"),
                   .init(basis:"local",limitCents:1800)])
        try settings.validate()
        try fm.createDirectory(at:FinanceSettings.file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(settings).write(to:FinanceSettings.file)
        let db = try Archive(write:true)
        let counts = Counts(fresh:10000,cached:400,output:300)
        let local = Fact(time:period.from+300,source:sources.count-1,model:"private-local-model",session:"",counts:counts)
        let cloud = Fact(time:period.from+321,source:0,model:"gpt-4.1",session:"CX-s",counts:counts)
        try db.save([("a",local),("b",cloud)],changes:[:],samples:[])
        let args = ["--by","account","--month",period.month]
        let original = try FinanceCommand.run(args+["--json"],now:now)
        let report = try inspect(["finance","--details"] + args)
        let energy = try XCTUnwrap(report["local"] as? ObjectMap)
        let baseline = try XCTUnwrap(original["local"] as? ObjectMap)
        for key in ["electricityUSD","amortizationUSD","operatingUSD","kWh","usdPerKWh","records","tokens","energyRecords","energyObservations"] {
          let amount = try XCTUnwrap(baseline[key] as? NSNumber,key)
          XCTAssertEqual(energy[key] as? NSNumber,amount,key)
        }
        XCTAssertEqual(energy["electricityUSD"] as? Double,1.5)
        XCTAssertEqual(energy["amortizationUSD"] as? Double,20)
        XCTAssertEqual(energy["operatingUSD"] as? Double,21.5)
        XCTAssertEqual(energy["energySource"] as? String,"configured-month")
        XCTAssertEqual(try rows(energy,"alternatives").count,2)
        XCTAssertEqual((report["forecast"] as? ObjectMap)?["state"] as? String,"closed-month")
        XCTAssertEqual((report["observed"] as? ObjectMap)?["billedUSD"] as? Double,12.5)
        let fees = try XCTUnwrap(report["subscriptions"] as? ObjectMap)
        XCTAssertEqual(fees["monthlyUSD"] as? Double,20)
        let plan = try XCTUnwrap(rows(fees,"plans").first)
        XCTAssertEqual(plan["accounts"] as? Int,2)
        XCTAssertTrue(FleetID.valid(plan["id"] as? String ?? ""))
        XCTAssertNil(plan["windows"],"A costs grant cannot disclose quota windows.")
        let localBudgets = try rows(original,"budgets"), projectedBudgets = try rows(report,"budgets")
        XCTAssertEqual(projectedBudgets.count,localBudgets.count)
        for (local,remote) in zip(localBudgets,projectedBudgets) {
          XCTAssertEqual(local["state"] as? String,remote["state"] as? String)
          XCTAssertEqual(local["basis"] as? String,remote["basis"] as? String)
          for key in ["limitUSD","usedUSD","usedPct","warnPct","projectedUSD","unpricedRecords"] {
            if local[key] is NSNull { XCTAssertTrue(remote[key] is NSNull,key) }
            else {
              let expected = try XCTUnwrap(local[key] as? NSNumber,key)
              let actual = try XCTUnwrap(remote[key] as? NSNumber,key)
              XCTAssertEqual(actual.doubleValue,expected.doubleValue,accuracy:1e-9,key)
            }
          }
        }
        XCTAssertEqual(projectedBudgets.last?["state"] as? String,"reached")
        let inputs = try inspect(["finance","settings"])
        let hardware = try XCTUnwrap(inputs["hardwareEstimate"] as? ObjectMap)
        XCTAssertEqual(hardware["purchaseCents"] as? Int,120000)
        XCTAssertEqual(hardware["months"] as? Int,36)
        XCTAssertEqual(hardware["from"] as? String,"2026-10")
        XCTAssertEqual(hardware["allocationPct"] as? Double,60)
        XCTAssertEqual((inputs["apiBudget"] as? ObjectMap)?["limitCents"] as? Int,5600)
        XCTAssertEqual((inputs["apiBudget"] as? ObjectMap)?["warnPct"] as? Double,65.5)
        XCTAssertEqual(inputs["usdPerKWh"] as? Double,0.125)
        XCTAssertNil(inputs["settings"])
        XCTAssertNil(inputs["versions"])
        var altered = inputs
        altered["hardwareEstimate"] = ["months":36,"from":"private-month","purchaseCents":0,"allocationPct":101] as ObjectMap
        XCTAssertThrowsError(try FleetToolReports.checked(query(["finance","settings"]),altered,at:now))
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

  func testFinanceBackupMetadataPagingMaskingAndMalformedFiles() throws {
    try FleetFixtures.isolated {
      let store = FinanceStore()
      let names = ["price-history-\(now-25)-\(UUID().uuidString).json",
                   "finance-\(now-20)-\(UUID().uuidString).json",
                   "finance-\(now-15)-\(UUID().uuidString).json"]
      try fm.createDirectory(at:store.archive,withIntermediateDirectories:true)
      let bytes = Data("private-unread-document".utf8)
      for filename in names { try bytes.write(to:store.archive.appendingPathComponent(filename)) }
      try bytes.write(to:store.archive.appendingPathComponent("finance-private-other.json"))
      let args = ["finance","backups","--limit","2"]
      let q = try query(args)
      XCTAssertEqual(q.permission,.costs)
      let page = try inspect(args)
      XCTAssertEqual(page["backupCount"] as? Int,3)
      XCTAssertEqual(page["backupsTruncated"] as? Bool,true)
      let entries = try rows(page,"backups")
      XCTAssertEqual(entries.compactMap { $0["createdAt"] as? Int },[now-15,now-20])
      XCTAssertTrue(entries.allSatisfy { FleetID.valid($0["id"] as? String ?? "") })
      let second = try inspect(args+["--offset","2"])
      let final = try XCTUnwrap(rows(second,"backups").first)
      XCTAssertEqual(final["kind"] as? String,"price-history")
      XCTAssertEqual(final["bytes"] as? Int,bytes.count)
      let id = try XCTUnwrap(entries.first?["id"] as? String)
      XCTAssertFalse(String(decoding:try JSONSerialization.data(withJSONObject:page),as:UTF8.self).contains(".json"))
      let otherKey = [UInt8](repeating:0x56,count:32)
      let other = try FleetToolReports.export(q,now:now,key:otherKey)
      XCTAssertNotEqual(try rows(other,"backups").first?["id"] as? String,id)
      XCTAssertEqual(try FleetFinanceBackups.selected(id,key:key)?.name,names[2])
      XCTAssertEqual(try FleetFinanceBackups.created(names[2],key:key)?.id,id)
      XCTAssertNil(try FleetFinanceBackups.selected(id,key:otherKey))
      XCTAssertNil(try FleetFinanceBackups.created("../"+names[2],key:key))
      var forged = page
      forged["backups"] = entries + entries
      XCTAssertThrowsError(try FleetToolReports.checked(q,forged,at:now))
      forged["backups"] = [entries[0],entries[0]]
      XCTAssertThrowsError(try FleetToolReports.checked(q,forged,at:now))
      var ui = FleetToolDisplay(query:q,result:page)
      let rendered = ui.render(stale:true,platform:"Linux")
      XCTAssertTrue(try rows(rendered).allSatisfy { $0["actionID"] == nil })
      // Eligible names alone do not establish usable regular files.
      let malformed = store.archive.appendingPathComponent("finance-\(now-10)-\(UUID().uuidString).json")
      try fm.createDirectory(at:malformed,withIntermediateDirectories:false)
      let filtered = try inspect(args)
      XCTAssertEqual(filtered["partial"] as? Bool,true)
      XCTAssertEqual(try rows(filtered,"backups").count,1)
      let current = store.archive.appendingPathComponent(names[2])
      try Data("replacement".utf8).write(to:current)
      XCTAssertNil(try FleetFinanceBackups.selected(id,key:key))
      #if !os(Windows)
      let extra = store.archive.appendingPathComponent("local-alias")
      try fm.linkItem(at:current,to:extra)
      XCTAssertNil(try FleetFinanceBackups.created(names[2],key:key))
      let link = store.archive.appendingPathComponent("finance-\(now-3)-\(UUID().uuidString).json")
      try fm.createSymbolicLink(at:link,withDestinationURL:current)
      XCTAssertNil(try FleetFinanceBackups.created(link.lastPathComponent,key:key))
      #endif
      XCTAssertEqual(try Data(contentsOf:store.archive.appendingPathComponent(names[0])),bytes)
    }
  }

  func testAlertWindowsMatchLocalThresholdsAndKeepCoverageSeparateFromFreshness() throws {
    try FleetFixtures.isolated {
      let now = self.now
      let low = Sample(provider:0,minutes:300,used:85.25,reset:now+300,time:now-4)
      let pace = Sample(provider:1,minutes:10080,used:45,reset:now+500,time:now-5)
      let zero = Sample(provider:1,minutes:300,used:0,reset:now+400,time:now-6)
      let old = Sample(provider:0,minutes:10080,used:95,reset:now-1,time:now-10)
      func report(_ limits:[Sample],age:Int = 0) throws -> ObjectMap {
        let meter = Meter(updated:now-age,today:blank(),week:blank(),recent:[],perMinute:0,projectedHour:0,
                          limits:limits,exhaust:["1-10080":now+90],days:[:],models:[:],problems:["private-source-warning"])
        try JSONEncoder().encode(meter).write(to:cache)
        let local = try MonitorCommand.run("alerts",["--json"],now:now)
        let compact = try inspect(["alerts"])
        XCTAssertNil(compact["windows"])
        let detailed = try inspect(["alerts","--details"])
        XCTAssertEqual(detailed["alertCount"] as? Int,(local["alerts"] as? [String])?.count)
        XCTAssertEqual(detailed["collectionWarnings"] as? Int,1)
        return detailed
      }
      let unavailable = try report([])
      XCTAssertEqual(unavailable["quotaState"] as? String,"not reported")
      XCTAssertEqual(unavailable["stale"] as? Bool,false)
      let measured = try report([zero])
      XCTAssertEqual(measured["quotaState"] as? String,"fresh")
      XCTAssertEqual(measured["validWindows"] as? Int,1)
      XCTAssertEqual(try rows(measured,"windows").count,0)
      XCTAssertEqual(try report([old])["quotaState"] as? String,"expired")
      let mixed = try report([low,pace,zero,old])
      XCTAssertEqual(mixed["quotaState"] as? String,"partial")
      XCTAssertEqual(mixed["validWindows"] as? Int,3)
      XCTAssertEqual(mixed["reportedWindows"] as? Int,4)
      let selected = try rows(mixed,"windows")
      guard selected.count == 2 else { return XCTFail("Only the low and projected windows qualify.") }
      XCTAssertEqual(selected[0]["remainingPct"] as? Double,low.leftPct)
      XCTAssertTrue(selected[0]["projectedAt"] is NSNull)
      XCTAssertEqual(selected[1]["projectedAt"] as? Int,now+90)
      XCTAssertEqual(selected[1]["observed"] as? Int,pace.time)
      XCTAssertEqual(selected[1]["reset"] as? Int,pace.reset)
      XCTAssertTrue(selected.allSatisfy { FleetID.valid($0["account"] as? String ?? "") })
      let stale = try report([low,pace],age:91)
      XCTAssertEqual(stale["quotaState"] as? String,"stale snapshot")
      XCTAssertEqual(stale["stale"] as? Bool,true)
      XCTAssertTrue(try rows(stale,"windows").isEmpty)
    }
  }
}
