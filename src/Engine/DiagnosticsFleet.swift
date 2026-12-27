import Foundation

/// Synchronized usage is a distinct, optional source. Never difference
/// cumulative "today" counters or infer zero traffic in a missing minute.
enum IncidentFleetUsage {
  private struct Total {
    var minutes = [Int: Set<String>]()
    var records = 0, uncached = 0
    var ambiguous = false
    var eligible: Bool { !ambiguous && minutes.count == IncidentPeriod.seconds / 60 }

    mutating func add(_ row: FleetTimeline.Usage) {
      guard !ambiguous, !row.partial, row.valid else { ambiguous = true; return }
      // A provider aggregate and its account breakdown can describe the
      // same traffic. Never add them, nor accept conflicting duplicates.
      let account = row.account ?? ""
      if let seen = minutes[row.minute], account.isEmpty || seen.contains("") || seen.contains(account) {
        ambiguous = true
        return
      }
      minutes[row.minute, default: []].insert(account)
      records += row.records
      uncached += row.fresh + row.output
    }
  }

  static func load(_ host: FleetTimeline.Host, into scan: inout IncidentScan) throws {
    guard host.state == "fresh", !host.partial, let machineID = host.machineID,
          FleetID.valid(machineID) else {
      scan.gaps.insert("Synchronized usage requires a fresh, identified host with complete reporting.")
      return
    }
    let period = IncidentPeriod(at: (scan.period.until / 60) * 60 - 1)
    let rows = try FleetTimeline.usage(key: machineID, since: period.baselineFrom, until: period.until,
                                       now: scan.period.at)
    evaluate(rows, host: host, period: period, into: &scan)
  }

  static func evaluate(_ rows: [FleetTimeline.Usage], host: FleetTimeline.Host, period: IncidentPeriod,
                       into scan: inout IncidentScan) {
    var groups = [String: [Int: Total]]()
    for row in rows {
      guard let index = period.index(row.minute) else { continue }
      groups[row.provider, default: [:]][index, default: Total()].add(row)
    }
    var eligible = 0
    for (provider, windows) in groups {
      guard let current = windows[0], current.eligible else { continue }
      let prior = windows.compactMap { index, total -> Double? in
        index > 0 && total.eligible ? Double(total.uncached) : nil
      }
      guard prior.count >= 4 else { continue }
      eligible += 1
      let evidence: [String: Any] = ["provider": provider, "completeMinutes": current.minutes.count,
                                    "baselineBasis": "median of complete 15-minute windows"]
      IncidentUsage.volume(scope: provider, value: Double(current.uncached), records: current.records,
                           earlier: prior, evidence: evidence, host: host, window: period, scan: &scan)
    }
    scan.coverage["synchronizedUsage"] = ["from": period.from, "until": period.until,
      "baselineFrom": period.baselineFrom, "rows": rows.count, "eligibleProviders": eligible]
    if eligible == 0 {
      scan.gaps.insert("Provider traffic requires 15 synchronized minutes and four complete earlier windows.")
    }
  }
}
