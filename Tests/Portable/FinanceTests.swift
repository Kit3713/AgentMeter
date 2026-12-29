import XCTest
import Foundation
@testable import AgentMeterEngine

final class FinanceTests: XCTestCase {
  func testPanelPreservesMicrodollarsAndDistinguishesZero() throws {
    let amounts = [9.55242,0.000001,0.0,0.0000004]
    let report:ObjectMap = [
      "overall":["estimatedUSD":amounts[0]],"observed":["billedUSD":amounts[1]],
      "subscriptions":["monthlyUSD":amounts[2]],"local":["minimumOperatingUSD":amounts[3]]
    ]
    let cards = try XCTUnwrap(FinanceDisplay().panel(report)["cards"] as? [ObjectMap])
    let values = try cards.map { try XCTUnwrap($0["value"] as? String) }
    XCTAssertEqual(values[0].compactMap(\.wholeNumberValue),[9,5,5,2,4,2])
    XCTAssertEqual(values[1].compactMap(\.wholeNumberValue),[0,0,0,0,0,0,1])
    XCTAssertEqual(values[2].compactMap(\.wholeNumberValue),[0,0,0])
    XCTAssertEqual(values[3],"≥ <$0.000001")
  }
  let utc = TimeZone(secondsFromGMT: 0)!
  let now = 1_797_811_200 // December 2026
  let rates = [1.0, 0.1, 5, 1.25, 2, 100000, 2, 3]

  private func month(_ key: String? = nil) throws -> FinancePeriod {
    try FinancePeriod(month: key, now: now, timeZone: utc)
  }
  private func scratch() throws -> URL {
    let url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: url, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }
  private func dictionary(_ object: ObjectMap, _ key: String) throws -> ObjectMap {
    try XCTUnwrap(object[key] as? ObjectMap)
  }
  private func list(_ object: ObjectMap, _ key: String) throws -> [ObjectMap] {
    try XCTUnwrap(object[key] as? [ObjectMap])
  }
  private func number(_ object: ObjectMap, _ key: String) throws -> Double {
    try XCTUnwrap((object[key] as? NSNumber)?.doubleValue)
  }

  func testVersionedCatalogAndBoundaries() throws {
    let base = "claude-opus-5-6", alias = "claude-opus-5-6-20261223"
    let free = [0.0, 0, 0, 0, 0, 0, 1, 1]
    let entries: [PriceBook.Revision] = [
      .init(id: "a", effective: 100, rates: [base: rates]),
      .init(id: "b", effective: 200, rates: [alias: free]),
      .init(id: "c", effective: 300, unpriced: [base]),
      .init(id: "d", effective: 400, reset: [alias]),
      .init(id: "e", effective: 500, reset: [base])
    ]
    let catalog = try PriceBook.Catalog(overrides: [base: free], history: .init(schema: 1, revisions: entries))
    func quote(_ time: Int, _ model: String) -> (Double, Int32, String) {
      let value = catalog.quote(model, at: time, counts: Counts(fresh: 1000))
      return (value.cost.input, value.cost.priced, value.version)
    }
    XCTAssertEqual(quote(99, alias).2, "legacy")
    XCTAssertEqual(quote(100, alias).0, 0.001, accuracy: 1e-10)
    XCTAssertEqual(quote(199, alias).2, "a")
    XCTAssertEqual(quote(200, alias).0, 0)
    XCTAssertEqual(quote(300, alias).1, 1)
    XCTAssertEqual(quote(300, base).1, 0)
    XCTAssertEqual(quote(400, alias).1, 0)
    XCTAssertEqual(quote(500, alias).2, "legacy")
    XCTAssertEqual(quote(500, alias).1, 1)
    XCTAssertEqual(quote(199, "unlisted").1, 0)
    XCTAssertEqual(quote(200, "claude-opus-5-6\0other").1, 0)
    let catalog2 = try PriceBook.Catalog()
    for (time, fee) in [(1798761599, 0.75), (1798761600, 1.5)] {
      let cost = catalog2.quote("gemini-3.8-flash", at: time, counts: Counts(fresh: 1_000_000))
      XCTAssertEqual(cost.cost.input, fee, accuracy: 1e-10)
    }
    XCTAssertThrowsError(try PriceBook.Catalog(history: .init(schema: 1, revisions: entries.reversed())))
    XCTAssertThrowsError(try PriceBook.Catalog(history: .init(schema: 2, revisions: entries)))
    XCTAssertThrowsError(try PriceBook.Catalog(history: .init(schema: 1, revisions: [
      .init(id: "a", effective: 100, rates: [base: rates], unpriced: [base])
    ])))
  }

