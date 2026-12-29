import Foundation

extension Fact {
  /// One bucket per response. A conflicting helper link is insufficient
  /// evidence to credit the session's direct workload.
  var analyticsAgentKey: String? {
    guard helperAmbiguous != true, !session.isEmpty else { return nil }
    return helper == nil ? session : helperKey
  }
}

struct AnalyticsKey {
  let id: String
  var label: String
  var drill: [String] = []
  var masked = false
  var order: Int?
  var interval: Range<Int>?
  var selector: String?
  var agentKind: String?
  var unassigned = false

  static func named(_ field: String, _ value: String?, display: String? = nil, masked: Bool = true) -> Self {
    guard let value, !value.isEmpty else {
      return Self(id: "", label: "Unassigned", drill: ["--unassigned-" + field])
    }
    return Self(id: value, label: display ?? value, masked: masked, selector: field == "model" ? "exact-model" : field)
  }

  // Sanitize each distinct key once. Large profiles commonly contain many
  // thousands of events for the same model, session or provider.
  func resolved() -> Self {
    guard let selector else { return self }
    let safe = !id.hasPrefix("--") && id != "-h" && id.utf8.count <= 512 &&
      !id.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    let title = label.components(separatedBy: .controlCharacters).joined(separator: " ")
    var key = self
    key.selector = nil
    key.label = String(title.prefix(512))
    key.drill = safe ? ["--" + selector, id] : []
    return key
  }
}

struct AnalyticsPoint {
  var at: Int
  var counts: Counts?
  var cost: APICost?
  var records = 1
  var resource: Double?
  var partial = false
  var edge = false
}

private struct AnalyticsBucket {
  var values = Report.Values()
  var records = 0
  var partial = false
  var measured = 0
  var sum = 0.0
  var hostMinutes = 0
  var missingMinutes: Int { max(0, hostMinutes - records) }

  mutating func add(_ p: AnalyticsPoint, query: AnalyticsQuery, range: Range<Int>?, profile: Bool) {
    records += p.records
    partial = partial || p.partial
    if let counts = p.counts {
      // A synced aggregate can cover many requests. Keep the reporter's record
      // count and avoid deriving request-level metrics from its minute total.
      if query.fleet { values.counts += counts }
      else { values.add(counts, at: p.at, price: p.cost, profile: profile, window: range) }
    } else {
      if p.edge { hostMinutes += 1 }
      if let n = p.resource { sum += n; measured += 1 }
    }
  }

  private var span: Int? {
    guard let first = values.firstEvent, let last = values.lastEvent else { return nil }
    return last - first
  }

  func value(_ q: AnalyticsQuery) -> NSNumber? {
    guard records > 0 else { return nil }
    if q.hostMetric { return measured > 0 ? NSNumber(value: sum / Double(measured)) : nil }
    if q.metric == "responses" { return NSNumber(value: records) }
    // The synchronized feed contains aggregate recorded reads only. It does
    // not carry per-record cache observations into Report.Values.
    if q.fleet && q.metric == "cached" { return NSNumber(value: values.counts.cached) }
    let n = q.metric == "span-seconds" ? span : values.value(q.metric)
    return n.map { NSNumber(value: $0) }
  }

  func fields(_ q: AnalyticsQuery, compact: Bool, details: Bool = false, scopePartial: Bool = false) -> [String: Any] {
    let result = value(q)
    let samples = q.hostMetric ? measured : (q.fleet ? records : values.known(q.metric))
    let known = result == nil ? 0 : samples
    let state = records == 0 ? "empty" : result == nil ? "unknown" :
      (partial || scopePartial || known < records || missingMinutes > 0 ? "partial" : "observed")
    var row: [String: Any] = ["value": result as Any? ?? NSNull(), "records": records, "known": known, "state": state]
    if q.hostMetric {
      row["missingHostMinutes"] = missingMinutes
      row["unknownHostMinutes"] = records - known
      return row
    }
    row["total"] = records > 0 ? values.counts.total as Any : NSNull()
    if compact || records == 0 { return row }
    row["input"] = values.counts.fresh
    row["cached"] = values.counts.cached
    row["output"] = values.counts.output
    guard !q.fleet else { return row }
    row["cacheKnown"] = values.cacheKnown
    row["firstAt"] = values.firstEvent
    row["lastAt"] = values.lastEvent
    row["spanSeconds"] = span
    row["activeMinutes"] = values.activeMinutes
    row["longestGapSeconds"] = values.longestGap as Any? ?? NSNull()
    row["peakMinute"] = values.peakMinute
    row["peakMinuteAt"] = values.peakMinuteAt
    row["estimatedUSD"] = values.cost.details["estimatedUSD"]
    row["pricedRecords"] = values.cost.priced
    if details {
      row["distributions"] = values.distributions
      if !values.paceDetails.isEmpty { row["observedOutput"] = values.paceDetails }
      for metric in ["ttft-ms", "total-ms", "turn-ms", "load-ms", "queue-ms", "prefill-ms", "eval-ms", "reported-tps",
                     "decode-tps", "prefill-tps", "failed", "blocked", "tool-calls", "write", "thinking"] {
        row[metric] = values.value(metric) as Any? ?? NSNull()
        row[metric + "Known"] = values.known(metric)
      }
    }
    return row
  }
}

