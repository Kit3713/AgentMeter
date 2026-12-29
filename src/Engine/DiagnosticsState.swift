import Foundation

struct IncidentOptions {
  enum Action: String { case list, poll, ack, unack, clear }
  let action: Action
  var id: String?, rule: IncidentObservation.Rule?, severity: String?, host: String?
  var details = false, fleet = false, display = false
  var at: Int?
  var limit = 20, cooldown = 3600, acknowledgement = 3600

  static let help = """
    agentmeter incidents [list|poll|ack ID|unack ID|clear ID] [--fleet | --host HOST] [--details] [--json]
      list [--at UNIX]                  Inspect current or replay archived readings. No writes.
      poll [--cooldown 60..86400]       Emit new, due and recovered rows. Save state locally.
      ack ID [--for 60..604800]          Mute a current finding for N seconds. Default 3600.
      unack ID                           Resume notifications for a current finding.
      clear ID                           Dismiss a measured recovery. Active findings stay open.
      --display                          Include localized summaries for the desktop.
      list and poll filters              --rule NAME --severity review|warning --limit 1..200
    The default is this computer. Fleet queries read cached reports without contacting peers.
    Recent 15 minutes vs up to 24 earlier hours on the same host. Empty results may reflect
    missing evidence. Check coverage. Live agent and job checks cannot be replayed.
    Rules: \(IncidentObservation.Rule.allCases.map(\.rawValue).joined(separator: ", "))
    """

  init(_ arguments: [String], now: Int) throws {
    let invalid = EngineFailure(Self.help)
    guard (1...32_503_680_000).contains(now) else { throw invalid }
    var args = arguments[...]
    if let first = args.first, !first.hasPrefix("--") {
      guard let value = Action(rawValue: first) else { throw invalid }
      action = value
      args = args.dropFirst()
    } else { action = .list }
    if action == .ack || action == .unack || action == .clear {
      guard let id = args.popFirst(), Self.valid(id) else { throw invalid }
      self.id = id
    }
    var seen = Set<String>()
    while let flag = args.popFirst() {
      guard seen.insert(flag).inserted else { throw invalid }
      switch flag {
      case "--json": continue
      case "--details": details = true
      case "--display": display = true; details = true
      case "--fleet": fleet = true
      default:
        guard let value = args.popFirst(), !value.hasPrefix("--"), !value.isEmpty else { throw invalid }
        switch flag {
        case "--host" where value.utf8.count <= 64: host = value
        case "--at" where action == .list:
          guard let n = Int(value), (1...now).contains(n) else { throw invalid }
          at = n
        case "--limit" where id == nil:
          guard let n = Int(value), (1...200).contains(n) else { throw invalid }
          limit = n
        case "--rule" where id == nil:
          guard let r = IncidentObservation.Rule(rawValue: value) else { throw invalid }
          rule = r
        case "--severity" where id == nil && ["warning", "review"].contains(value): severity = value
        case "--cooldown" where action == .poll:
          guard let n = Int(value), (60...86_400).contains(n) else { throw invalid }
          cooldown = n
        case "--for" where action == .ack:
          guard let n = Int(value), (60...604_800).contains(n) else { throw invalid }
          acknowledgement = n
        default: throw invalid
        }
      }
    }
    guard !fleet || host == nil else { throw invalid }
    if host != nil { fleet = true }
  }

  static func valid(_ id: String) -> Bool {
    id.utf8.count == 16 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  func matches(_ check: IncidentObservation) -> Bool {
    (rule == nil || rule == check.rule) && (severity == nil || severity == check.severity)
      && matches(host: check.host) && (id == nil || id == check.id)
  }

  func matches(host alias: String) -> Bool {
    host.map { $0.caseInsensitiveCompare(alias) == .orderedSame } ?? true
  }
}

/// Only explicit poll / ack actions write anything. The ledger stores opaque
/// scope keys and timestamps, never observations, user paths or session content.
struct IncidentState: Codable, Equatable {
  struct Entry: Codable, Equatable {
    var changed: Int, muted = 0, next = 0
  }
  private(set) var schema = 1
  private(set) var entries = [String: Entry]()
  static let lifetime = 604_800
  static let capacity = 4096

  private static func read(_ url: URL) throws -> IncidentState {
    guard fm.fileExists(atPath: url.path) else { return IncidentState() }
    let meta = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    let limit = 524_288
    guard meta.isRegularFile == true, meta.isSymbolicLink == false,
          let size = meta.fileSize, size <= limit else { throw EngineFailure("Invalid incident state file.", 2) }
    let data = try Data(contentsOf: url)
    guard data.count <= limit, let state = try? JSONDecoder().decode(Self.self, from: data),
          state.schema == 1, state.entries.count <= capacity, state.entries.allSatisfy({ id, entry in
            IncidentOptions.valid(id) && (1...32_503_680_000).contains(entry.changed)
              && (0...entry.changed + lifetime).contains(entry.muted)
              && (0...entry.changed + 86_400).contains(entry.next)
          }) else {
      throw EngineFailure("Cannot validate incident state. Preserve the file before restoring a known good copy.", 2)
    }
    return state
  }

