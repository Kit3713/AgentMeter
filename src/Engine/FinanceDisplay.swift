import Foundation

/// Format only the measured percentage window. Missing or contradictory
/// plan evidence cannot be replaced with billing amounts or token counts.
enum FinancePlanPace {
  static let source = "Recorded quota percentages"

  static func guidance(_ windows:[ObjectMap],at now:Int) -> ObjectMap? {
    guard windows.allSatisfy({ $0["paceIssue"] == nil && $0["state"] as? String != "conflict" }) else { return nil }
    return FleetQuotaPace.guidance(windows,at:now)
  }

  static func display(_ window:ObjectMap,at now:Int) -> ObjectMap? {
    var text:ObjectMap
    switch (window["state"] as? String,window["paceIssue"] as? String) {
    case ("conflict","conflict"):
      text = ["title":"Conflicting readings",
              "detail":"The readings disagree at the same time. Wait for a newer provider observation."]
    case ("fresh","multiple-accounts"):
      text = ["title":"Separate accounts",
              "detail":"The plan groups accounts without one verified allowance. Check each account in Quotas."]
    case ("fresh",nil):
      guard let raw = window["pace"] as? ObjectMap,
            let value = QuotaPace.checked(raw,window:window,at:now) else { return nil }
      let cutoff = min(window["validUntil"] as? Int ?? value.validUntil,window["paceValidUntil"] as? Int ?? value.validUntil)
      return FleetQuotaPace.display(value,at:now,until:cutoff)
    default: return nil
    }
    let limits = [window["validUntil"],window["paceValidUntil"],text["validUntil"]]
    if let end = limits.compactMap({ $0 as? Int }).min() {
      guard end > now else { return nil }
      text["validUntil"] = end
    }
    return text
  }

  /// Keep the individual windows so the desktop can retire them separately.
  /// A controller supplies all labels. Never render free text from a peer.
  static func row(_ window:ObjectMap,label:String,at now:Int) -> ObjectMap {
    guard let text = display(window,at:now) else { return [:] }
    var result:ObjectMap = ["label":label,"source":source,"paceDisplay":text]
    for key in ["minutes","usedPct","remainingPct","observed","reset","pace","paceIssue","state"] {
      result[key] = window[key]
    }
    result["validUntil"] = text["validUntil"]
    return result
  }

  static func summary(_ windows:[ObjectMap]) -> ObjectMap? {
    var labels = [String](), details = [String](), expires = [Int](), observations = [Int]()
    for item in windows {
      guard let text = item["paceDisplay"] as? ObjectMap, let title = text["title"] as? String else { continue }
      let span = item["minutes"] as? Int == 300 ? "5h" : "7d"
      labels.append(span + " " + title)
      var facts = [span,source]
      if let at = item["observed"] as? Int {
        observations.append(at)
        facts.append("Observed " + dateAt(at).formatted(date:.abbreviated,time:.shortened))
      }
      if let detail = text["detail"] as? String { facts.append(detail) }
      if let end = item["validUntil"] as? Int { expires.append(end) }
      details.append(facts.joined(separator:" · "))
    }
    guard !labels.isEmpty else { return nil }
    var result:ObjectMap = ["title":labels.joined(separator:" · "),"detail":details.joined(separator:"\n"),
                            "source":source,"expiredTitle":"Reading expired"]
    result["validUntil"] = expires.min()
    result["observed"] = observations.min()
    return result
  }
}

/// Both desktop clients render the same disclosure rows and evidence. Keep the
/// formatted view separate from the numeric JSON consumed by scripts.
struct FinanceDisplay {
  // Foundation's legacy currency NumberFormatter can force the ISO currency
  // scale of two on Linux, silently displaying a nonzero cost as zero.
  private let money = FloatingPointFormatStyle<Double>.Currency(code:"USD")
    .precision(.fractionLength(2...6))
  private func dollars(_ value: Any?) -> String {
    guard let x = (value as? NSNumber)?.doubleValue, x.isFinite else { return "—" }
    if x != 0, abs(x) < 0.000001 { return x < 0 ? "−<$0.000001" : "<$0.000001" }
    return x.formatted(money)
  }
  private func count(_ row: ObjectMap, _ key: String) -> String {
    (row[key] as? Int)?.formatted() ?? "—"
  }
  private func quantity(_ row: ObjectMap, _ key: String, _ singular: String, _ plural: String? = nil) -> String {
    count(row, key) + " " + (row[key] as? Int == 1 ? singular : (plural ?? singular + "s"))
  }
  private func components(_ row: ObjectMap) -> String {
    ["Input " + dollars(row["inputUSD"]), "Cache reads " + dollars(row["cachedUSD"]),
     "Cache writes " + dollars(row["writeUSD"]), "Output " + dollars(row["outputUSD"])]
      .joined(separator: "   ·   ")
  }
  private func item(_ title: String, _ value: String, _ note: String, _ detail: String = "",
                    fraction: Double? = nil) -> ObjectMap {
    var row: ObjectMap = ["title":title, "value":value, "note":note, "detail":detail]
    if let fraction {
      row["fraction"] = min(1, max(0, fraction))
      row["percentage"] = fraction * 100
    }
    return row
  }
  private func section(_ title: String, _ note: String, _ rows: [ObjectMap]) -> ObjectMap {
    ["title":title, "note":note, "rows":rows]
  }