/// A streaming aggregate. Never retain requests, titles or transcript text.
/// High-cardinality dimensions fail visibly instead of dropping the overflow.
final class AnalyticsPeriod {
  let query: AnalyticsQuery
  let interval: Range<Int>
  private var clock: AnalyticsClock
  private let useClock: Bool
  private let paceWindow: Range<Int>?
  private var lastHour: Range<Int>?
  private var timeKey: AnalyticsKey?
  fileprivate var total = AnalyticsBucket()
  fileprivate var buckets = [String: AnalyticsBucket]()
  fileprivate var keys = [String: AnalyticsKey]()
  fileprivate var cells = [Int: AnalyticsBucket]()
  var coverage = [String: Any]()
  var warnings = [String]()
  var hostStates = [String: String]()
  var scopePartial = false
  var detailExpiresAt: Int?
  func matchesClock(_ time: Int) -> Bool {
    if query.hour == nil && query.weekday == nil { return true }
    let slot = clock.slot(time)
    return (query.hour == nil || query.hour == slot.hour) && (query.weekday == nil || query.weekday == slot.weekday)
  }
  func include(_ key: AnalyticsKey) { keys[key.id] = key.resolved() }
  func matching(_ key: AnalyticsKey) -> AnalyticsKey? {
    if let own = keys[key.id] { return own }
    guard key.interval != nil, let order = key.order else { return nil }
    return clock.matching(order, group: query.group)
  }
  var contributions: Int { query.hostMetric ? total.measured : total.records }
  var tokenTotal: Int { total.values.counts.total }
  var overflow = false

  init(_ query: AnalyticsQuery, _ interval: Range<Int>) {
    self.query = query
    self.interval = interval
    clock = AnalyticsClock(query, period: interval)
    useClock = query.hour != nil || query.weekday != nil || query.heatmap ||
      ["day", "hour", "weekday", "heatmap"].contains(query.group)
    paceWindow = query.overallDetails && query.hour == nil && query.weekday == nil ? interval : nil
  }

  func add(_ point: AnalyticsPoint, key: @autoclosure () -> AnalyticsKey) {
    guard !overflow && interval.contains(point.at) else { return }
    var dimension: AnalyticsKey
    var range = paceWindow
    if useClock {
      let slot = clock.slot(point.at)
      if let day = query.weekday, slot.weekday != day { return }
      if let hour = query.hour, slot.hour != hour { return }
      if query.heatmap {
        cells[slot.cell, default: AnalyticsBucket()].add(point, query: query, range: nil, profile: false)
      }
      switch query.group {
      case "weekday", "heatmap", "day", "hour":
        if let timeKey, lastHour == slot.interval {
          dimension = timeKey
        } else {
          dimension = clock.key(slot, group: query.group)
          lastHour = slot.interval
          timeKey = dimension
        }
        if range != nil { range = dimension.interval }
      default: dimension = key()
      }
    } else { dimension = key() }
    if keys[dimension.id] == nil {
      guard keys.count < (query.details ? 4_096 : 16_384), dimension.id.utf8.count <= 4096 else {
        overflow = true
        return
      }
      include(dimension)
    }
    total.add(point, query: query, range: paceWindow, profile: query.overallDetails)
    buckets[dimension.id, default: AnalyticsBucket()].add(point, query: query, range: range, profile: query.details)
  }

