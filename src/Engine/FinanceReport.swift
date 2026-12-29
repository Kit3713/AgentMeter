import Foundation
import AgentMeterCore

/// One local Gregorian month. Boundaries and elapsed time use the actual length
/// of the days in this timezone, including daylight saving transitions.
struct FinancePeriod {
  let month: String
  let zone: String
  let from: Int
  let until: Int
  let end: Int
  let now: Int
  let days: [Int]
  var current: Bool { now < end }
  var fraction: Double { Double(until - from) / Double(end - from) }

  init(month requested: String?, now: Int, timeZone: TimeZone = .current) throws {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = timeZone
    let today = cal.dateComponents([.year, .month], from: dateAt(now))
    let selected = requested ?? String(format: "%04d-%02d", today.year ?? 0, today.month ?? 0)
    let parts = selected.split(separator: "-").compactMap { Int($0) }
    guard FinanceFile.month(selected), parts.count == 2,
          let start = cal.date(from: DateComponents(year: parts[0], month: parts[1], day: 1)),
          let stop = cal.date(byAdding: .month, value: 1, to: start),
          stamp(start) <= now, stamp(stop) > stamp(start) else {
      throw EngineFailure("Use a current or past calendar month in YYYY-MM.")
    }
    self.now = now
    zone = timeZone.identifier
    month = selected
    from = stamp(start)
    end = stamp(stop)
    until = min(now + 1, end)
    days = (0...31).compactMap { offset in
      guard let date = cal.date(byAdding: .day, value: offset, to: start), date < stop else { return nil }
      return stamp(cal.startOfDay(for: date))
    }
  }
  func ageInMonths(since other: String) -> Int {
    func serial(_ value: String) -> Int {
      (Int(value.prefix(4)) ?? 0) * 12 + (Int(value.suffix(2)) ?? 0)
    }
    return serial(month) - serial(other)
  }
}

private func amount(_ value: Double?) -> Any {
  guard let value, value.isFinite else { return NSNull() }
  return (value * 1e9).rounded() / 1e9
}

private func priced(_ value: AMCost) -> APICost {
  APICost(input: value.input, cached: value.read, output: value.output, writes: value.write,
          priced: Int(value.priced), records: 1, assumed: Int(value.assumed))
}

/// Disjoint totals per record. Local usage stays visible but has no paid API
/// rate, even when the local model has the same name as a cloud model.
struct FinanceAmounts {
  var cost = APICost()
  var tokens = Counts()
  var local = 0
  var cacheEffect = 0.0
  var records: Int { cost.records + local }
  var unpriced: Int { cost.records - cost.priced }
  var estimate: Double? { cost.priced == 0 ? nil : cost.total }
  var json: ObjectMap {
    var values = cost.details
    values["input"] = tokens.fresh
    values["cached"] = tokens.cached
    values["output"] = tokens.output
    values["total"] = tokens.total
    values["records"] = records
    values["localRecords"] = local
    values["unpricedRecords"] = unpriced
    values["cacheEffectUSD"] = amount(cost.priced == 0 ? nil : cacheEffect)
    return values
  }
  mutating func add(_ other: FinanceAmounts) {
    cost += other.cost
    tokens += other.tokens
    local += other.local
    cacheEffect += other.cacheEffect
  }
}

/// Meter readings and per-request energy are alternatives, never additive.
/// Local alternatives remain independent scenarios even when all are priced.
private struct FinanceLocal {
  var usage = Savings.Period(id: "Month")
  var measuredWh = 0.0, measured = 0, energyObservations = 0
  var alternatives = [String: APICost]()

  mutating func add(_ fact: Fact, settings: FinanceSettings.Local?, catalog: PriceBook.Catalog) {
    let c = fact.counts
    // Standard text tokens only, using the same write assumption as savings.
    let text = Counts(fresh: c.fresh, cached: c.cached, output: c.output)
    usage.counts += text
    usage.records += 1
    if c.fresh + c.cached > ClaudePrice.threshold {
      usage.longCounts += text
      usage.longRecords += 1
    }
    observeEnergy(c.lab?.energyWh)
    for model in settings?.alternatives ?? [] {
      alternatives[model, default: APICost()] += priced(catalog.quote(model, at: fact.time, counts: text).cost)
    }
  }

  mutating func observeEnergy(_ wh: Double?) {
    energyObservations += 1
    if let wh, (0...1e6).contains(wh) {
      measuredWh += wh
      measured += 1
    }
  }

