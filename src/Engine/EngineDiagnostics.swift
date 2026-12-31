import Foundation

/// Per-sample alert settings are part of the observation. A CLI can therefore
/// explain the same threshold as the GUI without reading another app's defaults.
struct ResourceThresholds: Codable {
  let cpuPct: Int, ramPct: Int, writeMBps: Int
  init(cpu: Int = 60, memory: Int = 25, writes: Int = 25) {
    cpuPct = (1...100).contains(cpu) ? cpu : 60
    ramPct = (1...100).contains(memory) ? memory : 25
    writeMBps = (1...1000).contains(writes) ? writes : 25
  }
  init(_ data: ObjectMap?) {
    self.init(cpu: QuotaPolicy.number(data?["cpuPct"]) as? Int ?? 60,
              memory: QuotaPolicy.number(data?["ramPct"]) as? Int ?? 25,
              writes: QuotaPolicy.number(data?["writeMBps"]) as? Int ?? 25)
  }
  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    self.init(cpu: try values.decodeIfPresent(Int.self, forKey: .cpuPct) ?? 60,
              memory: try values.decodeIfPresent(Int.self, forKey: .ramPct) ?? 25,
              writes: try values.decodeIfPresent(Int.self, forKey: .writeMBps) ?? 25)
  }
  var json: ObjectMap { ["cpuPct": cpuPct, "ramPct": ramPct, "writeMBps": writeMBps] }
}

struct ResourceFinding {
  let check: String, reading: String, hint: String, target: String
  var severity = "warning"
  var session: String?
  var summary: String { [check, reading, hint].filter { !$0.isEmpty }.joined(separator: " · ") }
  var json: ObjectMap {
    ["check": check, "reading": reading, "hint": hint, "target": target, "severity": severity]
  }
}

/// Short-lived observations for the dashboard and diagnose command. These are
/// independent of historical incident thresholds and notification state.
struct EngineDiagnostics {
  var detected = Set<String>(), reported = Set<String>()
  var limits = [Sample](), forecasts = [String: Int]()
  var problems = [String](), quiet = [Agent]()
  var increase: [String: Int]?
  var unreadable = 0, attention = 0
  var partial = false

  init() {}

  // The live dashboard compares adjacent windows per session. The incident
  // review separately requires a historical baseline for a given workload.
  static func usageIncrease(_ activity: [String: Activity], agents: [String: Agent]) -> [String: Int]? {
    var count = 0, strongest = 0, previous = 0
    for (id, value) in activity {
      guard value.current.requests >= 3, value.previous.requests >= 3,
            let source = agents[id]?.provider, sources.indices.contains(source),
            sources[source].enabled, sources[source].kind < 5, id.hasPrefix(keys[source] + "-") else { continue }
      let recent = value.current.counts.uncached, earlier = value.previous.counts.uncached
      guard rising(recent, earlier) else { continue }
      count += 1
      if recent - earlier > strongest - previous ||
          (recent - earlier == strongest - previous && recent > strongest) {
        strongest = recent
        previous = earlier
      }
    }
    return count == 0 ? nil : ["sessions": count, "current": strongest, "previous": previous]
  }

  private static func rising(_ current: Int, _ previous: Int) -> Bool {
    previous >= 0 && previous <= Int.max / 3 && current > previous * 3 && current - previous > 100_000
  }

  init(_ meter: Meter?, partial: Bool = false) {
    self.partial = partial
    guard let meter, meter.matchesProfiles else { return }
    let name = { (i: Int) in QuotaPolicy.supported(i) ? QuotaBridge.displayName(i) : providers[i] }
    detected = Set(available.map(name))
    reported = Set(meter.today.indices.filter { meter.today[$0].total > 0 }.map(name))
    limits = meter.limits
    increase = meter.usageIncrease
    forecasts = meter.exhaust
    problems = meter.problems
    self.partial = partial || problems.contains("Indexing local history") || problems.contains("Usage index is incomplete.")
    let waiting = Set((meter.waiting ?? []).map(\.id))
    attention = Set((meter.recent + (meter.quietReview ?? [])).compactMap { agent -> String? in
      guard sources.indices.contains(agent.provider),sources[agent.provider].enabled,
            !waiting.contains(agent.id),agent.visible("attention",now:meter.updated) else { return nil }
      return agent.id
    }).count
    quiet = meter.recent.filter {
      $0.running && $0.last > 0 && meter.updated > 300 && max($0.last, $0.busySince ?? 0) <= meter.updated - 300
    }
  }

