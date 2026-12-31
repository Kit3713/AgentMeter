import Foundation

/// A provider turn can span multiple incremental reads. Each boundary is optional.
/// Keys are local fingerprints, scoped to source and short session ID.
struct ExecutionTurn {
  enum Boundary {
    case started, completed, aborted

    static let names: [String:Self] = [
      "task_started":.started, "turn_started":.started,
      "task_complete":.completed, "turn_complete":.completed, "turn_completed":.completed,
      "turn_aborted":.aborted
    ]

    init?(_ type: String?) {
      guard let type, let boundary = Self.names[type] else { return nil }
      self = boundary
    }
  }

  var source: Int
  var session: String
  var key: String
  var started: Int?
  var ended: Int?
  var aborted: Bool

  /// Use the same small, deterministic local fingerprint as tool call deduplication.
  /// This is a correlation hint scoped to a provider session, never authorization.
  static func key(_ value: String?) -> String? {
    guard let value, !value.isEmpty, value.utf8.count <= 256, !value.utf8.contains(0) else { return nil }
    return fingerprint(value)
  }
  private static func fingerprint(_ value: String) -> String {
    let n = UInt64(truncatingIfNeeded: LogReader.fingerprint(value.utf8))
    let hex = String(n, radix: 16)
    return String(repeating: "0", count: 16 - hex.count) + hex
  }

  // Older event_msg records can omit a turn ID. Save their start/end signal
  // at the session's time resolution. No response is assigned by proximity,
  // and these markers never establish a turn duration or a separate child.
  static func sessionMarker(at time: Int) -> String {
    fingerprint("\u{0}session-boundary/\(time)")
  }

  var providerKey: String? {
    if let at = started ?? ended, key == Self.sessionMarker(at:at) { return nil }
    return key
  }

  // A long-running turn can remain active through measured responses.
  // A response explicitly belonging to another turn is not a heartbeat.
  static func canRefresh(_ key:String?, from start:Int, with response:String?, at time:Int) -> Bool {
    guard time - start > 900, let key, let response else { return true }
    return key == response
  }
}

/// Cache-only live evidence. A recent token event alone cannot identify a process.
/// Require one simultaneous observation and a unique process lifetime for a join.
struct ExecutionSnapshot {
  let now: Int
  let meter: Meter?
  let impact: Impact?
  let meterState: String
  let impactState: String
  let processes: [Int: ImpactRow]
  let owners: [Int: String]
  let jobOwners: [Int: String]
  let duplicatedProcesses: Set<Int>
  let duplicatedSessions: Set<String>
  let agents: [Agent]

  static func waitSignal(_ status: String) -> String? {
    switch status {
    case "waiting": return "Waiting"
    case "waiting_for_input": return "Waiting for input"
    case "waiting_for_permission": return "Waiting for permission"
    default: return nil
    }
  }

  static func state(_ time: Int?, now: Int) -> String {
    guard let time else { return "missing" }
    if time < now - 90 { return "stale" }
    if time > now + 5 { return "clock-skew" }
    return "fresh"
  }

  static func read<T: Decodable>(_ type: T.Type, _ file: URL) -> T? {
    // Snapshots are replaced atomically. Do not follow links or decode arbitrary
    // sized payloads when an invalid, incomplete or old cache is encountered.
    let limit = 32 * 1024 * 1024
    guard let info = try? file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]),
          info.isRegularFile == true, info.isSymbolicLink == false, let bytes = info.fileSize, bytes <= limit,
          let data = try? Data(contentsOf: file), data.count <= limit else { return nil }
    return try? JSONDecoder().decode(type, from: data)
  }

  static func load(now: Int) -> ExecutionSnapshot {
    let current = ExecutionSnapshot(now: now, meter: read(Meter.self, cache), impact: read(Impact.self, Impact.file))
    guard current.impact == nil, current.meter == nil, let sample = HeadlessSample.read(now:now) else {
      return current
    }
    return ExecutionSnapshot(now:now,meter:try? sample.usage(now:now).meter,impact:sample.impact)
  }

  init(now: Int, meter: Meter? = nil, impact: Impact? = nil) {
    self.now = now
    meterState = meter?.matchesProfiles == false ? "profile-mismatch" : Self.state(meter?.updated, now: now)
    impactState = Self.state(impact?.load.t, now: now)
    self.meter = meterState == "fresh" ? meter : nil
    self.impact = impactState == "fresh" ? impact : nil

    var rows = [Int: ImpactRow](), duplicates = Set<Int>()
    for row in self.impact?.rows ?? [] where row.id > 0 {
      if rows.updateValue(row, forKey: row.id) != nil { duplicates.insert(row.id) }
    }
    for id in duplicates { rows[id] = nil }
    processes = rows
    duplicatedProcesses = duplicates

    // Several profiles can mention the same process. Ambiguity invalidates all
    // candidates, regardless of the order of profiles and jobs in the file.
    var claims = [Int: String](), jobClaims = [Int: String]()
    var conflicts = Set<Int>(), seen = Set<String>(), multiple = Set<String>()
    let waits = self.meter?.waiting ?? []
    let waitIDs = Set(waits.map(\.id))
    let activity = (self.meter?.recent ?? []) + (self.meter?.quietReview ?? [])
    agents = waits + activity.filter {
      if waitIDs.contains($0.id) { multiple.insert($0.id); return false }
      return true
    }
    for agent in agents where !seen.insert(agent.id).inserted { multiple.insert(agent.id) }
    duplicatedSessions = multiple
    if let stamp = self.meter?.updated, stamp == self.impact?.load.t {
      for agent in agents {
        guard !multiple.contains(agent.id), let pid = agent.processID, let born = agent.processBorn, born > 0,
              let row = rows[pid], row.born == born, !row.child, sources.indices.contains(agent.provider),
              sources[agent.provider].enabled, agent.id.hasPrefix(keys[agent.provider] + "-"),
              ProcessTracker.brand(row.name) == row.provider else { continue }
        let family = Report.family(agent.provider)
        guard row.provider == (family == "Claude Code" ? "Claude" : family) else { continue }
        if claims.updateValue(agent.id, forKey: pid) != nil { conflicts.insert(pid) }
      }
      for pid in conflicts { claims[pid] = nil }
      for agent in agents {
        guard let owner = agent.processID, claims[owner] == agent.id,
              let ownerBorn = agent.processBorn else { continue }
        for job in agent.jobs ?? [] {
          guard let born = job.processBorn, born >= ownerBorn, let child = rows[job.pid],
                child.parent == owner, child.id != owner, child.born == born, job.start <= stamp else { continue }
          if jobClaims.updateValue(job.id, forKey: job.pid) != nil { conflicts.insert(job.pid) }
        }
      }
      for pid in conflicts { jobClaims[pid] = nil }
    }
    owners = claims
    jobOwners = jobClaims
  }

  func process(for agent: Agent) -> ImpactRow? {
    guard let pid = agent.processID, owners[pid] == agent.id,
          let row = processes[pid], row.born == agent.processBorn else { return nil }
    return row
  }

  func process(for job: TerminalJob, owner: Agent) -> ImpactRow? {
    guard let parent = process(for: owner), jobOwners[job.pid] == job.id,
          let row = processes[job.pid], row.parent == parent.id, row.born == job.processBorn else { return nil }
    return row
  }
}
