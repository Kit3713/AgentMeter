import Foundation
import XCTest
@testable import AgentMeterEngine

final class FleetToolFilterTests:XCTestCase {
  private let now = 1_798_761_900
  private let grant = [UInt8](repeating:0x52,count:32)

  private func query(_ args:[String]) throws -> FleetToolQuery {
    try FleetToolQuery(FleetControlCommand.Options(["inspect","studio"]+args),now:now)
  }
  private func rows(_ report:ObjectMap,_ source:String = "rows") throws -> [ObjectMap] {
    try XCTUnwrap(report[source] as? [ObjectMap])
  }
  private func inspect(_ args:[String],otherGrant:Bool = false) throws -> ObjectMap {
    let command = try query(args)
    XCTAssertEqual(try query(command.arguments),command)
    let key = otherGrant ? [UInt8](repeating:0x53,count:32) : grant
    let exported = try FleetToolReports.export(command,now:now,key:key)
    let wire = try JSONSerialization.data(withJSONObject:exported)
    let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with:wire) as? ObjectMap)
    let checked = try FleetToolReports.checked(command,decoded,at:now)
    var ui = FleetToolDisplay(query:command,result:checked)
    let displayed = ui.render(stale:false,platform:"Linux")
    let text = String(decoding:try JSONSerialization.data(withJSONObject:[checked,displayed]),as:UTF8.self)
    XCTAssertFalse(text.contains("private-"))
    XCTAssertFalse(text.contains("1234567890abcdef"))
    return checked
  }
  private func seed() throws {
    let db = try Archive(write:true)
    let task = Fact(time:now-60,source:1,model:"private-model",session:"CC-private-build",
                    counts:Counts(fresh:21,cached:2,output:5,telemetry:["ttft-ms":0]))
    let other = Fact(time:now-12,source:0,model:"gpt-4.1",session:"CX-private-other",
                     counts:Counts(fresh:5,cached:1,output:2,telemetry:["ttft-ms":12]))
    try db.save([("a",task),("b",other)],changes:[:],samples:[],helperLinks:[(1,"a",task.session,"private-child")])
    let settings = FinanceSettings(allocations:[task.session:FinanceAllocation(project:"private-app",task:"private-test")])
    try fm.createDirectory(at:FinanceSettings.file.deletingLastPathComponent(),withIntermediateDirectories:true)
    try JSONEncoder().encode(settings).write(to:FinanceSettings.file)
    let agents = [task,other].map {
      Agent(id:$0.session,provider:$0.source,model:$0.model,last:$0.time,counts:$0.counts,running:true)
    }
    var usage = Array(repeating:Counts(),count:sources.count)
    for fact in [task,other] { usage[fact.source] = fact.counts }
    let meter = Meter(updated:now,today:usage,week:usage,recent:agents,perMinute:1,projectedHour:60,
                      limits:[],exhaust:[:],days:[:],models:[:],problems:[])
    try JSONEncoder().encode(meter).write(to:cache)
  }
  func testEveryPublishedSelectorHasStrictTypedArguments() throws {
    let a = FleetFixtures.north,b = FleetFixtures.south
    for name in FleetToolQuery.Name.allCases {
      let base = name.rawValue.split(separator:" ").map(String.init)
      for (flag,choices) in name.filterOptions {
        for value in choices.isEmpty ? [a] : choices {
          var args = base + [flag,value]
          if flag == "--bucket" { args += ["--since","2h"] }
          if name == .compare {
            args += flag == "--vary" && value == "model" ? ["--before",a,"--after",b] : ["--before","1.1","--after","1.2"]
          }
          if flag == "--left" || flag == "--right" {
            args += ["--by","model",flag == "--left" ? "--right" : "--left",b]
          }
          let selection = try query(args)
          XCTAssertEqual(try query(selection.arguments),selection,args.description)
          let packet = FleetRequest(kind:.inspect,id:FleetID.make(),actor:a,target:b,at:now,tool:selection)
          XCTAssertEqual(try FleetRequest.read(packet.command(),actor:a),packet)
          var bad = selection
          bad.selections?[flag] = "private-name"
          XCTAssertFalse(bad.valid(at:now))
        }
      }
    }
    for args in [
      ["query","--by","model","--left",a],["query","--left",a,"--right",b],
      ["query","--by","model","--left",a,"--right",a],
      ["query","--by","model","--metric","cached","--left",a,"--right",b],
      ["query","--model","private-name"],["analytics","--provider","private-company"],
      ["tree","--root","process:123"],["agents","--session",String(a.prefix(16))],
      ["lab","compare","--vary","model","--before","1.0","--after","2.0"],
      ["lab","compare","--before",a,"--after",b],["accounts","--provider","claude","--account",a],
      ["disk","live","--scope","direct","--pid","77"],["storage","--model",a]
    ] { XCTAssertThrowsError(try query(args),args.description) }
  }

  func testOpaqueGroupsFilterQueriesAcrossReportsBeforeRanking() throws {
    try FleetFixtures.isolated {
      try seed()
      var filters = ["--provider","claude"]
      for dimension in ["account","model","session","helper","agent","project","task"] {
        let group = try rows(inspect(["analytics","--by",dimension]))
        let row = try XCTUnwrap(group.first { $0["total"] as? Int == 28 },dimension)
        let token = try XCTUnwrap(row["key"] as? String,dimension)
        XCTAssertTrue(FleetID.valid(token))
        filters += ["--"+dimension,token]
        let filtered = try inspect(["analytics","--by","model"]+filters)
        XCTAssertEqual((filtered["overall"] as? ObjectMap)?["total"] as? Int,28,dimension)
        if ["account","model","session","helper"].contains(dimension) {
          let report = try inspect(["query","--by",dimension]+filters)
          let matched = try rows(report)
          XCTAssertEqual(matched.count,1)
          XCTAssertEqual(matched.first?["key"] as? String,token)
          XCTAssertEqual((report["overall"] as? ObjectMap)?["total"] as? Int,28)
        }
      }
      let model = filters[5]
      let unrelated = try inspect(["query","--model",model],otherGrant:true)
      XCTAssertEqual((unrelated["overall"] as? ObjectMap)?["records"] as? Int,0)
      let selected = try inspect(["agents","--limit","1"] + Array(filters[2...7]))
      XCTAssertEqual(selected["matches"] as? Int,1)
      XCTAssertEqual(try rows(selected,"sessions").first?["tokens"] as? Int,28)
      XCTAssertEqual(try inspect(["helpers","--account",filters[3],"--session",filters[7]])["total"] as? Int,28)
      XCTAssertEqual(try rows(inspect(["accounts","--account",filters[3]]),"accounts").count,1)
      XCTAssertThrowsError(try inspect(["accounts","--account",filters[3]],otherGrant:true))
    }
  }

  func testModelPairUsesSameOpaqueIdentityAndRestrictsCosts() throws {
    try FleetFixtures.isolated {
      try seed()
      for group in ["model","account-model","provider-model"] {
        let base = ["--by",group]
        let ids = try rows(inspect(["query"]+base)).compactMap { $0["key"] as? String }
        guard ids.count == 2 else { return XCTFail(group) }
        let pair = base + ["--left",ids[0],"--right",ids[1]]
        let selected = try inspect(["query"]+pair)
        let measures = try XCTUnwrap(selected["metrics"] as? [String:ObjectMap])
        XCTAssertEqual(measures.count,7)
        XCTAssertNil(measures["usdPerPricedRecord"])
        XCTAssertEqual(measures["firstTokenMs"]?["delta"] as? Int,-12)
        XCTAssertEqual(measures["firstTokenMs"]?["leftSamples"] as? Int,1)
        XCTAssertEqual(measures["freshPerRecord"]?["delta"] as? Int,16)
        let costs = try inspect(["query","costs"]+pair)
        let billed = try XCTUnwrap(costs["metrics"] as? [String:ObjectMap])
        XCTAssertEqual(billed.count,8)
        XCTAssertTrue(billed["usdPerPricedRecord"]?["left"] is NSNull)
        XCTAssertNotNil(billed["usdPerPricedRecord"]?["right"] as? NSNumber)
        XCTAssertThrowsError(try FleetToolReports.checked(query(["query"]+pair),costs,at:now))
        XCTAssertThrowsError(try inspect(["query"]+pair,otherGrant:true))
      }
    }
  }

  func testOpaqueRootKeepsOnlyItsDescendantsAndResourceScope() throws {
    try FleetFixtures.isolated {
      try seed()
      let all = try rows(inspect(["tree"]))
      let row = try XCTUnwrap(all.first {
        $0["kind"] as? String == "session" && ($0["inclusive"] as? ObjectMap)?["total"] as? Int == 28
      })
      let root = try XCTUnwrap(row["id"] as? String)
      let account = try XCTUnwrap(row["account"] as? String)
      let branch = try inspect(["tree","--root",root,"--account",account])
      XCTAssertEqual((branch["overall"] as? ObjectMap)?["total"] as? Int,28)
      XCTAssertEqual(branch["roots"] as? Int,1)
      XCTAssertEqual(try rows(branch).first?["id"] as? String,root)
      try JSONEncoder().encode(FleetFixtures.impact(now)).write(to:Impact.file)
      let args = ["disk","live","--provider","codex","--sort","write","--scope"]
      let direct = try inspect(args+["direct"])
      XCTAssertEqual(try rows(direct).count,1)
      XCTAssertEqual((direct["matched"] as? ObjectMap)?["processes"] as? Int,1)
      XCTAssertEqual(try rows(inspect(args+["children"])).count,0)
    }
  }

  func testLlamaRuntimeBuildsAreSelectableAndMatchLocalComparison() throws {
    try FleetFixtures.isolated {
      let local = Source(label:"private-local",key:"LOC",kind:6,path:"~/local",enabled:true)
      let context = EngineContext(home:home,support:support,sources:Source.defaults+[local])
      try EngineContext.$active.withValue(context) {
        let db = try Archive(write:true)
        let versions = ["b4200-abcdef12","b4201-987FEDCB"]
        var events = [(String,Fact)]()
        for (index,version) in versions.enumerated() {
          let metadata = LabEvidence(runtime:"llama.cpp",hostID:"1234567890abcdef",platform:"linux",
            runtimeVersion:version,modelRevision:"private-revision",quantization:"Q4_K_M",context:4096,
            concurrent:1,queueDepth:0,state:.warm,backend:"private-backend")
          let count = Counts(fresh:80,cached:0,output:21,telemetry:["ttft-ms":10+index],lab:metadata)
          events.append((version,Fact(time:now-60+index,source:sources.count-1,model:"private-model",session:"",counts:count)))
        }
        try db.save(events,changes:[:],samples:[])
        let summary = try inspect(["lab","--runtime","llama.cpp","--details"])
        let builds = try rows(summary).compactMap { $0["runtimeVersion"] as? String }
        XCTAssertEqual(builds.sorted(),versions)
        let args = ["compare","--vary","runtime","--before",versions[0],"--after",versions[1],
                    "--runtime","llama.cpp","--state","warm","--details"]
        let report = try inspect(["lab"]+args)
        let reference = try LabCommand.run(args+["--json"],now:now)
        XCTAssertEqual(report["matches"] as? Int,1)
        XCTAssertEqual(report["before"] as? String,versions[0])
        XCTAssertEqual(report["after"] as? String,versions[1])
        let managed = try XCTUnwrap(rows(report).first)
        let direct = try XCTUnwrap(rows(reference).first)
        for field in ["beforeRequests","afterRequests"] {
          XCTAssertEqual(managed[field] as? Int,1)
          XCTAssertEqual(managed[field] as? Int,direct[field] as? Int)
        }
        let metrics = try XCTUnwrap(managed["metrics"] as? [String:ObjectMap])
        let timing = try XCTUnwrap(metrics["ttft-ms"])
        XCTAssertEqual((timing["before"] as? ObjectMap)?["p50"] as? Int,10)
        XCTAssertEqual((timing["after"] as? ObjectMap)?["p50"] as? Int,11)
      }
    }
  }

  func testNativeBuildIDsStayBoundToLlamaAndPublicFormat() throws {
    let before = "b1-abcdef", maximum = "b123456789-" + String(repeating:"a",count:40)
    let args = ["lab","compare","--before",before,"--after"]
    XCTAssertNoThrow(try query(args+[maximum]))
    XCTAssertThrowsError(try query(args+[maximum,"--runtime","vllm"]))
    for bad in ["b0-abcdef","b1-abcde","b01-abcdef","b1-abcdeg",maximum+"A","b1234567890-abcdef",
                "b1-abcdef\n","b1-abcdef/private","private-runtime",before] {
      XCTAssertThrowsError(try query(args+[bad]),bad)
    }
    let q = try query(["lab"])
    let raw:[ObjectMap] = [["runtime":"vllm","runtimeVersion":before],["runtimeVersion":maximum],
                           ["runtime":"llama.cpp","runtimeVersion":"private-fingerprint"]]
    let clean = try FleetProjection(query:q,key:grant).project(["rows":raw])
    XCTAssertTrue(try rows(clean).allSatisfy { $0["runtimeVersion"] == nil })
  }

  func testLabRevisionComparisonKeepsRawBuildsOnReporter() throws {
    try FleetFixtures.isolated {
      let local = Source(label:"private-local",key:"LOC",kind:6,path:"~/local",enabled:true)
      let context = EngineContext(home:home,support:support,sources:Source.defaults+[local])
      try EngineContext.$active.withValue(context) {
        let db = try Archive(write:true)
        var events = [(String,Fact)]()
        for (index,label) in ["private-v1","private-v2"].enumerated() {
          let metadata = LabEvidence(runtime:"vllm",hostID:"1234567890abcdef",platform:"linux",runtimeVersion:"1.2",
            modelRevision:label,quantization:"FP8",context:4096,concurrent:1,queueDepth:0,state:.warm,backend:"private-backend")
          let count = Counts(fresh:80,cached:0,output:21,telemetry:["ttft-ms":10+index],lab:metadata)
          events.append((label,Fact(time:now-60+index,source:sources.count-1,model:"private-model",session:"",counts:count)))
        }
        try db.save(events,changes:[:],samples:[])
        let builds = try rows(inspect(["lab","--runtime","vllm","--state","warm","--details"]))
        guard builds.count == 2 else { return XCTFail("Missing builds") }
        let latest = try XCTUnwrap(builds[0]["modelRevision"] as? String)
        let prior = try XCTUnwrap(builds[1]["modelRevision"] as? String)
        let account = try XCTUnwrap(builds[0]["account"] as? String)
        let model = try XCTUnwrap(builds[0]["model"] as? String)
        XCTAssertEqual(builds[0]["runtimeVersion"] as? String,"1.2")
        for field in ["hardwareID","backendID","quantizationID"] {
          let value = try XCTUnwrap(builds[0][field] as? String,field)
          XCTAssertTrue(FleetID.valid(value))
          XCTAssertEqual(builds[1][field] as? String,value)
        }
        let identities = try builds.map { try XCTUnwrap($0["cohortID"] as? String) }
        XCTAssertEqual(Set(identities).count,2)
        let updated = try rows(inspect(["lab","--runtime","vllm","--details","--since","1h"]))
        XCTAssertEqual(updated.compactMap { $0["cohortID"] as? String },identities)
        let rotated = try rows(inspect(["lab","--details"],otherGrant:true))
        XCTAssertTrue(Set(rotated.compactMap { $0["cohortID"] as? String }).isDisjoint(with:identities))
        XCTAssertEqual(try rows(builds[0],"timeline").first?["completed"] as? Int,1)
        let args = ["lab","compare","--vary","model","--before",prior,"--after",latest,"--account",account,"--model",model]
        let report = try inspect(args+["--details"])
        XCTAssertEqual(report["matches"] as? Int,1)
        XCTAssertEqual(report["vary"] as? String,"model")
        XCTAssertEqual(try rows(report).first?["afterRequests"] as? Int,1)
        XCTAssertEqual((try rows(report).first?["beforeMedianTokens"] as? ObjectMap)?["output"] as? Int,21)
        XCTAssertEqual(try inspect(args+["--state","cold"])["matches"] as? Int,0)
      }
    }
  }
}