  func report(_ period: FinancePeriod, settings: FinanceSettings.Local?, incomplete: Bool)
      -> (json: ObjectMap, usd: Double?, minimum: Double?) {
    let meter = settings?.kWhByMonth?[period.month]
    let recorded = measured > 0 ? measuredWh / 1000 : nil
    let kWh = meter ?? (!incomplete && measured == energyObservations ? recorded : nil)
    let energyCost = settings?.usdPerKWh.flatMap { unit in kWh.map { $0 * unit } }
    var amortization: Double?
    if let hardware = settings?.hardware {
      let age = period.ageInMonths(since: hardware.from)
      if (0..<hardware.months).contains(age) {
        let share = (hardware.allocationPct ?? 100) / 100
        amortization = Double(hardware.purchaseCents) / 100 / Double(hardware.months) * share * period.fraction
      } else if age >= hardware.months { amortization = 0 }
    }
    let operating = energyCost.flatMap { energy in amortization.map { energy + $0 } }
    // Missing requests cannot reduce measured usage. A monthly meter replaces
    // the observations completely, including when it explicitly reads zero.
    let knownPower = settings?.usdPerKWh.flatMap { unit in (meter ?? recorded).map { $0 * unit } }
    let subtotal = (knownPower ?? 0) + (amortization ?? 0)
    let minimum = operating == nil && subtotal > 0 ? subtotal : nil
    // A full-month meter cannot be compared to a truncated set of API requests.
    let comparable = incomplete ? nil : operating
    var rows = [ObjectMap]()
    if usage.records > 0 {
      if let configured = settings?.alternatives {
        for key in configured {
          guard let cost = alternatives[key] else { continue }
          var row = cost.details
          row["model"] = key
          row["basis"] = "effective-catalog"
          row["differenceUSD"] = amount(cost.priced == usage.records ? comparable.map { cost.total - $0 } : nil)
          rows.append(row)
        }
      } else {
        for price in ClaudePrice.list {
          let parts = price.components(usage)
          let total = price.estimate(usage)
          rows.append(["model": price.name, "basis": "built-in-list", "estimatedUSD": amount(total),
                       "pricedRecords": usage.records, "inputUSD": amount(parts["input"]),
                       "cachedUSD": amount(parts["cached"]), "outputUSD": amount(parts["output"]),
                       "writeUSD": 0, "differenceUSD": amount(comparable.map { total - $0 })])
        }
      }
    }
    let source = meter != nil ? "configured-month" :
      (kWh != nil ? "recorded-requests" : recorded != nil ? "partial-requests" : "unknown")
    let json: ObjectMap = [
      "records": usage.records, "tokens": usage.counts.total, "energyRecords": measured, "energyObservations": energyObservations,
      "recordedWh": amount(measured > 0 ? measuredWh : nil), "energySource": source,
      "kWh": amount(kWh), "usdPerKWh": amount(settings?.usdPerKWh),
      "electricityUSD": amount(energyCost), "amortizationUSD": amount(amortization),
      "operatingUSD": amount(operating), "minimumOperatingUSD": amount(minimum),
      "incompleteHistory": incomplete, "alternatives": rows,
      "assumptions": "Independent text API comparisons. Equal tokens can produce different results. " +
        "Writes use normal input prices. Hardware is prorated by elapsed month. Only recorded or entered energy is covered."
    ]
    return (json, operating, minimum)
  }
}

private struct FinanceForecast {
  var daily = [Int: Double]()
  mutating func add(_ estimate: Double, day: Int) { daily[day, default: 0] += estimate }

  func report(_ period: FinancePeriod, totals: FinanceAmounts, incomplete: Bool) -> (json: ObjectMap, usd: Double?) {
    // Yesterday and earlier only. A day without records cannot establish zero
    // usage. Require a contiguous series ending yesterday, capped at two weeks.
    let today = period.days.lastIndex(where: { $0 <= period.now }) ?? 0
    var beginning = today, measured = 0.0
    while beginning > 0, today - beginning < 14, let value = daily[beginning - 1] {
      beginning -= 1
      measured += value
    }
    let seconds = period.days[today] - period.days[beginning]
    var projected: Double?
    let status: String
    if !period.current { status = "closed-month" }
    else if incomplete { status = "incomplete-history" }
    else if totals.unpriced > 0 { status = "incomplete-pricing" }
    else if today - beginning < 3 || seconds <= 0 { status = "insufficient-history" }
    else {
      status = "estimate"
      projected = totals.cost.total + measured * Double(period.end - period.until) / Double(seconds)
    }
    return (["basis": "api", "state": status, "projectedUSD": amount(projected),
             "days": today - beginning, "sampleSeconds": seconds, "from": period.days[beginning],
             "until": period.days[today], "through": period.end,
             "method": "Recorded API equivalent plus elapsed-second pace on 3–14 consecutive prior days with priced activity. Gaps within a day may be unobserved."], projected)
  }
}