  init(desktop fields: ObjectMap, now: Int) {
    detected = Set(fields["detected"] as? [String] ?? [])
    reported = Set(fields["reported"] as? [String] ?? [])
    limits = QuotaBridge.samples(fields["quotas"] as? ObjectMap ?? [:], now: now)
    increase = fields["usageIncrease"] as? [String: Int]
    forecasts = fields["forecasts"] as? [String: Int] ?? [:]
    problems = fields["problems"] as? [String] ?? []
    unreadable = max(0, fields["readErrors"] as? Int ?? 0)
    partial = fields["partial"] as? Bool == true || unreadable > 0
    attention = max(0, fields["attention"] as? Int ?? 0)
  }

  static func resources(_ impact: Impact) -> [ResourceFinding] {
    let load = impact.load
    let thresholds = impact.thresholds ?? ResourceThresholds()
    var values = [ResourceFinding]()
    func leader(_ value: (ImpactRow) -> Double?) -> String {
      var best: ImpactRow?, amount = 0.0
      for row in impact.rows {
        guard let measured = value(row), measured.isFinite, measured > 0,
              measured > amount || (measured == amount && row.id < (best?.id ?? Int.max)) else { continue }
        best = row
        amount = measured
      }
      guard let best else { return "" }
      return "Largest measured contributor is \(best.name) (PID \(best.id)). "
    }
    let paired = (0.1...95).contains(load.seconds)
    if paired, load.sampleSkew != true, let n = load.machineShare, n >= Double(thresholds.cpuPct), n <= 100 {
      values.append(ResourceFinding(check: "High AI CPU", reading: pct(n) + " · " + load.coreLabel(load.cpu) + " cores",
        hint: leader { $0.cpu } + "Inspect the busiest process tree.", target: "cpu"))
    }
    if load.physical > 0, let n = load.ramShare, n >= Double(thresholds.ramPct) {
      values.append(ResourceFinding(check: "High AI memory", reading: bytes(load.memory),
        hint: leader { $0.memory.map(Double.init) } + "Compare with installed memory. Shared pages can overlap.", target: "ram"))
    }
    if paired, let written = load.written,
       Double(written) / load.seconds >= Double(thresholds.writeMBps) * 1_000_000 {
      let reading = IncidentDisplay.measurement(Double(written) / load.seconds, "bytes/s")
      let scope = impact.ioSource?.contains("network") == true ? " Windows transfers include network and device I/O." : ""
      values.append(ResourceFinding(check: "High AI writes", reading: reading,
        hint: leader { $0.written.map(Double.init) } + "Compare child tools and host disk activity." + scope, target: "disk"))
    }
    if ["Serious", "Critical"].contains(load.thermal) {
      values.append(ResourceFinding(check: "System thermal state", reading: load.thermal,
                                    hint: "Check sustained CPU use and cooling.", target: "cpu"))
    }
    if !paired {
      values.append(ResourceFinding(check: "Rate sampling", reading: "Warming up",
                                    hint: "Two nearby samples are needed for rates.", target: "disk", severity: "info"))
    } else {
      if load.diskRead == nil || load.diskWrite == nil {
        values.append(ResourceFinding(check: "Host disk", reading: "Unavailable",
          hint: "Check storage counter access. Virtual hosts can hide devices.", target: "disk"))
      }
      let total = max(impact.rows.count,load.linked ?? 0)
      let read = impact.rows.filter { $0.read != nil && $0.taskIOPartial != true }.count
      let written = impact.rows.filter { $0.written != nil && $0.taskIOPartial != true }.count
      let cpu = impact.rows.filter { $0.cpu != nil }.count
      let memory = impact.rows.filter { $0.memory != nil }.count
      if read < total || written < total {
        values.append(ResourceFinding(check: "Process I/O", reading: "\(read)/\(total) read counters · \(written)/\(total) write counters",
          hint: "Only complete pairs are counted here. Totals may include partial readings.", target: "disk", severity: "info"))
      }
      if memory < total {
        values.append(ResourceFinding(check:"Sampling",reading:"Process memory · \(memory)/\(total) measured",
          hint:"The sum includes only processes reporting memory.",target:"ram",severity:"info"))
      }
      if cpu < total {
        values.append(ResourceFinding(check: "Process CPU", reading: "\(cpu)/\(total) measured",
          hint: "Check process lifetimes and permissions before comparing totals.", target: "cpu", severity: "info"))
      }
    }
    for note in impact.notes where note != impact.ioSource && note != impact.diskSource {
      values.append(ResourceFinding(check: "Sampling", reading: note, hint: "", target: "cpu", severity: "info"))
    }
    return values
  }

