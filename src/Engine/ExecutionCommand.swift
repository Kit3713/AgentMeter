import Foundation

struct ExecutionOptions {
  let from: Int, until: Int, live: Bool
  let details: Bool, limit: Int, offset: Int
  let root: String?, state: String?, account: Int?

  init(_ args: [String], now: Int) throws {
    var options = [String: String](), it = args.makeIterator()
    let bad = EngineFailure("Invalid tree options. See agentmeter tree --help.")
    while let key = it.next() {
      guard options[key] == nil else { throw bad }
      if ["--json", "--details", "--compact"].contains(key) {
        options[key] = ""
        continue
      }
      guard ["--since", "--until", "--root", "--account", "--state", "--offset", "--limit"].contains(key),
            let value = it.next(), !value.isEmpty, value.utf8.count <= 240, !value.hasPrefix("--") else { throw bad }
      options[key] = value
    }
    let since = options["--since"] ?? "today"
    let end = options["--until"].map { Report.moment($0, now) }
      ?? (since == "yesterday" ? Report.moment("today", now) : now + 1)
    guard let start = Report.moment(since, now), let end, start >= 0, end > start, end <= now + 1,
          let size = Int(options["--limit"] ?? "50"), (1...1000).contains(size),
          let skip = Int(options["--offset"] ?? "0"), (0...50_000).contains(skip),
          options["--details"] == nil || options["--compact"] == nil else { throw bad }
    from = start
    until = end
    live = end == now + 1
    details = options["--details"] != nil
    limit = size
    offset = skip
    root = options["--root"]
    state = options["--state"]
    if let state, !["busy", "recent", "waiting", "finished", "unknown"].contains(state) { throw bad }
    if let value = options["--account"] {
      let matches = sources.indices.filter {
        sources[$0].enabled && (keys[$0].caseInsensitiveCompare(value) == .orderedSame ||
          providers[$0].caseInsensitiveCompare(value) == .orderedSame)
      }
      guard matches.count == 1 else { throw EngineFailure("Use one enabled account key from agentmeter sources.") }
      account = matches[0]
    } else {
      account = nil
    }
  }
}

enum ExecutionCommand {
  static let help = """
    agentmeter tree [--since today|1h|7d|all|ISO8601] [--until ISO8601]
      [--root ID] [--account KEY] [--state busy|recent|waiting|finished|unknown]
      [--limit 1..1000] [--offset N] [--details|--compact] [--json]

    Read local indexed responses, turns, helpers and the latest process sample.
    The default window starts at local midnight. The end is exclusive.
    Historical ranges omit current process counters. No files are reimported.
    --root shows the named branch. --state keeps matches and their descendants.
    --account restricts the tree to one source and associated processes.
    Rows appear parent first. Use nextOffset for additional pages (default 50 rows).
    Overall totals cover all matched rows before paging. Add only direct values.
    Inclusive measurements already contain the displayed node's descendants.
    Costs are API estimates in USD for priced records only. --details includes
    token components, tool and stop coverage, and measured process counts.
    CPU percent uses total host capacity. I/O covers the sampling interval.
    Process activity alone never implies a running agent or model inference.
    """
  static func run(_ args: [String], now: Int) throws -> [String: Any] {
    let options = try ExecutionOptions(args, now: now)
    let snapshot = options.live ? ExecutionSnapshot.load(now: now) : ExecutionSnapshot(now: now)
    let db = try? Archive()
    guard db != nil || snapshot.meter != nil || snapshot.impact != nil else {
      throw EngineFailure("No indexed usage or fresh activity. Start the collector or run agentmeter index.", 2)
    }
    do {
      return try ExecutionTree(options, archive: db, snapshot: snapshot).report()
    } catch let failure as EngineFailure { throw failure }
    catch { throw EngineFailure("Unable to read execution history.", 2) }
  }
}