  func testIndexedRowsCanRecoverHistoricalPricingAndPrivacy() throws {
    let period = try month(), url = try scratch().appendingPathComponent("test.sqlite")
    let change = period.from + 20
    let catalog = try PriceBook.Catalog(history: .init(schema: 1, revisions: [
      .init(id: "demo", effective: change, rates: ["test": rates])
    ]))
    let settings = FinanceSettings(allocations: [
      "CC-one": .init(project: "Red", task: "Build"),
      "CC-one/helper": .init(project: "Blue", task: nil)
    ])
    let counts = Counts(fresh: 30, cached: 100, output: 4, write: 20, reasoning: 3,
                        telemetry: ["cache-5m": 8, "cache-1h": 12])
    func record(_ when: Int) -> Fact {
      Fact(time: when, source: 1, model: "test", session: "CC-one", counts: counts)
    }
    let records = [("older", record(period.from - 1)), ("unknown", record(change - 1)),
                   ("first", record(change)), ("child", record(change + 1)), ("future", record(period.until))]
    do {
      let db = try Archive(write: true, url: url)
      for _ in 0..<2 {
        try db.save(records, changes: [:], samples: [], names: ["CC-one": "secret title"],
                    helperLinks: [(1, "child", "CC-one", "helper")])
      }
    }
    let archive = try Archive(url: url)
    func report(_ group: String, limit: Int = 20) throws -> ObjectMap {
      try FinanceCommand.report(period: period, by: group, limit: limit, catalog: catalog,
                                settings: settings, archive: archive)
    }
    let result = try report("project")
    XCTAssertTrue(JSONSerialization.isValidJSONObject(result))
    let raw = String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
    for secret in ["secret title", "CC-one", "helper", "older", "future", url.path] {
      XCTAssertFalse(raw.contains(secret))
    }
    let overall = try dictionary(result, "overall")
    XCTAssertEqual(overall["records"] as? Int, 3)
    XCTAssertEqual(overall["pricedRecords"] as? Int, 2)
    XCTAssertEqual(overall["unpricedRecords"] as? Int, 1)
    XCTAssertEqual(overall["total"] as? Int, 402)
    XCTAssertEqual(try number(overall, "estimatedUSD"), 0.000148, accuracy: 1e-10)
    XCTAssertEqual(try number(overall, "cacheEffectUSD"), 0.000152, accuracy: 1e-10)
    let componentSum = try ["inputUSD", "outputUSD", "cachedUSD", "writeUSD"].reduce(0.0) {
      try $0 + number(overall, $1)
    }
    XCTAssertEqual(try number(overall, "estimatedUSD"), componentSum, accuracy: 1e-10)
    let projects = try list(result, "rows")
    XCTAssertEqual(projects.compactMap { $0["key"] as? String }, ["Red", "Blue"])
    XCTAssertEqual(try list(report("agent"), "rows").compactMap { $0["key"] as? String }, ["CC-one", "CC-one/helper"])
    let task = try list(report("task"), "rows")
    XCTAssertEqual(task.count, 1)
    XCTAssertEqual(task.first?["key"] as? String, "Build")
    let limited = try report("project", limit: 1)
    XCTAssertEqual(try dictionary(limited, "other")["records"] as? Int, 1)
    XCTAssertEqual(try dictionary(limited, "overall")["total"] as? Int, 402)
    XCTAssertTrue(try dictionary(result, "observed")["billedUSD"] is NSNull)
    XCTAssertTrue(try dictionary(result, "subscriptions")["monthlyUSD"] is NSNull)
  }