struct FinanceReport {
  let period: FinancePeriod
  let by: String
  let catalog: PriceBook.Catalog
  let settings: FinanceSettings
  private let profiles: [Source]
  private let activePlans: [FinanceSettings.Plan]
  private let accountPlans: [String: String]
  private var planUsage = [String: FinanceAmounts]()
  private var versions = [String: Int]()
  private var local = FinanceLocal()
  private var forecast = FinanceForecast()
  private var overall = FinanceAmounts()
  private var groups = [String: FinanceAmounts]()
  private var other = FinanceAmounts()
  private var projects = [String: FinanceAmounts]()
  private var first: Int?, last: Int?
  private var days = Set<Int>(), dayIndex = 0
  private var invalid = false
  private let groupCap = 4096

  init(period: FinancePeriod, by: String, catalog: PriceBook.Catalog, settings: FinanceSettings,
       profiles: [Source] = sources) throws {
    self.period = period
    self.by = by
    self.catalog = catalog
    self.settings = settings
    self.profiles = profiles
    activePlans = (settings.plans ?? []).filter { $0.applies(period.month) }
    var links = [String: String](), owners = [String: String]()
    for plan in activePlans {
      for account in plan.accounts {
        if let linked = profiles.first(where: { $0.key == account })?.fleetID {
          if let previous = links[linked], previous != plan.id {
            throw EngineFailure("Assign accounts sharing one subscription to a single plan.", 2)
          }
          links[linked] = plan.id
        }
        owners[account] = plan.id
      }
    }
    accountPlans = owners
    for budget in settings.budgets ?? [] { if let project = budget.project { projects[project] = FinanceAmounts() } }
  }

  private func grouping(_ fact: Fact, account: Source, allocation: FinanceAllocation) -> String {
    switch by {
    case "account": return account.key
    case "model": return fact.model
    case "project": return allocation.project ?? "unassigned"
    case "task": return allocation.task ?? "unassigned"
    case "session": return fact.session
    case "agent":
      if fact.helperAmbiguous == true { return "unassigned" }
      return fact.helper == nil ? fact.session : fact.helperKey
    default:
      if sources.indices.contains(fact.source), sources[fact.source].kind == account.kind { return Report.family(fact.source) }
      return account.kind == 6 ? "Local AI" : account.key
    }
  }

  /// Include explicitly attributed energy on failed requests without usage.
  /// A restart is an observation about the runtime, not an inference request.
  mutating func addLifecycle(_ event: LabEvent) {
    guard event.counts == nil, event.evidence.kind != .restart,
          event.time >= period.from, event.time < period.until,
          profiles.indices.contains(event.source), profiles[event.source].enabled, profiles[event.source].kind == 6
    else { return }
    local.observeEnergy(event.evidence.energyWh)
  }

  /// Archive.visit is chronological. Keep a bounded number of groups in memory.
  mutating func add(_ fact: Fact) {
    guard !invalid, fact.time >= period.from, fact.time < period.until,
          profiles.indices.contains(fact.source), profiles[fact.source].enabled else { return }
    let c = fact.counts
    guard (0...1_000_000_000_000).contains(c.fresh), (0...1_000_000_000_000).contains(c.cached),
          (0...1_000_000_000_000).contains(c.output), overall.tokens.total <= Int.max - c.total else {
      invalid = true
      return
    }
    let account = profiles[fact.source]
    var row = FinanceAmounts(tokens: Counts(fresh: c.fresh, cached: c.cached, output: c.output))
    while dayIndex > 0 && period.days[dayIndex] > fact.time { dayIndex -= 1 }
    while dayIndex + 1 < period.days.count && period.days[dayIndex + 1] <= fact.time { dayIndex += 1 }
    days.insert(dayIndex)
    first = min(first ?? fact.time, fact.time)
    last = max(last ?? fact.time, fact.time)
    if account.kind == 6 {
      row.local = 1
      local.add(fact, settings: settings.local, catalog: catalog)
    } else {
      let price = catalog.quote(fact.model, at: fact.time, counts: c)
      versions[price.version, default: 0] += 1
      row.cost = priced(price.cost)
      if let estimate = row.estimate {
        if c.cached > 0 || (c.write ?? 0) > 0 {
          let fresh = Counts(fresh: c.fresh + c.cached, output: c.output)
          let comparison = priced(catalog.quote(fact.model, at: fact.time, counts: fresh).cost)
          row.cacheEffect = comparison.total - estimate
        }
        forecast.add(estimate, day: dayIndex)
      }
    }
    overall.add(row)
    if let id = accountPlans[account.key] { planUsage[id, default: FinanceAmounts()].add(row) }
    let allocation = FinanceAllocation.resolve(fact, in: settings.allocations ?? [:])
    if let project = allocation.project, projects[project] != nil { projects[project]?.add(row) }
    let key = grouping(fact, account: account, allocation: allocation)
    if key.utf8.count > 256 || (groups.count >= groupCap && groups[key] == nil) { other.add(row) }
    else { groups[key, default: FinanceAmounts()].add(row) }
  }
}