  func evaluate(_ impact: Impact?, now: Int) -> [ResourceFinding] {
    var values = impact.map(Self.resources) ?? [
      ResourceFinding(check: "Process monitoring", reading: "Unavailable",
                      hint: "Check the collector and latest sample time.", target: "settings", severity: "info"),
    ]
    if unreadable > 0 {
      values.append(ResourceFinding(check: "Unreadable logs", reading: String(unreadable),
        hint: "Check account access and source locations.", target: "settings"))
    }
    if partial {
      values.append(ResourceFinding(check: "Indexing", reading: "Partial",
        hint: "Check source coverage before comparing totals.", target: "history", severity: "info"))
    }
    for note in problems where !["Indexing local history", "Usage index is incomplete."].contains(note) {
      values.append(ResourceFinding(check: "Collection", reading: note, hint: "", target: "settings"))
    }
    if attention > 0 {
      values.append(ResourceFinding(check: "Agents to review", reading: String(attention),
        hint: "Inspect stop reasons, long runs and cache changes.", target: "agents"))
    }
    if !partial, let increase, let count = increase["sessions"], count > 0,
       let current = increase["current"], let previous = increase["previous"], Self.rising(current, previous) {
      let scope = count == 1 ? "One session" : "Largest increase among \(count) sessions"
      values.append(ResourceFinding(check: "Session tokens increased",
        reading: compact(current) + " vs " + compact(previous) + " in 15 min",
        hint: scope + ". Compare fresh input and output across the last two 15-minute windows in History.",
        target: "history"))
    }
    for agent in quiet where now >= agent.last {
      let elapsed = now - max(agent.last, agent.busySince ?? 0)
      values.append(ResourceFinding(check: "Busy signal", reading: agent.id + " · " + duration(elapsed),
        hint: "Check for a pending prompt or long tool call.", target: "agents", severity: "info", session: agent.id))
    }
    let fresh = QuotaPolicy.latest(limits, now: now)
    for index in sources.indices where QuotaPolicy.supported(index) {
      let provider = QuotaBridge.displayName(index)
      var hasWindow = false
      for minutes in QuotaPolicy.windows {
        guard let window = fresh[QuotaBridge.key(index, minutes)] else { continue }
        hasWindow = true
        let forecast = forecasts["\(index)-\(minutes)"].flatMap { $0 > now && $0 < window.reset ? $0 : nil }
        guard window.remaining <= 15 || forecast != nil else { continue }
        let reset = "Resets in " + duration(window.reset - now) + ". Compare the other windows."
        let hint = forecast.map { "At this pace the allowance may run out in " + duration($0 - now) + ". " } ?? ""
        values.append(ResourceFinding(check: provider + " · " + window.window,
          reading: pct(window.leftPct) + " left", hint: hint + reset, target: "quotas"))
      }
      if !hasWindow && reported.contains(provider) {
        values.append(ResourceFinding(check: provider, reading: "Quota unknown",
          hint: "Check the signed-in account and usage connection.", target: "quotas", severity: "info"))
      }
    }
    for label in detected.subtracting(reported).sorted() {
      values.append(ResourceFinding(check: label, reading: "No logs today",
        hint: "Check the log folder and account selection.", target: "settings", severity: "info"))
    }
    // The compact briefing presents only the first two items.
    return values.filter { $0.severity == "warning" } + values.filter { $0.severity != "warning" }
  }
}