  func testSubscriptionsQuotaFreshnessAndLedgerAreIndependent() throws {
    let period = try month()
    let plan = FinanceSettings.Plan(id: "Shared", accounts: ["CX","CC"], monthlyCents: 2000)
    let settings = FinanceSettings(plans: [plan], bills: [
      .init(id: "a", month: period.month, cents: 1400),
      .init(id: "b", month: period.month, cents: -150),
      .init(id: "c", month: "2020-01", cents: 50000)
    ], budgets: [.init(basis: "billing", limitCents: 1500), .init(basis: "subscriptions", limitCents: 2000),
                 .init(basis: "api", limitCents: 500), .init(basis: "local", limitCents: 1)])
    try settings.validate()
    var report = try FinanceReport(period: period, by: "account", catalog: PriceBook.Catalog(), settings: settings)
    for index in 0...1 {
      report.add(Fact(time: now, source: index, model: "gpt-6.3-astra", session: "synthetic",
                      counts: Counts(fresh: 500, output: 500)))
    }
    func sample(_ provider: Int, _ age: Int, _ pct: Double, _ minutes: Int = 300) -> Sample {
      Sample(provider: provider, minutes: minutes, used: pct, reset: now + 50, time: now - age)
    }
    let result = try report.result(limit: 1, readings: [
      sample(0, 20, 32), sample(1, 5, 0), sample(0, 1800, 35, 10080)
    ])
    XCTAssertEqual(try number(dictionary(result, "observed"), "billedUSD"), 12.5)
    let fees = try dictionary(result, "subscriptions")
    XCTAssertEqual(try number(fees, "monthlyUSD"), 20)
    let plans = try list(fees, "plans")
    XCTAssertEqual(plans.count, 1)
    XCTAssertEqual(try number(plans[0], "usdPerRecord"), 10)
    XCTAssertEqual(try number(plans[0], "usdPerMillionTokens"), 10000)
    XCTAssertEqual(try number(plans[0], "estimatedUSD"), 0.048, accuracy: 1e-9)
    let windows = try list(plans[0], "windows")
    XCTAssertEqual(windows[0]["state"] as? String, "fresh")
    XCTAssertEqual(try number(windows[0], "usedPct"), 0)
    XCTAssertEqual(windows[1]["state"] as? String, "stale")
    XCTAssertTrue(windows[1]["usedPct"] is NSNull)
    XCTAssertEqual(try list(result, "budgets").compactMap { $0["state"] as? String }, ["near", "reached", "below", "unknown"])
    XCTAssertEqual(try list(result, "alerts").count, 2)
    let conflict = try report.result(limit: 1, readings: [sample(0, 1, 20), sample(1, 1, 50)])
    let shared = try list(dictionary(conflict, "subscriptions"), "plans")[0]
    XCTAssertEqual(try list(shared, "windows")[0]["state"] as? String, "conflict")
  }

  func testLocalEnergyAndAlternativesNeverDoubleCount() throws {
    let period = try month("2026-11")
    let profiles = [Source(label: "Local", key: "P1", kind: 6, path: "/synthetic", enabled: true)]
    let hardware = FinanceSettings.Hardware(purchaseCents: 12000, months: 12, from: "2026-10", allocationPct: 50)
    func result(_ local: FinanceSettings.Local, missing: Bool = false) throws -> ObjectMap {
      var report = try FinanceReport(period: period, by: "model", catalog: PriceBook.Catalog(),
                                     settings: FinanceSettings(local: local), profiles: profiles)
      for n in 0..<2 {
        let data = LabEvidence(runtime: "ollama", energyWh: (n == 1 && missing) ? nil : 1000)
        let counts = Counts(fresh: 90000, cached: 10000 + n, output: 1000, lab: data)
        report.add(Fact(time: period.from + n, source: 0, model: "gpt-6.3-astra", session: "local", counts: counts))
      }
      let result = try report.result(limit: 3)
      XCTAssertTrue(try dictionary(result, "overall")["estimatedUSD"] is NSNull)
      XCTAssertEqual(try dictionary(result, "overall")["localRecords"] as? Int, 2)
      return try dictionary(result, "local")
    }
    var settings = FinanceSettings.Local(usdPerKWh: 0.1, hardware: hardware)
    XCTAssertTrue(try result(settings, missing: true)["operatingUSD"] is NSNull)
    let measured = try result(settings)
    XCTAssertEqual(try number(measured, "electricityUSD"), 0.2)
    XCTAssertEqual(try number(measured, "amortizationUSD"), 5)
    XCTAssertEqual(try number(measured, "operatingUSD"), 5.2)
    let alternatives = try list(measured, "alternatives")
    XCTAssertEqual(alternatives.count, 3)
    XCTAssertEqual(try number(alternatives[2], "estimatedUSD"), 0.05760005, accuracy: 1e-10)
    XCTAssertEqual(try number(alternatives[2], "differenceUSD"), -5.14239995, accuracy: 1e-10)
    settings.kWhByMonth = ["2026-11": 10]
    settings.alternatives = ["no-rate", "gpt-6.3-astra"]
    let energy = try result(settings, missing: true)
    XCTAssertEqual(try number(energy, "electricityUSD"), 1)
    XCTAssertEqual(try number(energy, "operatingUSD"), 6)
    let custom = try list(energy, "alternatives")
    XCTAssertTrue(custom[0]["estimatedUSD"] is NSNull)
    XCTAssertTrue(custom[0]["differenceUSD"] is NSNull)
    XCTAssertEqual(try number(custom[1], "estimatedUSD"), 1.5280004, accuracy: 1e-9)
    XCTAssertTrue(try result(.init(usdPerKWh: 0))["operatingUSD"] is NSNull)
  }
}