  static func apply(_ options: IncidentOptions, to scan: IncidentScan, file: URL,
                    expectedState:String? = nil) throws -> [String: Any] {
    do {
      if options.at != nil || options.action == .list {
        var state = options.at == nil ? try read(file) : IncidentState()
        return try state.report(options, scan)
      }
      try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                             attributes: [.posixPermissions: 0o700])
      return try IndexLease.withLock(file) {
        let old = try read(file)
        if let expectedState {
          // Recheck under the same lock used to save the acknowledgement.
          // A concurrent operator or a recovered incident invalidates review.
          var prior = old
          let listing = try IncidentOptions(["list","--limit","200"],now:scan.period.at)
          let current = try prior.report(listing,scan)["rows"] as? [ObjectMap] ?? []
          guard let id = options.id, current.contains(where:{
            $0["id"] as? String == id && $0["state"] as? String == expectedState
          }) else { throw FleetOperator.changed }
        }
        var next = old
        let report = try next.report(options, scan)
        guard next.entries.count <= capacity else {
          throw EngineFailure("Too many active incident acknowledgements. Try again after older entries expire.", 2)
        }
        if old != next { try JSONEncoder().encode(next).write(to: file, options: .atomic) }
        return report
      }
    } catch let error as EngineFailure { throw error }
    catch { throw EngineFailure("Cannot access local incident state. Check permissions or retry when idle.", 2) }
  }

  mutating func report(_ options: IncidentOptions, _ scan: IncidentScan) throws -> [String: Any] {
    let period = scan.period, at = scan.period.at
    entries = entries.filter { $0.value.changed > at - Self.lifetime }
    let ordered = scan.checks.filter(options.matches).sorted { a, b in
      if a.severity != b.severity { return a.severity == "warning" }
      if a.triggered != b.triggered { return a.triggered }
      if a.host != b.host { return a.host < b.host }
      if a.rule != b.rule { return a.rule.rawValue < b.rule.rawValue }
      return a.id < b.id
    }
    var seen = Set<String>(), rows = [[String: Any]](), matches = 0, active = 0, suppressed = 0
    for check in ordered {
      guard seen.insert(check.id).inserted else { throw EngineFailure("Ambiguous incident identity.", 2) }
      let old = entries[check.id]
      if options.action == .clear {
        guard !check.triggered, old != nil else { continue }
      } else {
        guard check.triggered || (old != nil && options.id == nil) else { continue }
      }
      if options.action != .list, let old, old.changed > at {
        throw EngineFailure("An incident update is newer than the current observation. Check the clock and retry.", 2)
      }
      if check.triggered { active += 1 }
      var entry = old ?? Entry(changed: at)
      var state = "open"
      if !check.triggered {
        state = "recovered"
      } else if options.action == .ack {
        entry = Entry(changed: at, muted: at + options.acknowledgement)
        state = "acknowledged"
      } else if options.action == .unack {
        guard entry.muted > at else { throw EngineFailure("That incident is not currently acknowledged.", 2) }
        entry = Entry(changed: at)
      } else if entry.muted > at {
        state = "acknowledged"
      } else if entry.next > at {
        state = "cooldown"
      }
      if state == "cooldown" || state == "acknowledged" {
        suppressed += 1
        if options.action == .poll { continue }
      }
      matches += 1
      // Don't consume a notice hidden by filters or the result limit.
      guard rows.count < options.limit else { continue }
      if options.action != .list {
        if options.action == .poll { entry = Entry(changed: at, next: at + options.cooldown) }
        entries[check.id] = check.triggered ? entry : nil
      }
      var row = check.json(in: period, state: state, details: options.details)
      if check.triggered, entry.muted > at { row["acknowledgedUntil"] = entry.muted }
      if check.triggered, entry.next > at { row["nextNotification"] = entry.next }
      if !check.triggered {
        row["action"] = "The observed signal returned within its review threshold. Continue monitoring."
        row["cause"] = "The current measurements no longer meet this rule."
      }
      rows.append(row)
    }
    if options.id != nil && rows.isEmpty {
      throw EngineFailure("This incident changed or has insufficient evidence. Refresh to review the latest state.", 2)
    }
    var coverage = scan.coverage
    coverage["gaps"] = scan.gaps.sorted()
    return [
      "schema": 1, "at": at, "from": period.from, "until": period.until, "baselineFrom": period.baselineFrom,
      "mode": options.action.rawValue, "replay": options.at != nil, "fleet": options.fleet,
      "matches": matches, "active": active, "suppressed": suppressed, "assessed": ordered.count,
      "rows": rows, "coverage": coverage, "overhead": scan.overhead,
    ]
  }
}
