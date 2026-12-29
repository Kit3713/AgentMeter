import Foundation

enum FinanceCommand {
  static let help = """
  agentmeter finance [--month YYYY-MM] [--by provider|account|model|project|task|agent|session] [--limit N] [--compact|--panel] [--json]
  agentmeter finance settings | validate | backups
  agentmeter finance set [--api-budget USD|off] [--kwh-usd USD|off]
          [--hardware-usd USD --months N --from YYYY-MM [--share PERCENT]] [--apply [--revision TAG]]
  agentmeter finance set --hardware-usd off [--apply [--revision TAG]]
  agentmeter finance configure --file FILE.json [--history] [--apply [--revision TAG]]
  agentmeter finance restore BACKUP [--apply [--revision TAG]]

  Read one calendar month from the local archive. Omit --month for the current month.
  API estimates, recorded bills, recurring fees and local alternatives are independent.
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
        guard setting, ["--api-budget","--kwh-usd","--hardware-usd","--months","--from","--share"].contains(key),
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

  static func run(_ args: [String], now: Int, includeWindowExpiry:Bool = false) throws -> ObjectMap {
    let options = args.filter { $0 != "--json" }
    guard args.count - options.count <= 1 else { throw EngineFailure(help) }
    if options == ["settings"] || options == ["validate"] { return try FinanceStore().inspect() }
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
    var meter: Meter?, readings = [Sample]()
    if period.current, !(settings.plans ?? []).isEmpty {
      if let saved = ExecutionSnapshot.read(Meter.self, cache), saved.matchesProfiles,
         ExecutionSnapshot.state(saved.updated, now: now) == "fresh" { meter = saved }
      for i in sources.indices where sources[i].enabled && sources[i].kind == 1 {
        readings.append(contentsOf: QuotaBridge.receipts(i, now: now))
      }
    }
    do {
      let resolve = by == "session" || needsLinks(by: by, settings: settings)
      let archive = fm.fileExists(atPath: Archive.file.path) ? try Archive(resolveSessions: resolve) : nil
      let result = try report(period: period, by: by, limit: limit, catalog: catalog, settings: settings,
                              archive: archive, meter: meter, readings: readings, includeWindowExpiry:includeWindowExpiry)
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

  static func report(period: FinancePeriod, by: String, limit: Int, catalog: PriceBook.Catalog,
                     settings: FinanceSettings, archive: Archive?, meter: Meter? = nil,
                     readings: [Sample] = [], includeWindowExpiry:Bool = false) throws -> ObjectMap {
    var report = try FinanceReport(period: period, by: by, catalog: catalog, settings: settings)
    var windows = readings
    var coverage: ObjectMap = ["state": "missing"]
    if let archive {
      try archive.withSnapshot {
        coverage = try archive.coverage()
        coverage["state"] = "available"
        if period.current, !(settings.plans ?? []).isEmpty {
          windows += try archive.quotaSamples(period.now - 1800, period.now + 6)
        }
        let local = !Savings.indices.isEmpty
        try archive.visit(period.from, period.until, helpers: needsLinks(by: by, settings: settings), lab: local) { _, fact in
          report.add(fact)
        }
        if local {
          try archive.visitLab(period.from, period.until, lifecycleOnly: true) { event in report.addLifecycle(event) }
        }
      }
    }
    return try report.result(limit: limit, meter: meter, readings: windows, archive: coverage,
                             includeWindowExpiry:includeWindowExpiry)
  }
}