extension FinanceTests {
  func testIncompleteEnergyIsOnlyAMinimumUnlessAMonthlyMeterIsSupplied() throws {
    let period = try month("2026-11")
    let profiles = [Source(label:"Fixture", key:"P1", kind:6, path:"/synthetic", enabled:true)]
    let hardware = FinanceSettings.Hardware(purchaseCents:0, months:12, from:period.month)
    func report(archive: ObjectMap, meter: Double? = nil, limit: Int = 1000) throws -> ObjectMap {
      let local = FinanceSettings.Local(usdPerKWh:1, kWhByMonth:meter.map { [period.month:$0] }, hardware:hardware)
      let settings = FinanceSettings(local:local, budgets:[.init(basis:"local", limitCents:limit)])
      var value = try FinanceReport(period:period, by:"model", catalog:PriceBook.Catalog(),
                                    settings:settings, profiles:profiles)
      let data = LabEvidence(runtime:"ollama", energyWh:3000)
      let usage = Counts(fresh:100, output:5, lab:data)
      value.add(Fact(time:period.end-5, source:0, model:"model", session:"session", counts:usage))
      return try value.result(limit:1, archive:archive)
    }
    for archive: ObjectMap in [["partial":true], ["retentionCutoff":period.days[27]]] {
      let partial = try report(archive:archive)
      let local = try dictionary(partial,"local")
      XCTAssertEqual(try number(local,"recordedWh"),3000)
      XCTAssertEqual(local["energySource"] as? String,"partial-requests")
      XCTAssertTrue(local["kWh"] is NSNull && local["electricityUSD"] is NSNull && local["operatingUSD"] is NSNull)
      XCTAssertEqual(try number(local,"minimumOperatingUSD"),3)
      XCTAssertTrue(try list(local,"alternatives").allSatisfy { $0["differenceUSD"] is NSNull })
      let budget = try list(partial,"budgets")[0]
      XCTAssertEqual(budget["state"] as? String,"partial")
      XCTAssertEqual(try number(budget,"minimumPct"),30)
      XCTAssertTrue(budget["usedUSD"] is NSNull && budget["usedPct"] is NSNull)
      XCTAssertTrue(try list(partial,"alerts").isEmpty)
      for (limit,state) in [(350,"near"),(250,"reached")] {
        let over = try report(archive:archive,limit:limit)
        let warning = try XCTUnwrap(list(over,"alerts").first)
        XCTAssertEqual(warning["state"] as? String,state)
        XCTAssertEqual(try number(warning,"minimumUSD"),3)
        let panel = FinanceDisplay().panel(over)
        let section = try list(panel,"sections")[1]
        let row = try XCTUnwrap(list(section,"rows").first)
        XCTAssertTrue((row["value"] as? String)?.hasPrefix("≥ ") == true)
      }
      for meter in [0.0,11.0] {
        let result = try report(archive:archive,meter:meter)
        let measured = try dictionary(result,"local")
        XCTAssertEqual(measured["energySource"] as? String,"configured-month")
        XCTAssertEqual(try number(measured,"operatingUSD"),meter)
        XCTAssertTrue(measured["minimumOperatingUSD"] is NSNull)
        XCTAssertTrue(try list(measured,"alternatives").allSatisfy { $0["differenceUSD"] is NSNull })
        XCTAssertEqual(try list(result,"budgets")[0]["state"] as? String,meter==0 ? "below" : "reached")
      }
    }
    let complete = try report(archive:["retentionCutoff":period.from])
    XCTAssertEqual(try number(dictionary(complete,"local"),"operatingUSD"),3)
    XCTAssertEqual(try list(complete,"budgets")[0]["state"] as? String,"below")
  }

  func testForecastUsesCalendarTimeAndSuppressesMissingEvidence() throws {
    let tz = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
    let calendarMonth = try FinancePeriod(month: "2026-03", now: now, timeZone: tz)
    XCTAssertEqual(calendarMonth.end - calendarMonth.from, 31 * 86400 - 3600)
    let period = try FinancePeriod(month: nil, now: calendarMonth.days[9] + 3600, timeZone: tz)
    let settings = FinanceSettings(allocations: ["CX-demo": .init(project: "Alias", task: nil)], budgets: [
      .init(basis: "api", limitCents: 2000),
      .init(basis: "api", limitCents: 300, project: "Alias")
    ])
    let catalog = try PriceBook.Catalog(overrides: ["demo": [1, 0, 0, 0, 0, 0, 1, 1]])
    var report = try FinanceReport(period: period, by: "account", catalog: catalog, settings: settings)
    func event(_ day: Int, model: String = "demo") -> Fact {
      Fact(time: period.days[day] + 1, source: 0, model: model, session: "CX-demo", counts: Counts(fresh: 1_000_000))
    }
    for day in [7, 8] { report.add(event(day)) }
    var result = try report.result(limit: 1)
    XCTAssertTrue(try dictionary(result, "forecast")["projectedUSD"] is NSNull)
    report.add(event(6))
    report.add(event(9))
    result = try report.result(limit: 1)
    let projected = try dictionary(result, "forecast")
    let duration = 3 * 86400 - 3600
    XCTAssertEqual(projected["sampleSeconds"] as? Int, duration)
    XCTAssertEqual(try number(projected, "projectedUSD"), 4 + 3 * Double(period.end - period.until) / Double(duration), accuracy: 1e-9)
    XCTAssertEqual(try list(result, "alerts").compactMap { $0["state"] as? String }, ["projected", "reached"])
    result = try report.result(limit: 1, archive: ["partial": true])
    XCTAssertEqual(try dictionary(result, "forecast")["state"] as? String, "incomplete-history")
    report.add(event(9, model: "missing"))
    result = try report.result(limit: 1)
    XCTAssertEqual(try dictionary(result, "forecast")["state"] as? String, "incomplete-pricing")
    XCTAssertEqual(try list(result, "budgets").first?["state"] as? String, "partial")
    XCTAssertThrowsError(try FinancePeriod(month: "2026-3", now: now, timeZone: tz))
    XCTAssertThrowsError(try FinancePeriod(month: "2029-03", now: now, timeZone: tz))
  }

