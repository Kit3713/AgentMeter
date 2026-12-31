import Foundation
import XCTest
@testable import AgentMeterEngine

final class FleetCacheTests: XCTestCase {
  private let link = "0123456789abcdef"

  /// Two Codex profiles, one without cache evidence, plus a Claude profile
  /// that explicitly reported zero. A repeated response must count once.
  private func fixture(_ now:Int) -> MachineReport {
    let extra = Source(label:"Private Name",key:"P01",kind:0,path:"~/private/sessions",enabled:true)
    let context = EngineContext(home:home,support:support,sources:Source.defaults + [extra])
    return EngineContext.$active.withValue(context) {
      let h = History()
      h.tick(now)
      h.record("unknown",0,"unknown","CX-private",now-3,Counts(fresh:100,output:1))
      h.record("zero",1,"zero","CC-private",now-2,Counts(fresh:100,output:1,telemetry:["cache-observed":1]))
      for _ in 0..<2 {
        h.record("hit",sources.count-1,"measured","P01-private",now-1,Counts(fresh:10,cached:90,output:1))
      }
      let meter = h.snapshot().meter, sample = FleetFixtures.impact(now)
      var report = MachineReport(name:"node",platform:"Windows",sample:sample)
      report.enrich(sample,meter:meter,shareModels:true)
      report.capture(sample,meter,true)
      return report
    }
  }

  func testMixedProfilesKeepEvidenceOutsideVersionOneValues() throws {
    try FleetFixtures.isolated {
      let now = midnight(epoch()) + 43_200, report = fixture(now)
      XCTAssertTrue(report.valid)
      let tool = try XCTUnwrap(report.tools?.first { $0.id == "Codex" })
      XCTAssertEqual(tool.total,202)
      XCTAssertEqual(tool.cacheKnown,1)
      XCTAssertEqual(tool.records,2)
      XCTAssertEqual(tool.cacheLabel,"90*")
      XCTAssertEqual(report.tools?.first { $0.id == "Claude" }?.cacheLabel,"0")
      XCTAssertEqual(report.models?.first { $0.model == "unknown" }?.cacheLabel,"—")
      XCTAssertTrue(report.models?.first { $0.model == "zero" }?.line.contains("0 cached") == true)

      let data = try JSONEncoder().encode(report)
      XCTAssertFalse(String(decoding:data,as:UTF8.self).lowercased().contains("private"))
      let decoded = try JSONDecoder().decode(MachineReport.self,from:data)
      // These are the exact fields used here that old controllers allow.
      let allowed = Set("total input cached output uncached records cachePct pricedRecords estimatedUSD running last last15mUncached last15mOutput jobs subagents".split(separator:" ").map(String.init))
      for group in ["usage","models","agents"] {
        let rows = try XCTUnwrap(decoded.readings?[group])
        XCTAssertEqual(rows.count,3,group)
        XCTAssertTrue(rows.allSatisfy { Set($0.values.keys).isSubset(of:allowed) && $0.records == 1 },group)
        let missing = try XCTUnwrap(rows.first { $0.account == "CX" })
        XCTAssertEqual(missing.values["cached"],0)
        XCTAssertNil(missing.values["cachePct"])
        XCTAssertEqual(missing.cacheKnown,0)
        XCTAssertEqual(missing.cacheLabel,"—")
        let zero = try XCTUnwrap(rows.first { $0.account == "CC" })
        XCTAssertEqual(zero.values["cachePct"],0)
        XCTAssertEqual(zero.cacheKnown,1)
        XCTAssertEqual(zero.cacheLabel,"0")
        let hit = try XCTUnwrap(rows.first { $0.account == "P01" })
        XCTAssertEqual(hit.values["cachePct"],90)
        XCTAssertEqual(hit.cacheKnown,1)
        XCTAssertEqual(hit.cacheLabel,"90")
      }
      let bundle = try JSONEncoder().encode(FleetBundle(generated:now,machines:[decoded]))
      let hidden = try XCTUnwrap(FleetBundle.read(bundle,now:now,live:true)?.machines.first)
      XCTAssertNil(hidden.models)
      XCTAssertNil(hidden.readings?["models"])
      XCTAssertTrue(hidden.readings?["agents"]?.allSatisfy { $0.model == nil && $0.records == 1 } == true)
    }
  }

