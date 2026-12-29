import Foundation

extension AnalyticsReport {
  typealias FleetHosts = (Int, Int, Int) throws -> [FleetTimeline.Host]
  typealias FleetUsage = (String, Int, Int) throws -> [FleetTimeline.Usage]
  typealias FleetDetails = (String, Int, Int) throws -> [FleetTimeline.DetailRow]

  /// No SSH or model calls. Resource samples and synchronized request totals
  /// have different denominators. The latter never come from cumulative snapshots.
  func readFleet(now: Int,
                 hosts: FleetHosts = { try FleetTimeline.hosts(now: $0, since: $1, until: $2) },
                 usage: FleetUsage? = nil, details: FleetDetails? = nil) throws {
    let selection = query.filters["--machine"]?.lowercased()
    let metricIndex = AnalyticsQuery.hostMetrics.firstIndex(of: query.metric).map { $0 + 1 }
    for period in periods {
      let end = period.interval.upperBound
      let start = max(period.interval.lowerBound, now - FleetTimeline.retention)
      if start > period.interval.lowerBound {
        period.warnings.append("Part of this period precedes Fleet retention.")
        period.scopePartial = period.interval.lowerBound != 0
      }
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
        period.coverResources(window:start..<end, hosts:eligible)
        if query.metric == "write-bps" {
          period.warnings.append("Process writes on Windows can include network and device transfers.")
        }
      } else {
        reporting = try readUsage(period, hosts: eligible, window: start..<end, now: now,
                                  usage: usage, details: details)
        period.warnings.append("Only complete synchronized minutes are included. Empty intervals can reflect gaps in sync.")
        if query.metric == "cached" {
          period.warnings.append("Synced cache totals count recorded reads. Per-request cache coverage is unavailable.")
        }
      }
      try period.checkLimit()
      if reporting < known.count {
        period.warnings.append("Some machines have no matching measurements. Missing readings are excluded.")
      }
      period.coverage.merge([
        "hosts": known.count, "reporting": reporting, "states": states,
        "retentionSeconds": FleetTimeline.retention,
        "basis": query.hostMetric ? "mean of measured host-minute samples" : "synced usage in complete minutes"
      ]) { _, new in new }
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
        let minute = point[0] / 60 * 60
        let edge = minute < window.lowerBound || minute + 60 > window.upperBound
        period.add(AnalyticsPoint(at: point[0], resource: measured, partial: series.partial, edge: edge), key: key)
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
                         now: Int, usage: FleetUsage?, details: FleetDetails?) throws -> Int {
    let filters = query.filters
    let provider = filters["--provider"]?.lowercased()
    let family = provider.map { ["local": "local ai", "claude code": "claude"][$0] ?? $0 }
    var reporting = 0, coverage = UsageCoverage()
    for host in hosts {
      let before = period.contributions
      func consume(_ sample: FleetTimeline.Usage, _ row: FleetTimeline.DetailRow? = nil) throws {
        guard sample.valid, sample.minute >= window.lowerBound, sample.minute + 60 <= window.upperBound,
              period.matchesClock(sample.minute) else { return }
        if let family, sample.provider.lowercased() != family { return }
        if let account = filters["--account"], sample.account != account {
          if sample.account == nil { coverage.unlinkedExcluded += sample.records }
          return
        }
        if filters["--unassigned-account"] != nil && sample.account != nil { return }
        let dimensions = (row?.expiresAt ?? 0) > now && row?.detail?.valid == true ? row?.detail : nil
        coverage.observe(sample, dimensions, host: host, query: query)
        if query.fleetDetails {
          guard coverage.matches(dimensions, query: query) else { return }
          if dimensions != nil, let expiry = row?.expiresAt {
            period.detailExpiresAt = min(period.detailExpiresAt ?? expiry, expiry)
          }
        }
        let c = Counts(fresh: sample.fresh, cached: sample.cached, output: sample.output)
        guard !period.tokenTotal.addingReportingOverflow(c.total).overflow else {
          throw EngineFailure("Narrow the Fleet interval. Its total exceeds the supported range.", 2)
        }
        period.add(AnalyticsPoint(at: sample.minute, counts: c, records: sample.records, partial: sample.partial),
                   key: fleetKey(host, sample, dimensions))
      }
      // Detailed partitions replace their parent minute. Never add them to a
      // second read of the aggregate. The timeline validates the partition.
      let first = window.lowerBound, last = window.upperBound
      if query.fleetDetails {
        let rows = try details?(host.key, first, last) ??
          FleetTimeline.detailedUsage(key: host.key, since: first, until: last, now: now)
        for row in rows {
          try consume(row.usage, row)
          if period.overflow { break }
        }
      } else {
        let rows = try usage?(host.key, first, last) ??
          FleetTimeline.usage(key: host.key, since: first, until: last, now: now)
        for sample in rows { try consume(sample) }
      }
      if period.contributions > before { reporting += 1 }
      try period.checkLimit()
    }
    coverage.publish(to: period)
    return reporting
  }

