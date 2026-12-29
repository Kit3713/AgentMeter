import Foundation

/// A dashboard saves a query, never a copy of the events it matched. Relative ranges
/// resolve when opened. Revealing identifiers always requires a fresh opt-in.
enum AnalyticsCommand {
  static let help = """
    agentmeter analytics [--since TIME] [--until TIME] [--timezone IANA]
      [--compare | --compare-since TIME --compare-until TIME]
      [--by all|machine|provider|account|model|project|task|session|agent|helper|day|hour|weekday|heatmap]
      [--metric METRIC] [--limit 1..1000] [--offset N] [--heatmap] [--details | --compact]
      [--provider FAMILY] [--account KEY] [--model TEXT | --exact-model ID]
      [--project NAME] [--task NAME] [--session ID] [--agent KEY] [--helper SESSION/ID]
      [--hour 0..23] [--weekday 1..7] [--fleet] [--machine ID] [--labels] [--json | --csv]
    agentmeter analytics save NAME [--replace] [query options]
    agentmeter analytics list | open NAME [--labels] [--csv | --json] | remove NAME --apply
    TIME accepts Unix seconds, ISO 8601, YYYY-MM-DD or a query shortcut like today or 7d.
    Intervals include the start and exclude the end. Monday is 1. Compare uses the
    preceding equal number of seconds. Defaults are 7d, provider, total and 50 rows.
    Use query metrics or span-seconds. --details includes timing percentile buckets.
    --compact limits each row to the selected value, token total and reporting coverage.
    Use --unassigned-project, --unassigned-task or --unassigned-helper for missing allocations.
    For synchronized Fleet usage, --by model, session or helper uses separately
    authorized details. --exact-model ID and --session ID use opaque 32-digit
    lowercase hex keys. --helper takes SESSION/HELPER with two such keys.
    --unassigned-account, --unassigned-model, --unassigned-session and
    --unassigned-helper include records without the corresponding link.
    Aggregate-only minutes and missing links stay unassigned. Check coverage.
    Dashboard names accept 1–48 lowercase letters, digits, hyphens and underscores.
    Labels are local identifiers. A saved view cannot enable --labels automatically.
    Use --since all --by agent for observed lifetimes. An agent is one session's
    direct usage or a linked helper. --agent KEY accepts SESSION or SESSION/ID.
    Conflicting helper links remain under --unassigned-agent. A session includes
    all of its helpers. Agent keys identify recorded software activity only.
    Fleet supports total, input, cached, output, uncached and responses from synced usage,
    or cpu-pct, memory-bytes, write-bps and runtime-cpu-pct from sampled reports.
    Names and IDs are masked unless --labels is specified. Exports go to stdout.
    """

  static func run(_ args: [String], now: Int) throws -> [String: Any] {
    try run(args, now: now, archiveURL: Archive.file,
            directory: support.appendingPathComponent("Analytics", isDirectory: true))
  }