  /// One opportunity per eligible host and complete UTC minute. Count an
  /// edge fragment only if it yielded a point. A rolling range needn't look
  /// incomplete simply because the current minute has yet to be sampled.
  /// Group by the same clock slots as the chart, including both fall hours.
  func coverResources(window: Range<Int>, hosts: [FleetTimeline.Host]) {
    var cursor = (window.lowerBound + 59) / 60 * 60
    let end = window.upperBound / 60 * 60
    var minutes = 0
    while cursor < end {
      let slot = useClock ? clock.slot(cursor) : nil
      let next = min(end, ((slot?.interval.upperBound ?? end) + 59) / 60 * 60)
      if matchesClock(cursor) {
        let count = (next - cursor) / 60
        minutes += count
        if let slot {
          // A bucket with no samples can still appear opposite an earlier
          // reading. Keep its denominator without manufacturing a point.
          if query.heatmap { cells[slot.cell, default: AnalyticsBucket()].hostMinutes += count * hosts.count }
          if query.group != "machine" && query.group != "all" {
            let key = clock.key(slot, group: query.group)
            buckets[key.id, default: AnalyticsBucket()].hostMinutes += count * hosts.count
          }
        }
      }
      cursor = next
    }
    total.hostMinutes += minutes * hosts.count
    if query.group == "machine" {
      for host in hosts { buckets[host.key, default: AnalyticsBucket()].hostMinutes += minutes }
    } else if query.group == "all" {
      buckets["all", default: AnalyticsBucket()].hostMinutes += minutes * hosts.count
    }
    coverage["resources"] = [
      "selectedHostMinutes": total.hostMinutes, "sampledHostMinutes": total.records,
      "measuredHostMinutes": total.measured, "missingHostMinutes": total.missingMinutes,
      "unknownHostMinutes": total.records - total.measured
    ]
    if total.missingMinutes > 0 {
      warnings.append("No sample for \(total.missingMinutes) host-minutes. Sleep, polling intervals and setup can leave gaps.")
    }
  }

  func checkLimit() throws {
    if overflow {
      throw EngineFailure("Too many groups or an oversized group in this selection. Narrow the time or account filter.", 2)
    }
  }
}

final class AnalyticsReport {
  let query: AnalyticsQuery
  let current: AnalyticsPeriod
  let previous: AnalyticsPeriod?
  var periods: [AnalyticsPeriod] { [current, previous].compactMap { $0 } }
  var detailExpiresAt: Int? { periods.compactMap(\.detailExpiresAt).min() }
  var hiddenFleetSelection: Bool {
    query.fleetDetails && detailExpiresAt == nil && AnalyticsQuery.fleetIDs.contains { query.filters[$0] != nil }
  }

  init(_ query: AnalyticsQuery) {
    self.query = query
    current = AnalyticsPeriod(query, query.period)
    previous = query.comparison.map { AnalyticsPeriod(query, $0) }
    if let prior = query.comparison {
      if prior.count != query.period.count { current.warnings.append("The intervals differ in length. Totals are unadjusted.") }
      if prior.overlaps(query.period) { current.warnings.append("The intervals overlap. Some records can appear in both.") }
    }
  }

  private static func family(_ i: Int) -> String {
    sources[i].kind == 5 ? "Other" : Report.family(i)
  }

