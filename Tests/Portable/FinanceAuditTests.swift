import Foundation
import XCTest
@testable import AgentMeterEngine

/// Expected amounts are independently worked examples in docs/audit-costs.md.
/// All profiles, months, usage events and configured prices here are synthetic.
final class FinanceAuditTests:XCTestCase {
  private let now = 1_797_811_200
  private let model = "gpt-6.3-astra"
  private let synthetic = [1.0,0.1,4,1.25,2.5,272_000,2,1.5]
  private let counts = Counts(fresh:8_000,cached:4_000,output:500,write:7_000,reasoning:200,
                              telemetry:["cache-30m":3_000,"cache-12h":4_000])

  private func period() throws -> FinancePeriod {
    try FinancePeriod(month:nil,now:now,timeZone:TimeZone(secondsFromGMT:0)!)
  }
  private func value(_ row:ObjectMap,_ key:String) throws -> Double {
    try XCTUnwrap((row[key] as? NSNumber)?.doubleValue,key)
  }
  private func checked(_ report:ObjectMap) throws -> ObjectMap {
    let options = try FleetControlCommand.Options(["inspect","fixture","finance","--details"])
    let query = try FleetToolQuery(options,now:now)
    let filtered = try FleetProjection(query:query,key:[UInt8](repeating:3,count:32)).project(report)
    let bytes = try JSONSerialization.data(withJSONObject:filtered)
    let wire = try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? ObjectMap)
    return try FleetToolReports.checked(query,wire,at:now)
  }

  func testDisjointTTLAndTierChargeWritesOnce() throws {
    let table = try PriceBook.Catalog(overrides:[model:synthetic])
    let detail = table.quote(model,at:now,counts:counts).cost
    XCTAssertEqual(detail.priced,1)
    XCTAssertEqual(detail.assumed,0)
    XCTAssertEqual(detail.input,0.001,accuracy:1e-12)
    XCTAssertEqual(detail.read,0.0004,accuracy:1e-12)
    XCTAssertEqual(detail.write,0.01375,accuracy:1e-12)
    XCTAssertEqual(detail.output,0.002,accuracy:1e-12)
    XCTAssertEqual(detail.cacheEffect,-0.00315,accuracy:1e-12)
    var long = counts
    long.fresh = 268_000
    XCTAssertEqual(table.quote(model,at:now,counts:long).cost.write,0.01375,accuracy:1e-12)
    long.fresh += 1
    let high = table.quote(model,at:now,counts:long).cost
    XCTAssertEqual(high.input+high.read+high.write+high.output,0.553302,accuracy:1e-12)
    XCTAssertEqual(high.cacheEffect,-0.0063,accuracy:1e-12)
    var missing = counts
    missing.telemetry = nil
    let assumed = table.quote(model,at:now,counts:missing).cost
    XCTAssertEqual(assumed.assumed,1)
    XCTAssertEqual(assumed.write,0.00875,accuracy:1e-12)
    let claude = Counts(fresh:8_000,cached:4_000,output:500,write:7_000,
                        telemetry:["cache-5m":3_000,"cache-1h":4_000])
    let rate = try PriceBook.Catalog().quote("claude-opus-5-6",at:now,counts:claude).cost
    XCTAssertEqual(rate.write,0.047,accuracy:1e-12)
    XCTAssertEqual(rate.cacheEffect,-0.0038,accuracy:1e-12)
  }

  func testUnknownCacheSplitNeverProducesAnInvoiceAmount() throws {
    let table = try PriceBook.Catalog()
    for fields in [["cache-observed":0],["cache-write-invalid":1],["cache-30m":1,"cache-1h":1],
                   ["cache-30m":4_000,"cache-12h":4_000],["cache-12h":-1]] {
      var invalid = counts
      invalid.telemetry = fields
      XCTAssertEqual(table.quote(model,at:now,counts:invalid).cost.priced,0)
    }
    for valid in [Counts(fresh:10),Counts(fresh:10,telemetry:["cache-observed":1])] {
      XCTAssertEqual(table.quote(model,at:now,counts:valid).cost.input,0.00008,accuracy:1e-12)
    }
  }

  func testEveryBundledRateAtItsTierBoundaryAndEachScheduledWindow() throws {
    let catalog = try PriceBook.Catalog()
    for (key,rates) in PriceBook.defaults {
      let threshold = Int(rates[5])
      // 1970-01-05 was Monday. These UTC fixtures test interval ends
      // independently of the production weekday calculation.
      let clocks:[(Int,Bool)] = threshold < 0 ?
        [(345_600+3_599,false),(345_600+3_600,true),(345_600+14_400,false),
         (345_600+21_600,true),(345_600+36_000,false),(172_800+7_200,false)] : [(0,false)]
      let sizes = threshold > 0 ? [threshold,threshold+1] : [10_000]
      for (at,peak) in clocks {
        for tokens in sizes {
          let detail = key.hasPrefix("gpt-") ? ["cache-30m":3,"cache-12h":4] : ["cache-5m":3,"cache-1h":4]
          let event = Counts(fresh:tokens-100,cached:100,output:43,write:7,reasoning:11,telemetry:detail)
          let price = catalog.quote(key,at:at,counts:event).cost
          let high = peak || (threshold > 0 && tokens > threshold)
          let input = high ? rates[6] : 1, output = high ? rates[7] : 1
          let ordinary = Double(tokens-107)*rates[0]
          let writes = rates[3] == 0 ? 7*rates[0] : 3*rates[3]+4*rates[4]
          let charged = (ordinary+100*rates[1]+writes)*input
          let uncached = Double(tokens)*rates[0]*input
          let generated = 43*rates[2]*output
          XCTAssertEqual(price.priced,1,key)
          XCTAssertEqual(price.assumed,threshold < 0 ? 1 : 0,key)
          XCTAssertEqual(price.input+price.read+price.write+price.output,(charged+generated)/1e6,accuracy:1e-12,key)
          XCTAssertEqual(price.cacheEffect,(uncached-charged)/1e6,accuracy:1e-12,key)
        }
      }
    }
  }

  func testFleetAndLocalKeepPricingCoverageSeparateFromThePlanAndLedger() throws {
    try FleetFixtures.isolated {
      let period = try period()
      let settings = FinanceSettings(plans:[.init(id:"Private",accounts:["CX"],monthlyCents:2_000)],
        bills:[.init(id:"charge",month:period.month,cents:1_400),.init(id:"credit",month:period.month,cents:-150)],
        budgets:[.init(basis:"api",limitCents:100)])
      try settings.validate()
      var report = try FinanceReport(period:period,by:"model",catalog:PriceBook.Catalog(),settings:settings)
      let fact = Fact(time:now,source:0,model:model,session:"fixture",counts:counts)
      XCTAssertEqual(fact.cost.total,0.1396,accuracy:1e-12)
      var bad = fact
      bad.counts = Counts(fresh:500,telemetry:["cache-observed":0])
      XCTAssertEqual(bad.cost.priced,0)
      report.add(fact)
      report.add(bad)
      let raw = try report.result(limit:10)
      let managed = try checked(raw)
      for row in [raw,managed] {
        let overall = try XCTUnwrap(row["overall"] as? ObjectMap)
        XCTAssertEqual(try value(overall,"estimatedUSD"),0.1396,accuracy:1e-12)
        XCTAssertEqual(try value(overall,"cacheEffectUSD"),-0.0236,accuracy:1e-12)
        XCTAssertEqual(try value(overall,"pricedRecords"),1)
        XCTAssertEqual(try value(overall,"unpricedRecords"),1)
        let fees = try XCTUnwrap(row["subscriptions"] as? ObjectMap)
        XCTAssertEqual(try value(fees,"monthlyUSD"),20)
        let plan = try XCTUnwrap((fees["plans"] as? [ObjectMap])?.first)
        XCTAssertEqual(try value(plan,"usdPerRecord"),10)
        XCTAssertEqual(try value(plan,"usdPerMillionTokens"),1538.461538462,accuracy:1e-9)
        XCTAssertEqual(try value(plan,"estimatedUSD"),0.1396,accuracy:1e-12)
        let ledger = try XCTUnwrap(row["observed"] as? ObjectMap)
        XCTAssertEqual(try value(ledger,"billedUSD"),12.5)
        XCTAssertEqual((row["forecast"] as? ObjectMap)?["state"] as? String,"incomplete-pricing")
        XCTAssertEqual((row["budgets"] as? [ObjectMap])?.first?["state"] as? String,"partial")
      }
      let local = FinanceDisplay().panel(raw)
      let plans = try XCTUnwrap((local["sections"] as? [ObjectMap])?.first { $0["title"] as? String == "Plans" })
      let detail = try XCTUnwrap((plans["rows"] as? [ObjectMap])?.first?["detail"] as? String)
      XCTAssertTrue(detail.contains("1 of 2 priced"))
      let opts = try FleetControlCommand.Options(["inspect","fixture","finance","--details"])
      let query = try FleetToolQuery(opts,now:now)
      var display = FleetToolDisplay(query:query,result:managed)
      let rendered = display.render(stale:false,platform:"Linux",at:now)
      let remote = try XCTUnwrap(rendered["usage"] as? ObjectMap)
      let remotePlans = try XCTUnwrap((remote["sections"] as? [ObjectMap])?.first { $0["title"] as? String == "Subscriptions" })
      let comparison = try XCTUnwrap((remotePlans["rows"] as? [[String]])?.first?.last)
      XCTAssertTrue(comparison.contains("1 of 2 priced"))
      XCTAssertTrue(detail.contains(comparison))
      let rows = try XCTUnwrap(rendered["rows"] as? [ObjectMap])
      XCTAssertTrue(rows.contains { ($0["note"] as? String)?.contains(comparison) == true })
    }
  }

  func testCacheComparisonRetainsSubMicroDollarDifferenceBesideLargeOutput() throws {
    let table = try PriceBook.Catalog(overrides:[model:[1,0.1,100_000,0,0,0,1,1]])
    let tiny = Counts(cached:1,output:1_000_000_000_000)
    let estimate = table.quote(model,at:now,counts:tiny).cost
    XCTAssertEqual(estimate.output,1e11,accuracy:0.001)
    XCTAssertEqual(estimate.cacheEffect,0.0000009,accuracy:1e-14)
  }

  func testCurrentEditorsAndHistoricalQuotesUseTheSameDatedBase() throws {
    try FleetFixtures.isolated {
      let catalog = try PriceBook.Catalog()
      for (at,expected) in [(1_798_761_599,[0.75,0.075,3.75]),(1_798_761_600,[1.5,0.15,7.5])] {
        let editor = try PriceBook.editor(["action":"read"],at:at)
        let rates = try XCTUnwrap(editor["rates"] as? [String:[Double]])
        for key in ["gemini-3.6-flash","gemini-3.8-flash"] {
          XCTAssertEqual(Array(try XCTUnwrap(rates[key]).prefix(3)),expected)
          XCTAssertEqual(rates[key],PriceBook.builtIn(key,at:at))
          let million = Counts(fresh:1_000_000,cached:1_000_000,output:1_000_000)
          let cost = catalog.quote(key,at:at,counts:million).cost
          XCTAssertEqual(cost.input,expected[0],accuracy:1e-12)
          XCTAssertEqual(cost.read,expected[1],accuracy:1e-12)
          XCTAssertEqual(cost.output,expected[2],accuracy:1e-12)
        }
      }
      _ = try PriceBook.save("gemini-3.8-flash",values:synthetic,expected:[:])
      let edited = try PriceBook.editor(["action":"read"],at:1_798_761_600)
      XCTAssertEqual((edited["rates"] as? [String:[Double]])?["gemini-3.8-flash"],synthetic)
    }
  }

  func testOnlyValidSnapshotDatesInheritAFamilyRate() throws {
    let catalog = try PriceBook.Catalog()
    for alias in ["gpt-5.4-2024-02-29","gpt-5.4-2000-02-29","claude-opus-5-6-20261231",
                  "claude-sonnet-4.5-20250929"] {
      XCTAssertEqual(catalog.quote(alias,at:now,counts:counts).cost.priced,1,alias)
    }
    let bad = ["gpt-5.4-2026-12-3-","gpt-5.4-2026-0--03","gpt-5.4-2026-02-29","gpt-5.4-1900-02-29",
               "gpt-5.4-2026-13-01","gpt-5.4-0000-01-01","gpt-5.4-2026-05-00","gpt-5.4-----------",
               "claude-opus-5-6-20260229","claude-opus-5-6-20261131","claude-opus-5-6-00000000"]
    for alias in bad { XCTAssertEqual(catalog.quote(alias,at:now,counts:counts).cost.priced,0,alias) }
    let override = try PriceBook.Catalog(overrides:[bad[0]:synthetic])
    XCTAssertEqual(override.quote(bad[0],at:now,counts:counts).version,"legacy")
  }

  func testSavingsRequiresPossibleDisjointPromptTiersOnSharedAndScopedReports() throws {
    let short = ["input":90_000,"cached":10_000,"output":1_000,"records":1,
                 "longInput":0,"longCached":0,"longOutput":0,"longPrompts":0]
    let long = ["input":0,"cached":100_001,"output":200,"records":1,
                "longInput":0,"longCached":100_001,"longOutput":200,"longPrompts":1]
    let both = short.merging(long,uniquingKeysWith:+)
    let empty = short.mapValues { _ in 0 }
    let verified = try XCTUnwrap(Savings(reported:[short,both,both]))
    XCTAssertTrue(Savings.validPeriods([empty,short,both,both],calendar:true))
    XCTAssertTrue(Savings.validPeriods([empty,both,short,both],calendar:true))
    XCTAssertFalse(Savings.validPeriods([empty,short,long,both],calendar:true))
    XCTAssertNil(Savings(reported:[both,short,both]))
    var impossible = long
    impossible["longPrompts"] = 1_000_000_000_000_000
    impossible["records"] = 1_000_000_000_000_000
    XCTAssertNil(Savings(reported:[empty,empty,impossible]))
    var noLong = short
    noLong["longOutput"] = 20
    XCTAssertNil(Savings(reported:[empty,empty,noLong]))
    var tooLarge = short
    tooLarge["cached"] = 10_001
    XCTAssertNil(Savings(reported:[empty,empty,tooLarge]))
    var tooSmall = long
    tooSmall["cached"] = 100_000
    tooSmall["longCached"] = 100_000
    XCTAssertNil(Savings(reported:[empty,empty,tooSmall]))
    // The longer period is valid on its own, but it reclassifies one
    // previous output token without any additional long requests.
    var changed = both
    changed["longOutput"] = 201
    XCTAssertNotNil(Savings(reported:[empty,empty,changed]))
    XCTAssertNil(Savings(reported:[short,both,changed]))

    let query = FleetToolQuery(name:.savings)
    let projection = FleetProjection(query:query,key:[UInt8](repeating:9,count:32))
    let scoped = try projection.project(verified.comparison)
    XCTAssertNoThrow(try FleetToolReports.checked(query,scoped,at:now))
    for field in ["total","longOutput","records"] {
      var tampered = scoped
      var periods = try XCTUnwrap(scoped["periods"] as? [ObjectMap])
      periods[2][field] = field == "records" ? 1 : 201
      tampered["periods"] = periods
      XCTAssertThrowsError(try FleetToolReports.checked(query,tampered,at:now))
    }
  }

  func testEnergyAndElectricityThresholdsAgreeAtExactlyEightyPercent() throws {
    try FleetFixtures.isolated {
      let period = try period()
      for (used,expected) in [(0.079999,"below"),(0.08,"near"),(0.100000,"reached")] {
        let settings = FinanceSettings(local:.init(usdPerKWh:0.7,kWhByMonth:[period.month:used],monthlyKWhBudget:0.1),
            budgets:[.init(basis:"electricity",limitCents:7)])
        try settings.validate()
        let report = try FinanceReport(period:period,by:"model",catalog:PriceBook.Catalog(),settings:settings)
        let result = try report.result(limit:10)
        for row in [result,try checked(result)] {
          let local = try XCTUnwrap(row["local"] as? ObjectMap)
          let energy = try XCTUnwrap(local["energyBudget"] as? ObjectMap)
          let cost = try XCTUnwrap((row["budgets"] as? [ObjectMap])?.first)
          XCTAssertEqual(energy["state"] as? String,expected)
          XCTAssertEqual(cost["state"] as? String,expected)
          XCTAssertEqual(try value(cost,"usedUSD"),used*0.7,accuracy:1e-12)
          XCTAssertNil(energy["exhaustsAt"])
        }
      }
    }
  }

  func testLastCoveredSecondHasNoProjectionHorizon() throws {
    let month = try period()
    let end = try FinancePeriod(month:nil,now:month.end-1,timeZone:TimeZone(secondsFromGMT:0)!)
    let report = try FinanceReport(period:end,by:"model",catalog:PriceBook.Catalog(),settings:FinanceSettings())
    let result = try report.result(limit:10)
    XCTAssertEqual((result["forecast"] as? ObjectMap)?["state"] as? String,"closed-month")
  }
}
