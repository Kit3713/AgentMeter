import Foundation

extension AnalyticsReport {
  typealias FleetHosts = (Int, Int, Int) throws -> [FleetTimeline.Host]
  typealias FleetUsage = (String, Int, Int) throws -> [FleetTimeline.Usage]

  /// No SSH or model calls. Resource samples and synchronized request totals
  /// have different denominators. The latter never come from cumulative snapshots.
  func readFleet(now: Int,
                 hosts: FleetHosts = { try FleetTimeline.hosts(now: $0, since: $1, until: $2) },
                 usage: FleetUsage = { try FleetTimeline.usage(key: $0, since: $1, until: $2) }) throws {
    let selection = query.filters["--machine"]?.lowercased()
    let metricIndex = AnalyticsQuery.hostMetrics.firstIndex(of: query.metric).map { $0 + 1 }
    for period in periods {
      let end = period.interval.upperBound
      let start = max(period.interval.lowerBound, now - FleetTimeline.retention)
      if start > period.interval.lowerBound { period.warnings.append("Part of this period precedes Fleet retention.") }
      guard end > start else {
        period.coverage = ["hosts": 0, "reporting": 0, "retentionSeconds": FleetTimeline.retention]
        continue
      }
      // For usage only the inventory is needed. Avoid reading the entire
      // resource timeline before querying synchronized token minutes.
      let inventory = try query.hostMetric ? hosts(now, start, end) : hosts(now, now, now + 1)
      let exact = selection.map { id in inventory.contains { $0.key == id } } ?? false
      var known = Set<String>()
      var states = [String: Int]()
      var eligible = [FleetTimeline.Host]()
      for host in inventory {
        if let selection, (exact ? host.key : host.id.lowercased()) != selection { continue }
        guard known.insert(host.key).inserted else { continue }
        if query.group == "machine" {
          period.include(.named("machine", host.key, display: host.id))
          period.hostStates[host.key] = host.state
        }
        states[host.state, default: 0] += 1
        if !["revoked", "clock-skew"].contains(host.state) { eligible.append(host) }
      }
      if selection != nil && known.count != 1 {
        throw EngineFailure("No unique matching machine in the local Fleet cache.", 2)
      }
      let reporting: Int
      if let metricIndex {
        reporting = try readSamples(period, hosts: eligible, field: metricIndex, window: start..<end) { lower, upper in
          try hosts(now, lower, upper)
        }
        if query.metric == "write-bps" {
          period.warnings.append("Process writes on Windows can include network and device transfers.")
        }
      } else {
        reporting = try readUsage(period, hosts: eligible, window: start..<end, usage: usage)
        period.warnings.append("Only opted-in, synchronized usage for complete minutes is included.")
        if query.metric == "cached" {
          period.warnings.append("Synced cache totals count recorded reads. Per-request cache coverage is unavailable.")
        }
      }
      try period.checkLimit()
      if reporting < known.count {
        period.warnings.append("Some machines have no matching measurements. Missing readings are excluded.")
      }
      period.coverage = [
        "hosts": known.count, "reporting": reporting, "states": states,
        "retentionSeconds": FleetTimeline.retention,
        "basis": query.hostMetric ? "mean of measured host-minute samples" : "synced usage in complete minutes"
      ]
    }
  }

  private func readSamples(_ period: AnalyticsPeriod, hosts: [FleetTimeline.Host], field: Int, window: Range<Int>,
                           slice: (Int, Int) throws -> [FleetTimeline.Host]) throws -> Int {
    var reporting = Set<String>()
    let scale = field == 1 || field == 4 ? 10.0 : 1.0
    func consume(_ series: FleetTimeline.Host, within range: Range<Int>) throws {
      guard !series.truncated else { throw EngineFailure("Narrow the Fleet history interval.", 2) }
      let key = query.group == "machine" ? AnalyticsKey.named("machine", series.key, display: series.id) :
        AnalyticsKey(id: "all", label: "All")
      let before = period.contributions
      for point in series.history where point.count == 5 && range.contains(point[0]) {
        let value = point[field]
        let measured = value < 0 ? nil : Double(value) / scale
        period.add(AnalyticsPoint(at: point[0], resource: measured, partial: series.partial), key: key)
      }
      if period.contributions > before { reporting.insert(series.key) }
    }
    let dense = Set(hosts.filter(\.truncated).map(\.key))
    for host in hosts where !host.truncated { try consume(host, within: window) }
    if dense.isEmpty { return reporting.count }

    // A large controller caps the combined response. Re-read whole-minute
    // slices once per interval, irrespective of how many hosts were truncated.
    var cursor = window.lowerBound
    while cursor < window.upperBound {
      let next = min(window.upperBound, cursor / 60 * 60 + 2 * 86_400)
      var remaining = dense
      for host in try slice(cursor, next) where !["revoked", "clock-skew"].contains(host.state) {
        if remaining.remove(host.key) != nil { try consume(host, within: cursor..<next) }
      }
      guard remaining.isEmpty else { throw EngineFailure("The Fleet selection changed. Refresh the view.", 2) }
      cursor = next
    }
    return reporting.count
  }

  private func readUsage(_ period: AnalyticsPeriod, hosts: [FleetTimeline.Host], window: Range<Int>,
                         usage: FleetUsage) throws -> Int {
    let filters = query.filters
    let provider = filters["--provider"]?.lowercased()
    let family = provider.map { ["local": "local ai", "claude code": "claude"][$0] ?? $0 }
    var reporting = 0
    for host in hosts {
      let before = period.contributions
      for sample in try usage(host.key, window.lowerBound, window.upperBound) {
        guard sample.valid, sample.minute >= window.lowerBound, sample.minute + 60 <= window.upperBound else { continue }
        if let family, sample.provider.lowercased() != family { continue }
        if let account = filters["--account"], sample.account != account { continue }
        if filters["--unassigned-account"] != nil && sample.account != nil { continue }
        let c = Counts(fresh: sample.fresh, cached: sample.cached, output: sample.output)
        guard !period.tokenTotal.addingReportingOverflow(c.total).overflow else {
          throw EngineFailure("Narrow the Fleet interval. Its total exceeds the supported range.", 2)
        }
        let key: AnalyticsKey
        switch query.group {
        case "machine": key = .named("machine", host.key, display: host.id)
        case "provider": key = .named("provider", sample.provider, masked: false)
        case "account":
          if let account = sample.account {
            let label = [host.id, sample.provider, account].joined(separator: " · ")
            key = AnalyticsKey(id: host.key + "/" + sample.provider + "/" + account, label: label,
                               drill: ["--machine", host.key, "--provider", sample.provider, "--account", account],
                               masked: true)
          } else { key = .named("account", nil) }
        default: key = AnalyticsKey(id: "all", label: "All")
        }
        period.add(AnalyticsPoint(at: sample.minute, counts: c, records: sample.records, partial: sample.partial), key: key)
      }
      if period.contributions > before { reporting += 1 }
      try period.checkLimit()
    }
    return reporting
  }
}