  func testLinkedAccountsMergeOldAndNewWithoutInventingRecords() throws {
    try FleetFixtures.isolated {
      let now = epoch()
      var a = FleetFixtures.report("A",now)
      var b = FleetFixtures.report("B",now,id:FleetFixtures.south)
      let stale = FleetFixtures.report("old",now-151)
      a.tools = [FleetTool(id:"Codex",input:9,records:1,cacheKnown:1)]
      a.readings = ["usage":[FleetReading(tool:"Codex",values:["cached":0,"records":1],account:link,cacheKnown:1,records:1)]]
      b.tools = [FleetTool(id:"Codex",input:3,records:1,cacheKnown:0)]
      b.readings = ["usage":[FleetReading(tool:"Codex",values:["cached":0],account:link,cacheKnown:0,records:1)]]
      var account = try XCTUnwrap(FleetAccount.rollup([a,b],now).first)
      XCTAssertEqual(account.hosts,["A","B"])
      XCTAssertEqual(account.records,2)
      XCTAssertEqual(account.cacheKnown,1)
      XCTAssertEqual(account.cacheLabel,"0*")
      let total = FleetSummary([a,b,stale],now:now)
      XCTAssertEqual(total.cached,0)
      XCTAssertEqual(total.cacheKnown,1)
      XCTAssertEqual(total.records,2)
      XCTAssertEqual(total.stale,1)

      // A pre-coverage usage row can supply a denominator without a
      // numerator. Its zero alone does not establish a measurement.
      let legacy = Data(#"{"tool":"Codex","account":"0123456789abcdef","values":{"cached":0,"records":2}}"#.utf8)
      let old = try JSONDecoder().decode(FleetReading.self,from:legacy)
      XCTAssertTrue(old.valid("usage"))
      XCTAssertEqual(old.cacheLabel,"—")
      b.readings = ["usage":[old]]
      account = try XCTUnwrap(FleetAccount.rollup([b,a],now).first)
      XCTAssertEqual(account.records,3)
      XCTAssertEqual(account.cacheKnown,1)
      XCTAssertEqual(account.cacheLabel,"0*")
      b.readings = ["usage":[FleetReading(tool:"Codex",values:["cached":20],account:link)]]
      account = try XCTUnwrap(FleetAccount.rollup([a,b],now).first)
      XCTAssertNil(account.cacheKnown)
      XCTAssertEqual(account.cacheLabel,"20*")
      XCTAssertNil(account.fields["cacheKnown"])
      b.tools = nil
      b.tokens = [TokenTotal(provider:"Codex",input:5,cached:20,output:1)]
      b.tokensSince = midnight(now)
      XCTAssertTrue(b.valid)
      let mixed = FleetSummary([a,b],now:now)
      XCTAssertEqual(mixed.tokens,35)
      XCTAssertEqual(mixed.cached,20)
      XCTAssertNil(mixed.cacheKnown)
      let token = try JSONSerialization.jsonObject(with:JSONEncoder().encode(b.tokens)) as? [ObjectMap]
      XCTAssertEqual(Set(try XCTUnwrap(token?.first).keys),Set(["input","cached","output","provider"]))
    }
  }

  func testCanonicalInventoryAndQueriesCarryCoverageOnce() throws {
    try FleetFixtures.isolated {
      let now = midnight(epoch()) + 43_200
      var report = fixture(now)
      try fm.createDirectory(at:MachineReport.direct,withIntermediateDirectories:true)
      let file = MachineReport.direct.appendingPathComponent(report.id + MachineReport.suffix)
      try JSONEncoder().encode(report).write(to:file)
      func rows(_ group:String, detailed:Bool) throws -> [ObjectMap] {
        let args = ["--by",group] + (detailed ? ["--details"] : [])
        let result = try FleetHub.response(args,now:now,folder:nil)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(result))
        return try XCTUnwrap(result["rows"] as? [ObjectMap])
      }
      for detailed in [false,true] {
        for group in ["hosts","providers","usage","models","agents","accounts"] {
          let projected = try rows(group,detailed:detailed)
          XCTAssertFalse(projected.isEmpty,group)
          let expected = group == "hosts" ? 1 : group == "providers" ? 2 : 3
          XCTAssertEqual(projected.count,expected,group)
          for key in ["cacheKnown","records","cached"] {
            let values = projected.compactMap { ($0[key] as? NSNumber)?.intValue }
            XCTAssertEqual(values.count,expected,"\(group) \(key)")
            XCTAssertEqual(values.reduce(0,+),key == "cacheKnown" ? 2 : key == "records" ? 3 : 90,group)
          }
        }
      }
      let decorated = try FleetBridge.summary(.init(items:[report]),now:now,decorated:true)
      XCTAssertEqual((decorated["accounts"] as? [ObjectMap])?.count,3)
      let text = try MachineCommand.inventory(MachineCommand.Options(["machines","--json"]),now:now)
      let document = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(text.utf8)) as? ObjectMap)
      let fleet = try XCTUnwrap(document["fleet"] as? ObjectMap)
      for result in [decorated,fleet] {
        XCTAssertEqual(result["cacheKnown"] as? Int,2)
        XCTAssertEqual(result["records"] as? Int,3)
        XCTAssertEqual(result["cached"] as? Int,90)
      }
      report.readings = nil
      try JSONEncoder().encode(report).write(to:file)
      let models = try rows("models",detailed:false)
      XCTAssertEqual(models.count,3)
      XCTAssertEqual(models.first { $0["model"] as? String == "zero" }?["cacheKnown"] as? Int,1)
    }
  }

  func testInvalidSourceCountsPreserveInputWithoutInventingReads() throws {
    try FleetFixtures.isolated {
      let now = midnight(epoch()) + 43_200, sample = FleetFixtures.impact(now)
      let h = History()
      h.tick(now)
      let record:ObjectMap = ["timestamp":ISO8601DateFormatter().string(from:dateAt(now)),
        "type":"token_usage_record","payload":["response_id":"private","model":"example",
          "usage":["input_tokens":10,"cached_input_tokens":25,"output_tokens":1]] as ObjectMap]
      LogReader(h).parse(try JSONSerialization.data(withJSONObject:record),"CX-private",false)
      let meter = h.snapshot().meter
      var report = MachineReport(name:"fixture",platform:"Windows",sample:sample)
      report.enrich(sample,meter:meter,shareModels:true)
      report.capture(sample,meter,true)
      XCTAssertTrue(report.valid)
      XCTAssertEqual(report.tools?.first?.total,11)
      XCTAssertEqual(report.tools?.first?.cacheLabel,"—")
      XCTAssertEqual(report.models?.first?.cacheLabel,"—")
      for group in ["usage","models","agents"] {
        let row = try XCTUnwrap(report.readings?[group]?.first)
        XCTAssertEqual(row.values["cached"],0)
        XCTAssertEqual(row.cacheKnown,0)
        XCTAssertEqual(row.records,1)
        XCTAssertNil(row.values["cachePct"])
        XCTAssertNil(row.cacheReading.value)
      }

      // The same response invalidates a cache-drop comparison that would
      // otherwise have enough evidence for a finding.
      let period = IncidentPeriod(at:now)
      var usage = IncidentUsage(period)
      for window in 0...4 {
        for i in 1...3 {
          let counts = window == 0 ? Counts(fresh:20_000,cached:1) : Counts(fresh:1_000,cached:19_000)
          usage.record(Fact(time:now-window*900-i,source:0,model:"example",session:"CX-private",counts:counts))
        }
      }
      var before = IncidentScan(period:period), after = IncidentScan(period:period)
      usage.evaluate(&before)
      XCTAssertTrue(before.checks.contains { $0.rule == .cache && $0.triggered })
      usage.record(try XCTUnwrap(h.pending.first?.1))
      usage.evaluate(&after)
      XCTAssertFalse(after.checks.contains { $0.rule == .cache })
    }
  }

  func testMalformedCoverageCannotClaimCompleteMeasurements() {
    XCTAssertFalse(FleetTool(id:"Codex",records:1,cacheKnown:2).valid)
    XCTAssertFalse(FleetModel(tool:"Claude",model:"model",input:1,cached:3,output:2,cacheKnown:0,records:-1).valid)
    var row = FleetReading(tool:"Claude",values:["cached":0,"records":1],cacheKnown:1,records:1)
    XCTAssertTrue(row.valid("usage"))
    XCTAssertFalse(row.valid("processes"))
    row.records = 2
    XCTAssertFalse(row.valid("usage"))
    row.records = 1
    row.cacheKnown = -1
    XCTAssertFalse(row.valid("usage"))
    row.cacheKnown = nil
    row.values["cacheKnown"] = 1
    XCTAssertFalse(row.valid("usage"))
  }
}
