import Foundation

struct LabQuery {
  let start: Int, end: Int, limit: Int
  let comparing: Bool, details: Bool
  let model: String?, runtime: String?, account: String?, state: String?
  let varying: String, before: String?, after: String?

  init(_ args: [String], now: Int) throws {
    var values = [String: String]()
    var valid = Set(["--since", "--until", "--limit", "--account", "--runtime", "--state",
                     "--model", "--json", "--details"])
    let action = args.first.flatMap { $0.hasPrefix("-") ? nil : $0 }
    guard action == nil || action == "summary" || action == "compare" else { throw EngineFailure(LabCommand.help) }
    comparing = action == "compare"
    if comparing { valid.formUnion(["--vary", "--before", "--after"]) }
    var it = args.dropFirst(action == nil ? 0 : 1).makeIterator()
    while let option = it.next() {
      guard valid.remove(option) != nil else { throw EngineFailure(LabCommand.help) }
      if ["--json", "--details"].contains(option) { values[option] = ""; continue }
      guard let value = it.next(), !value.hasPrefix("--"), !value.isEmpty, value.utf8.count <= 160 else {
        throw EngineFailure(LabCommand.help)
      }
      values[option] = value
    }
    details = values["--details"] != nil
    let since = values["--since"] ?? "7d"
    let until = values["--until"].map { Report.moment($0, now) }
      ?? (since == "yesterday" ? Report.moment("today", now) : now + 1)
    guard let start = Report.moment(since, now), start >= 0, let end = until, start < end, end <= now + 1,
          let limit = Int(values["--limit"] ?? "20"), (1...100).contains(limit) else {
      throw EngineFailure("Expected a valid range and --limit 1…100. See lab --help.")
    }
    self.start = start
    self.end = end
    self.limit = limit
    model = values["--model"]
    runtime = values["--runtime"]
    state = values["--state"]
    account = values["--account"]?.uppercased()
    varying = values["--vary"] ?? "runtime"
    before = values["--before"]
    after = values["--after"]
    if let runtime, !LabEvidence.runtimes.contains(runtime) { throw EngineFailure(LabCommand.help) }
    if let state, LabEvidence.State(rawValue: state) == nil { throw EngineFailure(LabCommand.help) }
    if comparing {
      guard let before, let after, before != after, ["runtime", "model"].contains(varying),
            [before, after].allSatisfy({
              $0.range(of: #"\A(?:sha256:)?[A-Za-z0-9][A-Za-z0-9._+-]{0,79}\z"#, options: .regularExpression) != nil
            }) else { throw EngineFailure("Use --before VERSION --after VERSION with two distinct builds and --vary runtime or model.") }
    }
  }

  var binSeconds: Int { max(1, (end - start + 47) / 48) }
  func bin(_ time: Int) -> Int? { details ? start + ((time - start) / binSeconds) * binSeconds : nil }

  /// Stable across rank, language and time-window changes. A comparison
  /// omits the varying build from its cohort, so include both requested
  /// versions here. Lengths keep model names containing separators distinct.
  /// Unknown and measured zero are different dimensions.
  func identified(_ input: [String:Any]) -> [String:Any] {
    var row = input
    let fields = ["source", "hostID", "platform", "runtime", "model", "runtimeVersion", "modelRevision",
                  "quantization", "contextTokens", "concurrency", "state", "queueDepth",
                  "inputBand", "cachedBand", "outputBand", "backend"]
    let dimensions: [String?] = fields.map { field in
      if let text = row[field] as? String { return text }
      if let count = row[field] as? Int { return String(count) }
      return nil
    }
    let values: [String?] = [comparing ? varying : "summary", before, after] + dimensions
    row["selectionKey"] = "lab1|" + values.map { value -> String in
      guard let text = value?.precomposedStringWithCanonicalMapping else { return "-" }
      return "\(text.utf8.count):\(text)"
    }.joined()
    if details {
      var parts = [row["source"] as? String, row["model"] as? String ?? "Runtime events",
                   row["hostID"] as? String, row["platform"] as? String, row["runtime"] as? String,
                   row["backend"] as? String, row["runtimeVersion"] as? String, row["modelRevision"] as? String,
                   row["quantization"] as? String].compactMap { $0 }
      if let context = row["contextTokens"] as? Int { parts.append("context \(context)") }
      if comparing {
        if let state = row["state"] as? String { parts.append(state) }
        if let active = row["concurrency"] as? Int { parts.append("\(active) active") }
        if let depth = row["queueDepth"] as? Int { parts.append("\(depth) queued") }
        for (key, name) in [("inputBand","in"), ("cachedBand","cached"), ("outputBand","out")] {
          guard let low = row[key] as? Int else { parts.append(name + " —"); continue }
          parts.append(name + (low == 0 ? " 0" : " \(low)–\(2 * low - 1)"))
        }
      }
      row["selectionTitle"] = parts.joined(separator:"  ·  ")
    }
    return row
  }
}

enum LabCommand {
  static let originNote = "Execution location depends on the exporter and can be unverified."
  static let help = """
    agentmeter lab [summary] [filters] [--details] [--json]
    agentmeter lab compare --before VERSION --after VERSION [--vary runtime|model] [filters] [--json]
    agentmeter lab devices [--json]
    Filters  --since 30m|24h|today|7d|all|YYYY-MM-DD|ISO8601  --until EXCLUSIVE
             --runtime ollama|lmstudio|llama.cpp|vllm|mlx  --account KEY  --model EXACT
             --state cold|warm  --limit 1..100
    Local, indexed usage only. The default covers seven local calendar days, up to 20 rows.
    Percentiles rank individual measured requests. --details adds tails and a sparse timeline.
    Output tokens/J uses positive exporter-attributed Wh paired to successful requests.
    Compare matches hardware identity, configuration and load. A slowdown calls for investigation.
    Only devices reads system GPU sensors. No inference calls or workload changes.
    """

