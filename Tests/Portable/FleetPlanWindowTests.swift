import Foundation
import XCTest
@testable import AgentMeterEngine

final class FleetPlanWindowTests:XCTestCase {
  private typealias Options = FleetControlCommand.Options
  private let now = 1_799_800_000
  private let request = ["inspect","studio","finance","--plan-windows"]
  private let noContact:FleetExchange.Transport = { _,_ in
    XCTFail("Plan windows attempted an implicit live read")
    throw FleetOperator.unavailable
  }
  private var settings:FinanceSettings {
    FinanceSettings(plans:[.init(id:"private-plan",accounts:["CX","CC"],monthlyCents:2000)])
  }
  private func sample(_ provider:Int,_ minutes:Int,_ used:Double,_ age:Int,
                      reset:Int = 600,tier:String? = nil) -> Sample {
    Sample(provider:provider,minutes:minutes,used:used,reset:now+reset,time:now-age,
           feed:"private-receipt",weeklyOnlyPlan:tier)
  }
  private func plan(_ report:ObjectMap) throws -> ObjectMap {
    let fees = try XCTUnwrap(report["subscriptions"] as? ObjectMap)
    return try XCTUnwrap((fees["plans"] as? [ObjectMap])?.first)
  }
  private func windows(_ report:ObjectMap) throws -> [ObjectMap] {
    let values = try XCTUnwrap(plan(report)["windows"] as? [ObjectMap])
    XCTAssertEqual(values.compactMap { $0["minutes"] as? Int },[300,10080])
    return values
  }

  func testLocalStatesAndMeasurementsRemainDistinctWithoutNames() throws {
    try FleetFixtures.isolated {
      let cases:[([Sample],String?,[String])] = [
        ([sample(0,300,0,20),sample(1,10080,35,1800)],nil,["fresh","stale"]),
        ([sample(0,300,30,10),sample(1,300,31,10)],nil,["conflict","unknown"]),
        ([sample(0,10080,12,15,tier:"Pro Max")],nil,["uncapped","fresh"]),
        ([sample(0,300,30,130,reset:-1),sample(1,10080,32,-15)],nil,["reset passed","clock mismatch"]),
        ([],nil,["unknown","unknown"]),
        ([sample(0,300,30,15)],"2025-01",["historical","historical"])
      ]
      for (samples,month,states) in cases {
        let period = try FinancePeriod(month:month,now:now)
        let local = try FinanceCommand.report(period:period,by:"provider",limit:20,catalog:PriceBook.Catalog(),
          settings:settings,archive:nil,readings:samples,includeWindowExpiry:true)
        let args = request + (month.map { ["--month",$0] } ?? [])
        let q = try FleetToolQuery(Options(args),now:now)
        let masked = try FleetProjection(query:q,key:[UInt8](repeating:4,count:32)).project(local)
        let received = try FleetToolReports.checked(q,masked,at:now)
        let original = try windows(local), result = try windows(received)
        XCTAssertEqual(result.compactMap { $0["state"] as? String },states)
        for (original,row) in zip(original,result) {
          XCTAssertNil(row["plan"])
          XCTAssertEqual(row["observed"] as? Int,original["observed"] as? Int)
          XCTAssertEqual(row["reset"] as? Int,original["reset"] as? Int)
          if row["state"] as? String == "fresh" {
            XCTAssertEqual(row["usedPct"] as? Double,original["usedPct"] as? Double)
          } else { XCTAssertTrue(row["usedPct"] is NSNull) }
        }
        var display = FleetToolDisplay(query:q,result:received)
        let rendered = display.render(stale:false,platform:"Windows")
        let rows = try XCTUnwrap(rendered["rows"] as? [ObjectMap])
        XCTAssertEqual(rows.filter { ($0["title"] as? String ?? "").hasSuffix("window") }.count,2)
        let data = try JSONSerialization.data(withJSONObject:[received,rendered])
        let output = String(decoding:data,as:UTF8.self)
        for value in ["private-plan","private-receipt","Pro Max","paired process sample"] {
          XCTAssertFalse(output.contains(value))
        }
      }
    }
  }