  func panel(_ report: ObjectMap) -> ObjectMap {
    func field(_ key: String) -> ObjectMap { report[key] as? ObjectMap ?? [:] }
    let totals = field("overall"), local = field("local"), observed = field("observed")
    let subscriptions = field("subscriptions"), forecast = field("forecast"), coverage = field("coverage")
    let alerts = (report["alerts"] as? [ObjectMap] ?? []).count
    let plans = subscriptions["plans"] as? [ObjectMap] ?? []
    let planNote = plans.isEmpty ? "No plans configured" : "\(plans.count) configured"
    let minimum = local["minimumOperatingUSD"] as? Double
    let modeled = local["energySource"] as? String == "modeled-runtime"
    let cards = [
      item("API equivalent", dollars(totals["estimatedUSD"]), count(totals,"pricedRecords") + " priced"),
      item("Bills entered", dollars(observed["billedUSD"]), quantity(observed, "entries", "ledger entry", "ledger entries")),
      item("Monthly fees", dollars(subscriptions["monthlyUSD"]), planNote),
      item("Local costs", minimum.map { "≥ " + dollars($0) } ?? dollars(local["operatingUSD"]),
           minimum == nil ? (modeled ? "Estimated power + hardware" : "Power + hardware") : "Partial cost")
    ]
    let archive = coverage["archive"] as? ObjectMap ?? [:]
    var notes = [String]()
    if archive["state"] as? String == "missing" { notes.append("No archive yet. Open a usage source to start indexing.") }
    if archive["partial"] as? Bool == true { notes.append("Incomplete history import.") }
    if let cutoff = archive["retentionCutoff"] as? Int, cutoff > (report["from"] as? Int ?? 0) {
      notes.append("Retention excludes part of this month.")
    }
    if coverage["limitedGroups"] as? Bool == true { notes.append("Some groups are combined into one row.") }
    if alerts > 0 { notes.append(alerts == 1 ? "1 budget alert." : "\(alerts) budget alerts.") }
    if let value = forecast["projectedUSD"] as? Double {
      notes.append("Month-end API estimate " + dollars(value) + " from " + count(forecast, "days") + " prior days with activity.")
    } else if forecast["state"] as? String == "insufficient-history" {
      notes.append("A projection needs three consecutive prior days with priced activity.")
    }
    let caption = quantity(totals,"records", "record") + "   ·   " + count(totals,"unpricedRecords") + " unpriced   ·   " +
      count(totals,"assumedRecords") + " with pricing assumptions   ·   " +
      count(totals,"localRecords") + " local   ·   " + quantity(coverage, "activeDays", "active day")
    let usage = usageRows(report, totals: totals)
    let energyRows = energyRows(local,budgets:report["budgets"] as? [ObjectMap] ?? [])
    let budgets = budgetRows(report) + energyRows.filter { $0["basis"] as? String == "energy" }
    let accounts = planRows(plans,at:report["asOf"] as? Int ?? epoch())
    let alternatives = localRows(local,energyRows:energyRows)
    let impact = "Cache effect " + dollars(totals["cacheEffectUSD"]) + " compared with all-fresh input. A negative value means extra cost."
    let breakdown = section("Breakdown", components(totals) + "\n" + impact, usage)
    let limits = section("Budgets", budgets.isEmpty ? "Set a monthly API, energy, electricity or operating budget in Finance." :
      "Budgets are advisory. Operating costs include electricity. Compare these amounts separately.", budgets)
    let recurring = section("Plans", accounts.isEmpty ? "Import a plan to see its monthly fee and quota readings." :
      "Each fee counts once. Estimates use the provider’s percentage readings and show which allowance may run out first.", accounts)
    let scenarios = section("Local AI", (modeled ? "Estimated power " : "Power ") + dollars(local["electricityUSD"]) + "   ·   Hardware " +
      dollars(local["amortizationUSD"]) + "   ·   " + quantity(local, "records", "local record") + "\n" +
      (local["assumptions"] as? String ?? ""), alternatives)
    return ["schema":1, "month": report["month"] ?? "", "by":report["by"] ?? "",
            "cards":cards, "coverage":caption, "notice":notes.joined(separator:"  "),
            "sections":[breakdown, limits, recurring, scenarios]]
  }