  func testNoImplicitPlanOrObservedChargeAndNoDuplicateSubscriptions() throws {
    let plan = FinanceSettings.Plan(id: "first", accounts: ["CX"], monthlyCents: 10000)
    let other = FinanceSettings.Plan(id: "second", accounts: ["CC"], monthlyCents: 200)
    let overlap = FinanceSettings.Plan(id: "second", accounts: ["CX"], monthlyCents: 200)
    XCTAssertThrowsError(try FinanceSettings(plans: [plan, overlap]).validate())
    var profiles = Source.defaults
    profiles[0].fleetID = "0123456789abcdef"
    profiles[1].fleetID = profiles[0].fleetID
    XCTAssertThrowsError(try FinanceReport(period: month(), by: "provider", catalog: PriceBook.Catalog(),
                                           settings: FinanceSettings(plans: [plan, other]), profiles: profiles))
    let result = try FinanceCommand.report(period: month(), by: "model", limit: 1, catalog: PriceBook.Catalog(),
                                           settings: FinanceSettings(), archive: nil)
    XCTAssertTrue(try dictionary(result, "subscriptions")["monthlyUSD"] is NSNull)
    XCTAssertTrue(try dictionary(result, "observed")["billedUSD"] is NSNull)
    XCTAssertTrue(try dictionary(result, "overall")["estimatedUSD"] is NSNull)
    XCTAssertTrue(try dictionary(result, "local")["operatingUSD"] is NSNull)
    XCTAssertEqual(try dictionary(dictionary(result, "coverage"), "archive")["state"] as? String, "missing")
  }

