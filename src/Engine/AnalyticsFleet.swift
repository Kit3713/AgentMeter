import Foundation

extension AnalyticsReport {
  /// No SSH or model calls. Coverage for resources is sampled host-minutes,
  /// not requests. Synced usage is already deduplicated on the controller.
  func readFleet(now: Int,
                 hosts: (Int, Int, Int) throws -> [FleetTimeline.Host] = {
                   try FleetTimeline.hosts(now: $0, since: $1, until: $2)
                 },
                 usage: (String, Int, Int) throws -> [FleetTimeline.Usage] = {
                   try FleetTimeline.usage(key: $0, since: $1, until: $2)
                 }) throws {
    let q = query
    let filters = q.filters
    let selection = filters["--machine"]?.lowercased()
    let metricIndex = AnalyticsQuery.hostMetrics.firstIndex(of: q.metric).map { $0 + 1 }
    for period in periods {
      let end = period.interval.upperBound
      let start = max(period.interval.lowerBound, now - FleetTimeline.retention)
      if start > period.interval.lowerBound { period.warnings.append("Part of this period precedes Fleet retention.") }
      guard end > start else {
        period.coverage = ["hosts": 0, "reporting": 0, "retentionSeconds": FleetTimeline.retention]
        continue
      }
      let available = try hosts(now, start, end).filter { host in
        selection == nil || host.id.lowercased() == selection || host.machineID == selection
      }
      if selection != nil && available.isEmpty { throw EngineFailure("No matching machine in the local Fleet cache.", 2) }
      var known = Set<String>()
      var states = [String: Int]()
      var reporting = 0
      for host in available where known.insert(host.key).inserted {
        let selector = host.machineID ?? host.id
        let machine = AnalyticsKey.named("machine", selector, display: host.id)
        if q.group == "machine" {
          period.include(machine)
          period.hostStates[machine.id] = host.state
        }
        states[host.state, default: 0] += 1
        guard !["revoked", "clock-skew"].contains(host.state) else { continue }
        let before = period.records
        if let index = metricIndex {
          func consume(_ series: FleetTimeline.Host) throws {
            guard !series.truncated else { throw EngineFailure("Narrow the Fleet history interval.", 2) }
            for point in series.history where point.count == 5 {
              let value = point[index]
              let measured = value < 0 ? nil : Double(value) / ((index == 1 || index == 4) ? 10 : 1)
              let key = q.group == "machine" ? machine : AnalyticsKey(id: "all", label: "All")
              period.add(AnalyticsPoint(at: point[0], resource: measured, partial: series.partial), key: key)
            }
          }
          if host.truncated {
            // Re-read dense histories in whole-minute chunks so a partial
            // cache response can never silently become the selected total.
            var cursor = start
            while cursor < end {
              let next = min(end, cursor / 60 * 60 + 2 * 86_400)
              guard let piece = try hosts(now, cursor, next).first(where: {
                $0.key == host.key && !["revoked", "clock-skew"].contains($0.state)
              }) else { throw EngineFailure("The Fleet selection changed. Refresh the view.", 2) }
              try consume(piece)
              cursor = next
            }
          } else { try consume(host) }
        } else {
          for sample in try usage(host.key, start, end) {
            guard sample.valid, sample.minute >= start, sample.minute + 60 <= end else { continue }
            if let provider = filters["--provider"]?.lowercased() {
              let alias = ["local": "local ai", "claude code": "claude"][provider] ?? provider
              if sample.provider.lowercased() != alias { continue }
            }
            if let account = filters["--account"], sample.account != account { continue }
            if filters["--unassigned-account"] != nil && sample.account != nil { continue }
            let c = Counts(fresh: sample.fresh, cached: sample.cached, output: sample.output)
            guard !period.tokenTotal.addingReportingOverflow(c.total).overflow else {
              throw EngineFailure("Narrow the Fleet interval. Its total exceeds the supported range.", 2)
            }
            let key: AnalyticsKey
            switch q.group {
            case "machine": key = machine
            case "provider": key = .named("provider", sample.provider, masked: false)
            case "account":
              if let account = sample.account {
                let label = [host.id, sample.provider, account].joined(separator: " · ")
                key = AnalyticsKey(id: host.key + "/" + sample.provider + "/" + account, label: label,
                                   drill: ["--machine", selector, "--provider", sample.provider, "--account", account],
                                   masked: true)
              } else { key = .named("account", nil) }
            default: key = AnalyticsKey(id: "all", label: "All")
            }
            period.add(AnalyticsPoint(at: sample.minute, counts: c, records: sample.records, partial: sample.partial), key: key)
          }
        }
        if period.records > before { reporting += 1 }
        try period.checkLimit()
      }
      if reporting < known.count {
        period.warnings.append("Some machines have no matching observations. Missing readings are excluded.")
      }
      if !q.hostMetric {
        period.warnings.append("Only opted-in, synchronized usage for complete minutes is included.")
      } else if q.metric == "write-bps" {
        period.warnings.append("Process writes on Windows can include network and device transfers.")
      }
      period.coverage = [
        "hosts": known.count, "reporting": reporting, "states": states,
        "retentionSeconds": FleetTimeline.retention,
        "basis": q.hostMetric ? "mean of measured host-minute samples" : "synced usage in complete minutes"
      ]
    }
  }
}
