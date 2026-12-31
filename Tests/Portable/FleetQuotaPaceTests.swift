import Foundation
import XCTest
@testable import AgentMeterEngine

/// Paired tests use an in-memory transport and disposable controller/reporter
/// profiles. No provider check, real account, network or hardware is involved.
final class FleetQuotaPaceTests:XCTestCase {
  typealias Row = ObjectMap
  typealias Options = FleetControlCommand.Options
  let now = 1_800_000_000
  let key = [UInt8](repeating:0x25,count:32)

  private func sample(_ amount:Double = 50, before:Int = 0) -> Sample {
    Sample(provider:0,minutes:300,used:amount,reset:now+9000,time:now-before,feed:"Codex session")
  }
  private func estimate(idle:Bool = false) throws -> QuotaPace {
    let values = [sample(idle ? 50:30,before:1800),sample(idle ? 50:40,before:900)]
    return try XCTUnwrap(QuotaPace.estimate(values,through:sample(),at:now))
  }
  private func window(_ pace:QuotaPace) -> Row {
    ["account":"private-account","provider":"Codex","source":"Codex session",
     "state":"fresh","minutes":300,"observed":now,"reset":now+9000,"usedPct":50.0,"remainingPct":50.0,
     "pace":pace.json,"paceDisplay":["title":"private-message"],"plan":"private-tier"]
  }
  private func first(_ report:Row) throws -> Row {
    try XCTUnwrap((report["windows"] as? [Row])?.first)
  }
  private func projected(_ query:FleetToolQuery, _ input:Row, requested:Bool = true) throws -> Row {
    let output = try FleetProjection(query:query,key:key,includeQuotaPace:requested,inspectionAt:now).project(input)
    let bytes = try JSONSerialization.data(withJSONObject:output)
    XCTAssertFalse(String(decoding:bytes,as:UTF8.self).contains("private-"))
    let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? Row)
    return try FleetToolReports.checked(query,parsed,at:now,quotaPace:requested)
  }

  func testLowBalanceUsesOriginalPercentInDesktopDiagnosticsLocalAndFleet() throws {
    try FleetFixtures.isolated {
      let query = try FleetToolQuery(Options(["inspect","studio","alerts","--details"]),now:now)
      for (amount,expected) in [(84.51,0),(84.999999,0),(85.0,1),(85.000001,1),(100.0,1)] {
        let reading = sample(amount)
        if amount < 85 { XCTAssertEqual(reading.remaining,15) }
        let h = History()
        h.tick(now)
        h.observe(reading)
        let meter = h.snapshot().meter
        XCTAssertEqual(meter.quotaAlerts(now).count,expected)
        XCTAssertTrue(meter.quotaAlerts(now+1800).isEmpty)
        let desktop = EngineDiagnostics(desktop:["quotas":QuotaBridge.windows([reading],now:now)],now:now)
        XCTAssertEqual(desktop.evaluate(nil,now:now).filter { $0.target == "quotas" }.count,expected)
        XCTAssertEqual(EngineDiagnostics(meter).evaluate(nil,now:now).filter { $0.target == "quotas" }.count,expected)
        try JSONEncoder().encode(meter).write(to:cache)
        let local = try MonitorCommand.run("alerts",["--json"],now:now,alertDetails:true)
        let managed = try projected(query,local,requested:false)
        XCTAssertEqual((local["windows"] as? [Row])?.count,expected)
        XCTAssertEqual((managed["windows"] as? [Row])?.count,expected)
        XCTAssertEqual(managed["alertCount"] as? Int,expected)
      }
      // A supported early depletion remains an independent warning.
      let history = History()
      history.tick(now)
      history.observe(sample(30,before:1800))
      history.observe(sample(50))
      let meter = history.snapshot().meter
      XCTAssertEqual(meter.quotaAlerts(now).first?.projected,now+4500)
      XCTAssertEqual(EngineDiagnostics(meter).evaluate(nil,now:now).filter { $0.target == "quotas" }.count,1)
    }
  }

  func testOptionalRequestLeavesTheOldQueryAndWaitContractIntact() throws {
    var quota = FleetToolQuery(name:.quotas)
    let original = FleetRequest(kind:.inspect,id:FleetID.make(),actor:FleetFixtures.north,
      target:FleetFixtures.south,at:now,tool:quota,inspectionFormat:.expanded)
    var request = original
    request.quotaPace = true
    XCTAssertTrue(request.valid)
    XCTAssertEqual(try FleetRequest.read(request.command(),actor:request.actor),request)
    var payload = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(request)) as? Row)
    XCTAssertEqual(payload.removeValue(forKey:"quotaPace") as? Bool,true)
    XCTAssertEqual(payload["inspectionFormat"] as? Int,2)
    // Removing the unknown sibling is what the 0.8.1 Codable reader does.
    XCTAssertEqual(try JSONDecoder().decode(FleetRequest.self,from:JSONSerialization.data(withJSONObject:payload)),original)
    XCTAssertFalse(String(decoding:try JSONEncoder().encode(quota),as:UTF8.self).contains("quotaPace"))
    var invalid = request
    invalid.quotaPace = false
    XCTAssertFalse(invalid.valid)
    invalid = request
    invalid.inspectionFormat = nil
    XCTAssertFalse(invalid.valid)
    for name:FleetToolQuery.Name in [.agents,.resets,.finance,.storage] {
      invalid = request
      invalid.tool = FleetToolQuery(name:name)
      XCTAssertFalse(invalid.valid,name.rawValue)
    }
    var accounts = request
    accounts.tool = FleetToolQuery(name:.accounts)
    XCTAssertTrue(accounts.valid)
    quota.limit = 1
    quota.by = "5h"
    quota.selections = ["--account":FleetFixtures.north,"--latest":""]
    quota.quotaWait = true
    request.tool = quota
    XCTAssertFalse(request.valid)
    request.quotaPace = nil
    XCTAssertTrue(request.valid)
    let plans = try FleetToolQuery(Options(["inspect","studio","finance","--plan-windows"]),now:now)
    request.tool = plans
    request.quotaPace = true
    XCTAssertTrue(request.valid)
    XCTAssertEqual(plans.combinedScopes,["costs","insights"])
  }

  func testPrivateSourceAndUnknownKeysAreExcludedAndForgedPaceIsRejected() throws {
    try FleetFixtures.isolated {
      let query = FleetToolQuery(name:.quotas)
      let measured = try estimate()
      var local = window(measured)
      let input:Row = ["asOf":now,"stale":false,"windows":[local]]
      let result = try projected(query,input)
      let row = try first(result)
      let pace = try XCTUnwrap(row["pace"] as? Row)
      XCTAssertTrue(FleetID.valid(try XCTUnwrap(row["account"] as? String)))
      XCTAssertEqual(row["source"] as? String,"Codex session")
      XCTAssertNil(row["paceDisplay"])
      XCTAssertEqual(QuotaPace.checked(pace,window:row,at:now),measured)
      XCTAssertThrowsError(try FleetToolReports.checked(query,result,at:now,quotaPace:false))
      let old = try first(projected(query,input,requested:false))
      XCTAssertNil(old["pace"])
      XCTAssertNil(old["source"])
      XCTAssertEqual(old["remainingPct"] as? Int,50)
      local["source"] = "private-path"
      let privateRow = try first(projected(query,["asOf":now,"windows":[local]]))
      XCTAssertNil(privateRow["source"])
      XCTAssertNotNil(privateRow["pace"])
      for (field,value) in ["state":"made-up","minutes":10080,"usedPct":55,"asOf":now-1,"reset":now+1,
                            "samples":true,"remainingSeconds":1,"pointsPerHour":-1,"validUntil":now+9001,
                            "label":"private-text","history":[1,2,3]] as Row {
        var altered = row
        var changed = pace
        changed[field] = value
        altered["pace"] = changed
        var wire = result
        wire["windows"] = [altered]
        XCTAssertThrowsError(try FleetToolReports.checked(query,wire,at:now),field)
      }
      for (field,value) in ["state":"no 5h cap","minutes":10080,"observed":now-1,"usedPct":false,
                            "remainingPct":99,"reset":now+1,"account":"private-label","source":"private-source",
                            "paceDisplay":["title":"private-instruction"]] as Row {
        var altered = row
        altered[field] = value
        var wire = result
        wire["windows"] = [altered]
        XCTAssertThrowsError(try FleetToolReports.checked(query,wire,at:now),field)
      }
      var duplicates = result
      duplicates["windows"] = [row,row]
      XCTAssertThrowsError(try FleetToolReports.checked(query,duplicates,at:now))
      duplicates["windows"] = [old,row]
      XCTAssertThrowsError(try FleetToolReports.checked(query,duplicates,at:now))
      var selected = query
      selected.by = "5h"
      selected.selections = ["--account":try XCTUnwrap(row["account"] as? String)]
      var scoped = try projected(selected,input)
      selected.by = "7d"
      XCTAssertThrowsError(try FleetToolReports.checked(selected,scoped,at:now))
      selected.by = "5h"
      selected.selections = ["--account":FleetFixtures.north]
      scoped["selections"] = selected.selections
      XCTAssertThrowsError(try FleetToolReports.checked(selected,scoped,at:now))
    }
  }

  func testOneWindowCanExpireBeforeAnotherWhileTheMachineIsFresh() throws {
    try FleetFixtures.isolated {
      let query = FleetToolQuery(name:.quotas)
      func early(_ used:Double, _ before:Int) -> Sample {
        Sample(provider:0,minutes:300,used:used,reset:now+60,time:now-before,feed:"Codex session")
      }
      let soon = try XCTUnwrap(QuotaPace.estimate([early(30,1800),early(40,900)],through:early(50,0),at:now))
      XCTAssertEqual(soon.state,"reset-first")
      var first = window(soon)
      first["reset"] = now+60
      first["account"] = "private-soon"
      let last = window(try estimate())
      var report = try projected(query,["asOf":now,"windows":[first,last]])
      FleetQuotaPace.present(&report,at:now+59,stale:false,freshUntil:now+151)
      let current = try XCTUnwrap(report["windows"] as? [Row])
      XCTAssertEqual(current[0]["paceValidUntil"] as? Int,now+60)
      XCTAssertEqual(current[1]["paceValidUntil"] as? Int,now+151)
      FleetQuotaPace.present(&report,at:now+60,stale:false,freshUntil:now+151)
      let after = try XCTUnwrap(report["windows"] as? [Row])
      XCTAssertNil(after[0]["pace"])
      XCTAssertNil(after[0]["paceDisplay"])
      XCTAssertEqual(after[0]["remainingPct"] as? Int,50)
      XCTAssertNotNil(after[1]["paceDisplay"])
      for (amount,state) in [(50.0,"insufficient"),(100.0,"exhausted")] {
        let simple = try XCTUnwrap(QuotaPace.estimate([],through:sample(amount),at:now))
        var measured = window(simple)
        measured["usedPct"] = amount
        measured["remainingPct"] = 100-amount
        let single = try projected(query,["asOf":now,"windows":[measured]])
        let pace = try XCTUnwrap((single["windows"] as? [Row])?.first?["pace"] as? Row)
        XCTAssertEqual(pace["state"] as? String,state)
        XCTAssertNil(pace["remainingSeconds"])
        XCTAssertNil(pace["pointsPerHour"])
      }
    }
  }

  func testNestedAccountWindowsShareTheSameProjectionAndKeepTheirTokenTables() throws {
    try FleetFixtures.isolated {
      let query = FleetToolQuery(name:.accounts)
      let sample = window(try estimate())
      let account:Row = ["account":"private-label","provider":"codex","input":21,"total":24,"output":3,
                         "windows":[sample],"path":"private-path"]
      let input:Row = ["asOf":now,"accounts":[account]]
      func projectedAccount(_ request:Bool) throws -> Row {
        let result = try projected(query,input,requested:request)
        return try XCTUnwrap((result["accounts"] as? [Row])?.first)
      }
      var record = try projectedAccount(true)
      XCTAssertEqual((try first(record)["pace"] as? Row)?["remainingSeconds"] as? Int,4500)
      XCTAssertNil(try first(projectedAccount(false))["pace"])
      FleetQuotaPace.present(&record,at:now+1,stale:false,freshUntil:now+151)
      let panel = try XCTUnwrap(MachineUsagePanel.managed(query:query,report:["accounts":[record]],
                                                        stale:false,at:now+1))
      let sections = try XCTUnwrap(panel["sections"] as? [Row])
      XCTAssertEqual((sections.first?["paceRows"] as? [Row])?.first?["validUntil"] as? Int,now+151)
      XCTAssertEqual(sections.last?["title"] as? String,"Accounts today")
      XCTAssertFalse(String(describing:panel).contains("private-"))
      FleetQuotaPace.present(&record,at:now+151,stale:true,freshUntil:now+151)
      XCTAssertNil(try first(record)["pace"])
      XCTAssertNil(MachineUsagePanel.managed(query:query,report:["accounts":[record]],stale:true,at:now+151))
    }
  }

  func testExplainChangeRequiresAnExplicitCompatibleQueryAndAnonymousRanks() throws {
    try FleetFixtures.isolated {
      let regular = FleetDashboard.query(.quotas)
      XCTAssertFalse(regular.explainQuota)
      for old:String? in [nil,"0.8.0","0.8.1","0.8.9","broken"] { XCTAssertFalse(FleetTools.supports090(old)) }
      for current in ["0.9.0","0.9.1","0.10.0","1.0.0"] { XCTAssertTrue(FleetTools.supports090(current)) }
      let query = try FleetToolQuery(Options(["inspect","studio","quotas","--explain","--latest"]),now:now)
      XCTAssertTrue(query.explainQuota)
      XCTAssertEqual(query.permission,.insights)
      XCTAssertEqual(try FleetToolQuery(Options(["inspect","studio"]+query.arguments),now:now),query)
      XCTAssertThrowsError(try FleetToolQuery(Options(["inspect","studio","accounts","--explain"]),now:now))
      var request = FleetRequest(kind:.inspect,id:FleetID.make(),actor:FleetFixtures.north,target:FleetFixtures.south,
                                 at:now,tool:query,inspectionFormat:.expanded)
      XCTAssertFalse(request.valid)
      request.quotaPace = true
      XCTAssertTrue(request.valid)
      let totals:Row = ["responses":1,"input":10,"cached":3,"output":7,"total":20,"cacheKnown":1]
      var model = totals
      model["rank"] = 1
      var session = model
      session["kind"] = 0
      let explanation:Row = ["state":"observed","from":now-1800,"asOf":now,"changePoints":20.0,
                             "partial":false,"truncated":false,"totals":totals,"models":[model],"sessions":[session]]
      var local = window(try estimate())
      local["explanation"] = explanation
      local["explanationDisplay"] = ["title":"private-caption"]
      let input:Row = ["asOf":now,"windows":[local]]
      XCTAssertNil(try first(projected(regular,input))["explanation"])
      XCTAssertThrowsError(try projected(query,input,requested:false))
      var result = try projected(query,input)
      let row = try first(result)
      XCTAssertNil(row["explanationDisplay"])
      XCTAssertEqual((row["explanation"] as? Row)?["state"] as? String,"observed")
      model["name"] = "private-model"
      session["path"] = "private-folder"
      for (field,value) in ["from":now-100,"asOf":now-1,"changePoints":50.0,"state":"other",
                            "models":[model],"sessions":[session],"input":"private-chat","truncated":true] as Row {
        var bad = explanation
        bad[field] = value
        var item = row
        item["explanation"] = bad
        var wire = result
        wire["windows"] = [item]
        XCTAssertThrowsError(try FleetToolReports.checked(query,wire,at:now),field)
      }
      FleetQuotaPace.present(&result,at:now+1,stale:false,freshUntil:now+151)
      let active = try first(result)
      let display = try XCTUnwrap(active["explanationDisplay"] as? Row)
      XCTAssertEqual(display["validUntil"] as? Int,now+151)
      let rendered = try XCTUnwrap(FleetQuotaPace.displayRow(active,label:"Codex",at:now+1))
      XCTAssertEqual(rendered["account"] as? String,active["account"] as? String)
      XCTAssertEqual((rendered["explanationDisplay"] as? Row)?["validUntil"] as? Int,now+151)
      XCTAssertFalse(String(describing:rendered).contains("private-"))
      FleetQuotaPace.present(&result,at:now+151,stale:true,freshUntil:now+151)
      XCTAssertNil(try first(result)["explanation"])
      XCTAssertNil(try first(result)["explanationDisplay"])
      XCTAssertEqual(try first(result)["remainingPct"] as? Int,50)
    }
  }

  func testGuidanceTracksTheLimitingWindowOnlyWithinEachAccount() throws {
    try FleetFixtures.isolated {
      let query = FleetToolQuery(name:.quotas)
      let soon = window(try estimate())
      let depleted = Sample(provider:0,minutes:10080,used:100,reset:now+90,time:now,feed:"Codex session")
      let pace = try XCTUnwrap(QuotaPace.estimate([],through:depleted,at:now))
      var week = window(pace)
      week["minutes"] = 10080
      week["usedPct"] = 100.0
      week["remainingPct"] = 0.0
      week["reset"] = now+90
      var other = soon
      other["account"] = "private-other"
      var report = try projected(query,["windows":[soon,other,week]])
      FleetQuotaPace.present(&report,at:now,stale:false,freshUntil:now+151)
      FleetQuotaPace.plans(&report,at:now)
      let plans = try XCTUnwrap(report["plans"] as? [Row])
      XCTAssertEqual(plans.count,2)
      XCTAssertEqual(plans[0]["state"] as? String,"exhausted")
      XCTAssertNil(plans[0]["secondsBeforeReset"])
      XCTAssertEqual(plans[0]["minutes"] as? Int,10080)
      XCTAssertEqual(plans[0]["validUntil"] as? Int,now+90)
      XCTAssertEqual(plans[1]["state"] as? String,"projected")
      XCTAssertEqual(plans[1]["secondsBeforeReset"] as? Int,4500)
      XCTAssertEqual(plans[1]["missingWindow"] as? Bool,true)
      let rows = try XCTUnwrap(report["windows"] as? [Row])
      XCTAssertEqual((rows[0]["planGuidance"] as? Row)?["state"] as? String,"exhausted")
      XCTAssertEqual((rows[1]["planGuidance"] as? Row)?["state"] as? String,"projected")
      XCTAssertEqual((rows[2]["planGuidance"] as? Row)?["state"] as? String,"exhausted")
      XCTAssertNil(FleetQuotaPace.displayRow(rows[0],label:"Codex",at:now+90)?["planGuidance"])
      FleetQuotaPace.present(&report,at:now+160,stale:true,freshUntil:now+151)
      FleetQuotaPace.plans(&report,at:now+160)
      XCTAssertNil(report["plans"])
      XCTAssertNil(try first(report)["planGuidance"])
      XCTAssertNil(try first(report)["sustainablePointsPerHour"])
      var uncapped = soon
      uncapped["state"] = "no 5h cap"
      for key in ["pace","reset","remainingPct","usedPct"] { uncapped[key] = nil }
      var weeklyOnly = try projected(query,["windows":[uncapped,week]])
      FleetQuotaPace.present(&weeklyOnly,at:now,stale:false,freshUntil:now+151)
      FleetQuotaPace.plans(&weeklyOnly,at:now)
      XCTAssertEqual((weeklyOnly["plans"] as? [Row])?.first?["weeklyOnly"] as? Bool,true)
      XCTAssertNil(try first(weeklyOnly)["pace"])
    }
  }

  func testExplicitDayHistoryIsBoundToTheSelectedAccountWindowAndClock() throws {
    try FleetFixtures.isolated {
      let measured = try estimate()
      let raw = window(measured)
      let regular = FleetToolQuery(name:.quotas)
      let basic = try first(projected(regular,["windows":[raw]]))
      let id = try XCTUnwrap(basic["account"] as? String)
      let query = try FleetToolQuery(Options(["inspect","studio","quotas","--by","5h","--explain","--account",id]),now:now)
      var calendar = Calendar(identifier:.gregorian)
      calendar.timeZone = TimeZone(secondsFromGMT:0)!
      var days = try XCTUnwrap(QuotaDays.Series(minutes:300,through:now,pace:measured,calendar:calendar))
      days.lastObservation = now
      days.pairs[82] = 2
      days.coveredSeconds[82] = 1200
      days.points[82] = 0
      var rawDays = days.wire
      rawDays["title"] = "private-name"
      let input:Row = ["asOf":now,"windows":[raw],"days":rawDays]
      XCTAssertNil(try projected(regular,input)["days"])
      var many = query
      many.selections = ["--explain":""]
      XCTAssertNil(try projected(many,input)["days"])
      var scope = try projected(query,input)
      let checked = try XCTUnwrap(scope["days"] as? Row)
      XCTAssertNil(checked["title"])
      for (key,value) in ["minutes":10080,"reset":now+8900,"validUntil":now+600,"asOf":now-1,
                           "label":"private-name","pairs":[-1]] as Row {
        var altered = checked
        altered[key] = value
        var wire = scope
        wire["days"] = altered
        XCTAssertThrowsError(try FleetToolReports.checked(query,wire,at:now),key)
      }
      FleetQuotaPace.present(&scope,at:now,stale:false,freshUntil:now+151)
      FleetQuotaPace.presentDays(&scope,query:query,at:now,stale:false,freshUntil:now+151)
      let output = try XCTUnwrap(scope["days"] as? Row)
      XCTAssertEqual(output["validUntil"] as? Int,now+151)
      XCTAssertEqual((output["weekdays"] as? [Row])?.count,7)
      let panel = try XCTUnwrap(MachineUsagePanel.managed(query:query,report:scope,stale:false,at:now))
      XCTAssertEqual((panel["days"] as? Row)?["title"] as? String,output["title"] as? String)
      var expired = try projected(query,input)
      FleetQuotaPace.present(&expired,at:now+151,stale:true,freshUntil:now+151)
      FleetQuotaPace.presentDays(&expired,query:query,at:now+151,stale:true,freshUntil:now+151)
      let saved = try XCTUnwrap(expired["days"] as? Row)
      XCTAssertEqual(saved["historical"] as? Bool,true)
      XCTAssertEqual(saved["asOf"] as? Int,now)
      XCTAssertEqual(saved["lastObservation"] as? Int,now)
      XCTAssertNil(saved["reset"])
      XCTAssertNil(saved["validUntil"])
      let historical = try XCTUnwrap(QuotaDays.Series(minutes:300,through:now,pace:nil,calendar:calendar))
      let missing:Row = ["account":"private-account","provider":"Codex","minutes":300,"state":"not reported"]
      var past = try projected(query,["asOf":now,"windows":[missing],"days":historical.wire])
      FleetQuotaPace.presentDays(&past,query:query,at:now+2,stale:false,freshUntil:now+151)
      XCTAssertEqual((past["days"] as? Row)?["historical"] as? Bool,true)
      XCTAssertNil((past["days"] as? Row)?["validUntil"])
      let summary = try XCTUnwrap(MachineUsagePanel.managed(query:query,report:past,stale:false,at:now+2,explain:true))
      let reference = try XCTUnwrap(((summary["sections"] as? [Row])?.first?["paceRows"] as? [Row])?.first)
      XCTAssertEqual(reference["account"] as? String,id)
      XCTAssertEqual(reference["minutes"] as? Int,300)
      XCTAssertNil(reference["pace"])
      XCTAssertNil(reference["observed"])
    }
  }

  func testControllerKeepsPositionsAndAgesOutEstimatesWithoutLosingAllowance() throws {
    try FleetFixtures.isolated {
      let query = FleetToolQuery(name:.quotas)
      var missing = window(try estimate())
      missing["pace"] = nil
      missing["account"] = "private-other"
      var idle = window(try estimate(idle:true))
      idle["account"] = "private-idle"
      let input:Row = ["asOf":now,"windows":[missing,window(try estimate()),idle]]
      var report = try projected(query,input)
      FleetQuotaPace.present(&report,at:now+5,stale:false,freshUntil:now+151)
      let panel = try XCTUnwrap(MachineUsagePanel.managed(query:query,report:report,stale:false,at:now+5))
      let estimates = try XCTUnwrap((panel["sections"] as? [Row])?.first?["paceRows"] as? [Row])
      XCTAssertEqual(estimates.count,3)
      XCTAssertTrue(estimates[0].isEmpty)
      XCTAssertEqual(estimates[1]["validUntil"] as? Int,now+151)
      XCTAssertEqual((estimates[1]["pace"] as? Row)?["remainingSeconds"] as? Int,4500)
      XCTAssertEqual((estimates[2]["pace"] as? Row)?["state"] as? String,"idle")
      XCTAssertNil((estimates[2]["pace"] as? Row)?["remainingSeconds"])
      let display = try XCTUnwrap(estimates[1]["paceDisplay"] as? Row)
      XCTAssertEqual(display["title"] as? String,try estimate().presentation(at:now+5)?.title)
      let current = try XCTUnwrap(report["windows"] as? [Row])
      XCTAssertNil(FleetQuotaPace.displayRow(current[1],label:"Account",at:now+151))
      FleetQuotaPace.present(&report,at:now+160,stale:true,freshUntil:now+151)
      let historical = try XCTUnwrap(report["windows"] as? [Row])
      XCTAssertTrue(historical.allSatisfy { $0["pace"] == nil && $0["paceDisplay"] == nil })
      XCTAssertEqual(historical[1]["remainingPct"] as? Int,50)
      let old = try XCTUnwrap(MachineUsagePanel.managed(query:query,report:report,stale:true,at:now+160))
      XCTAssertNil((old["sections"] as? [Row])?.first?["paceRows"])
    }
  }

  func testEarlierLimitAtCurrentRateIsDerivedOnTheControllerAndExpires() throws {
    try FleetFixtures.isolated {
      let model = QuotaPattern(from:now-28*86400,asOf:now,days:28,matchingDays:4,
                               observedSeconds:28*12*3600,usedPoints:200,
                               remainingAtResetPct:0,remainingSeconds:7200,matchedSeconds:7200)
      let pace = try XCTUnwrap(try estimate().withPattern(model))
      let local = try XCTUnwrap(QuotaGuidance.plan([window(pace)],at:now+60))
      XCTAssertEqual(local["remainingSeconds"] as? Int,7200)
      XCTAssertEqual(local["secondsBeforeReset"] as? Int,1800)
      XCTAssertEqual((local["recentLimit"] as? Row)?["secondsBeforeReset"] as? Int,4500)
      let warning = try XCTUnwrap(local["recentWarning"] as? String)
      XCTAssertEqual(warning,"At recent pace, 5h could run out in 1h 14m")
      let query = FleetToolQuery(name:.quotas)
      var managed = try projected(query,["asOf":now,"windows":[window(pace)]])
      XCTAssertNil(try first(managed)["planGuidance"])
      XCTAssertNil((try first(managed)["pace"] as? Row)?["secondsBeforeReset"])
      FleetQuotaPace.present(&managed,at:now+60,stale:false,freshUntil:now+151)
      FleetQuotaPace.plans(&managed,at:now+60)
      let guidance = try XCTUnwrap(try first(managed)["planGuidance"] as? Row)
      XCTAssertEqual(guidance["recentWarning"] as? String,warning)
      XCTAssertEqual(guidance["secondsBeforeReset"] as? Int,1800)
      XCTAssertEqual(guidance["detail"] as? String,local["detail"] as? String)
      XCTAssertEqual((guidance["recentLimit"] as? Row)?["secondsBeforeReset"] as? Int,4500)
      let display = try XCTUnwrap(try first(managed)["paceDisplay"] as? Row)
      XCTAssertEqual(display["secondsBeforeReset"] as? Int,4500)
      XCTAssertEqual((display["pattern"] as? Row)?["secondsBeforeReset"] as? Int,1800)
      XCTAssertNil(QuotaGuidance.current(guidance,at:now+151))
      var reading = FleetReading(tool:"Codex",values:["sourceIndex":0,"observed":Double(now),
        "minutes":300,"usedPct":50,"remainingPct":50,"reset":Double(now+9000)],account:"PABCDEF")
      reading.pace = pace
      var snapshot = FleetFixtures.report("builder",now,id:nil)
      snapshot.readings = ["quotas":[reading]]
      XCTAssertTrue(snapshot.valid)
      let host = FleetTimeline.Host(id:snapshot.id,machineID:nil,platform:snapshot.platform,
                                    timestamp:now,state:"fresh",route:"folder",cached:true)
      let view = FleetDashboardPreview(host:host,report:snapshot,now:now+60,fresh:true)
      let report = view.sharedReport(view.metrics)
      let shared = try XCTUnwrap((report["readings"] as? [String:[Row]])?["quotas"]?.first)
      XCTAssertEqual((shared["planGuidance"] as? Row)?["recentWarning"] as? String,warning)
      let panel = try XCTUnwrap(MachineUsagePanel.shared(page:"Quotas",report:report,at:now+60))
      let row = try XCTUnwrap(((panel["sections"] as? [Row])?.first?["paceRows"] as? [Row])?.first)
      XCTAssertEqual((row["planGuidance"] as? Row)?["recentWarning"] as? String,warning)
      XCTAssertEqual((row["planGuidance"] as? Row)?["secondsBeforeReset"] as? Int,1800)
      XCTAssertNil(row["account"])
    }
  }

  func testLearnedPaceSharesSummaryOnlyAndExpiresWithTheSelectedMachine() throws {
    try FleetFixtures.isolated {
      let pace = try estimate()
      let pattern = QuotaPattern(from:now-28*86400,asOf:now,days:28,matchingDays:4,
                                 observedSeconds:28*12*3600,usedPoints:200,
                                 remainingAtResetPct:0,remainingSeconds:300,matchedSeconds:300)
      let learned = try XCTUnwrap(pace.withPattern(pattern))
      XCTAssertEqual(learned.validUntil,now+300)
      let query = FleetToolQuery(name:.quotas)
      let input:Row = ["asOf":now,"windows":[window(learned)]]
      var report = try projected(query,input)
      let row = try first(report)
      let wire = try XCTUnwrap(row["pace"] as? Row)
      XCTAssertEqual(QuotaPace.checked(wire,window:row,at:now),learned)
      let summary = try XCTUnwrap(wire["pattern"] as? Row)
      XCTAssertEqual(Set(summary.keys),["from","asOf","days","matchingDays","observedSeconds",
                                        "usedPoints","remainingAtResetPct","remainingSeconds","matchedSeconds"])
      XCTAssertTrue(summary.values.allSatisfy { QuotaPolicy.number($0) != nil })
      XCTAssertNil(try first(projected(query,input,requested:false))["pace"])
      for (field,value) in ["weekday":2,"hour":17,"sessions":["private-title"],"calendar":[1,2],
                            "days":1000,"matchingDays":0,"observedSeconds":true,"matchedSeconds":301,
                            "remainingSeconds":-1,"asOf":now-1] as Row {
        var changed = summary
        changed[field] = value
        var bad = wire
        bad["pattern"] = changed
        var item = row
        item["pace"] = bad
        var payload = report
        payload["windows"] = [item]
        XCTAssertThrowsError(try FleetToolReports.checked(query,payload,at:now),field)
      }
      FleetQuotaPace.present(&report,at:now+2,stale:false,freshUntil:now+151)
      FleetQuotaPace.plans(&report,at:now+2)
      let measured = try first(report)
      let display = try XCTUnwrap(measured["paceDisplay"] as? Row)
      XCTAssertEqual((display["pattern"] as? Row)?["validUntil"] as? Int,now+151)
      XCTAssertEqual((measured["planGuidance"] as? Row)?["basis"] as? String,"pattern")
      XCTAssertNil(FleetQuotaPace.displayRow(measured,label:"Codex",at:now+151))
      let id = try XCTUnwrap(measured["account"] as? String)
      FleetQuotaPace.present(&report,at:now+3,stale:false,freshUntil:now+151,changed:[id])
      XCTAssertNil(try first(report)["pace"])
      XCTAssertNil(try first(report)["paceDisplay"])
      var reading = FleetReading(tool:"Codex",values:["sourceIndex":0,"observed":Double(now),
        "minutes":300,"usedPct":50,"remainingPct":50,"reset":Double(now+9000)],account:"PABCDEF")
      reading.pace = learned
      var reportOnly = FleetFixtures.report("builder",now,id:nil)
      reportOnly.readings = ["quotas":[reading]]
      let decoded = try JSONDecoder().decode(MachineReport.self,from:JSONEncoder().encode(reportOnly))
      XCTAssertTrue(decoded.valid)
      let host = FleetTimeline.Host(id:decoded.id,machineID:nil,platform:decoded.platform,
                                   timestamp:now,state:"fresh",route:"folder",cached:true)
      let preview = FleetDashboardPreview(host:host,report:decoded,now:now+2,fresh:true)
      let shared = preview.sharedReport(preview.metrics)
      let panel = try XCTUnwrap(MachineUsagePanel.shared(page:"Quotas",report:shared,at:now+2))
      let sharedRow = try XCTUnwrap(((panel["sections"] as? [Row])?.first?["paceRows"] as? [Row])?.first)
      let rendered = try XCTUnwrap(sharedRow["paceDisplay"] as? Row)
      XCTAssertEqual((rendered["pattern"] as? Row)?["validUntil"] as? Int,now+151)
      XCTAssertNil(sharedRow["account"])
      XCTAssertNil(sharedRow["explanationDisplay"])
      XCTAssertNil(panel["days"])
      XCTAssertNil(decoded.readings?["quotas"]?.first?.quotaPace(at:now+300))
    }
  }

  func testPairedOldAndNewReportersGrantsOfflineAndWithdrawal() throws {
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      let selection = ["inspect","studio","quotas","--by","5h","--limit","1","--expected-id",target]
      let live = try Options(selection+["--source","live"])
      let cached = try Options(selection+["--source","cached"])
      let query = try FleetToolQuery(live,now:now)
      let legacy = FleetRequest(kind:.inspect,id:FleetID.make(),actor:actor,target:target,at:now,
                                tool:query,inspectionFormat:.expanded)
      XCTAssertTrue(try send("restricted",legacy).refusedTool(legacy,now:now))
      XCTAssertThrowsError(try FleetTools.inspect(live,now:now,transport:send))
      try EngineContext.$active.withValue(reporter) {
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights",
                                         "--hours","1","--apply"],now:now)
        let zero = Array(repeating:Counts(),count:sources.count)
        var meter = Meter(updated:now+3,today:zero,week:zero,recent:[],perMinute:0,projectedHour:0,
                          limits:[sample()],exhaust:[:],days:[:],models:[:],problems:["private-note"])
        meter.quotaPace = ["0-300":try estimate()]
        try JSONEncoder().encode(meter).write(to:cache)
      }
      // A controller predating the capability receives only its known schema.
      let oldReply = try send("restricted",legacy)
      let old = try XCTUnwrap(oldReply.inspection)
      XCTAssertNil(old.quotaPace)
      let oldWire = try XCTUnwrap(JSONSerialization.jsonObject(with:old.data) as? Row)
      XCTAssertNil(try first(oldWire)["pace"])
      XCTAssertNil(try first(oldWire)["source"])
      XCTAssertEqual(try first(oldWire)["remainingPct"] as? Double,50)
      // An older reporter ignores the optional field in the outer envelope.
      let older = try FleetTools.inspect(live,now:now+1) { channel,packet in
        XCTAssertEqual(packet.quotaPace,true)
        var decoded = packet
        decoded.quotaPace = nil
        return try send(channel,decoded)
      }
      XCTAssertNil(try first(older)["pace"])
      XCTAssertEqual(try first(older)["remainingPct"] as? Int,50)
      let current = try FleetTools.inspect(live,now:now+3) { channel,packet in
        XCTAssertEqual(packet.quotaPace,true)
        let response = try send(channel,packet)
        let page = try XCTUnwrap(response.inspection)
        XCTAssertEqual(page.quotaPace,true)
        let text = String(decoding:page.data,as:UTF8.self)
        for marker in ["private-","paceDisplay","profileKey","quotaTrace","\"points\":","providerIndex"] {
          XCTAssertFalse(text.contains(marker),marker)
        }
        var wrong = packet
        wrong.quotaPace = nil
        XCTAssertFalse(response.matches(wrong,now:self.now+3))
        return response
      }
      let item = try first(current)
      XCTAssertEqual((item["pace"] as? Row)?["remainingSeconds"] as? Int,4500)
      XCTAssertEqual(item["source"] as? String,"Codex session")
      XCTAssertNotNil(item["paceDisplay"])
      let origin = try XCTUnwrap(current["fleet"] as? Row)
      XCTAssertEqual(origin["machineID"] as? String,target)
      XCTAssertEqual(origin["observedAt"] as? Int,now)
      XCTAssertEqual(origin["sampledAt"] as? Int,now+3)
      let delivery = try XCTUnwrap(origin["ageSeconds"] as? Int)
      XCTAssertEqual(origin["observationAgeSeconds"] as? Int,3+delivery)
      XCTAssertEqual(origin["permission"] as? String,"insights")
      let transport:FleetExchange.Transport = { _,_ in
        XCTFail("Cached reads cannot start a new request")
        throw FleetTools.invalid
      }
      let atHome = try FleetTools.inspect(cached,now:now+8,transport:transport)
      XCTAssertNotNil(try first(atHome)["pace"])
      let offline = try FleetTools.inspect(cached,now:now+180,transport:transport)
      XCTAssertEqual((offline["fleet"] as? Row)?["stale"] as? Bool,true)
      XCTAssertNil(try first(offline)["pace"])
      XCTAssertNil(try first(offline)["paceDisplay"])
      XCTAssertEqual(try first(offline)["remainingPct"] as? Int,50)
      XCTAssertThrowsError(try FleetTools.inspect(cached,now:now+3600,transport:transport))
      try FleetDetailFixture.matchReporterPlatform(target,now:now+181)
      try EngineContext.$active.withValue(reporter) {
        _ = try FleetControlCommand.run(["deny",actor,"--apply"],now:now+181)
      }
      XCTAssertThrowsError(try FleetTools.inspect(live,now:now+181,transport:send))
      XCTAssertThrowsError(try FleetTools.inspect(cached,now:now+181,transport:transport))
    }
  }

  func testSharedSummaryUsesOnlyTheAttachedCurrentWindow() throws {
    try FleetFixtures.isolated {
      var quota = FleetReading(tool:"Codex",model:"private-model",values:[
        "sourceIndex":0,"minutes":300,"usedPct":50,"remainingPct":50,"observed":Double(now),
        "reset":Double(now+9000)],account:"PABCDEF")
      quota.pace = try estimate()
      var regular = FleetFixtures.report("builder",now,id:nil)
      regular.readings = ["quotas":[quota]]
      XCTAssertTrue(regular.valid)
      let host = FleetTimeline.Host(id:regular.id,machineID:nil,platform:regular.platform,
                                    timestamp:now,state:"fresh",route:"folder",cached:true)
      func shared(_ time:Int,_ report:MachineReport) -> Row {
        let p = FleetDashboardPreview(host:host,report:report,now:time,fresh:report.fresh(time))
        return p.sharedReport(p.metrics)
      }
      let snapshot = shared(now+2,regular)
      let wire = String(decoding:try JSONSerialization.data(withJSONObject:snapshot),as:UTF8.self)
      XCTAssertFalse(wire.contains("private-"))
      XCTAssertFalse(wire.contains("PABCDEF"))
      XCTAssertEqual(snapshot["freshUntil"] as? Int,now+151)
      let panel = try XCTUnwrap(MachineUsagePanel.shared(page:"Quotas",report:snapshot,at:now+2))
      let row = try XCTUnwrap(((panel["sections"] as? [Row])?.first?["paceRows"] as? [Row])?.first)
      XCTAssertEqual(row["validUntil"] as? Int,now+151)
      XCTAssertEqual(row["source"] as? String,"Shared report")
      XCTAssertEqual((row["pace"] as? Row)?["remainingSeconds"] as? Int,4500)
      let expired = try XCTUnwrap(MachineUsagePanel.shared(page:"Quotas",report:snapshot,at:now+151))
      XCTAssertNil((expired["sections"] as? [Row])?.first?["paceRows"])
      XCTAssertNil(MachineUsagePanel.shared(page:"Quotas",report:shared(now+180,regular),at:now+180))
      var other = quota
      other.account = "PFEDCBA"
      other.pace = try estimate(idle:true)
      var weekly = quota
      weekly.values["minutes"] = 10080
      weekly.pace = nil
      regular.readings = ["quotas":[quota,other,weekly]]
      XCTAssertTrue(regular.valid)
      let both = shared(now,regular)
      let plain = String(decoding:try JSONSerialization.data(withJSONObject:both),as:UTF8.self)
      for marker in ["private-","PABCDEF","PFEDCBA"] { XCTAssertFalse(plain.contains(marker)) }
      let multi = try XCTUnwrap(MachineUsagePanel.shared(page:"Quotas",report:both,at:now))
      let section = try XCTUnwrap((multi["sections"] as? [Row])?.first)
      let labels = try XCTUnwrap(section["rows"] as? [[String]])
      XCTAssertEqual(labels.compactMap(\.first),["Codex 1 · 5h","Codex 2 · 5h","Codex 1 · 7d"])
      let forecasts = try XCTUnwrap(section["paceRows"] as? [Row])
      XCTAssertEqual((forecasts[0]["pace"] as? Row)?["state"] as? String,"projected")
      XCTAssertEqual((forecasts[1]["pace"] as? Row)?["state"] as? String,"idle")
      XCTAssertTrue(forecasts[2].isEmpty)
      quota.pace = nil
      regular.readings = ["quotas":[quota]]
      let legacy = try XCTUnwrap(MachineUsagePanel.shared(page:"Quotas",report:shared(now,regular),at:now))
      XCTAssertNil((legacy["sections"] as? [Row])?.first?["paceRows"])
    }
  }
}