  func testConfigurationPreviewStaleRevisionRestoreAndIsolation() throws {
    let first = try scratch(), second = try scratch()
    let source = first.appendingPathComponent("someone.json")
    let context = EngineContext(home: first, support: first, sources: Source.defaults)
    let store = FinanceStore(directory: first.appendingPathComponent(".agentmeter"))
    func write(_ amount: Int) throws {
      let bill = FinanceSettings.Bill(id: "invoice", month: "2026-12", cents: amount)
      try JSONEncoder().encode(FinanceSettings(bills: [bill])).write(to: source)
    }
    try write(42)
    try EngineContext.$active.withValue(context) {
      func invoke(_ flags: [String]) throws -> ObjectMap { try FinanceCommand.run(flags, now: now) }
      let args = ["configure", "--file", source.path]
      let preview = try invoke(args)
      let stale = try XCTUnwrap(preview["revision"] as? String)
      XCTAssertFalse(fm.fileExists(atPath: store.directory.path))
      try write(1250)
      XCTAssertThrowsError(try invoke(args + ["--apply", "--revision", stale]))
      XCTAssertFalse(fm.fileExists(atPath: store.preferences.path))
      let current = try XCTUnwrap(invoke(args)["revision"] as? String)
      let applied = try invoke(args + ["--apply", "--revision", current])
      XCTAssertEqual(applied["applied"] as? Bool, true)
      let backup = try XCTUnwrap(applied["backup"] as? String)
      XCTAssertEqual(try invoke(["backups"])["backups"] as? [String], [backup])
      #if os(macOS) || os(Linux)
      let copy = store.directory.appendingPathComponent("finance-backups").appendingPathComponent(backup)
      for file in [store.preferences, copy] {
        let permissions = try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)
      }
      #endif
      XCTAssertEqual(try invoke(["validate"])["bills"] as? Int, 1)
      XCTAssertEqual(try number(dictionary(invoke(["--json"]), "observed"), "billedUSD"), 12.5)
      try EngineContext.$active.withValue(EngineContext(home: second, support: second, sources: Source.defaults)) {
        XCTAssertTrue(try dictionary(invoke(["--json"]), "observed")["billedUSD"] is NSNull)
      }
      let undo = try invoke(["restore", backup])
      XCTAssertEqual(undo["applied"] as? Bool, false)
      _ = try invoke(["restore", backup, "--apply", "--revision", XCTUnwrap(undo["revision"] as? String)])
      XCTAssertTrue(try dictionary(invoke(["--json"]), "observed")["billedUSD"] is NSNull)
      XCTAssertThrowsError(try invoke(["restore", "../someone.json", "--apply"]))
      XCTAssertThrowsError(try invoke(["--limit", "0"]))
      XCTAssertThrowsError(try invoke(["--json", "--json"]))
      XCTAssertThrowsError(try invoke(["--by", "model", "--by", "account"]))
      XCTAssertThrowsError(try invoke(["--month", "tomorrow"]))
    }
  }

  func testHistorySnapshotsFollowContextWithoutReloadingForEachEvent() throws {
    let target = try scratch(), another = try scratch()
    let directory = target.appendingPathComponent(".agentmeter")
    let history = PriceBook.History(schema: 1, revisions: [.init(id: "A", effective: 1, rates: ["special": rates])])
    let source = target.appendingPathComponent("data.json")
    try JSONEncoder().encode(history).write(to: source)
    let old = EngineContext(home: target, support: target, sources: Source.defaults)
    let store = FinanceStore(directory: directory)
    let preview = try store.configure(source: source, prices: true, apply: false, revision: nil, now: now)
    let revision = try XCTUnwrap(preview["revision"] as? String)
    _ = try store.configure(source: source, prices: true, apply: true, revision: revision, now: now)
    let after = EngineContext(home: target, support: target, sources: Source.defaults)
    let other = EngineContext(home: another, support: another, sources: Source.defaults)
    let fact = Fact(time: now, source: 0, model: "special", session: "CX-one", counts: Counts(fresh: 10))
    XCTAssertEqual(EngineContext.$active.withValue(old) { fact.cost.priced }, 0)
    XCTAssertEqual(EngineContext.$active.withValue(after) { fact.cost.priced }, 1)
    XCTAssertEqual(EngineContext.$active.withValue(other) { fact.cost.priced }, 0)
    XCTAssertEqual(EngineContext.$active.withValue(after) { fact.cost.micro }, 10)
  }

  func testConfigurationRejectsAmbiguityAndOversizedFiles() throws {
    let source = try scratch().appendingPathComponent("finance.json")
    for entry in [
      #"{"schema":2}"#, #"{"plans":[]}"#, #"{"schema":1,"billls":[]}"#,
      #"{"schema":1,"local":{"usdPerKWh":true}}"#,
      #"{"schema":1,"local":{"usdPerKWh":-1}}"#,
      #"{"schema":1,"local":{"hardware":{"from":"2026-01","months":1,"purchaseCents":0,"unrecognised":0}}}"#,
      #"{"schema":1,"allocations":{"CX-x":{"task":"private/path"}}}"#,
      #"{"schema":1,"plans":[{"id":"a","accounts":["CX","CX"],"monthlyCents":20}]}"#,
      #"{"schema":1,"bills":[{"id":"a","month":"2026-12","cents":2},{"id":"a","month":"2026-12","cents":2}]}"#,
      #"{"schema":1,"budgets":[{"basis":"billing","project":"mine","limitCents":100}]}"#,
      #"{"schema":1,"budgets":[{"basis":"api","limitCents":0}]}"#
    ] {
      try Data(entry.utf8).write(to: source)
      XCTAssertThrowsError(try FinanceSettings.load(url: source), entry)
    }
    try Data(repeating: 32, count: FinanceFile.maxBytes + 1).write(to: source)
    XCTAssertThrowsError(try FinanceSettings.load(url: source))
  }
}

