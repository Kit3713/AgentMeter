import Foundation

/// Cache-only quota query. A normal report has one consistent dashboard cutoff.
/// --latest can also include receipts delivered since that snapshot.
enum QuotaCommand {
  static let help = """
    agentmeter quotas [--account KEY|LABEL] [--window 5h|7d] [--latest] [--json]
      Read local provider windows. No process or network checks run.
      By default use one current dashboard snapshot. Without a current snapshot,
      read recent indexed limits and status-line receipts. --latest includes those
      independent readings even when a dashboard snapshot is current.
      A missing or expired window has no percentage. Use observed and reset (Unix
      seconds) to judge freshness. Only explicit weekly plan evidence can show
      no 5h cap. Usage in the last 300 complete minutes is a separate measurement.
    """

  static func run(_ args: [String], now: Int) throws -> ObjectMap {
    var options = [String: String](), it = args.makeIterator()
    while let key = it.next() {
      guard options[key] == nil else { throw EngineFailure(help) }
      if key == "--json" || key == "--latest" { options[key] = ""; continue }
      guard ["--account", "--window"].contains(key), let value = it.next(),
            !value.hasPrefix("--"), !value.isEmpty else { throw EngineFailure(help) }
      options[key] = value
    }
    var profiles = sources.indices.filter(QuotaPolicy.supported)
    if let account = options["--account"] {
      guard let index = QuotaPolicy.index(account), QuotaPolicy.supported(index) else {
        throw EngineFailure("Unknown quota profile. Use one enabled account key.")
      }
      profiles = [index]
    }
    var windows = QuotaPolicy.windows
    if let name = options["--window"] {
      guard name == "5h" || name == "7d" else { throw EngineFailure(help) }
      windows = [name == "5h" ? 300 : 10080]
    }

    let cached = ExecutionSnapshot.read(Meter.self, cache)
    let snapshot = cached.flatMap { $0.matchesProfiles ? $0 : nil }
    let status = ExecutionSnapshot.state(snapshot?.updated, now: now)
    let active = status == "fresh" ? snapshot : nil
    let latest = options["--latest"] != nil || active == nil
    var values = active?.limits ?? []
    var warnings = active?.problems ?? []
    var indexed = false
    if latest {
      for index in profiles where sources[index].kind == 1 {
        values += QuotaBridge.receipts(index, now: now)
      }
      if let db = try? Archive(resolveSessions:false) {
        do {
          values += try db.quotaSamples(now-1800, now+6)
          indexed = true
        } catch { warnings.append("Could not read indexed plan windows.") }
      }
    }
    if cached != nil && snapshot == nil {
      warnings.append("Ignoring a snapshot from another profile configuration.")
    }
    guard snapshot != nil || indexed || !values.isEmpty else {
      throw EngineFailure("No quota information yet. Start a collector or run agentmeter index update.", 2)
    }
    let observed = QuotaPolicy.latest(values, now:now, allowStale:true)
    var rows = [ObjectMap]()
    for p in profiles {
      let weekly = observed[QuotaBridge.key(p,10080)]
      for minutes in windows {
        let sample = observed[QuotaBridge.key(p,minutes)]
        let stale = active == nil && snapshot != nil && sample == nil
        let fallback = stale ? snapshot?.limit(p,minutes) : nil
        var row: ObjectMap = [
          "account":keys[p], "provider":providers[p], "minutes":minutes,
          "state":stale ? "stale snapshot" : sample?.state(now) ?? "not reported"
        ]
        let family = ["Codex","Claude","Antigravity","Antigravity"][sources[p].kind]
        row["checked"] = active?.checks?[p < 4 ? family : keys[p]]
        if minutes == 300, let counts = active?.fiveHourTokens, counts.indices.contains(p) {
          row["last300CompleteMinutesTokens"] = counts[p].total
        }
        if minutes == 300, let tier = QuotaPolicy.noFiveHourCap(p, five:sample, week:weekly, now:now) {
          row["state"] = "no 5h cap"
          row["plan"] = tier
          row["observed"] = weekly?.time
          row["source"] = weekly?.origin
        } else if let value = sample ?? fallback, QuotaPolicy.valid(value) {
          row["observed"] = value.time
          row["reset"] = value.reset
          row["source"] = value.origin
          if !stale && value.valid(now) {
            row["usedPct"] = value.used
            row["remainingPct"] = value.leftPct
          }
        }
        rows.append(row)
      }
    }
    let fresh = observed.values.filter { $0.valid(now) }.map(\.time).max()
    let asOf = max(active?.updated ?? 0, fresh ?? 0)
    return ["schema":1, "asOf":asOf > 0 ? asOf as Any : snapshot?.updated as Any? ?? NSNull(),
            "stale":active == nil && fresh == nil && snapshot != nil,
            "snapshot":status, "windows":rows, "warnings":warnings]
  }

  static func table(_ result: ObjectMap) -> String {
    let rows = result["windows"] as? [ObjectMap] ?? []
    return rows.map { row in
      let window = row["minutes"] as? Int == 300 ? "5h" : "7d"
      let identity = (row["provider"] as? String ?? "Unknown") + " " + window
      var value = row["state"] as? String ?? "not reported"
      if let plan = row["plan"] as? String { value = plan + " · Unlimited" }
      if let used = row["usedPct"] as? Double, let remaining = row["remainingPct"] as? Double {
        value = used.formatted(.number.precision(.fractionLength(0...2))) + "% used · " +
          remaining.formatted(.number.precision(.fractionLength(0...2))) + "% left"
        if let reset = row["reset"] as? Int { value += " · resets in " + duration(reset-epoch()) }
      }
      if let source = row["source"] as? String, let at = row["observed"] as? Int {
        value += " · " + source + " " + duration(epoch()-at) + " ago"
      }
      return identity + " " + value
    }.joined(separator:"\n")
  }
}