  func testTwoGrantsCacheExclusionDeadlineAndDowngradeRejection() throws {
    try FleetDetailFixture.paired(now:now) { remote,owner,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      func grant(_ scopes:String) throws {
        _ = try EngineContext.$active.withValue(remote) {
          try FleetControlCommand.run(["grant",owner,"--role","observer","--allow",scopes,"--hours","1","--apply"],now:now)
        }
      }
      try EngineContext.$active.withValue(remote) {
        try fm.createDirectory(at:FinanceSettings.file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(settings).write(to:FinanceSettings.file)
        let counts = Array(repeating:Counts(),count:sources.count)
        let meter = Meter(updated:now,today:counts,week:counts,recent:[],perMinute:0,projectedHour:0,
                          limits:[sample(0,300,0,1700)],exhaust:[:],days:[:],models:[:],problems:[])
        try JSONEncoder().encode(meter).write(to:cache)
      }
      let live = try Options(request+["--source","live"])
      XCTAssertThrowsError(try FleetTools.inspect(Options(request),now:now,transport:noContact))
      try grant("costs,insights")
      let report = try FleetTools.inspect(live,now:now,transport:send)
      let fleet = try XCTUnwrap(report["fleet"] as? ObjectMap)
      XCTAssertEqual(fleet["permissions"] as? [String],["costs","insights"])
      XCTAssertEqual(fleet["expiresAt"] as? Int,now+100)
      XCTAssertEqual(try windows(report).first?["usedPct"] as? Double,0)
      XCTAssertFalse(fm.fileExists(atPath:FleetToolCache.file.path))
      XCTAssertThrowsError(try FleetTools.inspect(Options(request),now:now,transport:noContact))
      for bad in [nil,["costs"],["insights"],["costs","insights","storage"]] as [[String]?] {
        XCTAssertThrowsError(try FleetTools.inspect(live,now:now,transport:{ alias,packet in
          var response = try send(alias,packet)
          response.inspection?.permissions = bad
          return response
        }))
      }
      for only in ["insights","costs"] {
        try grant(only)
        XCTAssertThrowsError(try FleetTools.inspect(live,now:now,transport:send))
        let binding = try FleetTools.Binding("studio",expected:target)
        XCTAssertTrue(try FleetToolCache.access(binding,now:now).isEmpty)
      }
      let details = try Options(["inspect","studio","finance","--details","--source","live"])
      let ordinary = try FleetTools.inspect(details,now:now,transport:send)
      XCTAssertNil(try plan(ordinary)["windows"])
      XCTAssertNil((ordinary["fleet"] as? ObjectMap)?["permissions"])
      _ = try EngineContext.$active.withValue(remote) {
        try FleetControlCommand.run(["deny",owner,"--apply"],now:now)
      }
      XCTAssertThrowsError(try FleetTools.inspect(live,now:now,transport:send))
    }
  }

  func testWindowsRouteAllowsPlanSelectionAndNeverSamplesHardware() throws {
    try FleetDetailFixture.paired(now:now) { _,_,target,_ in
      try FleetDetailFixture.matchReporterPlatform(target,now:now,platform:"Windows")
      let catalog = try FleetControlCommand.run(["tools","studio"],now:now)
      let tools = try XCTUnwrap(catalog["tools"] as? [ObjectMap])
      let report = try XCTUnwrap(tools.first { $0["name"] as? String == "finance" })
      XCTAssertEqual(report["liveOnlySwitches"] as? [String],["--plan-windows"])
      XCTAssertEqual((report["switchPermissions"] as? [String:[String]])?["--plan-windows"],["costs","insights"])
      XCTAssertNil((report["unavailableSwitches"] as? [String:String])?["--plan-windows"])
      let selection = try Options(["save-view","plan","studio","finance","--plan-windows","--apply"])
      let saved = try FleetSavedTools.run(selection,now:now,transport:noContact)
      XCTAssertEqual(saved["liveOnly"] as? Bool,true)
      XCTAssertThrowsError(try FleetSavedTools.run(Options(["open-view","plan"]),now:now,transport:noContact))
      var calls = 0
      let explicit = try Options(["open-view","plan","--source","live"])
      XCTAssertThrowsError(try FleetSavedTools.run(explicit,now:now,transport:{ _,packet in
        calls += 1
        XCTAssertEqual(packet.tool?.nativeSample,false)
        XCTAssertEqual(packet.tool?.planWindows,true)
        throw FleetOperator.unavailable
      }))
      XCTAssertEqual(calls,1)
    }
  }

  func testStrictWindowShapeAndCrossToolIsolation() throws {
    let valid:ObjectMap = ["state":"fresh","minutes":300,"observed":now-10,"reset":now+100,"validUntil":now+100,"usedPct":0]
    let absent:ObjectMap = ["state":"unknown","minutes":10080,"usedPct":NSNull()]
    let fields:[(String,Any)] = [("minutes",10080),("usedPct",false),("usedPct",101),("state","private"),
                                 ("validUntil",now+101),("observed",now+10),("state","stale")]
    for (key,value) in fields {
      var changed = valid
      changed[key] = value
      XCTAssertThrowsError(try FleetPlanWindows.project([changed,absent],at:now,historical:false),key)
    }
    XCTAssertThrowsError(try FleetPlanWindows.project([valid],at:now,historical:false))
    var cap:ObjectMap = ["state":"uncapped","minutes":300,"observed":now-10,"validUntil":now+100]
    cap["usedPct"] = NSNull()
    XCTAssertThrowsError(try FleetPlanWindows.project([cap,absent],at:now,historical:false))
    for args in [["finance","--plan-windows","--plan-windows"],["finance","--plan-windows","true"],
                 ["finance","settings","--plan-windows"],["quotas","--plan-windows"],["finance","--sample"]] {
      XCTAssertThrowsError(try FleetToolQuery(Options(["inspect","studio"]+args),now:now))
    }
  }
}