  static func run(_ args: [String], now: Int, selectionKey: Report.SelectionKey? = nil) throws -> [String: Any] {
    if args.first == "devices" {
      guard args.count == 1 || args == ["devices", "--json"] else { throw EngineFailure(help) }
      return LabDevices.query(now: now)
    }
    let query = try LabQuery(args, now: now)
    let selected = Set(sources.indices.filter {
      sources[$0].enabled && sources[$0].kind == 6 && (query.account == nil || keys[$0] == query.account)
    })
    if selected.isEmpty {
      if query.account != nil { throw EngineFailure("Choose an enabled local source key. See agentmeter sources.") }
      return ["schema": 1, "state": "no-source", "rows": [], "matches": 0,
              "note": "Connect a dedicated local usage folder to inspect recorded requests."]
    }
    do {
      let archive = try Archive(resolveSessions: false)
      if query.comparing { return try report(query, archive: archive, selected: selected, usdPerKWh: nil, selectionKey:selectionKey) }
      // A bad price file must not obscure otherwise valid performance data.
      let settings = try? FinanceSettings.load()
      var value = try report(query, archive: archive, selected: selected, usdPerKWh: settings?.local?.usdPerKWh,
                             selectionKey:selectionKey)
      if settings == nil {
        value["costState"] = "configuration-error"
        value["note"] = "The electricity estimate is unavailable. Check Finance settings."
      }
      return value
    } catch let error as EngineFailure { throw error }
    catch { throw EngineFailure("Local history is unavailable. Check agentmeter index status.", 2) }
  }

  static func report(_ query: LabQuery, archive: Archive, selected: Set<Int>, usdPerKWh: Double?,
                     selectionKey: Report.SelectionKey? = nil) throws -> [String: Any] {
    let scan = LabScan(query: query, selectionKey:selectionKey)
    let settings = try archive.withSnapshot {
      let settings = try archive.settings()
      try archive.visit(query.start, query.end, only: selected, lab: true) { _, fact in
        try scan.add(time: fact.time, source: fact.source, model: fact.model, evidence: fact.counts.lab, counts: fact.counts)
      }
      if !query.comparing {
        try archive.visitLab(query.start, query.end, lifecycleOnly: true) { event in
          guard selected.contains(event.source), event.counts == nil, event.evidence.kind != .request else { return }
          try scan.add(time: event.time, source: event.source, model: event.model, evidence: event.evidence, counts: nil)
        }
      }
      return settings
    }
    return scan.result(settings: settings, usdPerKWh: usdPerKWh)
  }
}

private final class LabScan {
  let query: LabQuery
  private var groups = [LabGroup: LabStatistics]()
  private var pairs = [LabCohort: LabPair]()
  private static let limit = EngineFailure("Narrow the lab filters. Exact ranks cover up to 100,000 events, 256 builds or 1,024 matched groups.", 2)
  private var observed = 0, invalid = 0, metadataMissing = 0, unmatched = 0, remote = 0
  private let selectionKey: Report.SelectionKey?
  init(query: LabQuery, selectionKey: Report.SelectionKey?) {
    self.query = query
    self.selectionKey = selectionKey
  }

