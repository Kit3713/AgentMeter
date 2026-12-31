import Foundation
import AgentMeterCore
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// A controller's retained observations. Never re-export these as this
/// machine's usage. One row per installation and minute regardless of route.
enum FleetTimeline {
  static var file: URL { support.appendingPathComponent("fleet-history.sqlite") }
  static let retention = 30 * 86_400
  static let maxPoints = 262_144

  struct Host {
    let id: String
    let machineID: String?
    var platform: String?
    var timestamp: Int?
    var latestObserved: Int?
    var history = [[Int]]()
    var partial = false
    var state = "missing"
    var version: String?
    var route: String?
    var truncated = false
    var cached = false
    var key: String { machineID ?? "legacy:" + id.lowercased() }
  }

  struct Usage: Codable, Equatable {
    struct Group: Hashable {
      let minute: Int
      let provider: String
      let account: String?
    }
    var group: Group { Group(minute:minute,provider:provider,account:account) }
    let minute: Int
    let provider: String
    let account: String?
    var fresh: Int
    var cached: Int
    var output: Int
    var records: Int
    var partial: Bool
    var valid: Bool {
      guard minute % 60 == 0, (0...4_102_444_800).contains(minute),
            ["Claude", "Codex", "Antigravity", "Grok", "Other", "Local AI"].contains(provider),
            [fresh, cached, output].allSatisfy({ (0...100_000_000_000).contains($0) }),
            (1...1_000_000).contains(records) else { return false }
      guard let account else { return true }
      return (provider == "Claude" || provider == "Codex") &&
        (Source.validLink(account) || account == (provider == "Claude" ? "CC" : "CX") ||
         account.range(of: #"\AP[A-F0-9]{1,16}\z"#, options: .regularExpression) != nil)
    }
  }

  static func database(_ file: URL, write: Bool) throws -> IndexDatabase? {
    if write {
      try HubRole.privateDirectory(file.deletingLastPathComponent())
    } else if !fm.fileExists(atPath: file.path) { return nil }
    let db = try IndexDatabase(url: file, write: write, create: write)
    let version = try db.scalar("PRAGMA user_version")
    if version == 0 && write {
      try db.run("PRAGMA journal_mode=WAL")
      try db.withTransaction {
        try db.run("""
          CREATE TABLE IF NOT EXISTS hosts (
            key TEXT PRIMARY KEY, alias TEXT NOT NULL, platform TEXT NOT NULL,
            version TEXT NOT NULL, observed INTEGER NOT NULL, partial INTEGER NOT NULL, via TEXT NOT NULL
          ) WITHOUT ROWID;
          CREATE TABLE IF NOT EXISTS samples (
            key TEXT NOT NULL, minute INTEGER NOT NULL, t INTEGER NOT NULL,
            cpu INTEGER NOT NULL, memory INTEGER NOT NULL, writes INTEGER NOT NULL, runtime INTEGER NOT NULL,
            PRIMARY KEY(key,minute)
          ) WITHOUT ROWID;
          CREATE INDEX IF NOT EXISTS expire_samples ON samples(minute);
          CREATE TABLE IF NOT EXISTS usage (
            key TEXT NOT NULL, minute INTEGER NOT NULL, provider TEXT NOT NULL, account TEXT NOT NULL,
            fresh INTEGER NOT NULL, cached INTEGER NOT NULL, output INTEGER NOT NULL, records INTEGER NOT NULL,
            partial INTEGER NOT NULL, PRIMARY KEY(key,minute,provider,account)
          ) WITHOUT ROWID;
          CREATE INDEX IF NOT EXISTS expire_usage ON usage(minute);
          PRAGMA user_version=1;
          """)
      }
    } else if version != 1 { throw IndexDatabase.Failure.incompatible }
    if write { try db.run("PRAGMA max_page_count=131072") }
    return db
  }

  static func recordFolder(_ folder: URL, now: Int) throws {
    let policy = try FleetPolicy.load()
    let result = MachineReport.merge(.init(), MachineReport.scan(folder), now: now, policy: policy)
    try record(result, now: now)
  }

  static let hostStatement = """
    INSERT INTO hosts VALUES(?,?,?,?,?,?,?) ON CONFLICT(key) DO UPDATE SET
      alias=excluded.alias, platform=excluded.platform, version=excluded.version,
      observed=excluded.observed, partial=excluded.partial, via=excluded.via
      WHERE excluded.observed>hosts.observed
    """

  /// The original v1 key belongs to the platform that first occupied it.
  /// Another OS reusing the alias gets its own minute series. Keep that
  /// choice even after the original platform ages out of retention.
  private static func storageKey(_ db:IndexDatabase, key:String, platform:String) throws -> String {
    guard key.hasPrefix("legacy:") else { return key }
    let scoped = key + "@" + platform
    let query = try db.prepare("SELECT key,platform FROM hosts WHERE key IN (?1,?2)")
    defer { sqlite3_finalize(query) }
    try db.check(db.bind(query, 1, key))
    try db.check(db.bind(query, 2, scoped))
    var result = key
    try db.rows(query) { row in
      if db.string(row,0) == scoped || db.string(row,1) != platform { result = scoped }
    }
    return result
  }

  @discardableResult
  static func saveHost(_ db:IndexDatabase, _ statement:OpaquePointer,
                       report:MachineReport, route:String) throws -> String {
    let key = try storageKey(db,key:report.historyKey,platform:report.platform)
    try db.check(db.bind(statement, 1, key))
    try db.check(db.bind(statement, 2, report.id))
    try db.check(db.bind(statement, 3, report.platform))
    try db.check(db.bind(statement, 4, report.agentMeterVersion ?? ""))
    try db.check(db.bind(statement, 5, report.timestamp))
    try db.check(db.bind(statement, 6, report.partial ? 1 : 0))
    try db.check(db.bind(statement, 7, route))
    try db.step(statement)
    return key
  }

  /// A watcher calls this after validation. A repeat observation schedules no
  /// full-history rescan. Indexed expiration keeps the footprint independent
  /// of the lifetime of the installation.
  static func record(_ inventory: MachineReport.Inventory, now: Int, file: URL = file) throws {
    let reports = inventory.items.filter {
      $0.valid && $0.timestamp <= now + 10 && $0.timestamp >= now - retention
    }
    guard !reports.isEmpty, let db = try database(file, write: true) else { return }
    try db.withTransaction {
      let record = try db.prepare(hostStatement)
      defer { sqlite3_finalize(record) }
      for report in reports {
        let route = inventory.connections[report.id.lowercased()] ?? "folder"
        let key = try saveHost(db,record,report:report,route:route)
        var points = report.history ?? []
        // The full observation also wins a tie during an inventory read.
        // Apply the same choice when only the retained history remains.
        if points.last?.first == report.timestamp { points.removeLast() }
        points.append(report.point)
        try savePoints(db, key: key, points: points, now: now)
      }
      try expire(db, now: now)
    }
  }

  static func savePoints(_ db: IndexDatabase, key: String, points: [[Int]], now: Int) throws {
    let statement = try db.prepare("""
      INSERT INTO samples VALUES(?,?,?,?,?,?,?) ON CONFLICT(key,minute) DO UPDATE SET
        t=excluded.t, cpu=excluded.cpu, memory=excluded.memory, writes=excluded.writes, runtime=excluded.runtime
        WHERE excluded.t>samples.t
      """)
    defer { sqlite3_finalize(statement) }
    try db.check(db.bind(statement, 1, key))
    for p in points where p[0] >= now - retention && p[0] <= now + 10 {
      try db.check(db.bind(statement, 2, p[0] / 60 * 60))
      for (i, n) in p.enumerated() { try db.check(db.bind(statement, Int32(i+3), n)) }
      try db.step(statement)
    }
  }

  static func expire(_ db: IndexDatabase, now: Int) throws {
    let first = (now - retention) / 60 * 60
    try FleetDetailReceipt.expire(db,before:first,now:now)
    try db.run("""
      DELETE FROM samples WHERE minute < \(first);
      DELETE FROM usage WHERE minute < \(first);
      DELETE FROM hosts WHERE observed < \(first);
      """)
  }

  /// Read cache and history without starting a collector, polling a peer or
  /// deriving events from cumulative token counters. Empty coverage is unknown.
  static func hosts(now: Int, since: Int, until: Int, replay: Bool = false) throws -> [Host] {
    let policy = try FleetPolicy.load()
    let inventory = MachineReport.combined(MachineReport.folder, now: now)
    return try hosts(now: now, since: since, until: until, file: file, inventory: inventory,
                     peers: FleetHub.list(), policy: policy, replay: replay)
  }

  static func hosts(now: Int, since: Int, until: Int, file: URL, inventory: MachineReport.Inventory,
                    peers: [FleetPeer], policy: FleetPolicy?, replay: Bool = false) throws -> [Host] {
    guard now >= 0, now <= 4_102_444_800, since < until else { throw EngineFailure("Invalid fleet interval.") }
    if let db = try database(file,write:false) {
      return try db.withSnapshot {
        try project(now:now,since:since,until:until,db:db,inventory:inventory,peers:peers,policy:policy,replay:replay)
      }
    }
    return try project(now:now,since:since,until:until,db:nil,inventory:inventory,peers:peers,policy:policy,replay:replay)
  }

  private static func project(now: Int, since: Int, until: Int, db: IndexDatabase?,
                              inventory: MachineReport.Inventory, peers: [FleetPeer], policy: FleetPolicy?,
                              replay: Bool) throws -> [Host] {
    let end = min(now + 1, until)
    let oldest = max(0,now - retention)
    let start = max(oldest,since)
    let paused = FleetHub.Pauses(peers)
    var hosts = [String: Host]()
    var cached = [String: MachineReport]()
    var keys = Set<String>()
    for report in inventory.items where report.valid && report.timestamp >= oldest && policy?.accepts(report) != false {
      let alias = report.id.lowercased()
      guard hosts[alias] == nil, keys.insert(report.historyKey).inserted else { continue }
      var host = Host(id: report.id, machineID: report.machineID, platform: report.platform,
                      version: report.agentMeterVersion, route: inventory.connections[alias])
      host.latestObserved = report.timestamp
      host.cached = true
      host.partial = report.partial
      hosts[alias] = host
      cached[alias] = report
    }
    for p in peers where hosts[p.id] == nil {
      if let machineID = inventory.directAliases[p.id], keys.contains(machineID) { continue }
      if p.hub == true && inventory.connections.values.contains("hub:" + p.id) { continue }
      let pin = policy?.devices[p.id]
      if let pin, !keys.insert(pin.machineID).inserted { continue }
      hosts[p.id] = Host(id: p.id, machineID: pin?.machineID, state: pin?.revoked == true ? "revoked" : "missing",
                         route: p.hub == true ? "hub" : "ssh")
    }
    // Fill in previously seen hosts, including sleeping folder reporters.
    try db?.rows("SELECT key,alias,platform,version,observed,partial,via FROM hosts WHERE observed>=\(oldest) ORDER BY observed DESC,key LIMIT 256") { st in
      guard let db else { return }
      let stored = db.string(st, 0), id = db.string(st, 1), alias = id.lowercased(), platform = db.string(st, 2)
      let key = FleetID.valid(stored) ? stored : "legacy:" + alias
      guard hosts.count < 64 || hosts[alias] != nil,
            MachineReport.validName(id), ["macOS","Linux","Windows"].contains(platform),
            stored == key || stored == "legacy:" + alias + "@" + platform,
            policy?.devices.values.contains(where: { $0.machineID == key && $0.revoked }) != true,
            policy?.machineID != key else { return }
      if let host = hosts[alias] {
        if cached[alias] != nil || host.state == "revoked" || host.latestObserved != nil { return }
        if let pin = host.machineID {
          guard pin == key else { return }
        } else if !keys.insert(key).inserted {
          // The same installation already has a recent observation through
          // another alias. The old registration is not a second machine.
          hosts.removeValue(forKey:alias)
          return
        }
      } else if !keys.insert(key).inserted { return }
      let version = db.string(st, 3)
      hosts[alias] = Host(id: id, machineID: FleetID.valid(key) ? key : nil, platform: platform,
                          latestObserved: db.int(st, 4), partial: db.int(st, 5) != 0,
                          version: version.isEmpty ? nil : version, route: db.string(st, 6))
    }
    let perHost = maxPoints / max(hosts.count, 1)
    let select = try db?.prepare("""
      SELECT t,cpu,memory,writes,runtime FROM samples
      WHERE key=?1 AND minute >= ?2 AND minute < ?3 AND t >= ?4 AND t < ?3
      ORDER BY minute DESC LIMIT \(perHost + 1)
      """)
    defer { if let select { sqlite3_finalize(select) } }
    return try hosts.keys.sorted().prefix(64).compactMap { alias in
      guard var host = hosts[alias] else { return nil }
      if host.state == "revoked" { return host }
      var byMinute = [Int: [Int]]()
      if let db, let select, host.machineID != nil || host.platform != nil {
        let key = try storageKey(db,key:host.key,platform:host.platform ?? "")
        try db.check(db.bind(select, 1, key))
        try db.check(db.bind(select, 2, start / 60 * 60))
        try db.check(db.bind(select, 3, end))
        try db.check(db.bind(select, 4, start))
        try db.rows(select) { st in
          let p = (0...4).map { db.int(st, Int32($0)) }
          byMinute[p[0] / 60] = p
        }
      }
      if let report = cached[alias] {
        for p in (report.history ?? []) + [report.point] where p[0] >= start && p[0] < end {
          if byMinute[p[0] / 60]?[0] ?? 0 <= p[0] { byMinute[p[0] / 60] = p }
        }
      }
      host.truncated = byMinute.count > perHost
      host.partial = host.partial || host.truncated
      host.history = byMinute.keys.sorted().suffix(perHost).compactMap { byMinute[$0].map(MachineReport.measuredPoint) }
      let last = host.latestObserved
      let live = !replay && end > now
      host.timestamp = last.flatMap { $0 < end || (live && $0 <= now + 10) ? $0 : nil }
        ?? host.history.last?.first
      if live, let last, last > now + 10 {
        host.state = "clock-skew"
      } else if let seen = host.timestamp {
        let stale = (live && (!host.cached || paused.contains(alias,via:host.route))) || end - 1 - seen > 150
        host.state = stale ? "stale" : host.partial ? "partial" : "fresh"
      }
      return host
    }
  }

  static func usage(key: String, since: Int, until: Int, file: URL = file, now: Int = epoch()) throws -> [Usage] {
    let lower = max(since,now - retention)
    guard FleetID.valid(key), lower < until, let db = try database(file, write: false) else { return [] }
    return try usage(db,key:key,lower:lower,until:until)
  }

  static func usage(_ db:IndexDatabase, key:String, lower:Int, until:Int) throws -> [Usage] {
    let query = try db.prepare("""
      SELECT minute,provider,account,fresh,cached,output,records,partial FROM usage
      WHERE key=?1
        AND minute>=?2 AND minute+60<=?3
      ORDER BY minute,provider,account LIMIT \(maxPoints + 1)
      """)
    defer { sqlite3_finalize(query) }
    try db.check(db.bind(query, 1, key))
    try db.check(db.bind(query, 2, lower))
    try db.check(db.bind(query, 3, until))
    var result = [Usage]()
    try db.rows(query) { st in
      guard result.count < maxPoints else { throw EngineFailure("Narrow the fleet usage interval.", 2) }
      let account = db.string(st, 2)
      let row = Usage(minute: db.int(st, 0), provider: db.string(st, 1), account: account.isEmpty ? nil : account,
                      fresh: db.int(st, 3), cached: db.int(st, 4), output: db.int(st, 5),
                      records: db.int(st, 6), partial: db.int(st, 7) != 0)
      guard row.valid else { throw IndexDatabase.Failure.database }
      result.append(row)
    }
    return result
  }
}