  private func usageRows(_ report: ObjectMap, totals: ObjectMap) -> [ObjectMap] {
    var rows = report["rows"] as? [ObjectMap] ?? []
    if var rest = report["other"] as? ObjectMap, (rest["records"] as? Int ?? 0) > 0 {
      rest["key"] = "All omitted groups"
      rows.append(rest)
    }
    return rows.map { row in
      let detail = components(row) + "\nCache effect " + dollars(row["cacheEffectUSD"]) + "   ·   " +
        count(row, "assumedRecords") + " with pricing assumptions   ·   " +
        count(row, "unpricedRecords") + " unpriced   ·   " + count(row, "localRecords") + " local"
      let info = quantity(row, "total", "token") + "   ·   " + count(row,"pricedRecords") + " of " +
        count(row,"records") + " priced"
      var fraction: Double?
      if let all = totals["estimatedUSD"] as? Double, all > 0, let value = row["estimatedUSD"] as? Double {
        fraction = value / all
      }
      return item(row["key"] as? String ?? "Unassigned", dollars(row["estimatedUSD"]), info, detail, fraction: fraction)
    }
  }

  private func budgetRows(_ report: ObjectMap) -> [ObjectMap] {
    let labels = ["api":"API equivalent", "billing":"Bills entered", "subscriptions":"Monthly fees",
                  "local":"Local operating costs","electricity":"Electricity"]
    let states = ["reached":"Limit reached", "projected":"Projected over limit", "near":"Near limit",
                  "below":"Below warning", "partial":"Incomplete estimate", "unknown":"No amount available"]
    return (report["budgets"] as? [ObjectMap] ?? []).map { row in
      let title = (labels[row["basis"] as? String ?? ""] ?? "") + ((row["project"] as? String).map { " · " + $0 } ?? "")
      let minimum = row["minimumUSD"] as? Double
      let used = minimum.map { "≥ " + dollars($0) } ?? dollars(row["usedUSD"])
      let total = used + " / " + dollars(row["limitUSD"])
      let pct = row["usedPct"] as? Double
      var status = states[row["state"] as? String ?? ""] ?? "Unknown"
      if (report["local"] as? ObjectMap)?["energySource"] as? String == "modeled-runtime",
         let basis = row["basis"] as? String, ["local","electricity"].contains(basis) { status += " · Estimated energy" }
      var detail = "Warning threshold " + ((row["warnPct"] as? Double)?.formatted() ?? "—") + "%"
      if let lower = row["minimumPct"] as? Double {
        detail += "   ·   At least " + lower.formatted(.number.precision(.fractionLength(0...1))) +
          "% used. The full cost is unknown."
      } else if row["basis"] as? String == "api" {
        detail += "   ·   " + count(row, "unpricedRecords") + " unpriced"
      }
      return item(title, total, status + (pct.map { "   ·   " + $0.formatted(.number.precision(.fractionLength(0...1))) + "%" } ?? ""),
                  detail, fraction: pct.map { $0 / 100 })
    }
  }

  /// A subscription covers the whole month. Its API comparison can cover
  /// only a subset of the requests seen on that plan.
  func planEstimate(_ row:ObjectMap) -> String {
    let cost = dollars(row["estimatedUSD"])
    guard let count = row["records"] as? Int, count > 0,
          let priced = row["pricedRecords"] as? Int, (0...count).contains(priced) else { return cost }
    return cost + " · " + priced.formatted() + " of " + count.formatted() + " priced"
  }

