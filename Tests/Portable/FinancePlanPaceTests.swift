import Foundation
import XCTest
@testable import AgentMeterEngine

final class FinancePlanPaceTests:XCTestCase {
  private typealias Row = ObjectMap
  private typealias Options = FleetControlCommand.Options
  // Five minutes into January, in UTC. The provider's allowance began in December.
  private let now = 1_798_761_900
  private let flags = ["inspect","studio","finance","--plan-windows"]

  private func sample(_ used:Double,_ age:Int,_ provider:Int = 0,minutes:Int = 300,
                      reset:Int = 9000,plan:String? = nil) -> Sample {
    Sample(provider:provider,minutes:minutes,used:used,reset:now+reset,time:now-age,
           feed:"private-source",weeklyOnlyPlan:plan)
  }

  private func settings(_ accounts:[String]) -> FinanceSettings {
    FinanceSettings(plans:[.init(id:"private-plan",accounts:accounts,monthlyCents:2000)])
  }

  private func report(_ samples:[Sample],accounts:[String] = ["CX"],month:String? = nil,
                      archive:Archive? = nil,meter:Meter? = nil) throws -> Row {
    let period = try FinancePeriod(month:month,now:now,timeZone:TimeZone(secondsFromGMT:0)!)
    return try FinanceCommand.report(period:period,by:"provider",limit:20,catalog:PriceBook.Catalog(),
      settings:settings(accounts),archive:archive,meter:meter,readings:samples,includeWindowExpiry:true)
  }

  private func windows(_ report:Row) throws -> [Row] {
    let fees = try XCTUnwrap(report["subscriptions"] as? Row)
    let plan = try XCTUnwrap((fees["plans"] as? [Row])?.first)
    let rows = try XCTUnwrap(plan["windows"] as? [Row])
    XCTAssertEqual(rows.compactMap { $0["minutes"] as? Int },[300,10080])
    return rows
  }

  private func save(_ samples:[Sample]) throws {
    try fm.createDirectory(at:FinanceSettings.file.deletingLastPathComponent(),withIntermediateDirectories:true)
    try JSONEncoder().encode(settings(["CX"])).write(to:FinanceSettings.file)
    try Archive(write:true).save([],changes:[:],samples:[],quotas:samples)
  }