  func readLocal(_ url: URL, allocations: [String: FinanceAllocation]? = nil,
                 selectionKey: Report.SelectionKey? = nil) throws {
    let aliases = ["codex", "claude", "antigravity", "antigravity", "grok", "other", "local"]
    let filters = query.filters
    var allowed = Set(sources.indices.filter { sources[$0].enabled })
    if let provider = filters["--provider"]?.lowercased() {
      allowed = allowed.filter { aliases[sources[$0].kind] == provider || Self.family($0).lowercased() == provider }
    }
    if let account = filters["--account"]?.lowercased() {
      allowed = try allowed.filter { index in
        if let selectionKey { return try selectionKey("account",keys[index]) == account }
        return keys[index].lowercased() == account || providers[index].lowercased() == account
      }
    }
    func matches(_ dimension:String,_ value:String?,_ expected:String) throws -> Bool {
      guard let value else { return false }
      return try (selectionKey?(dimension,value) ?? value) == expected
    }
    guard !allowed.isEmpty else { throw EngineFailure("No matching enabled source.") }
    let map = try query.projectNeeded ? (allocations ?? FinanceAllocation.load()) : [:]
    let priceNeeded = !query.compact || query.metric == "api-microusd"
    let resolve = query.helperNeeded || query.group == "session" || filters["--session"] != nil
    do {
      let db = try Archive(url: url, resolveSessions: resolve)
      try db.withSnapshot {
        let coverage = try db.coverage()
        for period in periods {
          period.coverage = coverage
          var partial = coverage["partial"] as? Bool == true
          if partial { period.warnings.append("The latest import is incomplete.") }
          if query.projectNeeded && map.isEmpty {
            period.warnings.append("Assign sessions or helpers in Finance to see project and task totals.")
          }
          if let cutoff = coverage["retentionCutoff"] as? Int, period.interval.lowerBound > 0,
             cutoff > period.interval.lowerBound {
            partial = true
            period.warnings.append("Part of this period precedes the retention cutoff.")
          }
          if let first = coverage["firstEvent"] as? Int, period.interval.lowerBound > 0, first > period.interval.lowerBound {
            period.warnings.append("The selection begins before the earliest indexed event.")
          }
          try db.visit(period.interval.lowerBound, period.interval.upperBound, only: allowed, helpers: query.helperNeeded) { _, fact in
            guard !period.overflow else { return }
            if let model = filters["--exact-model"], try !matches("model",fact.model,model) { return }
            if let match = filters["--model"], !fact.model.localizedCaseInsensitiveContains(match) { return }
            if let session = filters["--session"], try !matches("session",fact.session,session) { return }
            if let agent = filters["--agent"], try !matches("agent",fact.analyticsAgentKey,agent) { return }
            if filters["--unassigned-agent"] != nil && fact.analyticsAgentKey != nil { return }
            if let helper = filters["--helper"], try !matches("helper",fact.helper == nil ? nil : fact.helperKey,helper) { return }
            if filters["--unassigned-helper"] != nil && fact.helper != nil { return }
            let allocation = self.query.projectNeeded ? FinanceAllocation.resolve(fact, in: map) : nil
            if let project = filters["--project"], try !matches("project",allocation?.project,project) { return }
            if let task = filters["--task"], try !matches("task",allocation?.task,task) { return }
            if filters["--unassigned-project"] != nil && allocation?.project != nil { return }
            if filters["--unassigned-task"] != nil && allocation?.task != nil { return }
            period.add(AnalyticsPoint(at: fact.time, counts: fact.counts, cost: priceNeeded ? fact.cost : nil, partial: partial),
                       key: self.localKey(fact, allocation))
          }
          try period.checkLimit()
        }
      }
    } catch let error as EngineFailure { throw error }
    catch { throw EngineFailure("The usage archive could not be read. Check agentmeter index status.", 2) }
  }

  private func localKey(_ fact: Fact, _ allocation: FinanceAllocation?) -> AnalyticsKey {
    switch query.group {
    case "machine": return .named("machine", "local", display: "This machine", masked: false)
    case "provider": return .named("provider", Self.family(fact.source), masked: false)
    case "account": return .named("account", keys[fact.source], display: providers[fact.source] + " · " + keys[fact.source])
    case "model": return .named("model", fact.model)
    case "session": return .named("session", fact.session)
    case "agent":
      var key = AnalyticsKey.named("agent", fact.analyticsAgentKey)
      key.agentKind = key.id.isEmpty ? "unassigned" : fact.helper == nil ? "direct" : "helper"
      return key
    case "helper": return .named("helper", fact.helper == nil ? nil : fact.helperKey)
    case "project": return .named("project", allocation?.project)
    case "task": return .named("task", allocation?.task)
    default: return AnalyticsKey(id: "all", label: "All")
    }
  }

  private func joined(_ current: AnalyticsBucket?, _ previous: AnalyticsBucket?, compact: Bool, overall: Bool = false) -> [String: Any] {
    let empty = AnalyticsBucket()
    let expanded = !compact && (overall ? query.overallDetails : query.details)
    var row = (current ?? empty).fields(query, compact: compact, details: expanded, scopePartial: self.current.scopePartial)
    if query.comparison != nil {
      let prior = (previous ?? empty).fields(query, compact: compact, details: expanded,
                                             scopePartial: self.previous?.scopePartial == true)
      row["previous"] = prior
      if row["state"] as? String == "observed", prior["state"] as? String == "observed",
         let now = row["value"] as? NSNumber, let then = prior["value"] as? NSNumber {
        row["delta"] = query.hostMetric ? NSNumber(value: now.doubleValue - then.doubleValue) :
          NSNumber(value: now.int64Value - then.int64Value)
      } else { row["delta"] = NSNull() }
    }
    return row
  }