  static func run(_ args: [String], now: Int, archiveURL: URL, directory: URL) throws -> [String: Any] {
    var options = args
    let interactive = options.first == "workspace"
    if interactive {
      options.removeFirst()
      guard options.contains("--labels"), !options.contains("--csv"),
            options.first == "open" || options.first?.hasPrefix("--") == true else {
        throw EngineFailure("The local analytics workspace requires --labels and accepts read-only options.")
      }
    }
    let views = AnalyticsViews(directory: directory)
    var opened: String?
    if let action = options.first, !action.hasPrefix("--") {
      options.removeFirst()
      if action == "list" {
        guard options.isEmpty || options == ["--json"] else { throw EngineFailure("Use analytics list [--json].") }
        return ["schema": 1, "dashboards": try views.names()]
      }
      guard ["save", "open", "remove"].contains(action), let name = options.first, AnalyticsViews.valid(name)
      else { throw EngineFailure("Use analytics save, open or remove with a short dashboard name.") }
      options.removeFirst()
      switch action {
      case "save":
        let replace = options.contains("--replace")
        if let i = options.firstIndex(of: "--replace") { options.remove(at: i) }
        let query = try AnalyticsQuery(options, now: now)
        guard !query.csv else { throw EngineFailure("Use --csv when opening a dashboard.") }
        let stored = options.filter { !["--json", "--labels"].contains($0) }
        try views.save(name, args: stored, replace: replace)
        return ["schema": 1, "saved": name]
      case "remove":
        guard options.filter({ $0 != "--json" }) == ["--apply"], options.count <= 2 else {
          throw EngineFailure("Remove one dashboard with analytics remove NAME --apply.")
        }
        try views.remove(name)
        return ["schema": 1, "removed": name]
      default:
        guard options.allSatisfy({ ["--json", "--csv", "--labels"].contains($0) }) else {
          throw EngineFailure("Use analytics open NAME [--labels] [--csv | --json].")
        }
        options = try views.read(name) + options
        opened = name
      }
    }
    let query = try AnalyticsQuery(options, now: now, interactive: interactive)
    let started = ProcessInfo.processInfo.systemUptime
    let report = AnalyticsReport(query)
    if query.fleet {
      try report.readFleet(now: now)
    } else if interactive && !fm.fileExists(atPath: archiveURL.path) {
      report.current.coverage = ["state": "missing"]
      report.current.warnings.append("No local index yet. Check sources or open a cached Fleet view.")
    } else {
      try report.readLocal(archiveURL)
    }
    var result = report.result()
    if interactive {
      let saved = try? views.names()
      if saved == nil {
        let warnings = (result["warnings"] as? [String] ?? []) + ["Saved dashboards are unavailable."]
        result["warnings"] = warnings
      }
      try AnalyticsWorkspace.attach(to: &result, report: report, saved: saved ?? [])
    }
    if let opened, query.labels && !report.hiddenFleetSelection {
      result["dashboard"] = opened
      result["options"] = options.filter { !["--json", "--csv", "--labels"].contains($0) }
    }
    let output = query.csv ? ["csv": AnalyticsExport.csv(result)] : result
    if let expiry = report.detailExpiresAt, expiry <= now + Int(ProcessInfo.processInfo.systemUptime - started) {
      throw EngineFailure("Fleet detail permission expired. Check the current grant and refresh the view.", 2)
    }
    return output
  }
}

struct AnalyticsQuery {
  static let groups = ["all", "machine", "provider", "account", "model", "project", "task",
                       "session", "agent", "helper", "day", "hour", "weekday", "heatmap"]
  static let hostMetrics = ["cpu-pct", "memory-bytes", "write-bps", "runtime-cpu-pct"]
  static let syncedMetrics = ["total", "input", "cached", "output", "uncached", "responses"]
  static let fleetDetailGroups = ["model", "session", "helper"]
  static let fleetScopes = ["machine", "all", "hour", "day", "weekday", "heatmap"]
  static let fleetUsageScopes = fleetScopes + ["provider", "account"] + fleetDetailGroups
  static let fleetIDs = ["--exact-model", "--session", "--helper"]
  static let detailSelectors = fleetIDs + ["--unassigned-model", "--unassigned-session", "--unassigned-helper"]
  private static let values: Set<String> = [
    "--since", "--until", "--compare-since", "--compare-until", "--timezone", "--by", "--metric",
    "--limit", "--offset", "--machine", "--provider", "--account", "--model", "--exact-model",
    "--session", "--agent", "--helper", "--project", "--task", "--hour", "--weekday"
  ]
  private static let switches: Set<String> = [
    "--json", "--csv", "--details", "--compact", "--compare", "--heatmap", "--labels", "--fleet",
    "--unassigned-project", "--unassigned-task", "--unassigned-agent", "--unassigned-helper", "--unassigned-account",
    "--unassigned-model", "--unassigned-session"
  ]

  let period: Range<Int>
  let comparison: Range<Int>?
  let zone: TimeZone
  let group: String
  let metric: String
  let limit: Int
  let offset: Int
  let filters: [String: String]
  let weekday: Int?
  let hour: Int?
  let fleet: Bool
  let fleetDetails: Bool
  let hostMetric: Bool
  let interactive: Bool
  let heatmap: Bool
  let labels: Bool
  let details: Bool
  let compact: Bool
  var overallDetails: Bool { details || (heatmap && !compact) }
  let csv: Bool
  let projectNeeded: Bool
  let helperNeeded: Bool

