import Foundation
import XCTest
@testable import AgentMeterEngine

final class FinanceEnergyTests:XCTestCase {
  private typealias Row = ObjectMap
  private typealias Options = FleetControlCommand.Options
  private let now = 1_797_811_200
  private let arguments = ["set","--kwh-budget","12.500001","--electricity-budget","24.50",
                           "--local-budget","60","--kwh-usd","0.25","--idle-watts","20","--load-watts","120.5"]
  private let key = [UInt8](repeating:7,count:32)

  private func period() throws -> FinancePeriod {
    try FinancePeriod(month:nil,now:now,timeZone:TimeZone(secondsFromGMT:0)!)
  }

  private func report(_ period:FinancePeriod,readings:[(Int,Double?)],meter:Double? = nil,
                      incomplete:Bool = false,price:Double? = 0.25,limit:Double = 5,electricity:Int = 125) throws -> Row {
    let source = Source(label:"Local",key:"LOCAL",kind:6,path:"/synthetic",enabled:true)
    let settings = FinanceSettings(local:.init(usdPerKWh:price,kWhByMonth:meter.map { [period.month:$0] },
      hardware:.init(purchaseCents:12_000,months:12,from:period.month,allocationPct:40),monthlyKWhBudget:limit),
      budgets:[.init(basis:"electricity",limitCents:electricity),.init(basis:"local",limitCents:400)])
    var report = try FinanceReport(period:period,by:"model",catalog:PriceBook.Catalog(),settings:settings,profiles:[source])
    let today = try XCTUnwrap(period.days.lastIndex { $0 <= period.now })
    for (age,amount) in readings {
      let event = LabEvidence(runtime:"ollama",energyWh:amount)
      report.add(Fact(time:period.days[today-age],source:0,model:"private-model",session:"private-key",
                      counts:Counts(fresh:123,lab:event)))
    }
    return try report.result(limit:20,archive:["state":"available","partial":incomplete])
  }

  private func energy(_ result:Row) throws -> Row {
    try XCTUnwrap((result["local"] as? Row)?["energyBudget"] as? Row)
  }
  private func number(_ row:Row,_ key:String) throws -> Double {
    try XCTUnwrap((row[key] as? NSNumber)?.doubleValue,key)
  }

  func testMatchedRequestEnergyDrivesSeparateBudgetsAndTypedProjection() throws {
    try FleetFixtures.isolated {
      let period = try period()
      let result = try report(period,readings:[(3,1000),(2,1000),(1,1000)])
      let query = try FleetToolQuery(Options(["inspect","studio","finance","--details"]),now:now)
      let projected = try FleetProjection(query:query,key:key).project(result)
      let payload = try JSONSerialization.data(withJSONObject:projected)
      XCTAssertFalse(String(decoding:payload,as:UTF8.self).contains("private-"))
      let wire = try XCTUnwrap(JSONSerialization.jsonObject(with:payload) as? Row)
      let verified = try FleetToolReports.checked(query,wire,at:now)
      for (name,value) in [("coverage","partial" as Any),("usedKWh",3.5),("rateDays",1),
                           ("remainingKWh",-1),("exhaustsAt",period.end+1)] {
        var invalid = wire
        var local = try XCTUnwrap(invalid["local"] as? Row)
        var budget = try energy(invalid)
        budget[name] = value
        local["energyBudget"] = budget
        invalid["local"] = local
        XCTAssertThrowsError(try FleetToolReports.checked(query,invalid,at:now),name)
      }
      for data in [result,verified] {
        let plan = try energy(data)
        XCTAssertEqual(plan["state"] as? String,"projected")
        XCTAssertEqual(plan["source"] as? String,"recorded-requests")
        XCTAssertEqual(plan["rateDays"] as? Int,3)
        XCTAssertEqual(try number(plan,"rateKWhPerDay"),1)
        XCTAssertEqual(try number(plan,"remainingKWh"),2)
        XCTAssertEqual(try number(plan,"allowanceToDateKWh"),5*period.fraction,accuracy:1e-8)
        XCTAssertEqual(try number(plan,"exhaustsAt"),Double(period.until+2*86400),accuracy:1)
        let rows = try XCTUnwrap(data["budgets"] as? [Row])
        XCTAssertEqual(rows.compactMap { $0["basis"] as? String },["electricity","local"])
        XCTAssertEqual(try number(rows[0],"usedUSD"),0.75)
        XCTAssertEqual(try number(rows[0],"remainingUSD"),0.50)
        XCTAssertEqual(try number(rows[0],"exhaustsAt"),Double(period.until+2*86400),accuracy:1)
        XCTAssertEqual(try number(rows[1],"usedUSD"),0.75+4*period.fraction,accuracy:1e-8)
        XCTAssertEqual(try number(rows[1],"projectedUSD"),try number(rows[0],"projectedUSD")+4,accuracy:1e-8)
        XCTAssertNotNil(rows[1]["exhaustsAt"] as? Int)
      }
      let panel = FinanceDisplay().panel(result)
      let sections = try XCTUnwrap(panel["sections"] as? [Row])
      let local = try XCTUnwrap(sections[3]["rows"] as? [Row])
      XCTAssertTrue(local.contains { $0["title"] as? String == "Monthly energy budget" })
      let managed = MachineUsagePanel.managed(query:query,report:verified,stale:false,at:now)
      XCTAssertTrue((managed?["sections"] as? [Row] ?? []).contains { $0["title"] as? String == "Local AI energy" })
      let old = try FleetProjection(query:query,key:key,includeEnergyBudget:false).project(result)
      XCTAssertNil((old["local"] as? Row)?["energyBudget"])
      XCTAssertEqual((old["budgets"] as? [Row])?.count,1)
      XCTAssertThrowsError(try FleetToolReports.checked(query,projected,at:now,energyBudget:false))
      _ = try FleetToolReports.checked(query,old,at:now,energyBudget:false)
    }
  }

