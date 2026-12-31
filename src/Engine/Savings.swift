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

  struct Views {
    let rolling: Savings
    let calendar: Savings
    let scannedFrom: Int
  }

  /// A dashboard can reuse all completed minutes. Re-read the open minute
  /// and later events, including events initially observed ahead of the clock.
  /// Backfill, archive replacement, retention, profile changes and midnight
  /// invalidate the prefix. No cache is persisted or shared between Qt readers.
  final class Reader: @unchecked Sendable {
    private struct Scope: Equatable {
      let archive: URL
      let profiles: [Int]
      let boundaries: [Int]
    }

    private struct Prefix {
      let scope: Scope
      let generation: Int
      let end: Int
      var first: Int?
      var periods = ["Today", "7 days", "Week", "Month", "All"].map { Period(id:$0) }

      mutating func add(_ part: Period, at time: Int) {
        first = min(first ?? time, time)
        for i in periods.indices where time >= scope.boundaries[i] { periods[i].add(part) }
      }

      func views(scannedFrom start: Int) -> Views {
        var rolling = Savings(), calendar = Savings()
        rolling.periods[0] = periods[0]
        rolling.periods[1] = periods[1]
        rolling.periods[2].add(periods[4])
        calendar.periods = [periods[0], periods[2], periods[3], periods[4]]
        rolling.first = first
        calendar.first = first
        return Views(rolling: rolling, calendar: calendar, scannedFrom: start)
      }
    }

    private let lock = NSLock()
    private var prefix: Prefix?

    func read(_ db: Archive, _ now: Int, _ indices: [Int] = Savings.indices,
              timeZone: TimeZone = .current) throws -> Views {
      var cal = Calendar(identifier: .iso8601)
      cal.timeZone = timeZone
      let date = dateAt(now)
      let day = cal.startOfDay(for: date)
      guard let start = cal.date(byAdding: .day, value: -6, to: day),
            let monday = cal.dateInterval(of: .weekOfYear, for: date)?.start,
            let first = cal.dateInterval(of: .month, for: date)?.start else { throw Archive.Failure.database }
      // Monday and the first of the month can occur in either order.
      let boundaries = [stamp(day), stamp(start), stamp(monday), stamp(first), 0]
      let scope = Scope(archive: db.url, profiles: indices.compactMap(db.profileID).sorted(), boundaries: boundaries)
      let minute = now - now % 60
      lock.lock()
      let prior = prefix
      lock.unlock()
      return try db.withSnapshot {
        let generation = try db.generation()
        var lower = 0
        var saved = Prefix(scope: scope, generation: generation, end: minute)
        if db.version >= 2, let prior, prior.scope == scope, prior.generation > 0,
           prior.end <= minute, try (db.dirtyStart(since: prior.generation) ?? Int.max) >= prior.end {
          lower = prior.end
          saved.periods = prior.periods
          saved.first = prior.first
        }
        var current: (Period, Int)?
        try db.costBuckets(indices, boundaries: boundaries + [minute], from: lower,
                           now: now, threshold: ClaudePrice.threshold) { part, at in
          if at < minute { saved.add(part, at: at) }
          else { current = (part, at) }
        }
        lock.lock()
        prefix = saved
        lock.unlock()
        if let (part, at) = current { saved.add(part, at: at) }
        return saved.views(scannedFrom: lower)
      }
    }
  }

  private static let nativeReader = Reader()
  static func views(_ db: Archive, _ now: Int, _ indices: [Int] = Savings.indices,
                    timeZone: TimeZone = .current) throws -> Views {
    let reusable = EngineContext.active == nil && db.url == Archive.file
    let reader = reusable ? nativeReader : Reader()
    return try reader.read(db, now, indices, timeZone: timeZone)
  }
  static func calendar(_ db: Archive, _ now: Int, _ indices: [Int] = Savings.indices) throws -> Savings {
    try views(db, now, indices).calendar
  }
  static func load(_ db: Archive, _ now: Int, _ indices: [Int] = Savings.indices) throws -> Savings {
    try views(db, now, indices).rolling
  }

  static let assumptions = "One record per prompt. Haiku rates are 5× above 100,000 input tokens including cache reads. Cache writes use standard input rates. " +
    "Current reports exclude marked remote requests. Older or unmarked records can include remote work."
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
  static let promptFields = ["input","cached","output","records","longInput","longCached","longOutput","longPrompts"]

  /// Each nested period adds a disjoint group of requests. Its long-prompt
  /// subset must be possible on its own. Test the input bound by division
  /// because multiplying a reported record count by 100,000 could overflow.
  static func validPeriods(_ rows:[[String:Int]],calendar:Bool = false) -> Bool {
    guard (1...(calendar ? 4 : 3)).contains(rows.count),
          rows.allSatisfy({ row in
            row.count == promptFields.count && promptFields.allSatisfy {
              (0...1_000_000_000_000_000).contains(row[$0] ?? -1)
            }
          }) else { return false }
    func contains(_ larger:[String:Int],_ smaller:[String:Int]) -> Bool {
      func delta(_ key:String) -> Int { larger[key,default:0] - smaller[key,default:0] }
      let long = delta("longPrompts"), regular = delta("records") - long
      let fresh = delta("longInput"), cached = delta("longCached"), output = delta("longOutput")
      guard long >= 0, regular >= 0, fresh >= 0, cached >= 0, output >= 0,
            fresh <= delta("input"), cached <= delta("cached"), output <= delta("output") else { return false }
      let largeInput = fresh + cached
      let smallInput = delta("input") + delta("cached") - largeInput
      let threshold = ClaudePrice.threshold
      return (long > 0 || (largeInput == 0 && output == 0)) &&
        (regular > 0 || (smallInput == 0 && output == delta("output"))) &&
        long <= largeInput/(threshold+1) && regular >= (smallInput+threshold-1)/threshold
    }
    guard contains(rows[0],[:]) else { return false }
    var ordered = rows
    // Both calendar windows end at the observation. Depending on the date,
    // Monday can precede or follow the first day of the month.
    if calendar, ordered.count >= 3, !contains(ordered[2],ordered[1]) { ordered.swapAt(1,2) }
    return zip(ordered.dropFirst(),ordered).allSatisfy { contains($0.0,$0.1) }
  }

  /// The phone and desktop receive aggregate counts only.
  init?(reported: [[String:Int]]) {
    self.init()
    guard reported.count == periods.count, Self.validPeriods(reported) else { return nil }
    for (i, row) in reported.enumerated() {
      periods[i].counts = Counts(fresh:row["input"]!, cached:row["cached"]!, output:row["output"]!)
      periods[i].longCounts = Counts(fresh:row["longInput"]!, cached:row["longCached"]!, output:row["longOutput"]!)
      periods[i].records = row["records"]!
      periods[i].longRecords = row["longPrompts"]!
    }
  }
}

enum SavingsCommand {
  static let help = """
  agentmeter savings [--fleet | --cached | --scan] [--calendar] [--json]
  Compare enabled local usage with separate Claude list prices for today, seven days and all history.
  With no fresh dashboard, refresh the local index incrementally for up to one second.
  --cached reads the existing archive only. --scan completes the local import without a time budget.
  --calendar uses local widget periods (today, Monday through now, month, all).
  --fleet reads fresh remote reports from the local cache. It never contacts a machine.
  These scenarios exclude subscription fees, electricity and hardware. See agentmeter finance.
  """

  static func run(_ args: [String], now: Int) throws -> ObjectMap {
    let calendar = args.contains("--calendar")
    let options = args.filter { $0 != "--json" && $0 != "--calendar" }
    guard Set(args).count == args.count, options.count <= 1, !(calendar && options.contains("--fleet")),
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
        let views = try Savings.views(db, now, indices)
        let comparison = calendar ? views.calendar : views.rolling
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
