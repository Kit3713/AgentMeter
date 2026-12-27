import Foundation

/// Keep only active scopes, not an in-memory copy of the archive. Build them
/// from the current window first, then consult earlier records for those scopes.
struct IncidentUsage {
  private struct Workload: Hashable {
    let source: Int
    let model: String
    var scope: String { keys[source] + " · " + model }
  }

  private struct Usage {
    var records = 0, fresh = 0, reads = 0, output = 0, cacheSamples = 0
    var cost = APICost()
    var uncached: Int { fresh + output }
    var cachePercent: Double? {
      guard cacheSamples == records, fresh + reads >= 10_000 else { return nil }
      return 100 * Double(reads) / Double(fresh + reads)
    }
    mutating func add(_ fact: Fact) {
      let c = fact.counts
      records += 1
      fresh += c.fresh
      reads += c.cached
      output += c.output
      if c.cacheObserved { cacheSamples += 1 }
      cost += fact.cost
    }
  }

  private struct Session: Hashable {
    let workload: Workload, session: String, helper: String?
    var id: String { workload.scope + "|" + session + "|" + (helper ?? "") }
  }
  private struct Stops {
    var total = 0, failures = 0, blocks = 0
  }
  private struct Runtime: Hashable {
    let workload: Workload, host: String, runtime: String
  }
  private struct Lifecycle {
    var reported = 0, failed = 0, oom = 0
  }
  private struct RateGroup: Hashable {
    let cohort: LabCohort
    let reported: Bool
  }
  private struct Rates {
    var current = [Double](), previous = [Double]()
  }

  let period: IncidentPeriod
  private var groups = [Workload: [Int: Usage]]()
  private var sessions = [Session: Stops]()
  private var rates = [RateGroup: Rates]()
  private var events = [Runtime: Lifecycle]()
  private var unmatched = 0, malformed = 0
  private var capped = false
  static let limit = 100_000

  init(_ period: IncidentPeriod) { self.period = period }

  private static func valid(_ model: String) -> Bool {
    !model.isEmpty && model.utf8.count <= 160 &&
      !model.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
  }

  mutating func record(_ fact: Fact) {
    guard let index = period.index(fact.time) else { return }
    let counts = fact.counts
    guard keys.indices.contains(fact.source), Self.valid(fact.model),
          (0...2_000_000_000).contains(counts.fresh), (0...1_000_000_000).contains(counts.cached),
          (0...2_000_000_000).contains(counts.output) else { malformed += 1; return }
    let model = Workload(source: fact.source, model: fact.model)
    if groups[model] == nil {
      guard index == 0 else { return }
      guard groups.count < 256 else { capped = true; return }
    }
    groups[model, default: [:]][index, default: Usage()].add(fact)
    // Provider stops are reported categories, not operation identifiers. Group
    // within one session and helper. Lifecycle failures are counted separately.
    if index == 0, let code = counts.telemetry?["finish-code"], (1...6).contains(code),
       counts.lab == nil, fact.helperAmbiguous != true, !fact.session.isEmpty,
       fact.session.utf8.count <= 128, (fact.helper?.utf8.count ?? 0) <= 128 {
      let session = Session(workload: model, session: fact.session, helper: fact.helper)
      guard sessions.count < 1024 || sessions[session] != nil else { capped = true; return }
      sessions[session, default: Stops()].total += 1
      if code == 5 { sessions[session]?.failures += 1 }
      if code == 4 { sessions[session]?.blocks += 1 }
    }
    guard let lab = counts.lab, lab.kind == .request else { return }
    let timed = LabEvidence.decodeTPS(counts)
    let reported = counts.telemetry?["reported-tps"].map { Double($0) / 1_000 }
    guard let rate = timed ?? reported, rate.isFinite, rate >= 0 else { return }
    guard let cohort = LabCohort.match(fact) else { unmatched += 1; return }
    let key = RateGroup(cohort: cohort, reported: timed == nil)
    if index == 0 {
      guard rates.count < 512 || rates[key] != nil else { capped = true; return }
      rates[key, default: Rates()].current.append(rate)
    } else { rates[key]?.previous.append(rate) }
  }

  mutating func lifecycle(_ event: LabEvent) {
    guard period.index(event.time) == 0, event.evidence.kind != .restart,
          keys.indices.contains(event.source), Self.valid(event.model) else { return }
    let model = Workload(source: event.source, model: event.model)
    let key = Runtime(workload: model, host: event.evidence.hostID ?? "", runtime: event.evidence.runtime)
    guard events.count < 256 || events[key] != nil else { capped = true; return }
    events[key, default: Lifecycle()].reported += 1
    if event.evidence.kind == .failed { events[key]?.failed += 1 }
    if event.evidence.kind == .oom { events[key]?.oom += 1 }
  }