extension FinanceTests {
  func testDashboardSettingsAndCompactOutput() throws {
    let root = try scratch(), directory = root.appendingPathComponent(".agentmeter")
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    let config = FinanceSettings(bills: [.init(id: "receipt", month: "2026-12", cents: 0)],
                                 budgets: [.init(basis: "api", limitCents: 50, warnPct: 77)])
    try JSONEncoder().encode(config).write(to: directory.appendingPathComponent("finance.json"))
    let context = EngineContext(home: root, support: root, sources: Source.defaults)
    try EngineContext.$active.withValue(context) {
      func route(_ flags: [String]) throws -> ObjectMap {
        try EngineRouter.query(["finance"] + flags, now: now)
      }
      let edit = ["set", "--api-budget", "99.95", "--kwh-usd", "0.126", "--hardware-usd", "480",
                  "--months", "24", "--from", "2026-10", "--share", "50"]
      let preview = try route(edit), rev = try XCTUnwrap(preview["revision"] as? String)
      XCTAssertEqual(try FinanceSettings.load().budgets?[0].limitCents, 50)
      let applied = try route(edit + ["--revision", rev, "--apply"])
      XCTAssertEqual(applied["applied"] as? Bool, true)
      let prefs = try FinanceSettings.load()
      XCTAssertEqual(prefs.bills?.count, 1)
      XCTAssertEqual(prefs.budgets?[0].limitCents, 9995)
      XCTAssertEqual(prefs.budgets?[0].warnPct, 77)
      XCTAssertEqual(prefs.local?.usdPerKWh, 0.126)
      XCTAssertEqual(prefs.local?.hardware?.purchaseCents, 48000)
      XCTAssertEqual(prefs.local?.hardware?.allocationPct, 50)
      let summary = try route(["--compact", "--json"])
      XCTAssertNil(summary["rows"])
      XCTAssertTrue(summary["estimatedUSD"] is NSNull)
      XCTAssertEqual(try number(summary, "billedUSD"), 0)
      let display = try route(["--panel"])
      XCTAssertTrue(JSONSerialization.isValidJSONObject(display))
      let cards = try list(display, "cards")
      XCTAssertEqual(cards.count, 4)
      XCTAssertEqual(cards[0]["value"] as? String, "—")
      XCTAssertNotEqual(cards[1]["value"] as? String, "—")
      let tabs = try list(display, "sections")
      XCTAssertEqual(tabs.count, 4)
      XCTAssertEqual(try list(tabs[1], "rows").count, 1)
      XCTAssertThrowsError(try route(["set", "--api-budget", "22.555"]))
      XCTAssertThrowsError(try route(["set", "--months", "0"]))
      XCTAssertThrowsError(try route(["set", "--hardware-usd", "1"]))
      XCTAssertThrowsError(try route(["set", "--kwh-usd", "-1"]))
      _ = try route(["set", "--api-budget", "off", "--apply"])
      XCTAssertTrue(try FinanceSettings.load().budgets?.isEmpty == true)
    }
  }
}

extension FinanceTests {
  func testEffectiveCatalogUsesSameRevisionsAsEventPrices() throws {
    let model = "claude-opus-5-6"
    let catalog = try PriceBook.Catalog(history: .init(schema: 1, revisions: [
      .init(id: "special-price", effective: 100, rates: [model:rates]),
      .init(id: "unavailable", effective: 300, unpriced: [model]),
      .init(id: "normal", effective: 400, reset: [model])
    ]))
    for t in [99,100,299,300,399,400,1798761599,1798761600] {
      let prices = catalog.rates(at: t)
      let available = try XCTUnwrap(prices["rates"] as? [String:[Double]])
      let absent = try XCTUnwrap(prices["unpriced"] as? [String])
      for key in [model,"gemini-3.8-flash"] {
        let charge = catalog.quote(key, at: t, counts: Counts(fresh: 1000))
        if let standard = available[key]?.first {
          XCTAssertEqual(charge.cost.priced, 1)
          XCTAssertEqual(charge.cost.input, standard / 1000, accuracy: 1e-10)
        } else {
          XCTAssertTrue(absent.contains(key))
          XCTAssertEqual(charge.cost.priced, 0)
        }
      }
      XCTAssertTrue(JSONSerialization.isValidJSONObject(prices))
    }
  }

  func testNativeAndBridgePriceEditorsHonorSameRevisionAndValidation() throws {
    let root = try scratch()
    try EngineContext.$active.withValue(EngineContext(home: root, support: root, sources: Source.defaults)) {
      let id = "sample"
      func read() throws -> String {
        let data = try PriceBook.editor(["action":"read"], at: now)
        return try XCTUnwrap(data["revision"] as? String)
      }
      let start = try read()
      let bad: [Any] = [0, true, 5, 1.25, 2, 100000, 2, 3]
      XCTAssertThrowsError(try PriceBook.editor(["action":"save","model":id,"revision":start,"values":bad], at: now))
      let new = try PriceBook.editor(["action":"save","model":id,"revision":start,"values":rates], at: now)
      let saved = try PriceBook.load()
      XCTAssertEqual(saved[id], rates)
      XCTAssertEqual(new["saved"] as? Bool, true)
      XCTAssertThrowsError(try PriceBook.save(id, values: nil, expected: [:]))
      XCTAssertThrowsError(try PriceBook.editor(["action":"reset","model":id,"revision":start], at: now))
      XCTAssertThrowsError(try PriceBook.save("a/b#bad", values: rates, expected: saved))
      XCTAssertEqual(try PriceBook.load(), saved)
      _ = try PriceBook.save(id, values: nil, expected: saved)
      XCTAssertTrue(try PriceBook.load().isEmpty)
    }
  }
}