  func testMissingEnergyGapsEnteredMetersAndRealZeroHaveDistinctMeanings() throws {
    try FleetFixtures.isolated {
      let period = try period()
      let known:[(Int,Double?)] = [(3,1000),(2,1000),(1,1000)]
      for row in [try report(period,readings:known+[(0,nil)]),try report(period,readings:known,incomplete:true)] {
        let budget = try energy(row)
        XCTAssertEqual(budget["coverage"] as? String,"partial")
        XCTAssertTrue(budget["usedKWh"] is NSNull)
        XCTAssertEqual(try number(budget,"minimumKWh"),3)
        XCTAssertTrue(budget["remainingKWh"] is NSNull)
        XCTAssertNil(budget["exhaustsAt"])
        let money = try XCTUnwrap((row["budgets"] as? [Row])?.first)
        XCTAssertEqual(try number(money,"minimumUSD"),0.75)
        XCTAssertTrue(money["usedUSD"] is NSNull && money["projectedUSD"] is NSNull)
      }
      let meter = try report(period,readings:known,meter:2,incomplete:true)
      XCTAssertEqual(try number(energy(meter),"usedKWh"),2)
      XCTAssertEqual(try number(XCTUnwrap(meter["local"] as? Row),"recordedWh"),3000)
      XCTAssertEqual(try energy(meter)["rateState"] as? String,"meter-only")
      XCTAssertNil(try energy(meter)["exhaustsAt"])
      let gap = try energy(report(period,readings:[(4,1000),(3,1000),(1,1000)]))
      XCTAssertEqual(gap["rateState"] as? String,"insufficient-history")
      XCTAssertTrue(gap["projectedKWh"] is NSNull)
      let empty = try energy(report(period,readings:[]))
      XCTAssertEqual(empty["coverage"] as? String,"unknown")
      XCTAssertTrue(empty["remainingKWh"] is NSNull)
      let zero = try energy(report(period,readings:[(3,0),(2,0),(1,0)]))
      XCTAssertEqual(zero["rateState"] as? String,"idle")
      XCTAssertEqual(try number(zero,"usedKWh"),0)
      XCTAssertEqual(try number(zero,"remainingKWh"),5)
      XCTAssertNil(zero["exhaustsAt"])
      let noPrice = try report(period,readings:known,price:nil,limit:3)
      XCTAssertEqual(try energy(noPrice)["state"] as? String,"reached")
      XCTAssertTrue((noPrice["budgets"] as? [Row])?.first?["usedUSD"] is NSNull)
      XCTAssertTrue((noPrice["alerts"] as? [Row] ?? []).contains { $0["basis"] as? String == "energy" })
      let atGoal = try report(period,readings:[(3,6000),(2,6000),(1,6000)],price:0.15,limit:18,electricity:270)
      let bill = try XCTUnwrap((atGoal["budgets"] as? [Row])?.first)
      XCTAssertEqual(bill["state"] as? String,"reached")
      XCTAssertNil(bill["exhaustsAt"])
      XCTAssertNil(try energy(atGoal)["exhaustsAt"])
    }
  }