  mutating func load(_ db: Archive, into scan: inout IncidentScan, partial: Bool) throws {
    var windows = IncidentPeriod.windows
    var start = period.baselineFrom
    while try db.eventCount(start, period.until, limit: Self.limit + 1) > Self.limit {
      guard windows > 0 else {
        scan.gaps.insert("Current usage exceeds the incident query limit. Usage checks are unavailable.")
        return
      }
      windows /= 2
      start = period.from - windows * IncidentPeriod.seconds
    }
    scan.coverage["usageFrom"] = start
    if windows < IncidentPeriod.windows { scan.gaps.insert("Usage history was shortened to fit the query limit.") }
    try db.visit(period.from, period.until, helpers: true, lab: true) { id, fact in
      record(fact)
      if let lab = fact.counts.lab {
        lifecycle(LabEvent(source: fact.source, id: id, time: fact.time, model: fact.model, evidence: lab))
      }
    }
    // A runtime can emit failures without emitting any tokens. Read those
    // separately, without decoding all the joined token events a second time.
    enum Limit: Error { case lifecycle }
    var count = 0
    do {
      try db.visitLab(period.from, period.until, lifecycleOnly: true) { event in
        guard count < Self.limit else { throw Limit.lifecycle }
        count += 1
        lifecycle(event)
      }
    } catch Limit.lifecycle {
      events.removeAll()
      scan.gaps.insert("Runtime event limit reached. Failure and out-of-memory checks are unavailable.")
    }
    if !groups.isEmpty && !partial {
      try db.visit(start, period.from, lab: true) { _, fact in record(fact) }
    }
    evaluate(&scan, partial: partial)
  }

