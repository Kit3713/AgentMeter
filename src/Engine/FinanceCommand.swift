import Foundation

enum FinanceCommand {
  static let help = """
  agentmeter finance [--month YYYY-MM] [--by provider|account|model|project|task|agent|session] [--limit N] [--compact|--panel] [--json]
  agentmeter finance settings | validate | backups
  agentmeter finance set [--api-budget USD|off] [--kwh-usd USD|off]
          [--kwh-budget KWH|off] [--electricity-budget USD|off] [--local-budget USD|off]
          [--idle-watts W --load-watts W | --idle-watts off --load-watts off]
          [--hardware-usd USD --months N --from YYYY-MM [--share PERCENT]] [--apply [--revision TAG]]
  agentmeter finance set --hardware-usd off [--apply [--revision TAG]]
  agentmeter finance configure --file FILE.json [--history] [--apply [--revision TAG]]
  agentmeter finance restore BACKUP [--apply [--revision TAG]]

  Read one calendar month from the local archive. Omit --month for the current month.
  API estimates, recorded bills, recurring fees and local alternatives are independent.
  Set monthly Local AI goals in kWh, electricity USD or total operating USD including hardware.
  Entered monthly kWh replace request energy. Budgets are advisory and never stop local jobs.
  Optional calibration uses idle and full CPU watts excluding discrete GPU power.
  Current subscriptions.plans[].windows show pace from recorded quota percentages.
  pace.remainingSeconds is estimated at pace.asOf. Check pace.state and pace.validUntil.
  planGuidance compares the plan's windows and shows its coverage and hourly allowance.
  Use quotas for individual accounts in a grouped plan. With costs and insights access, run
  agentmeter manage inspect HOST finance --plan-windows --source live
  Unknown costs stay null. Use --limit 1..500 (default 20). Overall totals include omitted rows.
  Configure and restore preview by default. --apply saves a backup and replaces one settings file.
  --history selects dated price revisions. Restart long-running clients after pricing changes.
  See docs/finance.md for settings, component costs and forecast coverage.
  """

  private static func edit(_ args: [String], now: Int, store: FinanceStore) throws -> ObjectMap {
    let restoring = args.first == "restore", setting = args.first == "set"
    var edits = [String:String]()
    let start = restoring ? 2 : 1
    guard args.count >= start else { throw EngineFailure(help) }
    var source: URL?, prices = false, apply = false, revision: String?
    var flags = args.dropFirst(start).makeIterator()
    while let key = flags.next() {
      switch key {
      case "--history" where !restoring && !setting && !prices: prices = true
      case "--apply" where !apply: apply = true
      case "--revision" where revision == nil:
        guard let value = flags.next(), !value.hasPrefix("-") else { throw EngineFailure(help) }
        revision = value
      case "--file" where !restoring && !setting && source == nil:
        guard let path = flags.next(), !path.hasPrefix("-"), !path.isEmpty, !path.utf8.contains(0) else {
          throw EngineFailure(help)
        }
        source = URL(fileURLWithPath: path)
      default:
      guard setting, ["--api-budget","--kwh-usd","--hardware-usd","--months","--from","--share",
                      "--kwh-budget","--electricity-budget","--local-budget","--idle-watts","--load-watts"].contains(key),
              edits[key] == nil, let value = flags.next(), !value.hasPrefix("--") else { throw EngineFailure(help) }
        edits[key] = value
      }
    }
    guard revision == nil || apply else { throw EngineFailure(help) }
    do {
      if setting { return try store.adjust(edits, apply: apply, revision: revision, now: now) }
      if restoring { return try store.restore(args[1], apply: apply, revision: revision, now: now) }
      guard let source else { throw EngineFailure(help) }
      return try store.configure(source: source, prices: prices, apply: apply, revision: revision, now: now)
    } catch let failure as EngineFailure { throw failure }
    catch { throw EngineFailure("Could not read or save finance settings. Check the file format and permissions.", 2) }
  }

  static func run(_ args: [String], now: Int, includeWindowExpiry:Bool = false,
                  includeWindows:Bool = true,includeModeled:Bool = true) throws -> ObjectMap {
    let options = args.filter { $0 != "--json" }
    guard args.count - options.count <= 1 else { throw EngineFailure(help) }
    if options == ["settings"] || options == ["validate"] {
      return try FinanceStore().inspect(numericInputs:options == ["settings"])
    }
    if options == ["backups"] { return ["backups": try FinanceStore().backups()] }
    if options.first == "configure" || options.first == "restore" || options.first == "set" {
      return try edit(options, now: now, store: FinanceStore())
    }
    let presentation = options.filter { $0 == "--compact" || $0 == "--panel" }
    guard presentation.count <= 1 else { throw EngineFailure(help) }
    var flags = options.filter { !presentation.contains($0) }.makeIterator(), values = [String: String]()
    while let flag = flags.next() {
      guard ["--month", "--by", "--limit"].contains(flag), values[flag] == nil, let value = flags.next() else {
        throw EngineFailure(help)
      }
      values[flag] = value
    }
    let by = values["--by"] ?? "provider"
    guard ["provider", "account", "project", "task", "agent", "session", "model"].contains(by),
          let limit = Int(values["--limit"] ?? "20"), (1...500).contains(limit) else { throw EngineFailure(help) }
    let period = try FinancePeriod(month: values["--month"], now: now)
    let settings = try FinanceSettings.load()
    let catalog = try PriceBook.installed.get()
    let profiles = includeWindows && presentation.first != "--compact" ? quotaProfiles(period,settings) : []
    let (meter,readings) = quotaInputs(profiles,now:now)
    do {
      let resolve = by == "session" || needsLinks(by: by, settings: settings)
      let archive = fm.fileExists(atPath: Archive.file.path) ? try Archive(resolveSessions: resolve) : nil
      let result = try report(period: period, by: by, limit: limit, catalog: catalog, settings: settings,
                              archive: archive, meter: meter, readings: readings,
                              includeWindowExpiry:includeWindowExpiry || presentation.first == "--panel",
                              windowProfiles:profiles,includeModeled:includeModeled)
      if presentation.first == "--panel" { return FinanceDisplay().panel(result) }
      if presentation.first == "--compact" {
        var compact = result.filter { ["schema","currency","month","from","until","asOf","alerts"].contains($0.key) }
        for (key, section) in [("estimatedUSD","overall"), ("records","overall"), ("pricedRecords","overall"),
                               ("unpricedRecords","overall"), ("localRecords","overall"), ("billedUSD","observed"),
                               ("monthlyUSD","subscriptions"), ("projectedUSD","forecast"), ("operatingUSD","local"),
                               ("minimumOperatingUSD","local")] {
          compact[key] = (result[section] as? ObjectMap)?[key]
        }
        compact["archive"] = (result["coverage"] as? ObjectMap)?["archive"]
        return compact
      }
      return result
    } catch let failure as EngineFailure { throw failure }
    catch { throw EngineFailure("Could not read the local usage history. Check index status.", 2) }
  }