extension ExecutionCommand {
  /// Compact plain-text fallback for an operator. Keep stable IDs visible so
  /// a second invocation can target exactly the branch that needs attention.
  static func table(_ result: [String: Any]) -> String {
    let rows = result["rows"] as? [[String: Any]] ?? []
    let coverage = result["coverage"] as? [String: Any] ?? [:]
    let matchCount = result["matches"] as? Int ?? 0
    let start = result["offset"] as? Int ?? 0
    var lines = ["Branch totals · \(matchCount) nodes · token usage and API estimates include descendants"]
    if coverage["archive"] as? String != "indexed" { lines.append("Usage archive unavailable.") }
    if coverage["partial"] as? Bool == true { lines.append("History coverage is partial.") }
    if let status = coverage["resources"] as? String, status != "fresh" {
      lines.append("Current process counters omitted (\(status)).")
    }
    if rows.isEmpty { lines.append("No matching activity on this page.") }
    for row in rows {
      let indent = String(repeating:"  ", count:min(row["depth"] as? Int ?? 0, 12))
      let totals = row["inclusive"] as? [String: Any] ?? [:]
      var fields = [indent + (row["id"] as? String ?? "?"), row["state"] as? String ?? "unknown"]
      if let outcome = row["outcome"] as? String { fields.append(outcome) }
      if let n = totals["total"] as? Int {
        fields.append("\(n) tokens")
        let priced = totals["pricedRecords"] as? Int ?? 0
        let records = totals["records"] as? Int ?? 0
        if let price = totals["estimatedUSD"] as? Double { fields.append(APICost.usd(price)) }
        if priced < records { fields.append("\(priced)/\(records) priced") }
      }
      if let cpu = totals["cpuPercent"] as? Double { fields.append(pct(cpu) + " CPU") }
      if let label = row["evidence"] as? String { fields.append(label) }
      lines.append(fields.joined(separator: " · "))
    }
    if result["truncated"] as? Bool == true {
      lines.append("Remaining rows start at --offset \(start + rows.count)")
    }
    return lines.joined(separator:"\n")
  }
}

extension ExecutionCommand {
  // Keep both clients' explanation of the same attribution in one place.
  static let evidence = [
    "session-log": "Grouped by account and the local short session ID.",
    "invalid-session": "The record has no usable session key. Its usage is unassigned.",
    "response-turn": "The provider reported this turn on the response. A boundary may be missing.",
    "turn-started": "A start was recorded. No matching end is visible in this period.",
    "turn-completed": "The provider reported completion for this turn.",
    "turn-aborted": "The provider reported that this turn was interrupted.",
    "turn-ended": "The latest observed turn ended. The session can run again.",
    "conflicting-times": "The reported end precedes the start. Duration is unavailable.",
    "helper-log": "A helper log identifies the parent session. The branch includes that usage once.",
    "conflicting-links": "Multiple links claim the response. Only its parent session is known.",
    "invalid-helper": "The helper key is unusable. Only its parent session is known.",
    "outside-turn": "The response falls outside the recorded turn. Only its session is known.",
    "conflicting-sessions": "More than one session claims this ID. Process counters remain separate.",
    "provider-wait": "The provider reported waiting and the corresponding process lifetime was verified.",
    "live-turn": "A recent provider turn is open. No completion has been observed.",
    "busy-signal": "A busy signal is present. A matching process lifetime could not be verified.",
    "busy-process": "The session reports activity and its process start identity matches.",
    "conflicting-turn-signals": "The activity snapshot and archived turn disagree. Refresh to check again.",
    "terminal-job": "A terminal job was observed without a matching process sample.",
    "terminal-process": "Job, process start identity and parent agree in the same sample.",
    "unbound-process": "No verified session owns this process. A running process alone does not prove work.",
    "os-parent": "The sampled parent PID and order of process start times agree.",
    "parent-identity-mismatch": "A process start is missing or inconsistent. This row stays separate.",
    "parent-unavailable": "The parent is absent. It may have exited, detached or been hidden.",
    "session-process": "The PID, process start identity and provider match one session in the same sample.",
    "conflicting-ancestry": "The observed parent links form a loop. These counters stay separate."
  ]
}