  func testRateUsesActualDayLengthAndNeverProjectsAClosedMonth() throws {
    try FleetFixtures.isolated {
      let zone = try XCTUnwrap(TimeZone(identifier:"America/New_York"))
      let month = try FinancePeriod(month:"2026-03",now:now,timeZone:zone)
      let current = try FinancePeriod(month:nil,now:month.days[9]+3600,timeZone:zone)
      let samples:[(Int,Double?)] = [(3,1000),(2,1000),(1,1000)]
      let live = try energy(report(current,readings:samples))
      XCTAssertEqual(live["rateSeconds"] as? Int,3*86400-3600)
      XCTAssertEqual(try number(live,"rateKWhPerDay"),3*86400.0/Double(3*86400-3600),accuracy:1e-8)
      let closed = try energy(report(month,readings:samples))
      XCTAssertEqual(closed["rateState"] as? String,"closed-month")
      XCTAssertTrue(closed["projectedKWh"] is NSNull)
      XCTAssertNil(closed["exhaustsAt"])
    }
  }

  func testSampledPowerIsSeparateFromRequestAndMeterEnergy() throws {
    try FleetFixtures.isolated {
      let start = try period().from
      let interval = try FinancePeriod(month:nil,now:start+119,timeZone:TimeZone(secondsFromGMT:0)!)
      let database = try Archive(write:true)
      let settings = FinanceSettings(local:.init(usdPerKWh:0.5,monthlyKWhBudget:1))
      var load = FleetFixtures.impact(start+59).load
      load.seconds = 60
      load.power = PowerSample(systemW:500,source:.calibrated,localW:10,clientW:20,localChildW:2,clientChildW:4)
      func read(_ setup:FinanceSettings) throws -> Row {
        try FinanceCommand.report(period:interval,by:"provider",limit:10,catalog:PriceBook.Catalog(),
                                  settings:setup,archive:database)
      }
      try database.save([],changes:[:],samples:[load])
      let partial = try read(settings)
      let first = try XCTUnwrap(partial["local"] as? Row)
      XCTAssertEqual(first["energySource"] as? String,"partial-runtime")
      XCTAssertEqual(try number(first,"modeledWh"),0.2,accuracy:1e-9)
      XCTAssertEqual(try number(first,"modeledCoveragePct"),50)
      XCTAssertEqual(try number(energy(partial),"sampledKWh"),0.0002,accuracy:1e-9)
      XCTAssertTrue(first["kWh"] is NSNull && first["electricityUSD"] is NSNull)
      XCTAssertTrue(try energy(partial)["remainingKWh"] is NSNull)
      load.t += 60
      try database.save([],changes:[:],samples:[load])
      let modeled = try read(settings)
      let meter = try read(.init(local:.init(usdPerKWh:0.5,kWhByMonth:[interval.month:2],monthlyKWhBudget:1)))
      XCTAssertEqual(try number(energy(meter),"usedKWh"),2)
      XCTAssertEqual(try number(XCTUnwrap(meter["local"] as? Row),"modeledWh"),0.4,accuracy:1e-9)
      let measured = try XCTUnwrap(modeled["local"] as? Row)
      XCTAssertEqual(measured["energySource"] as? String,"modeled-runtime")
      XCTAssertEqual(try number(measured,"kWh"),0.0004,accuracy:1e-9)
      XCTAssertEqual(try number(measured,"electricityUSD"),0.0002,accuracy:1e-9)
      XCTAssertNil(try energy(modeled)["exhaustsAt"])

      let source = Source(label:"Local",key:"LOCAL",kind:6,path:"/synthetic",enabled:true)
      var requests = try FinanceReport(period:interval,by:"model",catalog:PriceBook.Catalog(),settings:settings,profiles:[source])
      requests.add(Fact(time:start,source:0,model:"model",session:"local",
                        counts:Counts(fresh:1,lab:LabEvidence(runtime:"ollama",energyWh:150))))
      let history = try PowerEnergy.read(database,from:start,until:interval.until)
      let reported = try requests.result(limit:20,power:history)
      XCTAssertEqual(try number(energy(reported),"usedKWh"),0.15,accuracy:1e-9)
      XCTAssertEqual(try number(XCTUnwrap(reported["local"] as? Row),"modeledWh"),0.4,accuracy:1e-9)
      let query = try FleetToolQuery(Options(["inspect","studio","finance"]),now:interval.now)
      for input in [partial,modeled,meter,reported] {
        let projected = try FleetProjection(query:query,key:key).project(input)
        let verified = try FleetToolReports.checked(query,projected,at:interval.now)
        XCTAssertEqual(try energy(verified)["source"] as? String,try energy(input)["source"] as? String)
        XCTAssertNotNil((verified["local"] as? Row)?["modeledWh"])
      }
    }
  }