extension FinanceTests {
  func testArchiveIncludesEnergyOnlyFailuresOnceAndExcludesRestarts() throws {
    let root = try scratch()
    let local = Source(label: "Local", key: "P6", kind: 6, path: root.appendingPathComponent("local").path, enabled: true)
    let context = EngineContext(home: root, support: root, sources: Source.defaults + [local])
    try EngineContext.$active.withValue(context) {
      let period = try month(), start = period.from + 60
      let url = root.appendingPathComponent("energy.sqlite")
      let db = try Archive(write: true, url: url)
      let settings = FinanceSettings(local: .init(usdPerKWh: 0.2,
                                                 hardware: .init(purchaseCents: 0, months: 1, from: period.month)))
      func sample(_ event: String, _ kind: LabEvidence.Kind, energy: Double?) -> LabEvent {
        LabEvent(source: 5, id: event, time: start, model: "demo",
                 evidence: .init(runtime: "ollama", kind: kind, energyWh: energy))
      }
      let observation = sample("record", .request, energy: 100)
      let record = Fact(time: start, source: 5, model: "demo", session: "P6-one", counts: Counts(fresh: 5, lab: observation.evidence))
      let failed = sample("failed", .failed, energy: 400)
      let restart = sample("restart", .restart, energy: nil)
      try db.save([("record",record)], changes: [:], samples: [], labEvents: [observation, failed, restart, failed])
      func run() throws -> ObjectMap {
        let report = try FinanceCommand.report(period: period, by: "provider", limit: 10,
                                               catalog: PriceBook.Catalog(), settings: settings, archive: db)
        return try dictionary(report, "local")
      }
      var energy = try run()
      XCTAssertEqual(energy["records"] as? Int, 1)
      XCTAssertEqual(energy["energyObservations"] as? Int, 2)
      XCTAssertEqual(energy["energyRecords"] as? Int, 2)
      XCTAssertEqual(try number(energy, "recordedWh"), 500)
      XCTAssertEqual(try number(energy, "operatingUSD"), 0.1, accuracy: 1e-10)
      try db.save([], changes: [:], samples: [], labEvents: [sample("oom", .oom, energy: nil)])
      energy = try run()
      XCTAssertEqual(energy["energyObservations"] as? Int, 3)
      XCTAssertTrue(energy["operatingUSD"] is NSNull)
      XCTAssertEqual(try number(energy, "recordedWh"), 500)
    }
  }
}

extension FinanceTests {
  func testPlanUsesBoundQtReceiptsAndExplicitWeeklyEvidence() throws {
    let root = try scratch(), qt = root.appendingPathComponent("receipts")
    try fm.createDirectory(at: qt, withIntermediateDirectories: false)
    let context = EngineContext(home: root, support: root, sources: Source.defaults, quotaStorage: qt)
    try EngineContext.$active.withValue(context) {
      let config = FinanceSettings(plans: [.init(id: "Team", accounts: ["CC"], monthlyCents: 800)])
      let store = FinanceStore()
      try fm.createDirectory(at: store.directory, withIntermediateDirectories: true)
      try JSONEncoder().encode(config).write(to: store.preferences)
      let receipt = QuotaBridge.receiptFile(1, directory: qt)
      var sample: ObjectMap = ["1/300":["usedPct":0, "reset":now+200, "observed":now-10], "binding":"other"]
      func windows(_ report: ObjectMap) throws -> [ObjectMap] {
        let subscriptions = try dictionary(report, "subscriptions")
        return try list(list(subscriptions, "plans")[0], "windows")
      }
      func read() throws -> ObjectMap {
        try JSONSerialization.data(withJSONObject: sample).write(to: receipt, options: .atomic)
        return try windows(FinanceCommand.run([], now: now))[0]
      }
      XCTAssertTrue(try read()["usedPct"] is NSNull)
      sample["binding"] = QuotaBridge.binding(1)
      XCTAssertEqual(try read()["usedPct"] as? Double, 0)
      let report = try FinanceReport(period: month(), by: "provider", catalog: PriceBook.Catalog(), settings: config)
      var weekly = Sample(provider: 1, minutes: 10080, used: 17, reset: now + 120, time: now - 5, weeklyOnlyPlan: "Ultra")
      XCTAssertEqual(try windows(report.result(limit: 1, readings: [weekly]))[0]["state"] as? String, "uncapped")
      weekly.profileKey = "CX"
      XCTAssertEqual(try windows(report.result(limit: 1, readings: [weekly]))[0]["state"] as? String, "unknown")
    }
  }
}