  static func unit(_ metric:String) -> String {
    switch metric {
    case "memory-bytes": return "bytes"
    case "write-bps": return "bytes/s"
    case "cpu-pct", "runtime-cpu-pct", "cache-rate", "output-share", "thinking-share", "write-share": return "%"
    case "api-microusd": return "microUSD"
    case "span-seconds", "longest-gap": return "seconds"
    case "active-minutes": return "minutes"
    case "responses", "peak-records-minute", "cache-reads", "long-prompts": return "records"
    case "searches", "fetches", "tool-calls": return "calls"
    default:
      if metric.hasSuffix("-ms") { return "ms" }
      if metric.hasSuffix("-tps") { return "tokens/s" }
      return Report.outcomes.contains(metric) ? "records" : "tokens"
    }
  }

  func result(labels: Bool? = nil, identityKeys: Bool = false) -> [String: Any] {
    let reportingLabels = labels ?? query.labels
    var keys = current.keys
    if let previous { keys.merge(previous.keys) { selected, _ in selected } }
    let q = query
    let scores = current.buckets.mapValues { $0.value(q)?.doubleValue ?? -1 }
    let dimensions = keys.values.sorted { a, b in
      if let lhs = a.order, let rhs = b.order { return lhs < rhs }
      let lhs = scores[a.id] ?? -1
      let rhs = scores[b.id] ?? -1
      return lhs == rhs ? a.id < b.id : lhs > rhs
    }
    var rows = [[String: Any]]()
    for (index, key) in dimensions.enumerated().dropFirst(q.offset).prefix(q.limit) {
      var item = joined(current.buckets[key.id], previous?.buckets[key.id], compact: q.compact)
      let selected = current.matching(key)
      let before = previous?.matching(key)
      let displayed = selected ?? key
      let privateLabel = key.masked && !reportingLabels
      item["key"] = privateLabel ? q.group.capitalized + " " + String(index + 1) : displayed.label
      if reportingLabels && identityKeys && key.masked { item["key"] = key.id }
      if reportingLabels && identityKeys && key.id.isEmpty { item["unassigned"] = true }
      if !privateLabel, !displayed.drill.isEmpty { item["drill"] = displayed.drill }
      if let kind = key.agentKind { item["agentKind"] = kind }
      if q.fleet && (q.group == "account" || AnalyticsQuery.fleetDetailGroups.contains(q.group)) {
        item["unassigned"] = key.unassigned
      }
      if let status = current.hostStates[key.id] { item["hostState"] = status }
      if let prior = before?.interval {
        item["previousFrom"] = prior.lowerBound
        item["previousUntil"] = prior.upperBound
        if selected == nil { item["drillPeriod"] = "previous" }
      }
      if let range = selected?.interval {
        item["from"] = range.lowerBound
        item["until"] = range.upperBound
      }
      rows.append(item)
    }
    let source = q.fleet ? (q.hostMetric ? "fleet-history" : "fleet-usage") : "archive"
    var result: [String: Any] = [
      "schema": 1, "source": source, "from": q.period.lowerBound, "until": q.period.upperBound,
      "timezone": q.zone.identifier, "by": q.group, "metric": q.metric, "unit": Self.unit(q.metric), "labels": reportingLabels,
      "matches": dimensions.count, "offset": q.offset, "truncated": q.offset > 0 || rows.count < dimensions.count,
      "overall": joined(current.total, previous?.total, compact: q.compact, overall: true), "rows": rows,
      "coverage": current.coverage, "warnings": current.warnings
    ]
    if q.compact { result["compact"] = true }
    if let previous {
      result["comparison"] = ["from": previous.interval.lowerBound, "until": previous.interval.upperBound,
                              "coverage": previous.coverage, "warnings": previous.warnings] as [String: Any]
    }
    if q.overallDetails && !q.fleet { result["percentiles"] = "zero-based containing bins, upper bounds inclusive" }
    if q.heatmap {
      var ids = Set(current.cells.compactMap { $0.value.records > 0 ? $0.key : nil })
      if let previous { ids.formUnion(previous.cells.compactMap { $0.value.records > 0 ? $0.key : nil }) }
      result["heatmap"] = ids.sorted().map { cell -> [String: Any] in
        var fields = joined(current.cells[cell], previous?.cells[cell], compact: true)
        fields["weekday"] = cell / 24 + 1
        fields["hour"] = cell % 24
        return fields
      }
    }
    return result
  }
}