extension FinanceReport {
  private func windows(_ plan: FinanceSettings.Plan, meter: Meter?, readings: [Sample],
                       includeWindowExpiry:Bool) -> [ObjectMap] {
    let indexes = Set(profiles.indices.filter { profiles[$0].enabled && plan.accounts.contains(profiles[$0].key) })
    let values = (readings + (meter?.limits ?? [])).filter { indexes.contains($0.provider) && QuotaPolicy.valid($0) }
    let current = QuotaPolicy.latest(values, now: period.now, allowStale: true)
    func selected(_ minutes: Int) -> Sample? {
      let options = current.values.filter { $0.minutes == minutes }
      return options.filter { $0.valid(period.now) }.max { $0.time < $1.time }
        ?? options.max { $0.time < $1.time }
    }
    func conflict(_ q: Sample) -> Bool {
      values.contains { other in
        other.minutes == q.minutes && other.time == q.time && other.valid(period.now) &&
          (other.used != q.used || other.reset != q.reset || other.weeklyOnlyPlan != q.weeklyOnlyPlan)
      }
    }
    let weekly = selected(10080)
    // Fleet needs the actual selected source's deadline without its name.
    // A transport delay cannot extend a short-lived quota observation.
    func deadline(_ sample:Sample) -> Int {
      min(sample.reset,sample.time + Int(am_quota_lifetime(Int32(sources[sample.provider].kind))))
    }
    return QuotaPolicy.windows.map { minutes -> ObjectMap in
      var row: ObjectMap = ["minutes": minutes, "usedPct": NSNull(), "state": "unknown"]
      guard period.current else { row["state"] = "historical"; return row }
      let sample = selected(minutes)
      if minutes == 300, let weekly, !conflict(weekly),
         let tier = QuotaPolicy.noFiveHourCap(weekly.provider, five: sample, week: weekly, now: period.now) {
        row["state"] = "uncapped"
        row["plan"] = tier
        row["observed"] = weekly.time
        if includeWindowExpiry { row["validUntil"] = deadline(weekly) }
      } else if let q = sample {
        row["observed"] = q.time
        if q.valid(period.now) && conflict(q) {
          row["state"] = "conflict"
        } else {
          row["state"] = q.state(period.now)
          row["reset"] = q.reset
          if q.valid(period.now) {
            row["usedPct"] = q.used
            if includeWindowExpiry { row["validUntil"] = deadline(q) }
          }
        }
      }
      return row
    }
  }

  private func subscriptions(_ meter: Meter?, readings: [Sample], includeWindowExpiry:Bool) -> (json: ObjectMap, usd: Double?) {
    let monthly = activePlans.isEmpty ? nil : Double(activePlans.reduce(0) { $0 + $1.monthlyCents }) / 100
    let rows = activePlans.map { plan -> ObjectMap in
      let fee = Double(plan.monthlyCents) / 100, usage = planUsage[plan.id] ?? FinanceAmounts()
      let available = profiles.filter { $0.enabled && plan.accounts.contains($0.key) }.count
      return ["id": plan.id, "accounts": plan.accounts.count, "availableAccounts": available,
              "monthlyUSD": fee, "records": usage.records, "tokens": usage.tokens.total,
              "pricedRecords": usage.cost.priced, "estimatedUSD": amount(usage.estimate),
              "usdPerRecord": amount(usage.records > 0 ? fee / Double(usage.records) : nil),
              "usdPerMillionTokens": amount(usage.tokens.total > 0 ? 1e6 * fee / Double(usage.tokens.total) : nil),
              "windows": windows(plan, meter: meter, readings: readings, includeWindowExpiry:includeWindowExpiry)]
    }
    return (["monthlyUSD": amount(monthly), "basis": "configured monthly fees", "plans": rows], monthly)
  }