  func testPreviewCommitRecoveryAndCalibrationCache() throws {
    try FleetFixtures.isolated {
      let store = FinanceStore()
      func call(_ args:[String]) throws -> Row { try FinanceCommand.run(args,now:now) }
      for bad in [["--idle-watts","20"],["--load-watts","100"],["--idle-watts","0","--load-watts","10"],
                  ["--idle-watts","20","--load-watts","20"],["--idle-watts","60","--load-watts","30"],
                  ["--idle-watts","20","--load-watts","100001"],["--kwh-budget","0"],
                  ["--kwh-budget","1.1234567"],["--kwh-budget","nan"],["--electricity-budget","0"],
                  ["--local-budget","0.001"]] {
        XCTAssertThrowsError(try call(["set"]+bad))
      }
      XCTAssertNil(store.powerCalibration())
      let preview = try call(arguments)
      XCTAssertFalse(fm.fileExists(atPath:store.preferences.path))
      let tag = try XCTUnwrap(preview["revision"] as? String)
      let committed = try call(arguments+["--revision",tag,"--apply"])
      XCTAssertEqual(committed["applied"] as? Bool,true)
      let settings = try call(["settings"])
      XCTAssertEqual(try number(settings,"monthlyKWhBudget"),12.500001)
      XCTAssertEqual((settings["localBudget"] as? Row)?["limitCents"] as? Int,6000)
      XCTAssertEqual((settings["electricityBudget"] as? Row)?["limitCents"] as? Int,2450)
      XCTAssertEqual(store.powerCalibration()?.idle,20)
      XCTAssertEqual(store.powerCalibration()?.load,120.5)
      _ = try call(["set","--idle-watts","21","--load-watts","121.5","--apply"])
      XCTAssertEqual(store.powerCalibration()?.idle,21)
      XCTAssertEqual(store.powerCalibration()?.load,121.5)
      XCTAssertThrowsError(try call(arguments+["--revision",tag,"--apply"]))
      let clearing = try call(["set","--idle-watts","off","--load-watts","off","--kwh-usd","off","--apply"])
      XCTAssertNil(store.powerCalibration())
      XCTAssertEqual(try FinanceSettings.load().local?.monthlyKWhBudget,12.500001)
      let backup = try XCTUnwrap(clearing["backup"] as? String)
      _ = try call(["restore",backup,"--apply"])
      XCTAssertEqual(store.powerCalibration()?.load,121.5)
      let facts = try FleetFinanceFacts(Data(contentsOf:store.preferences),prices:false)
      XCTAssertTrue(facts.valid("finance"))
      XCTAssertEqual(facts.localBudgetCents,6000)
      XCTAssertEqual(facts.electricityBudgetCents,2450)
      XCTAssertEqual(facts.monthlyKWhBudget,12.500001)
      XCTAssertEqual(facts.idleWatts,21)
      XCTAssertEqual(facts.loadWatts,121.5)
    }
  }