  init(_ args: [String], now: Int, interactive: Bool = false) throws {
    self.interactive = interactive
    var options = [String: String]()
    var it = args.makeIterator()
    while let key = it.next() {
      guard options[key] == nil else { throw EngineFailure("Duplicate analytics option.") }
      if Self.switches.contains(key) { options[key] = ""; continue }
      guard Self.values.contains(key), let raw = it.next(), !raw.hasPrefix("--"), raw.utf8.count <= 512,
            !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
      else { throw EngineFailure("Invalid analytics option. Try agentmeter analytics --help.") }
      options[key] = raw
    }
    guard options["--model"] == nil || options["--exact-model"] == nil,
          options["--exact-model"] == nil || options["--unassigned-model"] == nil,
          options["--compact"] == nil || options["--details"] == nil,
          options["--json"] == nil || options["--csv"] == nil,
          ["project", "task", "agent", "helper", "account", "session", "model"].allSatisfy({
            options["--" + $0] == nil || options["--unassigned-" + $0] == nil
          }) else { throw EngineFailure("Conflicting analytics options.") }
    let selectedZone: TimeZone
    if let id = options["--timezone"] {
      guard let tz = TimeZone(identifier: id) else { throw EngineFailure("Unknown time zone. Try UTC.") }
      selectedZone = tz
    } else { selectedZone = .current }
    func time(_ value: String) throws -> Int {
      if value.allSatisfy({ $0.isASCII && $0.isNumber }), let stamp = Int(value) { return stamp }
      guard let stamp = Report.moment(value, now, timeZone: selectedZone) else {
        throw EngineFailure("Invalid time. Use a query shortcut, Unix seconds or an ISO 8601 date.")
      }
      return stamp
    }
    func range(_ lower: Int, _ upper: Int) throws -> Range<Int> {
      guard lower >= 0, upper > lower, upper <= now + 1 else {
        throw EngineFailure("Supply a nonempty period ending no later than the current second.")
      }
      return lower..<upper
    }
    let since = options["--since"] ?? "7d"
    let end = try options["--until"].map(time) ?? (since == "yesterday" ? time("today") : now + 1)
    let window = try range(time(since), end)
    if options["--compare-since"] != nil || options["--compare-until"] != nil {
      guard let first = options["--compare-since"], let last = options["--compare-until"], options["--compare"] == nil else {
        throw EngineFailure("Supply both comparison times or use --compare alone.")
      }
      comparison = try range(time(first), time(last))
    } else if options["--compare"] != nil {
      comparison = try range(window.lowerBound - window.count, window.lowerBound)
    } else { comparison = nil }
    let selectedGroup = options["--by"] ?? (options["--fleet"] != nil ? "machine" : "provider")
    let selectedMetric = options["--metric"] ?? "total"
    guard Self.groups.contains(selectedGroup) else { throw EngineFailure("Unknown analytics grouping.") }
    let resource = Self.hostMetrics.contains(selectedMetric)
    if options["--fleet"] != nil {
      let supported = resource ? Self.fleetScopes : Self.fleetUsageScopes
      var unsupported = ["--model", "--agent", "--unassigned-agent",
                         "--task", "--project", "--unassigned-project", "--unassigned-task"]
      if resource { unsupported += ["--account", "--unassigned-account", "--provider"] + Self.detailSelectors }
      guard supported.contains(selectedGroup), resource || Self.syncedMetrics.contains(selectedMetric),
            !unsupported.contains(where: { options[$0] != nil }) else {
        throw EngineFailure("The selected Fleet reports do not expose this filter, grouping or metric.")
      }
      for key in Self.fleetIDs {
        guard let raw = options[key] else { continue }
        let parts = raw.components(separatedBy: "/")
        guard parts.count == (key == "--helper" ? 2 : 1), parts.allSatisfy(FleetID.valid) else {
          throw EngineFailure("Use the opaque Fleet key from --labels. A helper key is SESSION/HELPER.")
        }
        if key == "--helper" && (options["--unassigned-session"] != nil ||
                                  options["--session"].map({ $0 != parts[0] }) == true) {
          throw EngineFailure("The Fleet helper must belong to the selected session.")
        }
      }
    } else {
      guard options["--machine"] == nil || options["--machine"] == "local",
            options["--unassigned-account"] == nil, options["--unassigned-model"] == nil,
            options["--unassigned-session"] == nil, Report.metrics.contains(selectedMetric) || selectedMetric == "span-seconds"
      else { throw EngineFailure("Use local query metrics or select a remote machine with --fleet.") }
    }
    func number(_ key: String, _ allowed: ClosedRange<Int>) throws -> Int? {
      guard let raw = options[key] else { return nil }
      guard let n = Int(raw), allowed.contains(n) else { throw EngineFailure("Out of range analytics option \(key).") }
      return n
    }
    weekday = try number("--weekday", 1...7)
    hour = try number("--hour", 0...23)
    offset = try number("--offset", 0...1_000_000) ?? 0
    limit = try number("--limit", 1...1000) ?? (selectedGroup == "heatmap" ? 168 : 50)
    if options["--details"] != nil, limit > 250 {
      throw EngineFailure("Use up to 250 detailed rows at once. Continue with --offset.")
    }
    period = window
    group = selectedGroup
    metric = selectedMetric
    zone = selectedZone
    filters = options
    fleet = options["--fleet"] != nil
    fleetDetails = fleet && (Self.fleetDetailGroups.contains(selectedGroup) ||
      Self.detailSelectors.contains { options[$0] != nil })
    hostMetric = resource
    heatmap = interactive || options["--heatmap"] != nil
    labels = options["--labels"] != nil
    details = options["--details"] != nil
    compact = !interactive && options["--compact"] != nil
    csv = options["--csv"] != nil
    projectNeeded = selectedGroup == "project" || selectedGroup == "task" ||
      ["--project", "--task", "--unassigned-project", "--unassigned-task"].contains { options[$0] != nil }
    helperNeeded = projectNeeded || selectedGroup == "helper" || selectedGroup == "agent" ||
      options["--helper"] != nil || options["--unassigned-helper"] != nil ||
      options["--agent"] != nil || options["--unassigned-agent"] != nil
  }
}