  private func checks(billed: Double?, recurring: Double?, operating: Double?, minimumLocal: Double?,
                      projected: Double?, incomplete: Bool) -> [ObjectMap] {
    (settings.budgets ?? []).map { budget -> ObjectMap in
      let limit = Double(budget.limitCents) / 100, warn = budget.warnPct ?? 80
      let usd: Double?, unpriced: Int
      switch budget.basis {
      case "subscriptions": usd = recurring; unpriced = 0
      case "billing": usd = billed; unpriced = 0
      case "local": usd = operating; unpriced = 0
      default:
        let scope = budget.project.flatMap { projects[$0] } ?? overall
        usd = scope.estimate
        unpriced = scope.unpriced
      }
      let prediction = budget.basis == "api" && budget.project == nil ? projected : nil
      let minimum = budget.basis == "local" ? minimumLocal : nil
      let state: String
      if let raw = usd ?? minimum {
        let value = (raw * 1e9).rounded() / 1e9
        if value >= limit { state = "reached" }
        else if let prediction, prediction >= limit { state = "projected" }
        else if value >= limit * warn / 100 { state = "near" }
        else { state = minimum != nil || unpriced > 0 || (incomplete && budget.basis == "api") ? "partial" : "below" }
      } else { state = "unknown" }
      var row: ObjectMap = ["basis": budget.basis, "limitUSD": limit, "warnPct": warn, "state": state,
                            "usedUSD": amount(usd), "usedPct": amount(usd.map { 100 * $0 / limit }),
                            "unpricedRecords": unpriced, "projectedUSD": amount(prediction)]
      if let project = budget.project { row["project"] = project }
      if let minimum {
        row["minimumUSD"] = amount(minimum)
        row["minimumPct"] = amount(100 * minimum / limit)
      }
      return row
    }
  }

  func result(limit: Int, meter: Meter? = nil, readings: [Sample] = [], archive: ObjectMap = [:],
              includeWindowExpiry:Bool = false) throws -> ObjectMap {
    guard !invalid else { throw EngineFailure("Invalid token counts in the selected archive period.", 2) }
    var remainder = other, rows = [ObjectMap]()
    let ordered = groups.sorted { lhs, rhs in
      let a = lhs.value, b = rhs.value
      if a.estimate != b.estimate { return (a.estimate ?? -1) > (b.estimate ?? -1) }
      if a.tokens.total != b.tokens.total { return a.tokens.total > b.tokens.total }
      return lhs.key < rhs.key
    }
    for (key, values) in ordered {
      if rows.count >= limit { remainder.add(values); continue }
      var row = values.json
      row["key"] = key
      rows.append(row)
    }
    let bills = (settings.bills ?? []).filter { $0.month == period.month }
    let billed = bills.isEmpty ? nil : Double(bills.reduce(0) { $0 + $1.cents }) / 100
    let fees = subscriptions(meter, readings: readings, includeWindowExpiry:includeWindowExpiry)
    let incomplete = (archive["partial"] as? Bool == true) || (archive["retentionCutoff"] as? Int ?? 0) > period.from || archive["state"] as? String == "missing"
    let estimate = forecast.report(period, totals: overall, incomplete: incomplete)
    let model = local.report(period, settings: settings.local, incomplete: incomplete)
    let budgets = checks(billed: billed, recurring: fees.usd, operating: model.usd, minimumLocal: model.minimum,
                         projected: estimate.usd, incomplete: incomplete)
    let alerts = budgets.filter { ["near", "projected", "reached"].contains($0["state"] as? String ?? "") }
    let coverage: ObjectMap = [
      "firstAt": first as Any? ?? NSNull(), "lastAt": last as Any? ?? NSNull(), "activeDays": days.count,
      "pricedPct": amount(overall.cost.records == 0 ? nil : 100 * Double(overall.cost.priced) / Double(overall.cost.records)),
      "archive": archive, "basis": "Enabled profiles and retained events. Missing logs and unpriced events can understate totals.",
      "limitedGroups": other.records > 0, "ratesChecked": ClaudePrice.checked, "versionRecords": versions
    ]
    return [
      "schema": 1, "currency": "USD", "month": period.month, "timezone": period.zone,
      "asOf": period.now, "from": period.from, "until": period.until, "by": by,
      "overall": overall.json, "rows": rows, "other": remainder.json, "coverage": coverage,
      "observed": ["billedUSD": amount(billed), "entries": bills.count, "basis": "user-entered ledger"],
      "subscriptions": fees.json, "forecast": estimate.json, "local": model.json, "budgets": budgets, "alerts": alerts
    ]
  }
}
