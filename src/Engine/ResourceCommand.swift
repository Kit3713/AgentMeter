import Foundation

struct ResourceOptions {
  let topic: String
  var sort: String, provider = "", scope = "all", limit = 5
  var tree = false, grouped = false, compact = false, sample = false, details = false
  var pid: Int?, at: Int?, interval: Range<Int>?
  var historical: Bool { at != nil || interval != nil }

  init(_ args: [String], now: Int) throws {
    let invalid = EngineFailure(ProcessReport.guide)
    guard let verb = args.first, ["impact", "disk", "diagnose", "power"].contains(verb),
          (1...32_503_680_000).contains(now) else { throw invalid }
    topic = verb
    sort = topic == "disk" ? "write" : "cpu"
    var since: String?, until: String?, seen = Set<String>()
    var it = args.dropFirst().makeIterator()
    while let argument = it.next() {
      let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      guard let part = parts.first, !part.isEmpty else { throw invalid }
      let flag = String(part)
      guard seen.insert(flag).inserted else { throw invalid }
      switch argument {
      case "--json": continue
      case "--compact": compact = true; continue
      case "--details" where topic != "diagnose": details = true; continue
      case "--sample": sample = true; continue
      case "--tree" where topic != "diagnose": tree = true; continue
      default: break
      }
      guard topic != "diagnose", let value = parts.count == 2 ? String(parts[1]) : it.next(),
            !value.isEmpty, !value.hasPrefix("--") else { throw invalid }
      switch flag {
      case "--limit":
        guard let n = Int(value), (1...100).contains(n) else { throw invalid }
        limit = n
      case "--pid":
        guard let n = Int(value), n > 0 else { throw invalid }
        pid = n
      case "--sort":
        let key = ["memory": "ram", "reads": "read", "writes": "write"][value] ?? value
        guard ["cpu", "ram", "read", "write", "gpu"].contains(key) else { throw invalid }
        sort = key
      case "--by" where ["provider", "providers"].contains(value): grouped = true
      case "--scope" where ["direct", "children", "all", "local"].contains(value): scope = value
      case "--provider":
        guard value.utf8.count <= 256, !value.utf8.contains(0) else { throw invalid }
        provider = (ProcessTracker.brand(value) ?? value).lowercased()
      case "--at":
        guard let t = Int(value), t > 0, t <= now else { throw invalid }
        at = t
      case "--since": since = value
      case "--until": until = value
      default: throw invalid
      }
    }
    guard !tree || !grouped else { throw invalid }
    if since != nil || until != nil {
      guard let since, at == nil, let start = Report.moment(since, now),
            let end = until.map({ Report.moment($0, now) })
              ?? (since == "yesterday" ? Report.moment("today", now) : now + 1),
            start >= 0, end > start, end <= now + 1 else { throw invalid }
      interval = start..<end
    }
    if details && (compact || !historical) { throw invalid }
    if historical && !seen.isSubset(of: ["--at", "--since", "--until", "--json", "--compact", "--details"]) {
      throw invalid
    }
    if topic == "power" && !seen.isSubset(of:["--at","--since","--until","--details","--sample","--json"]) {
      throw EngineFailure(PowerCommand.help)
    }
  }
}