  private func fleetKey(_ host: FleetTimeline.Host, _ sample: FleetTimeline.Usage,
                        _ detail: FleetTimeline.Dimensions?) -> AnalyticsKey {
    switch query.group {
    case "machine": return .named("machine", host.key, display: host.id)
    case "provider": return .named("provider", sample.provider, masked: false)
    case "account", "model", "session", "helper": break
    default: return AnalyticsKey(id: "all", label: "All")
    }
    // Empty dimensions are scoped too. Two computers may use the same
    // account key, and missing accounts must never collapse across providers.
    let base = [host.key, sample.provider, sample.account ?? ""]
    var labels = [host.id, sample.provider, sample.account ?? "Unassigned account"]
    var drill = ["--machine", host.key, "--provider", sample.provider]
    drill += sample.account.map { ["--account", $0] } ?? ["--unassigned-account"]
    if query.group == "account" {
      return AnalyticsKey(id: base.joined(separator: "/"), label: labels.joined(separator: " · "),
                          drill: drill, masked: true, unassigned: sample.account == nil)
    }
    let value: String?
    switch query.group {
    case "model": value = detail?.modelID
    case "session": value = detail?.sessionID
    default: value = detail?.helperKey
    }
    if let value {
      drill += [query.group == "model" ? "--exact-model" : "--" + query.group, value]
      labels.insert(value, at: 0)
    } else {
      drill.append("--unassigned-" + query.group)
      labels.insert(query.group == "helper" ? "No linked helper" : "Unassigned " + query.group, at: 0)
    }
    return AnalyticsKey(id: (base + [value ?? ""]).joined(separator: "/"), label: labels.joined(separator: " · "),
                        drill: drill, masked: true, unassigned: value == nil)
  }
}

private extension FleetTimeline.Dimensions {
  var helperKey: String? {
    guard !helperAmbiguous, let sessionID, let helperID else { return nil }
    return sessionID + "/" + helperID
  }
}

/// Measured token coverage and attribution coverage have different denominators.
/// Count the available parent scope before applying a narrower identity filter.
private struct UsageCoverage {
  var records = 0, partial = 0, offline = 0, unlinked = 0, unlinkedExcluded = 0
  var aggregateOnly = 0, noModel = 0, noSession = 0, noHelper = 0, conflicts = 0
  var minutes = Set<Int>()
  var omitted = false

  mutating func observe(_ sample: FleetTimeline.Usage, _ detail: FleetTimeline.Dimensions?,
                        host: FleetTimeline.Host, query: AnalyticsQuery) {
    let n = sample.records
    records += n
    minutes.insert(sample.minute)
    if sample.partial { partial += n }
    if host.state == "missing" || host.state == "stale" { offline += n }
    if sample.account == nil { unlinked += n }
    guard query.fleetDetails else { return }
    guard let detail else { aggregateOnly += n; return }
    if detail.modelID == nil { noModel += n }
    if detail.sessionID == nil { noSession += n }
    if detail.helperKey == nil { noHelper += n }
    if detail.helperAmbiguous { conflicts += n }
  }

  mutating func matches(_ detail: FleetTimeline.Dimensions?, query: AnalyticsQuery) -> Bool {
    let filters = query.filters
    var unknown = false
    for (field, value) in [("model", detail?.modelID), ("session", detail?.sessionID), ("helper", detail?.helperKey)] {
      if filters["--unassigned-" + field] != nil && value != nil { return false }
      if let match = filters[field == "model" ? "--exact-model" : "--" + field], match != value {
        if value != nil { return false }
        // A normal parent response is not evidence of a missing helper link.
        if field == "helper", detail?.sessionID != nil, detail?.helperAmbiguous == false { return false }
        unknown = true
      }
    }
    if unknown { omitted = true; return false }
    return true
  }

  func publish(to period: AnalyticsPeriod) {
    let query = period.query
    var fields = ["scopeRecords": records, "partialRecords": partial, "offlineRecords": offline,
                  "unlinkedAccountRecords": unlinked, "excludedUnlinkedRecords": unlinkedExcluded]
    fields["observedMinutes"] = minutes.count
    fields["firstMinute"] = minutes.min()
    fields["lastMinute"] = minutes.max()
    if offline > 0 {
      period.warnings.append("Retained history includes offline or stale machines. Recent minutes may be missing.")
    }
    if partial > 0 { period.warnings.append("Some synchronized minutes have incomplete source coverage.") }
    if unlinkedExcluded > 0 || (unlinked > 0 && (query.group == "account" || query.fleetDetails)) {
      period.warnings.append("Some records have no linked account. Exact account filters exclude them.")
      period.scopePartial = true
    }
    if query.fleetDetails {
      fields["detailRecords"] = records - aggregateOnly
      fields["aggregateOnlyRecords"] = aggregateOnly
      fields["missingModelRecords"] = noModel
      fields["missingSessionRecords"] = noSession
      fields["unlinkedHelperRecords"] = noHelper
      fields["conflictingHelperRecords"] = conflicts
      if aggregateOnly > 0 {
        period.warnings.append("Some minutes have totals only. Older peers, missing syncs or expired permissions can leave detail unavailable.")
      }
      if noModel > 0 || noSession > 0 {
        period.warnings.append("Some synchronized records lack model or session keys. Exact filters exclude missing keys.")
      }
      if conflicts > 0 { period.warnings.append("Conflicting helper links remain unassigned.") }
      if aggregateOnly > 0 || omitted || (query.group == "model" && noModel > 0) ||
          (query.group == "session" && noSession > 0) || (query.group == "helper" && (conflicts > 0 || noSession > 0)) {
        period.scopePartial = true
      }
    }
    period.coverage["usage"] = fields
    period.coverage["scopePartial"] = period.scopePartial
  }
}