  private func planRows(_ plans: [ObjectMap],at now:Int) -> [ObjectMap] {
    plans.map { row in
      let windows = row["windows"] as? [ObjectMap] ?? []
      let readings = windows.map { window -> String in
        let label = window["minutes"] as? Int == 300 ? "5h" : "7d"
        if let used = window["usedPct"] as? Double {
          return label + " " + used.formatted(.number.precision(.fractionLength(0...2))) + "% used"
        }
        return label + " " + (window["state"] as? String ?? "unknown")
      }
      let info = quantity(row, "records", "record") + "   ·   " + readings.joined(separator: "   ·   ")
      let detail = dollars(row["usdPerRecord"]) + " per record   ·   " + dollars(row["usdPerMillionTokens"]) +
        " per million tokens\n" + count(row,"availableAccounts") + " of " + count(row,"accounts") +
        " accounts enabled   ·   API equivalent " + planEstimate(row)
      let title = row["id"] as? String ?? "Plan"
      var entry = item(title,dollars(row["monthlyUSD"]),info,detail)
      entry["records"] = row["records"]
      let rendered = windows.map { window -> ObjectMap in
        let pace = FinancePlanPace.row(window,label:title,at:now)
        return pace.isEmpty ? window.filter { !["pace","paceDisplay"].contains($0.key) } : pace
      }
      entry["windows"] = rendered
      entry["pace"] = FinancePlanPace.summary(rendered)
      entry["planGuidance"] = row["planGuidance"]
      return entry
    }
  }

  func refreshPlans(_ panel:ObjectMap,plans:[ObjectMap],at now:Int) throws -> ObjectMap {
    let reload = EngineFailure("Plan settings changed. Reload Finance.")
    guard var sections = panel["sections"] as? [ObjectMap],
          let index = sections.firstIndex(where:{ $0["title"] as? String == "Plans" }),
          var existing = sections[index]["rows"] as? [ObjectMap], existing.count == plans.count else { throw reload }
    var updates = plans
    for i in plans.indices {
      guard let n = existing[i]["records"] as? Int else { throw reload }
      updates[i]["records"] = n
    }
    let rendered = planRows(updates,at:now)
    for i in existing.indices {
      guard existing[i]["title"] as? String == rendered[i]["title"] as? String,
            existing[i]["value"] as? String == rendered[i]["value"] as? String else { throw reload }
      for key in ["note","windows","pace","planGuidance"] { existing[i][key] = rendered[i][key] }
    }
    sections[index]["rows"] = existing
    var result = panel
    result["sections"] = sections
    return result
  }

