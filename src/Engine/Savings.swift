import Foundation
import AgentMeterCore

/// Offline list-price scenarios for the same local workload. These are
/// intentionally independent of a user's paid API overrides and billing.
struct ClaudePrice {
  let name: String, input: Double, cached: Double, output: Double
  let inputMultiplier: Double, outputMultiplier: Double
  static let checked = "2026-12-23"
  static let page = "https://platform.claude.com/docs/en/about-claude/pricing"

  // The long-prompt subset is part of the v1 report contract.
  static let threshold = 100_000
  static let list: [ClaudePrice] = [
    ("Claude Opus 5.6","claude-opus-5-6"), ("Claude Sonnet 5.6","claude-sonnet-5-6"),
    ("Claude Haiku 5.5","claude-haiku-5-5")
  ].compactMap { name, key in
    let r = am_find_rate(key)
    guard r.model != nil, r.threshold == 0 || r.threshold == threshold else { return nil }
    return ClaudePrice(name: name, input: r.input, cached: r.read, output: r.output,
                       inputMultiplier: r.longInput, outputMultiplier: r.longOutput)
  }

  fileprivate func quote(_ c: Counts, long: Counts) -> APICost {
    func component(_ tokens: Int, _ higher: Int, _ rate: Double, _ multiplier: Double) -> Double {
      (Double(tokens) + Double(higher) * (multiplier - 1)) * rate / 1e6
    }
    return APICost(input: component(c.fresh, long.fresh, input, inputMultiplier),
                   cached: component(c.cached, long.cached, cached, inputMultiplier),
                   output: component(c.output, long.output, output, outputMultiplier))
  }
  func cost(_ c: Counts) -> Double { quote(c, long: Counts()).total }
  func estimate(_ period: Savings.Period) -> Double { quote(period.counts, long: period.longCounts).total }
  func components(_ period: Savings.Period) -> [String: Double] {
    let value = quote(period.counts, long: period.longCounts)
    return ["input":value.input, "cached":value.cached, "output":value.output]
  }
  func breakdown(_ p: Savings.Period) -> String {
    let value = quote(p.counts, long: p.longCounts)
    return String(format:"USD · Input %.6f · Cache reads %.6f · Output %.6f", value.input, value.cached, value.output)
  }
  static func dollars(_ value: Double) -> String { APICost.usd(value) }
  static func widgetDollars(_ value: Double) -> String {
    value >= 100 ? String(format: "$%.0f", value) : dollars(value)
  }
  var numeric: ObjectMap {
    ["model":name, "input":input, "cached":cached, "output":output,
     "threshold":inputMultiplier > 1 || outputMultiplier > 1 ? Self.threshold : 0,
     "inputMultiplier":inputMultiplier, "outputMultiplier":outputMultiplier]
  }
}

struct Savings {
  struct Period: Identifiable {
    let id: String
    var counts = Counts(), longCounts = Counts()
    var records = 0, longRecords = 0
    var numeric: [String:Int] {
      ["input":counts.fresh, "cached":counts.cached, "output":counts.output, "records":records,
       "longInput":longCounts.fresh, "longCached":longCounts.cached,
       "longOutput":longCounts.output, "longPrompts":longRecords]
    }
    mutating func add(_ part: Period) {
      counts += part.counts
      longCounts += part.longCounts
      records += part.records
      longRecords += part.longRecords
    }

    func comparison(display: Bool) -> ObjectMap {
      var row: ObjectMap = numeric
      row["period"] = id
      row["total"] = counts.total
      var costs = [String:Double](), parts = [String:[String:Double]]()
      for price in ClaudePrice.list {
        let quote = price.quote(counts, long: longCounts)
        parts[price.name] = ["input":quote.input, "cached":quote.cached, "output":quote.output]
        costs[price.name] = quote.total
      }
      row["cost"] = costs
      row["components"] = parts
      if display {
        row["labels"] = costs.mapValues(ClaudePrice.dollars)
      }
      return row
    }
  }