enum ProcessReport {
  static let guide = """
    agentmeter impact [--provider NAME] [--sort cpu|ram|read|write|gpu] [--limit 1..100] [--json]
    agentmeter impact --tree [--pid ROOT] [--limit 1..100] [--json]
    agentmeter impact --by provider [--sort write] [--limit 5] [--json]
    agentmeter impact --at UNIX [--json]    archived interval covering that second
    agentmeter impact --since 1h|today|7d|month|all [--until YYYY-MM-DD] [--details] [--json]
    agentmeter disk [same options as impact] [--json]
    agentmeter diagnose [--sample] [--json]
    --scope all|direct|children|local filters live process rows. --pid alone selects one PID.
    --compact omits lists. --sample takes one paired OS reading without starting a collector.
    Sorting defaults to CPU for impact, process writes for disk. Default limit 5.
    CPU% is share of machine capacity. Cores are average logical cores in use.
    JSON cpuPercent and cpuPctRaw are measured machine share. cpuPct is capped at 100 for gauges.
    cpu is legacy percent per core. A true sampleSkew flags inconsistent host or process timing.
    load and impact describe global totals. matched covers filtered rows before --limit.
    read and written are interval bytes. readBps and writeBps are bytes per second.
    Windows process transfers include network and device I/O. Host disk counters are separate.
    GPU-ms/s estimates driver time, which can overlap. Missing values are unknown.
    Date ranges use sample end times in [since, until). --at joins usage by time only.
    --details includes up to 120 nonempty time buckets, with measured CPU, peak memory and I/O rates.
    Use agentmeter power for system and estimated AI watts, energy and coverage.
    """

  static func run(_ args: [String], now: Int, payload: ObjectMap = [:]) throws -> ObjectMap {
    let options = try ResourceOptions(args, now: now)
    if options.historical { return try history(options, now: now) }
    let capture: ResourceCapture
    if payload.isEmpty {
      capture = try ResourceCapture.local(now: now, options: options)
    } else {
      capture = try ResourceCapture.desktop(payload, now: now, topic: options.topic)
    }
    return try capture.output(options, now: now)
  }

  /// Qt owns OS counters and local dashboard IPC. Parse options before any
  /// sample. The rendering bridge never imports logs or starts a collector.
  static func bridge(_ args: [String], now: Int, payload: ObjectMap) throws -> ObjectMap {
    let flags = Array(args.dropFirst())
    switch args.first {
    case "findings":
      guard flags.isEmpty, let raw = payload["impact"] as? ObjectMap else { throw EngineFailure(guide) }
      let time = (payload["asOf"] as? Int).flatMap { (1...32_503_680_000).contains($0) ? $0 : nil } ?? now
      let cores = (payload["cores"] as? Int).flatMap { (1...65536).contains($0) ? $0 : nil } ?? 1
      let impact = Impact.desktop(raw, at: time, cores: cores)
      let checks = EngineDiagnostics(desktop: payload, now: time).evaluate(impact, now: time)
      return ["diagnostics": checks.map(\.json)]
    case "prepare":
      let options = try ResourceOptions(flags, now: now)
      return ["historical": options.historical, "sample": options.sample]
    case "cache", "dashboard":
      let options = try ResourceOptions(flags, now: now)
      guard !options.sample, !options.historical else { throw EngineFailure(guide) }
      let reading: ResourceCapture?
      if args.first == "dashboard" {
        guard payload["liveDashboard"] as? Bool == true else { return ["ready": false] }
        reading = try? ResourceCapture.desktop(payload, now: now, topic: options.topic)
      } else {
        reading = try? ResourceCapture.local(now: now, options: options)
      }
      guard let capture = reading, let load = capture.impact?.load,
            (0.1...95).contains(load.seconds) else { return ["ready": false] }
      let result = try capture.output(options, now: now)
      return ["ready": true, "text": try EngineRouter.output(flags, result: result)]
    case "command":
      guard !payload.isEmpty else { throw EngineFailure(guide) }
      let result = try run(flags, now: now, payload: payload)
      return ["text": try EngineRouter.output(flags, result: result)]
    default: throw EngineFailure(guide)
    }
  }