  /// Format verified fields identically on local and managed Finance pages.
  func energyRows(_ local:ObjectMap,budgets:[ObjectMap]) -> [ObjectMap] {
    guard let plan = local["energyBudget"] as? ObjectMap else { return [] }
    var rows = [ObjectMap]()
    func number(_ value:Any?) -> String {
      guard let n = QuotaPolicy.number(value)?.doubleValue else { return "—" }
      return n > 0 && n < 0.000001 ? "<0.000001" : n.formatted(.number.precision(.fractionLength(0...6)))
    }
    func time(_ stamp:Any?) -> String? {
      guard let t = QuotaPolicy.number(stamp) as? Int, (1...253_402_300_799).contains(t) else { return nil }
      return dateAt(t).formatted(date:.abbreviated,time:.shortened)
    }
    func budget(_ data:ObjectMap,_ title:String,_ unit:String) -> ObjectMap {
      let energy = unit == "KWh"
      func formatted(_ value:Any?) -> String { energy ? number(value) + " kWh" : dollars(value) }
      let minimum = data["minimum"+unit]
      let used = minimum is NSNumber ? "≥ "+formatted(minimum) : formatted(data["used"+unit])
      let value = used + " / " + formatted(data["limit"+unit])
      let labels = ["below":"Below warning","near":"Near budget","reached":"Budget reached",
                    "projected":"Projected over budget","partial":"Incomplete coverage","unknown":"Usage unknown"]
      var notes = [labels[data["state"] as? String ?? ""] ?? "Unknown"]
      if plan["source"] as? String == "modeled-runtime" { notes.append("Estimated energy") }
      if let sampled = data["sampledKWh"] as? NSNumber {
        notes.append("Estimated " + number(sampled) + " kWh for sampled time")
      }
      if let at = time(data["exhaustsAt"]) { notes.append("May reach budget " + at) }
      if let remaining = data["remaining"+unit] as? NSNumber { notes.append(formatted(remaining) + " left") }
      var details = ["Budget through this date at an even pace " + formatted(data["allowanceToDate"+unit])]
      if let daily = data["dailyAllowance"+unit] as? NSNumber { details.append(formatted(daily) + " per day remaining") }
      if let projected = data["projected"+unit] as? NSNumber { details.append(formatted(projected) + " projected for the month") }
      if minimum is NSNumber { details.append("Measured minimum only. Remaining budget is unknown.") }
      var row = item(title,value,notes.joined(separator:" · "),details.joined(separator:" · "),
                     fraction:QuotaPolicy.number(data["usedPct"]).map { $0.doubleValue/100 })
      row["basis"] = energy ? "energy" : data["basis"]
      return row
    }
    if let modeled = local["modeledWh"] as? NSNumber {
      var notes = [number(local["modeledCoveragePct"])+"% of the elapsed month sampled"]
      if let cost = local["modeledElectricityUSD"] as? NSNumber { notes.append("Estimated " + dollars(cost)) }
      if local["modeledPartial"] as? Bool == true { notes.append("Incomplete coverage") }
      var detail = ["Estimated local runtime and helper share of machine power"]
      if let seconds = QuotaPolicy.number(local["modeledSeconds"]), let time = time(local["modeledAt"]) {
        detail.append(duration(Int(seconds.doubleValue)) + " sampled through " + time)
      }
      let sources = ["modeled":"Power model","battery":"Battery draw","device":"Device sensors",
                     "mixed":"Mixed sources","calibrated":"Calibrated power model"]
      if let name = sources[local["modeledSource"] as? String ?? ""] { detail.append(name) }
      if let source = local["energySource"] as? String, !["modeled-runtime","partial-runtime"].contains(source) {
        detail.append("Shown separately from the budget’s selected energy source")
      }
      rows.append(item("Estimated local AI energy",number(modeled)+" Wh",notes.joined(separator:" · "),
                       detail.joined(separator:" · ")))
    }
    if plan["limitKWh"] is NSNumber { rows.append(budget(plan,"Monthly energy budget","KWh")) }
    let status = plan["rateState"] as? String ?? "unknown"
    let reasons = ["closed-month":"Month complete","meter-only":"A single meter total cannot establish a rate",
                   "modeled":"A monthly runtime estimate cannot establish a recent request rate",
                   "partial":"Incomplete energy coverage",
                   "unknown":"No measured request energy","insufficient-history":"Needs three consecutive completed days with energy readings",
                   "idle":"No energy recorded on the measured days"]
    var notes = [reasons[status] ?? (count(plan,"rateDays") + " completed days with measured requests")]
    if let projected = plan["projectedKWh"] as? NSNumber { notes.append(number(projected) + " kWh projected this month") }
    var facts = [String]()
    if let date = time(plan["observedAt"]) { facts.append("Last measured request " + date) }
    if let start = time(plan["rateFrom"]), let end = time(plan["rateUntil"]) { facts.append(start + " to " + end) }
    facts.append("Only recorded request energy informs the rate. Gaps within a day can go unobserved.")
    let rate = plan["rateKWhPerDay"] is NSNumber ? number(plan["rateKWhPerDay"]) + " kWh/day" : "—"
    rows.append(item("Recent energy use",rate,notes.joined(separator:" · "),facts.joined(separator:" · ")))
    for row in budgets {
      switch row["basis"] as? String {
      case "electricity": rows.append(budget(row,"Electricity budget","USD"))
      case "local": rows.append(budget(row,"Operating budget","USD"))
      default: break
      }
    }
    return rows
  }

  private func localRows(_ local: ObjectMap,energyRows:[ObjectMap]) -> [ObjectMap] {
    var rows = [ObjectMap]()
    let energy = (local["kWh"] as? Double)?.formatted(.number.precision(.fractionLength(0...6))) ?? "—"
    let source = ["configured-month":"Monthly meter input", "recorded-requests":"Per-request measurements",
                  "partial-requests":"Partial request measurements",
                  "modeled-runtime":"Estimated runtime energy","partial-runtime":"Incomplete runtime estimate",
                  "unknown":"Energy unavailable"][local["energySource"] as? String ?? "unknown"] ?? "Unknown"
    let note = source + "   ·   " + count(local,"energyRecords") + " of " + count(local,"energyObservations") + " with energy"
    var detail = "Electricity " + dollars(local["usdPerKWh"]) + " per kWh."
    if let wh = local["recordedWh"] as? Double {
      detail += " Recorded requests account for " + wh.formatted() + " Wh."
    }
    if local["incompleteHistory"] as? Bool == true {
      detail += " History is incomplete. API comparisons cover retained requests only."
    }
    rows.append(item("Energy", energy + " kWh", note, detail))
    rows.append(contentsOf:energyRows)
    for row in local["alternatives"] as? [ObjectMap] ?? [] {
      let basis = row["basis"] as? String == "built-in-list" ? "Built-in list" : "Effective catalog"
      let hint = "API minus local " + dollars(row["differenceUSD"]) + "   ·   " + basis
      let details = components(row) + "\n" + count(row,"pricedRecords") + " of " + count(local,"records") + " priced"
      rows.append(item(row["model"] as? String ?? "Alternative", dollars(row["estimatedUSD"]), hint, details))
    }
    return rows
  }
}