  func evaluate(_ scan: inout IncidentScan, partial: Bool = false) {
    scan.coverage["usage"] = ["models": groups.count, "sessionsWithStops": sessions.count,
      "timedCohorts": rates.count, "unmatchedSpeeds": unmatched, "runtimeGroups": events.count,
      "invalidRecords": malformed, "scopeLimitReached": capped] as [String: Any]
    if capped { scan.gaps.insert("Only the first active scopes within the incident limits were evaluated.") }
    if malformed > 0 { scan.gaps.insert("Invalid usage records prevent historical comparisons.") }
    if unmatched > 0 { scan.gaps.insert("Some reported speeds lack metadata for a matched workload.") }
    let incomplete = partial || malformed > 0
    for (scope, stops) in sessions where stops.total >= 3 {
      for (rule, count, phrase) in [(IncidentObservation.Rule.failures, stops.failures, "failed"),
                                    (.blocks, stops.blocks, "blocked")] {
        if incomplete && count < 3 { continue }
        scan.add(IncidentObservation(rule, scope: scope.workload.scope, key: scope.id,
          title: "Repeated \(phrase) responses", triggered: count >= 3, severity: "warning", confidence: "high",
          observed: Double(count), unit: "responses", samples: stops.total,
          cause: "The same session recorded several \(phrase) stops. This does not establish identical retries.",
          action: "Review the session's recent stop reasons and tool handoffs before retrying.",
          evidence: ["session": String(scope.session.suffix(16)), "helper": scope.helper as Any? ?? NSNull(),
                     "reportedStops": stops.total, "minimum": 3]))
      }
    }
    for (key, counts) in events {
      let id = [key.workload.scope, key.host, key.runtime].joined(separator: "|")
      let scope = key.workload.scope + " · " + key.runtime
      if counts.failed >= 3 || (!incomplete && counts.reported >= 3) {
        scan.add(IncidentObservation(.runtimeFailure, scope: scope, key: id,
          title: "Repeated runtime failures", triggered: counts.failed >= 3, severity: "warning",
          confidence: "high", observed: Double(counts.failed), unit: "failures", samples: counts.reported,
          cause: "The exporter reported failed requests. Their causes may differ.",
          action: "Review the runtime and client error counters for this model.", evidence: ["minimum": 3]))
      }
      if counts.oom > 0 || (!incomplete && counts.reported > counts.failed) {
        scan.add(IncidentObservation(.oom, scope: scope, key: id,
          title: "Runtime reported out of memory", triggered: counts.oom > 0, severity: "warning",
          confidence: "high", observed: Double(counts.oom), unit: "events", samples: counts.reported,
          cause: "Model allocations or concurrent requests may have exhausted available memory.",
          action: "Check model context, concurrency and device memory in Local AI.", evidence: ["minimum": 1]))
      }
    }
    guard !incomplete else {
      scan.gaps.insert("Incomplete usage coverage. Rate, token, cache and cost comparisons are suppressed.")
      return
    }
    for (model, windows) in groups {
      guard let current = windows[0], current.records >= 3 else { continue }
      let prior = windows.keys.sorted().compactMap { $0 > 0 ? windows[$0] : nil }.filter { $0.records >= 3 }
      let common: [String: Any] = ["account": keys[model.source], "model": model.model,
        "baselineBasis": "median of active 15-minute windows", "minimumRecordsPerWindow": 3]
      Self.volume(scope: model.scope, value: Double(current.uncached), records: current.records,
                  earlier: prior.map { Double($0.uncached) }, evidence: common, scan: &scan)
      let priced = prior.filter { $0.cost.priced == $0.records }
      if current.cost.priced == current.records,
         let base = IncidentBaseline(priced.map { $0.cost.total }, minimum: 4) {
        let value = current.cost.total
        var evidence = common
        evidence["assumedRecords"] = current.cost.assumed
        evidence["medianAbsoluteDeviation"] = base.deviation
        scan.add(IncidentObservation(.cost, scope: model.scope, key: model.scope,
          title: "API-equivalent cost increased", triggered: base.rose(value, by: 1, factor: 3),
          observed: value, baseline: base.median, unit: "estimated USD / 15 min", samples: current.records,
          baselineSamples: base.count, cause: "Volume, cache misses or the applicable rate may have changed.",
          action: "Compare cost components and dated prices. Check billing separately.", evidence: evidence))
      }
      let known = prior.filter { $0.cachePercent != nil }
      if let value = current.cachePercent, let base = IncidentBaseline(known.compactMap(\.cachePercent), minimum: 4),
         let fresh = IncidentBaseline.median(known.map { Double($0.fresh) }) {
        let drop = base.median - value >= max(40, 4 * base.deviation) && Double(current.fresh) - fresh >= 10_000
        var evidence = common
        evidence["freshInput"] = current.fresh
        evidence["baselineFreshInput"] = fresh
        evidence["medianAbsoluteDeviation"] = base.deviation
        scan.add(IncidentObservation(.cache, scope: model.scope, key: model.scope,
          title: "Cache read share fell", triggered: drop,
          observed: value, baseline: base.median, unit: "% of input", samples: current.records,
          baselineSamples: base.count, cause: "A changed prefix, cache expiry or a new task can reduce reuse.",
          action: "Compare fresh and cached input for the affected sessions.", evidence: evidence))
      }
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    for (group, values) in rates {
      let match = group.cohort
      guard values.current.count >= 5, let value = IncidentBaseline.median(values.current),
            let base = IncidentBaseline(values.previous, minimum: 10), base.median > 0,
            let data = try? encoder.encode(match) else { continue }
      let method = group.reported ? "runtime-reported generation" : "timed decode"
      let id = String(decoding: data, as: UTF8.self) + "|" + method
      let evidence: [String: Any] = [
        "basis": "median per request", "method": method, "medianAbsoluteDeviation": base.deviation,
        "context": match.context, "concurrency": match.concurrent, "state": match.state.rawValue,
        "quantization": match.quantization, "runtimeVersion": match.runtimeVersion as Any? ?? NSNull(),
        "modelRevision": match.modelRevision as Any? ?? NSNull(), "inputBand": match.inputBand,
        "outputBand": match.outputBand, "cachedBand": match.cachedBand,
      ]
      scan.add(IncidentObservation(.speed, scope: keys[match.source] + " · " + match.model + " · " + match.runtime,
        key: id, title: "Matched generation speed fell",
        triggered: base.median - value >= max(base.median * 0.30, 4 * base.deviation),
        observed: value, baseline: base.median, unit: "tokens/s", samples: values.current.count,
        baselineSamples: base.count, cause: "Other workloads or thermal limits may slow similar requests.",
        action: "Compare matched timings and resource load. No update or cause is inferred.", evidence: evidence))
    }
  }

  static func volume(scope: String, value: Double, records: Int, earlier: [Double], evidence: [String: Any],
                     host: FleetTimeline.Host? = nil, window: IncidentPeriod? = nil, scan: inout IncidentScan) {
    guard records >= 3, let base = IncidentBaseline(earlier, minimum: 4) else { return }
    var details = evidence
    details["medianAbsoluteDeviation"] = base.deviation
    details["minimumIncrease"] = max(100_000, 4 * base.deviation)
    details["minimumFactor"] = 3
    let action = host == nil ? "Group this model by session and compare input and output with the previous period."
      : "Compare provider activity in this machine's indexed history. Check the originating machine for session details."
    scan.add(IncidentObservation(.tokens, host: host?.id ?? "local", identity: host?.key ?? "local",
      scope: scope, key: scope, title: "Uncached token volume increased",
      triggered: base.rose(value, by: 100_000, factor: 3),
      observed: value, baseline: base.median, unit: "tokens / 15 min", samples: records,
      baselineSamples: base.count, cause: "Larger prompts, more output or more sessions can raise traffic.",
      action: action, evidence: details, window: window))
  }
}