private struct AnalyticsViews {
  struct Document: Codable {
    let schema: Int
    let options: [String]
  }
  let directory: URL

  static func valid(_ name: String) -> Bool {
    name.range(of: #"\A[a-z0-9][a-z0-9_-]{0,47}\z"#, options: .regularExpression) != nil
  }
  private func file(_ name: String) -> URL {
    directory.appendingPathComponent("view-" + name + ".json")
  }
  private func validDirectory(create: Bool = false) throws -> Bool {
    guard create || fm.fileExists(atPath: directory.path) else { return false }
    do { try IndexDatabase.ensureDirectory(directory) }
    catch { throw EngineFailure("The dashboard directory is unavailable.", 2) }
    return true
  }
  func names() throws -> [String] {
    guard try validDirectory() else { return [] }
    let names = try fm.contentsOfDirectory(atPath: directory.path).compactMap { path -> String? in
      guard path.hasPrefix("view-"), path.hasSuffix(".json") else { return nil }
      let name = String(path.dropFirst(5).dropLast(5))
      return Self.valid(name) ? name : nil
    }
    return names.sorted()
  }
  private static let maxBytes = 32_768
  private func contents(_ url: URL) -> Data? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    return try? handle.read(upToCount: Self.maxBytes + 1)
  }
  func read(_ name: String) throws -> [String] {
    let url = file(name)
    guard try validDirectory(),
          let fields = try? fm.attributesOfItem(atPath: url.path),
          fields[.type] as? FileAttributeType == .typeRegular,
          let data = contents(url), data.count <= Self.maxBytes,
          let document = try? JSONDecoder().decode(Document.self, from: data), document.schema == 1,
          !document.options.contains(where: { ["--labels", "--csv", "--json"].contains($0) }) else {
      throw EngineFailure("This dashboard is missing or incompatible.", 2)
    }
    return document.options
  }
  func save(_ name: String, args: [String], replace: Bool) throws {
    guard try validDirectory(create: true) else { throw EngineFailure("Cannot create the dashboard directory.", 2) }
    let url = file(name)
    let existing = fm.fileExists(atPath: url.path)
    if existing {
      guard replace else { throw EngineFailure("Dashboard exists. Use --replace to update it.") }
      _ = try read(name)
    }
    let data = try JSONEncoder().encode(Document(schema: 1, options: args))
    guard data.count <= Self.maxBytes else { throw EngineFailure("This dashboard has too many options.") }
    do {
      // Replacement is explicit. For a new view publish only a completed file,
      // leaving an existing name untouched if another writer won the race.
      let staged = existing ? url : directory.appendingPathComponent("." + UUID().uuidString + ".partial")
      defer { if !existing { try? fm.removeItem(at: staged) } }
      if existing { try StateFile.replace(data,to:staged) }
      else { try data.write(to:staged,options:.withoutOverwriting) }
      #if !os(Windows)
      try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
      #endif
      if !existing { try fm.moveItem(at: staged, to: url) }
    } catch { throw EngineFailure("Could not save the dashboard.", 2) }
  }
  func remove(_ name: String) throws {
    _ = try read(name)
    do { try fm.removeItem(at: file(name)) }
    catch { throw EngineFailure("Could not remove the dashboard.", 2) }
  }
}