  private static func needsLinks(by: String, settings: FinanceSettings) -> Bool {
    ["agent", "project", "task"].contains(by) || settings.budgets?.contains { $0.project != nil } == true
  }

  private static func quotaProfiles(_ period:FinancePeriod,_ settings:FinanceSettings) -> [Int] {
    guard period.current else { return [] }
    let accounts = Set((settings.plans ?? []).filter { $0.applies(period.month) }.flatMap(\.accounts))
    return sources.indices.filter { QuotaPolicy.supported($0) && accounts.contains(sources[$0].key) }
  }

  private static func quotaInputs(_ profiles:[Int],now:Int) -> (Meter?,[Sample]) {
    guard !profiles.isEmpty else { return (nil,[]) }
    let meter = ExecutionSnapshot.read(Meter.self,cache).flatMap {
      $0.matchesProfiles && ExecutionSnapshot.state($0.updated,now:now) == "fresh" ? $0 : nil
    }
    return (meter,profiles.filter { sources[$0].kind == 1 }.flatMap { QuotaBridge.receipts($0,now:now) })
  }

  private static func history(_ archive:Archive,profiles:[Int],now:Int,
                              readings:inout [Sample],earlier:inout [Sample]) throws {
    guard !profiles.isEmpty else { return }
    // Older percentages can inform the rate across a day or month change.
    // They cannot become the winning current reading.
    let series = try archive.quotaSeries(profiles,now:now)
    earlier += series.evidence
    for sample in series.observations {
      if sample.time >= now-1800 { readings.append(sample) }
      else { earlier.append(sample) }
    }
  }

  /// A provider reset should refresh the open Plans page without rescanning
  /// the month's usage or energy history. The caller owns full report reloads.
  static func refreshPlans(_ panel:ObjectMap,now:Int) throws -> ObjectMap {
    guard let month = panel["month"] as? String else { throw EngineFailure("Reload Finance to refresh plans.") }
    let period = try FinancePeriod(month:month,now:now)
    let settings = try FinanceSettings.load()
    let profiles = quotaProfiles(period,settings)
    let (meter,saved) = quotaInputs(profiles,now:now)
    var readings = saved, earlier = [Sample]()
    if !profiles.isEmpty, fm.fileExists(atPath:Archive.file.path) {
      let archive = try Archive(resolveSessions:false)
      try archive.withSnapshot {
        try history(archive,profiles:profiles,now:now,readings:&readings,earlier:&earlier)
      }
    }
    let report = try FinanceReport(period:period,by:"provider",catalog:PriceBook.Catalog(),settings:settings)
    let plans = report.planReadings(meter:meter,readings:readings,earlier:earlier)
    return try FinanceDisplay().refreshPlans(panel,plans:plans,at:now)
  }

  static func report(period: FinancePeriod, by: String, limit: Int, catalog: PriceBook.Catalog,
                     settings: FinanceSettings, archive: Archive?, meter: Meter? = nil,
                     readings: [Sample] = [], includeWindowExpiry:Bool = false,
                     windowProfiles:[Int]? = nil,includeModeled:Bool = true) throws -> ObjectMap {
    var report = try FinanceReport(period: period, by: by, catalog: catalog, settings: settings)
    var windows = readings
    var earlier = [Sample]()
    var power:PowerEnergy?
    var coverage: ObjectMap = ["state": "missing"]
    if let archive {
      try archive.withSnapshot {
        coverage = try archive.coverage()
        coverage["state"] = "available"
        if includeModeled {
          power = try PowerEnergy.read(archive,from:period.from,until:period.until)
        }
        let profiles = windowProfiles ?? quotaProfiles(period,settings)
        try history(archive,profiles:profiles,now:period.now,readings:&windows,earlier:&earlier)
        let local = !Savings.indices.isEmpty
        try archive.visit(period.from, period.until, helpers: needsLinks(by: by, settings: settings), lab: local) { _, fact in
          report.add(fact)
        }
        if local {
          try archive.visitLab(period.from, period.until, lifecycleOnly: true) { event in report.addLifecycle(event) }
        }
      }
    }
    return try report.result(limit: limit, meter: meter, readings: windows, earlier:earlier, archive: coverage,
                             includeWindowExpiry:includeWindowExpiry,power:power)
  }
}