  static func text(_ result: ObjectMap, topic: String) -> String {
    let legacyWarning = result["legacyProcessIO"] as? Bool == true
      ? ["Earlier Linux process counters may include child I/O again after the parent waits."] : []
    if topic == "diagnose" {
      let notes = result["notes"] as? [String] ?? []
      return notes.isEmpty ? "No active warnings in measured data" : notes.joined(separator: "\n")
    }
    if let end = result["sampleEnd"] as? Int {
      var lines = [
        "Sample ending \(end) · \(pct(result["cpuPercent"] as? Double)) CPU · \(bytes(result["memoryBytes"] as? Int)) RAM · \(bytes(result["written"] as? Int)) written",
        "\(result["tokens"] as? Int ?? 0) tokens in \(result["records"] as? Int ?? 0) records · time overlap only",
      ]
      let amounts = result["tokensByModel"] as? [String: Int] ?? [:]
      if topic == "impact" { lines.append(ResourceMemoryBasis.current.explanation) }
      if let power = PowerSample.checked(result["power"]) {
        lines.append("Power · \(PowerPresentation.watts(power.systemW)) system · \(PowerPresentation.watts(power.aiW)) estimated AI · \(PowerPresentation.basis(power))")
      }
      for key in amounts.keys.sorted(by: {
        amounts[$0] == amounts[$1] ? $0 < $1 : amounts[$0, default: 0] > amounts[$1, default: 0]
      }) { lines.append("\(key) \(amounts[key, default: 0])") }
      return (lines + legacyWarning).joined(separator: "\n")
    }
    if let seconds = result["observedSeconds"] as? Double {
      let transfers = (result["ioSource"] as? String)?.hasPrefix("Windows process transfers") == true
      let incoming = transfers ? "Incoming transfers" : "Process reads"
      let outgoing = transfers ? "Outgoing transfers" : "Writes"
      var lines = ["Observed \(duration(Int(seconds))) · Average CPU \(pct(result["averageCPUPercent"] as? Double)) · Peak CPU \(pct(result["peakCPUPercent"] as? Double)) · Peak memory \(bytes(result["peakMemoryBytes"] as? Int))",
                   "\(incoming) \(bytes(result["read"] as? Int)) · \(outgoing) \(bytes(result["written"] as? Int)) · Direct \(bytes(result["direct"] as? Int)) · Children \(bytes(result["children"] as? Int))",
                   "Host disk reads \(bytes(result["diskRead"] as? Int)) · Writes \(bytes(result["diskWrite"] as? Int))"]
      if transfers { lines.append("Process transfers include file, network and device I/O.") }
      if topic == "impact" { lines.append(ResourceMemoryBasis.current.explanation) }
      if let start = result["from"] as? Int, let end = result["until"] as? Int,
         let e = PowerEnergy.checked(result["powerEnergy"],from:start,until:end) {
        lines.append("Energy · \(PowerPresentation.energy(e.systemWh)) system · \(PowerPresentation.energy(e.aiWh)) estimated AI · \(duration(Int(e.seconds))) covered · \(PowerPresentation.basis(e))")
      }
      if let elapsed = result["runtimeObservedSeconds"] as? Double, elapsed > 0,
         let used = result["runtimeCoreSeconds"] as? Double {
        lines.append("Local runtime subset · \(String(format: "%.1f", used)) core-seconds in \(duration(Int(elapsed)))")
      }
      if let coverage = result["coverage"] as? ObjectMap {
        if let gaps = coverage["gapSeconds"] as? Int, gaps > 0 {
          lines.append("No samples for \(duration(gaps)) of the selected interval.")
        }
        if let n = coverage["skewedSamples"] as? Int, n > 0 {
          lines.append("Check CPU timing for \(n) samples with inconsistent counters.")
        }
      }
      if let series = result["series"] as? [ObjectMap] {
        lines.append("Archive · \(series.count) nonempty time buckets · Latest sample time in each bucket")
        for row in series {
          guard let end = row["sampleEnd"] as? Int else { continue }
          func speed(_ key:String) -> String { IncidentDisplay.measurement(row[key] as? Double,"bytes/s") }
          let cpu = pct(row["cpuPercent"] as? Double)
          let memory = bytes(row["peakMemoryBytes"] as? Int)
          let io = "\(incoming) \(speed("readBps")) · \(outgoing) \(speed("writeBps"))"
          lines.append("\(end) · AI CPU \(cpu) · Peak RAM \(memory) · \(io) · Direct \(speed("directWriteBps")) · Children \(speed("childWriteBps"))")
        }
      }
      return (lines + legacyWarning).joined(separator: "\n")
    }
    guard let impact = result["impact"] as? ObjectMap else { return "Resource counters unavailable" }
    func rate(_ field: String, in row: ObjectMap) -> String {
      IncidentDisplay.measurement(row[field] as? Double, "bytes/s")
    }
    var lines = [
      "AI CPU \(pct(impact["cpuPercent"] as? Double)) · \(IncidentDisplay.measurement(impact["cpuCores"] as? Double, "cores")) · RAM \(bytes(impact["memoryBytes"] as? Int))",
      "AI reads \(rate("readBps", in:impact)) · Writes \(rate("writeBps", in:impact)) · Direct \(rate("directWriteBps", in:impact)) · Children \(rate("childWriteBps", in:impact))",
      "Host disk reads \(rate("diskReadBps", in:impact)) · Writes \(rate("diskWriteBps", in:impact))",
      impact["ioSource"] as? String ?? "",
    ]
    let host = impact["systemCPUPercent"] as? Double
    let available = impact["availableBytes"] as? Int, total = impact["physicalBytes"] as? Int
    if host != nil || available != nil || total != nil {
      let source = available == nil ? "" : " · " + ResourceMemoryBasis.current.available
      lines.insert("Host CPU \(pct(host)) · Available \(bytes(available)) of \(bytes(total)) RAM" + source,at:0)
    }
    if topic == "impact", impact["memoryBytes"] is NSNumber { lines.append(ResourceMemoryBasis.current.explanation) }
    if impact["noAIDetected"] as? Bool == true {
      lines.insert("No AI detected in checked processes.",at:0)
    }
    for service in impact["services"] as? [ObjectMap] ?? [] {
      guard let name = service["id"] as? String else { continue }
      lines.append("\(name) service · \(pct(service["cpuPercent"] as? Double)) CPU · \(bytes(service["memoryBytes"] as? Int)) RAM · separate scope")
    }
    if topic == "impact", let p = PowerSample.checked(impact["power"]) {
      lines.append("Power · \(PowerPresentation.watts(p.systemW)) system · \(PowerPresentation.watts(p.aiW)) estimated AI · \(PowerPresentation.watts(p.childrenW)) children · \(PowerPresentation.basis(p))")
    }
    if result["sampleSkew"] as? Bool == true {
      lines.append("CPU totals reflect different observation times. Check adjacent samples.")
    }
    if let matched = result["matched"] as? ObjectMap, let count = matched["count"] as? Int,
       count != impact["linkedProcesses"] as? Int {
      lines.append("Matched \(count) processes · \(pct(matched["cpuPercent"] as? Double)) CPU · \(bytes(matched["memoryBytes"] as? Int)) RAM · Write \(rate("writeBps", in:matched))")
    }
    if let note = result["gpuStatus"] as? String, topic == "impact" { lines.append(note) }
    for row in (result["clients"] ?? result["rows"]) as? [ObjectMap] ?? [] {
      let indent = String(repeating: "  ", count: min(32, row["depth"] as? Int ?? 0))
      var name = row["provider"] as? String ?? "Unknown"
      if let pid = row["pid"] as? Int, let tool = row["name"] as? String { name += " · \(tool) #\(pid)" }
      if let count = row["processes"] as? Int { name += " · \(count) processes" }
      let gpu = gpuText(row["gpuMsPerSecond"] as? Double)
      lines.append("\(indent)\(name) · \(pct(row["cpuPercent"] as? Double)) CPU · \(bytes(row["memoryBytes"] as? Int)) RAM · Read \(rate("readBps", in:row)) · Write \(rate("writeBps", in:row)) · GPU \(gpu) ms/s")
    }
    return lines.joined(separator: "\n")
  }
}