  var periods = ["Today", "7 days", "All recorded"].map { Period(id:$0) }
  var first: Int?
  static var indices: [Int] { sources.indices.filter { sources[$0].enabled && sources[$0].kind == 6 } }

  /// Fetch the rolling view and widget calendar from one disjoint range query.
  /// On a month boundary Monday and the first can occur in either order.
  static func views(_ db: Archive, _ now: Int, _ indices: [Int] = Savings.indices,
                    timeZone: TimeZone = .current) throws -> (rolling: Savings, calendar: Savings) {
    var cal = Calendar(identifier: .iso8601)
    cal.timeZone = timeZone
    let date = dateAt(now)
    let day = cal.startOfDay(for: date)
    guard let start = cal.date(byAdding: .day, value: -6, to: day),
          let monday = cal.dateInterval(of: .weekOfYear, for: date)?.start,
          let first = cal.dateInterval(of: .month, for: date)?.start else { throw Archive.Failure.database }
    let boundaries = [stamp(day), stamp(start), stamp(monday), stamp(first), 0]
    var totals = ["Today","7 days","Week","Month","All"].map { Period(id:$0) }
    var earliest: Int?
    try db.costBuckets(indices, boundaries: boundaries, now: now, threshold: ClaudePrice.threshold) { part, at in
      earliest = min(earliest ?? at, at)
      for i in boundaries.indices where at >= boundaries[i] { totals[i].add(part) }
    }
    var rolling = Savings(), widget = Savings()
    rolling.periods[0] = totals[0]
    rolling.periods[1] = totals[1]
    rolling.periods[2] = Period(id: "All recorded", counts: totals[4].counts, longCounts: totals[4].longCounts,
                                records: totals[4].records, longRecords: totals[4].longRecords)
    widget.periods = [totals[0], totals[2], totals[3], totals[4]]
    rolling.first = earliest
    widget.first = earliest
    return (rolling, widget)
  }
  static func calendar(_ db: Archive, _ now: Int, _ indices: [Int] = Savings.indices) throws -> Savings {
    try views(db, now, indices).calendar
  }
  static func load(_ db: Archive, _ now: Int, _ indices: [Int] = Savings.indices) throws -> Savings {
    try views(db, now, indices).rolling
  }

  static let assumptions = "One record per prompt. Haiku rates are 5× above 100,000 input tokens including cache reads. Cache writes use standard input rates."
  var numeric: [[String: Int]] { periods.map(\.numeric) }
  var widget: ObjectMap {
    let rows = ClaudePrice.list.map { price -> ObjectMap in
      ["model":price.name.replacingOccurrences(of: "Claude ", with: ""),
       "labels":periods.map { ClaudePrice.widgetDollars(price.estimate($0)) }]
    }
    return ["periods":periods.map { $0.id }, "totals":periods.map { $0.counts.total }, "rows":rows]
  }

  var comparison: ObjectMap { comparison(display: false) }
  func comparison(display: Bool) -> ObjectMap {
    ["currency":"USD", "pricesChecked":ClaudePrice.checked, "first":first as Any? ?? NSNull(),
     "estimate":true, "basis":"Claude API list prices", "assumptions":Self.assumptions,
     "periods":periods.map { $0.comparison(display: display) }, "ratesPerMillion":ClaudePrice.list.map(\.numeric)]
  }
}

extension Savings {
  /// The phone and desktop receive aggregate counts only. Every long-prompt
  /// counter is a subset and each period contains the previous period.
  init?(reported: [[String:Int]]) {
    self.init()
    guard reported.count == periods.count else { return nil }
    let fields = ["input","cached","output","records","longInput","longCached","longOutput","longPrompts"]
    for (i, row) in reported.enumerated() {
      guard row.count == fields.count else { return nil }
      for (j, key) in fields.enumerated() {
        guard let n = row[key], (0...1_000_000_000_000_000).contains(n),
              j < 4 || n <= row[fields[j-4], default:0],
              i == 0 || n >= reported[i-1][key, default:0] else { return nil }
      }
      periods[i].counts = Counts(fresh:row["input"]!, cached:row["cached"]!, output:row["output"]!)
      periods[i].longCounts = Counts(fresh:row["longInput"]!, cached:row["longCached"]!, output:row["longOutput"]!)
      periods[i].records = row["records"]!
      periods[i].longRecords = row["longPrompts"]!
    }
  }
}

