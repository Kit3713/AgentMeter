import Foundation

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
    let cards = [
      item("API equivalent", dollars(totals["estimatedUSD"]), count(totals,"pricedRecords") + " priced"),
      item("Bills entered", dollars(observed["billedUSD"]), quantity(observed, "entries", "ledger entry", "ledger entries")),
      item("Monthly fees", dollars(subscriptions["monthlyUSD"]), planNote),
      item("Local costs", minimum.map { "≥ " + dollars($0) } ?? dollars(local["operatingUSD"]),
           minimum == nil ? "Power + hardware" : "Partial cost")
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
    let budgets = budgetRows(report)
    let accounts = planRows(plans)
    let alternatives = localRows(local)
    let impact = "Cache effect " + dollars(totals["cacheEffectUSD"]) + " compared with all-fresh input. A negative value means extra cost."
    let breakdown = section("Breakdown", components(totals) + "\n" + impact, usage)
    let limits = section("Budgets", budgets.isEmpty ? "Use the Finance menu to set an API budget or import monthly limits." :
      "Each budget covers a single cost basis. Unpriced records can make totals incomplete.", budgets)
    let recurring = section("Plans", accounts.isEmpty ? "Import a plan to see its monthly fee and quota readings." :
      "Each shared plan is counted once. Current quota readings come from the provider.", accounts)
    let scenarios = section("Local AI", "Power " + dollars(local["electricityUSD"]) + "   ·   Hardware " +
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
    let labels = ["api":"API equivalent", "billing":"Bills entered", "subscriptions":"Monthly fees", "local":"Local costs"]
    let states = ["reached":"Limit reached", "projected":"Projected over limit", "near":"Near limit",
                  "below":"Below warning", "partial":"Incomplete estimate", "unknown":"No amount available"]
    return (report["budgets"] as? [ObjectMap] ?? []).map { row in
      let title = (labels[row["basis"] as? String ?? ""] ?? "") + ((row["project"] as? String).map { " · " + $0 } ?? "")
      let minimum = row["minimumUSD"] as? Double
      let used = minimum.map { "≥ " + dollars($0) } ?? dollars(row["usedUSD"])
      let total = used + " / " + dollars(row["limitUSD"])
      let pct = row["usedPct"] as? Double
      let status = states[row["state"] as? String ?? ""] ?? "Unknown"
      var detail = "Warning threshold " + ((row["warnPct"] as? Double)?.formatted() ?? "—") + "%"
      if let lower = row["minimumPct"] as? Double {
        detail += "   ·   At least " + lower.formatted(.number.precision(.fractionLength(0...1))) +
          "% used. The full operating cost is unknown."
      } else if row["basis"] as? String == "api" {
        detail += "   ·   " + count(row, "unpricedRecords") + " unpriced"
      }
      return item(title, total, status + (pct.map { "   ·   " + $0.formatted(.number.precision(.fractionLength(0...1))) + "%" } ?? ""),
                  detail, fraction: pct.map { $0 / 100 })
    }
  }

  private func planRows(_ plans: [ObjectMap]) -> [ObjectMap] {
    plans.map { row in
      let readings = (row["windows"] as? [ObjectMap] ?? []).map { window -> String in
        let label = window["minutes"] as? Int == 300 ? "5h" : "7d"
        if let used = window["usedPct"] as? Double {
          return label + " " + used.formatted(.number.precision(.fractionLength(0...2))) + "% used"
        }
        return label + " " + (window["state"] as? String ?? "unknown")
      }
      let info = quantity(row, "records", "record") + "   ·   " + readings.joined(separator: "   ·   ")
      let detail = dollars(row["usdPerRecord"]) + " per record   ·   " + dollars(row["usdPerMillionTokens"]) +
        " per million tokens\n" + count(row,"availableAccounts") + " of " + count(row,"accounts") +
        " accounts enabled   ·   API equivalent " + dollars(row["estimatedUSD"])
      return item(row["id"] as? String ?? "Plan", dollars(row["monthlyUSD"]), info, detail)
    }
  }

  private func localRows(_ local: ObjectMap) -> [ObjectMap] {
    var rows = [ObjectMap]()
    let energy = (local["kWh"] as? Double)?.formatted(.number.precision(.fractionLength(0...6))) ?? "—"
    let source = ["configured-month":"Monthly meter input", "recorded-requests":"Per-request measurements",
                  "partial-requests":"Partial request measurements",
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
    for row in local["alternatives"] as? [ObjectMap] ?? [] {
      let basis = row["basis"] as? String == "built-in-list" ? "Built-in list" : "Effective catalog"
      let hint = "API minus local " + dollars(row["differenceUSD"]) + "   ·   " + basis
      let details = components(row) + "\n" + count(row,"pricedRecords") + " of " + count(local,"records") + " priced"
      rows.append(item(row["model"] as? String ?? "Alternative", dollars(row["estimatedUSD"]), hint, details))
    }
    return rows
  }
}