  func testPairedBudgetEditsHonorScopesRecoveryAndOldControllers() throws {
    try FleetDetailFixture.paired(now:now) { remote,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      let peer = try XCTUnwrap(FleetHub.list().first { $0.id == "studio" })
      var host = MachineReport(name:"studio",platform:FleetInspection.platformName,sample:FleetFixtures.impact(now))
      host.machineID = target
      host.tools = FleetFixtures.report("studio",now).tools
      try FleetHub.save(host,for:peer)
      _ = try FleetControlCommand.run(["enroll","studio","--id",target,"--channel","restricted",
                                        "--role","operator","--apply"],now:now)
      func grant(_ scopes:String) throws {
        _ = try EngineContext.$active.withValue(remote) {
          try FleetControlCommand.run(["grant",actor,"--role","operator","--allow",scopes,"--apply"],now:now)
        }
      }
      func action(_ args:[String],_ at:Int) throws -> Row {
        try FleetExchange.execute(Options(args),now:now+at,transport:send)
      }
      let commands = [["kwh-budget","12.000001"],["electricity-budget","7.05"],["local-budget","19"],
                      ["power-calibration","12.5","250"]]
      try grant("costs")
      for command in commands { XCTAssertThrowsError(try action(["preview","studio"]+command,0)) }
      try grant("costs,costs-control")
      for malformed in [["power-calibration","12.5/250"],["power-calibration","12.5"],
                        ["power-calibration","25","24"],["kwh-budget","-1"],["electricity-budget","7.051"]] {
        XCTAssertThrowsError(try action(["preview","studio"]+malformed,0))
      }
      for (i,command) in commands.enumerated() {
        let start = i*6
        let preview = try action(["preview","studio"]+command,start)
        let id = try XCTUnwrap(preview["request"] as? String)
        XCTAssertEqual(preview["required"] as? String,"costs-control")
        XCTAssertEqual(preview["before"] as? String,"off")
        if command[0] == "power-calibration" {
          XCTAssertTrue(FleetDisplay.description(preview,action:"preview").contains("12.5 W idle"))
        }
        let result = try action(["apply","studio",id,"--apply"],start+1)
        XCTAssertEqual(result["phase"] as? String,"verified")
        let undo = try action(["recover","studio",id],start+2)
        let inverse = try XCTUnwrap(undo["request"] as? String)
        XCTAssertEqual(try action(["apply","studio",inverse,"--apply"],start+3)["phase"] as? String,"verified")
        let replay = try action(["preview","studio"]+command,start+4)
        XCTAssertEqual(replay["before"] as? String,"off")
        let again = try XCTUnwrap(replay["request"] as? String)
        XCTAssertEqual(try action(["apply","studio",again,"--apply"],start+5)["phase"] as? String,"verified")
      }
      XCTAssertFalse(fm.fileExists(atPath:FinanceSettings.file.path))
      let options = try Options(["inspect","studio","finance","settings","--source","live"])
      let current = try FleetTools.inspect(options,now:now+25,transport:send)
      XCTAssertEqual(try number(current,"monthlyKWhBudget"),12.000001)
      XCTAssertEqual(try number(current,"idleWatts"),12.5)
      XCTAssertEqual(try number(current,"loadWatts"),250)
      XCTAssertEqual((current["electricityBudget"] as? Row)?["limitCents"] as? Int,705)
      XCTAssertEqual((current["localBudget"] as? Row)?["limitCents"] as? Int,1900)
      let legacy = try FleetTools.inspect(options,now:now+26,transport:{ name,request in
        var original = request
        original.energyBudget = nil
        return try send(name,original)
      })
      for key in ["idleWatts","loadWatts","monthlyKWhBudget","electricityBudget","localBudget"] {
        XCTAssertNil(legacy[key],key)
      }
      let pending = try action(["preview","studio","kwh-budget","off"],27)
      let id = try XCTUnwrap(pending["request"] as? String)
      _ = try EngineContext.$active.withValue(remote) {
        try FleetControlCommand.run(["deny",actor,"--apply"],now:now+28)
      }
      XCTAssertThrowsError(try action(["apply","studio",id,"--apply"],29))
      let retained = try EngineContext.$active.withValue(remote) { try FinanceSettings.load() }
      XCTAssertEqual(retained.local?.monthlyKWhBudget,12.000001)
    }
  }
}