  func testArchivePaceCrossesTheMonthOnlyForTheSameProviderWindow() throws {
    try FleetFixtures.isolated {
      try save([sample(40,2400),sample(60,0),
                sample(20,3600,minutes:10080,reset:3000),sample(22,0,minutes:10080,reset:3000),
                sample(98,1000,1)])
      let archive = try Archive()
      let local = try windows(report([],archive:archive))
      let five = try XCTUnwrap(local[0]["pace"] as? Row)
      XCTAssertEqual(five["state"] as? String,"projected")
      XCTAssertEqual(five["remainingSeconds"] as? Int,4800)
      XCTAssertEqual(five["from"] as? Int,now-2400)
      XCTAssertEqual(five["samples"] as? Int,2)
      XCTAssertEqual((local[1]["pace"] as? Row)?["state"] as? String,"reset-first")
      let previous = try windows(report([],month:"2026-12",archive:archive))
      XCTAssertTrue(previous.allSatisfy { $0["state"] as? String == "historical" && $0["pace"] == nil })
      let corrected = try windows(report([sample(60,-1,reset:600)],archive:archive))
      XCTAssertEqual((corrected[0]["pace"] as? Row)?["state"] as? String,"insufficient")
      XCTAssertNil((corrected[0]["pace"] as? Row)?["remainingSeconds"])

      let raw = try FinanceCommand.run([],now:now)
      let json = try EngineRouter.output(["finance"],result:raw)
      let roundTrip = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(json.utf8)) as? Row)
      XCTAssertEqual((try windows(roundTrip)[0]["pace"] as? Row)?["remainingSeconds"] as? Int,4800)
      XCTAssertNil(try windows(roundTrip)[0]["validUntil"])
      XCTAssertNil(try FinanceCommand.run(["--compact"],now:now)["subscriptions"])
      let panel = try FinanceCommand.run(["--panel"],now:now)
      let plans = try XCTUnwrap((panel["sections"] as? [Row])?.first { $0["title"] as? String == "Plans" })
      let row = try XCTUnwrap((plans["rows"] as? [Row])?.first)
      let aggregate = try XCTUnwrap(row["pace"] as? Row)
      XCTAssertEqual(aggregate["validUntil"] as? Int,now+1800)
      XCTAssertEqual((row["planGuidance"] as? Row)?["remainingSeconds"] as? Int,4800)
      XCTAssertTrue((aggregate["detail"] as? String)?.contains("Observed") == true)
      XCTAssertEqual((row["windows"] as? [Row])?.count,2)
    }
  }

  func testOpenPlanUpdatesOnlyItsWindowsOnEarlyReset() throws {
    try FleetFixtures.isolated {
      try save([sample(40,1200),sample(60,0)])
      let panel = try FinanceCommand.run(["--panel"],now:now)
      func plan(_ panel:Row) throws -> Row {
        let sections = try XCTUnwrap(panel["sections"] as? [Row])
        return try XCTUnwrap((sections[2]["rows"] as? [Row])?.first)
      }
      let before = try plan(panel)
      XCTAssertEqual((before["planGuidance"] as? Row)?["state"] as? String,"projected")
      try Archive(write:true).save([],changes:[:],samples:[],quotas:[sample(3,-5,reset:17000)])
      let args = ["finance","--refresh-plans"]
      XCTAssertThrowsError(try EngineRouter.query(args,now:now+5))
      let refreshed = try EngineRouter.query(args,now:now+5,payload:["panel":panel])
      let after = try plan(refreshed)
      XCTAssertEqual(after["value"] as? String,before["value"] as? String)
      XCTAssertEqual(after["detail"] as? String,before["detail"] as? String)
      XCTAssertEqual((after["planGuidance"] as? Row)?["state"] as? String,"insufficient")
      XCTAssertEqual((after["windows"] as? [Row])?.first?["usedPct"] as? Double,3)
      try JSONEncoder().encode(FinanceSettings()).write(to:FinanceSettings.file)
      XCTAssertThrowsError(try FinanceCommand.refreshPlans(panel,now:now+5))
    }
  }

  func testEachPlanUsesItsOwnPercentagesRegardlessOfSpendOrTokens() throws {
    try FleetFixtures.isolated {
      let plans = FinanceSettings(plans:[
        .init(id:"large",accounts:["CX"],monthlyCents:20000),
        .init(id:"small",accounts:["CC"],monthlyCents:100)
      ])
      let period = try FinancePeriod(month:nil,now:now)
      var finance = try FinanceReport(period:period,by:"provider",catalog:PriceBook.Catalog(),settings:plans)
      finance.add(Fact(time:now,source:0,model:"model",session:"example",counts:Counts(fresh:1_000_000)))
      let input = [sample(20,1200),sample(10,1200,1),sample(30,0),sample(70,0,1)]
      let local = try finance.result(limit:20,readings:input,includeWindowExpiry:true)
      let query = try FleetToolQuery(Options(flags),now:now)
      let remote = try FleetProjection(query:query,key:[UInt8](repeating:3,count:32)).project(local)
      for output in [local,try FleetToolReports.checked(query,remote,at:now)] {
        let fees = try XCTUnwrap(output["subscriptions"] as? Row)
        let plans = try XCTUnwrap(fees["plans"] as? [Row])
        XCTAssertEqual(plans.compactMap { $0["tokens"] as? Int },[1_000_000,0])
        let durations = plans.compactMap { plan -> Int? in
          let window = (plan["windows"] as? [Row])?.first
          return (window?["pace"] as? Row)?["remainingSeconds"] as? Int
        }
        XCTAssertEqual(durations,[8400,600])
      }
    }
  }

  func testGroupingDoesNotBlendAccountsOrAliasHistory() throws {
    try FleetFixtures.isolated {
      let measured = [sample(40,2400),sample(60,0)]
      for group in [["CX","CC"],["CX","P99"],["CX","GR"]] {
        let window = try windows(report(measured,accounts:group))[0]
        XCTAssertEqual(window["usedPct"] as? Double,60)
        XCTAssertEqual(window["paceIssue"] as? String,"multiple-accounts")
        XCTAssertNil(window["pace"])
        let text = try XCTUnwrap(window["paceDisplay"] as? Row)
        XCTAssertTrue((text["detail"] as? String)?.contains("Quotas") == true)
      }
      let link = "0123456789abcdef"
      var profiles = Source.defaults
      profiles[0].fleetID = link
      profiles[1].fleetID = link
      profiles.append(Source(label:"Alias",key:"P5",kind:0,path:"~/alias/sessions",enabled:true,fleetID:link))
      let linked = EngineContext(home:home,support:support,sources:profiles)
      try EngineContext.$active.withValue(linked) {
        let aliases = ["CX","P5"]
        let unrelated = try windows(report(measured,accounts:["CX","CC"]))[0]
        XCTAssertEqual(unrelated["paceIssue"] as? String,"multiple-accounts")
        let separate = try windows(report([sample(40,1200,5),sample(60,0)],accounts:aliases))[0]
        XCTAssertEqual((separate["pace"] as? Row)?["state"] as? String,"insufficient")
        let selected = try windows(report(measured+[sample(5,1200,5)],accounts:aliases))[0]
        XCTAssertEqual((selected["pace"] as? Row)?["remainingSeconds"] as? Int,4800)
        let corrected = try windows(report([sample(20,100),sample(30,50,5,reset:-5)],accounts:aliases))[0]
        XCTAssertEqual(corrected["state"] as? String,"reset passed")
        XCTAssertNil(corrected["pace"])
      }
    }
  }

  func testConflictsResetsAndMissingMeasurementsCannotYieldAnEstimate() throws {
    try FleetFixtures.isolated {
      let current = sample(60,10)
      for mismatch in [sample(59,10),sample(60,10,reset:7000),sample(60,10,reset:-1)] {
        for pair in [[current,mismatch],[mismatch,current]] {
          let row = try windows(report([sample(40,1200)]+pair))[0]
          XCTAssertEqual(row["state"] as? String,"conflict")
          XCTAssertEqual(row["paceIssue"] as? String,"conflict")
          XCTAssertTrue(row["usedPct"] is NSNull)
          XCTAssertNil(row["pace"])
        }
      }
      let unavailable:[([Sample],String)] = [
        ([],"unknown"),([sample(40,1800)],"stale"),([sample(40,-6)],"clock mismatch"),
        ([sample(40,20,reset:-1)],"reset passed"),
        ([sample(40,20,minutes:10080,plan:"Pro Max")],"uncapped")
      ]
      for (samples,state) in unavailable {
        let row = try windows(report(samples))[0]
        XCTAssertEqual(row["state"] as? String,state)
        XCTAssertNil(row["pace"])
        XCTAssertNil(row["paceDisplay"])
      }
      let idle = try windows(report([sample(0,1200),sample(0,0)]))[0]
      XCTAssertEqual((idle["pace"] as? Row)?["state"] as? String,"idle")
      let exhausted = try windows(report([sample(100,0)]))[0]
      XCTAssertEqual((exhausted["pace"] as? Row)?["state"] as? String,"exhausted")
    }
  }

  func testMeterPaceRequiresTheSameFreshObservationAndProfiles() throws {
    try FleetFixtures.isolated {
      let last = sample(60,0)
      let pace = try XCTUnwrap(QuotaPace.estimate([sample(40,1200)],through:last,at:now))
      let counts = Array(repeating:Counts(fresh:1_000_000),count:sources.count)
      var meter = Meter(updated:now,today:counts,week:counts,recent:[],perMinute:0,projectedHour:0,
                        limits:[last],exhaust:[:],days:[:],models:[:],problems:[],quotaPace:["0-300":pace])
      let fromMeter = try windows(report([],meter:meter))[0]
      XCTAssertEqual((fromMeter["pace"] as? Row)?["remainingSeconds"] as? Int,pace.remainingSeconds)
      let newer = try windows(report([sample(75,-1,reset:1200)],meter:meter))[0]
      XCTAssertEqual((newer["pace"] as? Row)?["state"] as? String,"insufficient")
      meter.profileKeys = Array(keys.reversed())
      XCTAssertNil(try windows(report([],meter:meter))[0]["pace"])
      meter.profileKeys = keys
      meter.updated = now-20
      XCTAssertNil(try windows(report([],meter:meter))[0]["pace"])
      XCTAssertTrue(try windows(report([],meter:meter))[0]["usedPct"] is NSNull)
      meter.updated = now-300
      XCTAssertNil(try windows(report([],meter:meter))[0]["pace"])
      meter.updated = now
      meter.limits = []
      XCTAssertNil(try windows(report([],meter:meter))[0]["pace"])
    }
  }

  func testNegotiatedPlanShapeIsBoundToItsObservedWindowAndStaleRowsRetire() throws {
    try FleetFixtures.isolated {
      let query = try FleetToolQuery(Options(flags),now:now)
      let projection = FleetProjection(query:query,key:[UInt8](repeating:2,count:32),inspectionAt:now)
      let local = try report([sample(30,1500,minutes:10080),sample(55,0,minutes:10080)])
      let projected = try projection.project(local)
      var checked = try FleetToolReports.checked(query,projected,at:now)
      let first = try windows(checked)
      XCTAssertNil(first[0]["pace"])
      XCTAssertNil(first[1]["paceDisplay"])
      XCTAssertNotNil(first[1]["pace"])
      XCTAssertThrowsError(try FleetToolReports.checked(query,projected,at:now,quotaPace:false))
      let grouped = try report([sample(30,100),sample(50,0,1)],accounts:["CX","CC"])
      var mixedReport = try FleetToolReports.checked(query,projection.project(grouped),at:now)
      FleetPlanWindows.present(&mixedReport,at:now,stale:false,freshUntil:now+45)
      let mix = try windows(mixedReport)[0]
      XCTAssertEqual(mix["paceIssue"] as? String,"multiple-accounts")
      XCTAssertNil(mix["pace"])
      XCTAssertEqual((mix["paceDisplay"] as? Row)?["validUntil"] as? Int,now+45)
      XCTAssertNil(FinancePlanPace.display(mix,at:now+45))
      var malformed = first
      malformed[1]["usedPct"] = 20
      XCTAssertThrowsError(try FleetPlanWindows.project(malformed,at:now,historical:false,includePace:true))
      malformed = first
      malformed[1]["paceIssue"] = "multiple-accounts"
      XCTAssertThrowsError(try FleetPlanWindows.project(malformed,at:now,historical:false,includePace:true,accounts:2))
      FleetPlanWindows.present(&checked,at:now,stale:false,freshUntil:now+45)
      var display = FleetToolDisplay(query:query,result:checked)
      let rendered = display.render(stale:false,platform:"Linux",at:now)
      let sections = try XCTUnwrap((rendered["usage"] as? Row)?["sections"] as? [Row])
      let table = try XCTUnwrap(sections.first { $0["title"] as? String == "Plan windows at capture" })
      let aligned = try XCTUnwrap(table["paceRows"] as? [Row])
      XCTAssertEqual(aligned.count,2)
      XCTAssertTrue(aligned[0].isEmpty)
      XCTAssertEqual(aligned[1]["validUntil"] as? Int,now+45)
      XCTAssertEqual((aligned[1]["planGuidance"] as? Row)?["validUntil"] as? Int,now+45)
      XCTAssertEqual((aligned[1]["paceDisplay"] as? Row)?["validUntil"] as? Int,now+45)
      XCTAssertEqual((try windows(checked)[1]["paceDisplay"] as? Row)?["validUntil"] as? Int,now+45)
      XCTAssertNil(FinancePlanPace.display(try windows(checked)[1],at:now+45))
      let title = try XCTUnwrap((aligned[1]["paceDisplay"] as? Row)?["title"] as? String)
      XCTAssertTrue((rendered["rows"] as? [Row] ?? []).contains { ($0["note"] as? String)?.contains(title) == true })
      FleetPlanWindows.present(&checked,at:now+5,stale:true,freshUntil:now+45)
      let stale = try windows(checked)[1]
      XCTAssertNil(stale["pace"])
      XCTAssertNil(stale["paceDisplay"])
      XCTAssertEqual(stale["usedPct"] as? Double,55)
    }
  }

  func testPairedHeadlessPlanReadRetainsOlderReportersAndHonorsExpiry() throws {
    try FleetDetailFixture.paired(now:now) { remote,owner,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      try EngineContext.$active.withValue(remote) {
        try save([sample(50,1200),sample(96,0)])
        _ = try FleetControlCommand.run(["grant",owner,"--role","observer","--allow","costs,insights",
                                         "--hours","1","--apply"],now:now)
      }
      let live = try Options(flags+["--source","live"])
      let current = try FleetTools.inspect(live,now:now,transport:{ alias,packet in
        XCTAssertEqual(packet.quotaPace,true)
        let result = try send(alias,packet)
        XCTAssertEqual(result.inspection?.quotaPace,true)
        XCTAssertFalse(String(decoding:result.inspection?.data ?? Data(),as:UTF8.self).contains("private-"))
        return result
      })
      let window = try windows(current)[0]
      XCTAssertEqual((window["pace"] as? Row)?["remainingSeconds"] as? Int,104)
      XCTAssertNotNil(window["paceDisplay"])
      XCTAssertEqual((current["fleet"] as? Row)?["expiresAt"] as? Int,now+104)
      XCTAssertFalse(fm.fileExists(atPath:FleetToolCache.file.path))
      let old = try FleetTools.inspect(live,now:now,transport:{ alias,packet in
        var legacy = packet
        legacy.quotaPace = nil
        return try send(alias,legacy)
      })
      let original = try windows(old)[0]
      XCTAssertNil(original["pace"])
      XCTAssertNil(original["paceDisplay"])
      XCTAssertEqual(original["usedPct"] as? Double,96)
      XCTAssertEqual((old["fleet"] as? Row)?["expiresAt"] as? Int,now+150)
    }
  }
}