  func add(time: Int, source: Int, model: String, evidence: LabEvidence?, counts: Counts?) throws {
    if let filter = query.model, try (selectionKey?("model",model) ?? model) != filter { return }
    if counts?.telemetry?["remote-execution"] == 1 {
      if query.state == nil,
         query.runtime == nil || query.runtime == "ollama" { remote += 1 }
      return
    }
    guard query.runtime == nil || evidence?.runtime == query.runtime,
          query.state == nil || evidence?.state?.rawValue == query.state else { return }
    guard keys.indices.contains(source), model.utf8.count <= 160,
          !model.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { invalid += 1; return }
    if let c = counts {
      guard [c.fresh, c.cached, c.output, c.write ?? 0, c.reasoning ?? 0].allSatisfy({ (0...2_000_000_000).contains($0) }),
            (c.telemetry?.count ?? 0) <= 64,
            c.telemetry?.allSatisfy({ $0.key.utf8.count <= 64 && (0...2_000_000_000).contains($0.value) }) ?? true else {
        invalid += 1
        return
      }
    }
    observed += 1
    guard observed <= 100_000 else { throw Self.limit }
    if evidence == nil { metadataMissing += 1 }
    if query.comparing {
      guard let counts, let evidence, evidence.kind == .request, counts.telemetry?["finish-code"] != 5,
            let rawVersion = query.varying == "runtime" ? evidence.runtimeVersion : evidence.modelRevision
      else { unmatched += 1; return }
      let version = query.varying == "runtime" ? rawVersion : try selectionKey?("revision",rawVersion) ?? rawVersion
      guard version == query.before || version == query.after,
            let cohort = LabCohort.match(Fact(time: time, source: source, model: model, session: "", counts: counts),
                                         varying: query.varying) else { unmatched += 1; return }
      if pairs[cohort] == nil {
        guard pairs.count < 1_024 else { throw Self.limit }
        pairs[cohort] = LabPair()
      }
      let side = version == query.before ? pairs[cohort]!.before : pairs[cohort]!.after
      side.add(time: time, evidence: evidence, counts: counts)
    } else {
      let group = LabGroup(source: source, model: model, evidence: evidence)
      if groups[group] == nil {
        guard groups.count < 256 else { throw Self.limit }
        groups[group] = LabStatistics()
      }
      groups[group]!.add(time: time, evidence: evidence, counts: counts, bin: query.bin(time))
    }
  }

  func result(settings: [String: Int], usdPerKWh: Double?) -> [String: Any] {
    let partial = invalid > 0 || settings["partial"] == 1 || (settings["retentionCutoff"] ?? 0) > query.start
    var result: [String: Any] = [
      "schema": 1, "from": query.start, "until": query.end, "observations": observed,
      "withoutMetadata": metadataMissing, "invalid": invalid, "partial": partial,
      "remoteExcluded": remote,
      "state": partial ? "partial" : observed > 0 ? "recorded" : "no-records",
      "lastIndexed": settings["lastIndexed"] as Any? ?? NSNull(), "percentiles": "nearest-rank"
    ]
    if query.details { result["guide"] = LabStatistics.guide }
    if query.comparing {
      let selected = pairs.filter { $0.value.matched }
      let rows = selected.map { query.identified($0.value.json(cohort: $0.key, partial: partial)) }
        .sorted { before, after in
          let left = before["assessment"] as? String == "slower"
          let right = after["assessment"] as? String == "slower"
          if left != right { return left }
          let a = before["beforeRequests"] as? Int ?? 0, b = after["beforeRequests"] as? Int ?? 0
          if a != b { return a > b }
          return (before["selectionKey"] as? String ?? "") < (after["selectionKey"] as? String ?? "")
        }
      result["vary"] = query.varying
      result["before"] = query.before
      result["after"] = query.after
      result["matches"] = rows.count
      result["unmatchedRequests"] = unmatched + pairs.values.filter { !$0.matched }.reduce(0) { $0 + $1.before.total + $1.after.total }
      result["rows"] = Array(rows.prefix(query.limit))
      result["note"] = rows.isEmpty
        ? "No matched builds. Check host, versions, quantization, context, load and warm or cold state on both sides."
        : "Review slower groups on the same host. An association with an update does not establish its cause."
    } else {
      let selected = groups.sorted { a, b in
        if a.value.last != b.value.last { return a.value.last > b.value.last }
        return a.key.sortKey < b.key.sortKey
      }
      result["matches"] = groups.count
      result["usdPerKWh"] = usdPerKWh as Any? ?? NSNull()
      if query.details { result["binSeconds"] = query.binSeconds }
      result["rows"] = selected.prefix(query.limit).map { group, stats in
        let summary = stats.json(details: query.details, usdPerKWh: usdPerKWh)
        return query.identified(group.json.merging(summary) { a, _ in a })
      }
      result["note"] = "Request timings cover measured completions. Failures include out-of-memory events. Energy covers only attributed measurements."
    }
    if remote > 0, let note = result["note"] as? String {
      result["note"] = note + " Excluded \(remote) remote Ollama " + (remote == 1 ? "request." : "requests.")
    }
    if let note = result["note"] as? String { result["note"] = note + " " + LabCommand.originNote }
    return result
  }

}