enum SavingsCommand {
  static let help = """
  agentmeter savings [--fleet | --cached | --scan] [--json]
  Compare enabled local usage with separate Claude list prices for today, seven days and all history.
  With no fresh dashboard, refresh the local index incrementally for up to one second.
  --cached reads the existing archive only. --scan completes the local import without a time budget.
  --fleet reads fresh remote reports from the local cache. It never contacts a machine.
  These scenarios exclude subscription fees, electricity and hardware. See agentmeter finance.
  """

  static func run(_ args: [String], now: Int) throws -> ObjectMap {
    let options = args.filter { $0 != "--json" }
    guard args.count - options.count <= 1, options.count <= 1,
          options.allSatisfy({ ["--fleet", "--cached", "--scan"].contains($0) }) else { throw EngineFailure(help) }
    if options == ["--fleet"] {
      let inventory = MachineReport.combined(MachineReport.folder, now: now)
      let (remote, reporting, hosts) = MachineReport.comparison(inventory.items, now)
      guard reporting > 0 else { throw EngineFailure("No fresh hosts reported local savings.", 2) }
      var result = remote.comparison
      result["reporting"] = reporting
      result["hosts"] = hosts
      result["partial"] = inventory.unavailable || inventory.ignored > 0 || reporting < hosts
      return result
    }

    let indices = Savings.indices
    guard !indices.isEmpty else { throw EngineFailure("No local usage log connected. See Local AI in AgentMeter.", 2) }
    do {
      var partial = false
      if options != ["--cached"] {
        let dashboard = ExecutionSnapshot.read(Meter.self, cache)
        let recent = dashboard?.matchesProfiles == true && ExecutionSnapshot.state(dashboard?.updated, now: now) == "fresh"
        if options == ["--scan"] || !recent {
          let update = try UsageIndex.update(now: now, budgetMS: options == ["--scan"] ? 0 : 1_000, localOnly: true)
          partial = update.partial
        }
      }
      let db = try Archive(resolveSessions: false)
      return try db.withSnapshot {
        let comparison = try Savings.load(db, now, indices)
        guard comparison.first != nil else {
          throw EngineFailure(partial ? "Local import incomplete. Run agentmeter savings --scan." :
                              "No local usage records yet. Check Local AI in AgentMeter.", 2)
        }
        var result = comparison.comparison
        let status = try db.settings()
        result["partial"] = partial || status["partial"] == 1
        return result
      }
    } catch let failure as EngineFailure { throw failure }
    catch { throw EngineFailure("Usage index unavailable. Check agentmeter index status.", 2) }
  }

  static func table(_ report: ObjectMap) -> String {
    guard let periods = report["periods"] as? [ObjectMap] else { return "" }
    var lines = [String]()
    if let reporting = report["reporting"] as? Int, let hosts = report["hosts"] as? Int {
      lines.append("Local usage from \(reporting) of \(hosts) live hosts")
    }
    if report["partial"] as? Bool == true { lines.append("Partial coverage") }
    func row(_ title: String, _ cell: (ObjectMap) -> String) {
      lines.append(([title] + periods.map(cell)).joined(separator: "\t"))
    }
    row("Est. USD at API rates") { $0["period"] as? String ?? "—" }
    for price in ClaudePrice.list {
      row(price.name) { ($0["cost"] as? [String:Double])?[price.name].map(ClaudePrice.dollars) ?? "—" }
    }
    for (title,key) in [("Fresh input","input"), ("Cache reads","cached"), ("Output","output"),
                        ("Tokens","total"), ("Requests","records"), ("Long prompts","longPrompts")] {
      row(title) { ($0[key] as? Int).map { String($0) } ?? "—" }
    }
    lines.append("Prices checked \(ClaudePrice.checked). Excludes electricity and hardware. " + Savings.assumptions)
    return lines.joined(separator: "\n")
  }
}
