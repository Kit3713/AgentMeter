import Foundation

/// Cache-only quota query. A normal report has one consistent dashboard cutoff.
/// --latest can also include receipts delivered since that snapshot.
enum QuotaCommand {
  static let help = """
    agentmeter quotas [--account KEY|LABEL] [--window 5h|7d] [--latest] [--explain] [--json]
      Read local provider windows. No process or network checks run.
      By default use one current dashboard snapshot. Without a current snapshot,
      read recent indexed limits and status-line receipts. --latest includes those
      independent readings even when a dashboard snapshot is current.
      A missing or expired window has no percentage. Use observed and reset (Unix
      seconds) to judge freshness. Only explicit weekly plan evidence can show
      no 5h cap. Usage in the last 300 complete minutes is a separate measurement.
      Pace uses recorded percentages for this account and reset cycle. A rate
      needs at least 15 minutes of comparable readings. A labeled early estimate
      can appear sooner with a comparable pair. remainingSeconds is
      measured from pace.asOf. A reset-first estimate would outlast the window.
      Omit --window to see the first constraint on each individual account.
      With repeated observations, pace.pattern compares the same weekday and
      hour over the last 12 weeks. Recent pace stays visible for comparison.
      Neither estimate anticipates an unexpected refill or a changed reset.
      --explain compares the change with local responses after the first reading
      through the last one. Anonymous rankings cannot establish quota charges.
      Add --account KEY for up to 84 days of measured allowance changes and
      weekday averages, plus the forecast, hourly habits and replay error.
      Use --window 5h or 7d to choose one allowance.
    """

  static func run(_ args: [String], now: Int) throws -> ObjectMap {
    var options = [String: String](), it = args.makeIterator()
    while let key = it.next() {
      guard options[key] == nil else { throw EngineFailure(help) }
      if ["--json","--latest","--explain"].contains(key) { options[key] = ""; continue }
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

    let explain = options["--explain"] != nil
    let days = explain && options["--account"] != nil && profiles.count == 1
    let read = QuotaReadings(profiles,now:now,latest:options["--latest"] != nil,explaining:explain)
    let snapshot = read.snapshot, active = read.active
    guard days || snapshot != nil || read.indexed || !read.values.isEmpty else {
      throw EngineFailure("No quota information yet. Start a collector or run agentmeter index update.", 2)
    }
    let observed = read.values
    var rows = [ObjectMap](), plans = [ObjectMap]()
    for p in profiles {
      let first = rows.count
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
            row["validUntil"] = value.quotaDeadline
            if let pace = read.pace(value,at:now) {
              row["pace"] = pace.json
              row["paceDisplay"] = pace.display(at:now)
              row["sustainablePointsPerHour"] = pace.sustainablePointsPerHour
            }
          }
        }
        rows.append(row)
      }
      if windows.count == 2, var plan = QuotaGuidance.plan(Array(rows[first...]),at:now) {
        plan["account"] = keys[p]
        plan["provider"] = providers[p]
        plans.append(plan)
      }
    }
    if explain { QuotaExplanation.attach(&rows,at:now,readings:read) }
    let fresh = observed.values.filter { $0.valid(now) }.map(\.time).max()
    let asOf = max(active?.updated ?? 0, fresh ?? 0)
    var result:ObjectMap = ["schema":1, "asOf":asOf > 0 ? asOf as Any : snapshot?.updated as Any? ?? NSNull(),
                            "stale":active == nil && fresh == nil && snapshot != nil,
                            "snapshot":read.status, "windows":rows, "warnings":read.warnings]
    if windows.count == 2 { result["plans"] = plans }
    if days, let provider = profiles.first {
      result["days"] = QuotaDays.selected(provider,windows:rows,preferred:plans.first?["minutes"] as? Int,
                                           at:now,readings:read)
    }
    return result
  }

  static func table(_ result: ObjectMap) -> String {
    let rows = result["windows"] as? [ObjectMap] ?? []
    let plans = result["plans"] as? [ObjectMap] ?? []
    var output = rows.map { row in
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
      if let display = row["paceDisplay"] as? ObjectMap, let title = display["title"] as? String,
         let detail = display["detail"] as? String {
        if let pattern = display["pattern"] as? ObjectMap, let personal = pattern["title"] as? String,
           let note = pattern["detail"] as? String, let evidence = pattern["evidence"] as? String {
          value += " · " + personal + " · " + note + " · " + evidence + " · Recent pace"
        }
        value += " · " + title + " · " + detail
        if let budget = display["budget"] as? String { value += " · " + budget }
      }
      var lines = [String]()
      if window == "5h", let key = row["account"] as? String,
         let plan = plans.first(where:{ $0["account"] as? String == key }),
         let title = plan["title"] as? String, let detail = plan["detail"] as? String {
        lines.append("\(key) · \(title) · \(detail)")
      }
      lines.append(identity + " " + value)
      if let explanation = row["explanationDisplay"] as? ObjectMap,
         let title = explanation["title"] as? String, let detail = explanation["detail"] as? String {
        lines.append("  " + title)
        lines += (explanation["rows"] as? [String] ?? []).map { "  " + $0 }
        lines.append("  " + detail)
      }
      return lines.joined(separator:"\n")
    }.joined(separator:"\n")
    if let history = result["days"] as? ObjectMap, let title = history["title"] as? String,
       let detail = history["detail"] as? String {
      output += "\n\n" + title + "\n" + detail
      if let outlook = history["forecast"] as? ObjectMap {
        for key in ["title","detail","trend","accuracy","method"] {
          if let line = outlook[key] as? String { output += "\n" + line }
        }
        for (key,heading) in [("days","Daily outlook"),("hours","Usual hours"),("checks","Forecast check")] {
          guard let rows = outlook[key] as? [ObjectMap],!rows.isEmpty else { continue }
          output += "\n" + heading
          for row in rows {
            if let date = row["label"] as? String,let value = row["value"] as? String,
               let evidence = row["detail"] as? String { output += "\n  " + date + " · " + value + " · " + evidence }
          }
        }
      }
      for (key,heading) in [("weekdays","Weekday averages"),("dates","Daily changes")] {
        output += "\n" + heading
        for row in history[key] as? [ObjectMap] ?? [] {
          guard let name = row["label"] as? String, let value = row["value"] as? String,
                let note = row["detail"] as? String else { continue }
          output += "\n  \(name) · \(value) · \(note)"
        }
      }
    }
    return output
  }
}
