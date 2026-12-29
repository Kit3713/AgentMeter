import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// v0.6.1 archives have user_version=0. Keep their event layout and profile IDs
/// intact so an older app can still read acquired history after an upgrade.
enum IndexSchema {
  static let version = 2
  static let tables = """
    CREATE TABLE IF NOT EXISTS profiles(id INTEGER PRIMARY KEY, identity TEXT UNIQUE);
    CREATE TABLE IF NOT EXISTS events(src INTEGER, eid TEXT, t INTEGER, model TEXT, session TEXT, fresh INTEGER, cached INTEGER, output INTEGER, w INTEGER, r INTEGER, UNIQUE(src,eid));
    CREATE TABLE IF NOT EXISTS helper_links(src INTEGER,eid TEXT,parent TEXT,helper TEXT,PRIMARY KEY(src,eid)) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS telemetry(src INTEGER, eid TEXT, data TEXT, PRIMARY KEY(src,eid)) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS tool_calls(src INTEGER,eid TEXT,call INTEGER,PRIMARY KEY(src,eid,call)) WITHOUT ROWID;
    CREATE INDEX IF NOT EXISTS eventTime ON events(t);
    CREATE INDEX IF NOT EXISTS profileTime ON events(src,t);
    CREATE INDEX IF NOT EXISTS sessionTime ON events(src,session,t);
    CREATE TABLE IF NOT EXISTS cursors(key TEXT PRIMARY KEY,pos INTEGER);
    CREATE TABLE IF NOT EXISTS names(src INTEGER, session TEXT, title TEXT, UNIQUE(src,session));
    CREATE TABLE IF NOT EXISTS machine(t INTEGER PRIMARY KEY,data BLOB);
    CREATE TABLE IF NOT EXISTS index_scan(scope INTEGER PRIMARY KEY, bookmark TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS index_changes(generation INTEGER PRIMARY KEY, dirty INTEGER, affected INTEGER);
    CREATE TABLE IF NOT EXISTS index_state(key TEXT PRIMARY KEY, value INTEGER NOT NULL) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS lab_events(src INTEGER,eid TEXT,t INTEGER,model TEXT,data TEXT,PRIMARY KEY(src,eid)) WITHOUT ROWID;
    CREATE INDEX IF NOT EXISTS labTime ON lab_events(t);
    CREATE TABLE IF NOT EXISTS response_turns(src INTEGER,eid TEXT,turn TEXT,PRIMARY KEY(src,eid)) WITHOUT ROWID;
    CREATE TABLE IF NOT EXISTS turns(src INTEGER,session TEXT,turn TEXT,started INTEGER,ended INTEGER,aborted INTEGER,PRIMARY KEY(src,session,turn)) WITHOUT ROWID;
    CREATE INDEX IF NOT EXISTS turnStart ON turns(started);
    CREATE INDEX IF NOT EXISTS turnEnd ON turns(ended);
    CREATE TABLE IF NOT EXISTS quota_samples(src INTEGER,minutes INTEGER,t INTEGER,data TEXT,PRIMARY KEY(src,minutes,t)) WITHOUT ROWID;
    CREATE INDEX IF NOT EXISTS quotaTime ON quota_samples(t);
    """

  static func inspect(_ conn: IndexDatabase) throws -> Int? {
    let v = try conn.scalar("PRAGMA user_version") ?? -1
    guard (0...version).contains(v) else { throw IndexDatabase.Failure.incompatible }
    if v == 0, (try conn.scalar("SELECT 1 FROM sqlite_master WHERE type='table' LIMIT 1")) == nil {
      return nil
    }
    // Reject foreign or incomplete databases before attempting any schema write.
    do {
      for query in ["SELECT id,identity FROM profiles LIMIT 0",
                    "SELECT src,eid,t,model,session,fresh,cached,output,w,r FROM events LIMIT 0",
                    "SELECT key,pos FROM cursors LIMIT 0"] {
        try conn.rows(query) { _ in }
      }
      if v >= 1 {
        try conn.rows("SELECT key,value FROM index_state LIMIT 0") { _ in }
      }
      if v >= 2 {
        try conn.rows("SELECT generation,dirty,affected FROM index_changes LIMIT 0") { _ in }
      }
    } catch IndexDatabase.Failure.database { throw IndexDatabase.Failure.incompatible }
    return v
  }

  static func prepare(_ conn: IndexDatabase, write:Bool, preserve:Bool = true) throws -> Int {
    let current = try inspect(conn)
    if !write {
      guard let current else { throw IndexDatabase.Failure.incompatible }
      return current
    }
    if preserve, let current, current < version {
      _ = try IndexBackup.capture(conn, kind:"migration")
    }
    try conn.run("PRAGMA journal_mode=WAL")
    if current != version {
      try conn.withTransaction {
        try conn.run(tables)
        try conn.run("PRAGMA user_version=\(version)")
        if current != nil { try markChanged(conn,dirty:0) }
      }
    }
    try conn.run("PRAGMA synchronous=NORMAL")
    return version
  }

  static func generation(_ db:IndexDatabase) throws -> Int {
    guard (try db.scalar("PRAGMA user_version") ?? 0) >= 1 else { return 0 }
    return try db.scalar("SELECT value FROM index_state WHERE key='generation'") ?? 0
  }

  /// A wall-clock seed distinguishes a recreated database. The previous
  /// generation is a strict lower bound even with a clock correction.
  static func markChanged(_ db:IndexDatabase, dirty:Int?, auxiliary:Int? = nil, after:Int = 0) throws {
    let previous = max(try generation(db),after)
    guard previous >= 0 && previous < 9_007_199_254_740_991 else { throw IndexDatabase.Failure.incompatible }
    let next = max(previous+1, Int(Date().timeIntervalSince1970 * 1000))
    let affected = [dirty,auxiliary].compactMap { $0 }.min()
    let stmt = try db.prepare("INSERT INTO index_changes(generation,dirty,affected) VALUES(?,?,?)")
    defer { sqlite3_finalize(stmt) }
    try db.check(db.bind(stmt,1,next)); try db.check(db.bind(stmt,2,dirty))
    try db.check(db.bind(stmt,3,affected)); try db.step(stmt)
    try db.run("""
      DELETE FROM index_changes WHERE generation <=
        (SELECT generation FROM index_changes ORDER BY generation DESC LIMIT 1 OFFSET 64);
      INSERT OR REPLACE INTO index_state VALUES('generation',\(next));
      """)
  }

  static func verify(_ conn: IndexDatabase) throws {
    guard try inspect(conn) != nil else { throw IndexDatabase.Failure.incompatible }
    var ok = false
    try conn.rows("PRAGMA quick_check(1)") { ok = conn.string($0,0) == "ok" }
    guard ok else { throw IndexDatabase.Failure.database }
  }
}

/// Use SQLite's online backup API so committed pages in a WAL and cursors
/// always travel together. Never rename a live database out from under readers.
enum IndexBackup {
  static func directory(_ url:URL) -> URL { url.appendingPathExtension("snapshots") }
  private static func discardPartial(_ url:URL) {
    // WAL mode can leave a .partial-shm after the main file was published.
    // Only remove this operation's unique scratch file and its sidecars.
    for suffix in ["","-shm","-wal","-journal"] {
      try? fm.removeItem(atPath:url.path+suffix)
    }
  }
  static func list(_ url:URL) -> [String] {
    let dir = directory(url)
    guard (try? fm.attributesOfItem(atPath:dir.path)[.type] as? FileAttributeType) == .typeDirectory,
          let entries = try? fm.contentsOfDirectory(atPath:dir.path) else { return [] }
    return entries.filter {
      $0.range(of:#"\A(migration|manual|recovery|retention)-[0-9]+-[A-F0-9-]{36}\.sqlite\z"#, options:.regularExpression) != nil
    }.sorted()
  }
  private static func copy(_ source:IndexDatabase, to destination:IndexDatabase,
                           checkpoint:() throws -> Void) throws {
    try source.withSnapshot {
      try checkpoint()
      try IndexSchema.verify(source)
      guard let op = sqlite3_backup_init(destination.db, "main", source.db, "main") else {
        throw IndexDatabase.Failure.backup
      }
      // Finishing a partial SQLite backup rolls back its transaction. Check
      // the remaining lease before copying each batch, including the last.
      var rc = SQLITE_OK
      do {
        while rc == SQLITE_OK {
          try checkpoint()
          rc = sqlite3_backup_step(op,256)
        }
      } catch {
        sqlite3_backup_finish(op)
        throw error
      }
      try destination.check(sqlite3_backup_finish(op))
      guard rc == SQLITE_DONE else { throw IndexDatabase.Failure.backup }
    }
    try IndexSchema.verify(destination)
  }
  @discardableResult
  static func capture(_ conn:IndexDatabase, kind:String, checkpoint:() throws -> Void = {}) throws -> String {
    let dir = directory(conn.url)
    try IndexDatabase.ensureDirectory(dir)
    let name = "\(kind)-\(epoch())-\(UUID().uuidString).sqlite"
    let tmp = dir.appendingPathComponent(".\(name).partial")
    defer { discardPartial(tmp) }
    do {
      let destination = try IndexDatabase(url:tmp, write:true, create:true)
      try copy(conn, to:destination,checkpoint:checkpoint)
      try destination.run("PRAGMA journal_mode=DELETE")
    }
    try checkpoint()
    try fm.moveItem(at:tmp, to:dir.appendingPathComponent(name))
    return name
  }
  static func restore(_ url:URL, name:String, apply:Bool) throws -> [String:Any] {
    guard list(url).contains(name) else { throw EngineFailure("Unknown index backup. See index status.") }
    let source = try IndexDatabase(url:directory(url).appendingPathComponent(name))
    try IndexSchema.verify(source)
    var result:[String:Any] = ["applied":apply, "backup":name, "events":try source.scalar("SELECT COUNT(*) FROM events") ?? 0]
    if apply {
      try IndexLease.withWriter(url) {
        let existing = fm.fileExists(atPath:url.path)
        let target = try IndexDatabase(url:url, write:true, create:!existing)
        if existing { result["recoveryBackup"] = try capture(target, kind:"recovery") }
        try publish(source,to:target)
      }
    }
    return result
  }

  /// Caller holds the ordinary writer lease and has saved a recovery copy.
  /// Mark the staged snapshot before publication so an interruption can
  /// never expose old history behind an unchanged generation.
  static func publish(_ source:IndexDatabase, to target:IndexDatabase,
                      checkpoint:() throws -> Void = {}) throws {
    let prior = try IndexSchema.generation(target)
    let stagedURL = directory(target.url).appendingPathComponent(".\(UUID().uuidString).partial")
    defer { discardPartial(stagedURL) }
    let stage = try IndexDatabase(url:stagedURL,write:true,create:true)
    try copy(source,to:stage,checkpoint:checkpoint)
    _ = try IndexSchema.prepare(stage,write:true,preserve:false)
    try stage.withTransaction {
      try stage.run("DELETE FROM index_changes")
      try IndexSchema.markChanged(stage,dirty:0,after:prior)
    }
    try copy(stage,to:target,checkpoint:checkpoint)
  }
}

extension Archive {
  func settings() throws -> [String:Int] {
    var values = [String:Int]()
    if version > 0 {
      try rows("SELECT key,value FROM index_state") { values[string($0,0)] = int($0,1) }
    }
    return values
  }

  func generation() throws -> Int {
    if version == 0 { return 0 }
    return try scalar("SELECT value FROM index_state WHERE key='generation'") ?? 0
  }

  /// A nil result means token rows did not change. Zero requests a complete
  /// refresh when the selected generation has aged out, or metadata changed.
  func dirtyStart(since generation:Int) throws -> Int? {
    try withSnapshot {
      let current = try self.generation()
      if current == generation { return nil }
      guard version >= 2, generation > 0, generation < current,
        try scalar("SELECT 1 FROM index_changes WHERE generation=\(generation)") != nil else { return 0 }
      return try scalar("SELECT MIN(dirty) FROM index_changes WHERE generation>\(generation)")
    }
  }

  private func set(_ key: String, _ value: Int) throws {
    let stmt = try prepare("INSERT OR REPLACE INTO index_state VALUES(?,?)")
    defer { sqlite3_finalize(stmt) }
    try check(bind(stmt,1,key)); try check(bind(stmt,2,value)); try step(stmt)
  }

  /// Optional heartbeat for a usage pass paired with a machine sample.
  /// lastIndexed remains the timestamp of an actual index change.
  func markSampledIndex(_ at:Int) throws {
    try set("lastSampledIndex",at)
  }

  func saveCoverage(_ index:IndexResult, changed:Bool) throws {
    let scope = index.localOnly ? 1 : 0
    if let bookmark = index.resume {
      let stmt = try prepare("INSERT OR REPLACE INTO index_scan VALUES(?,?)")
      defer { sqlite3_finalize(stmt) }
      try check(bind(stmt,1,scope))
      try check(bind(stmt,2,String(decoding:try JSONEncoder().encode(bookmark),as:UTF8.self)))
      try step(stmt)
    } else {
      try run("DELETE FROM index_scan WHERE scope=\(scope)")
    }
    // A savings-only query says nothing about paid-provider coverage.
    if index.localOnly { return }
    let previous = try settings()
    let fields = ["partial":index.partial ? 1 : 0, "unreadable":index.unreadable,
                  "unfinished":index.unfinished, "oversized":index.oversized, "offline":index.offline]
    var updated = changed
    for (key,value) in fields where previous[key] != value {
      try set(key,value)
      updated = true
    }
    // Avoid one extra WAL transaction per pass when nothing changed.
    if updated && previous["lastIndexed"] != index.now { try set("lastIndexed",index.now) }
  }

  /// A revision is a change detector, never authorization. Encode exact
  /// measurements instead of relying on a hash or a rounded JSON number.
  private func retentionPreview(_ days:Int?, at now:Int) throws -> [String:Any] {
    let cutoff = days.map { midnight(now, 1-$0) }
    var eventCount = 0, sampleCount = 0
    if let cutoff {
      eventCount = try scalar("SELECT COUNT(*) FROM events WHERE t<\(cutoff)") ?? 0
      sampleCount = try scalar("SELECT COUNT(*) FROM machine WHERE t<\(cutoff)") ?? 0
    }
    let current = try settings()
    let state = [version, current["generation"] ?? 0, current["retentionDays"] ?? 0,
                 current["retentionCutoff"] ?? 0, days ?? 0, cutoff ?? 0, eventCount, sampleCount]
    let revision = state.map { String($0,radix:36) }.joined(separator:".")
    return ["applied":false, "days":days as Any? ?? NSNull(), "cutoff":cutoff as Any? ?? NSNull(),
            "eventsToExpire":eventCount, "samplesToExpire":sampleCount, "revision":revision]
  }

  private func matchesPreview(_ revision:String, _ current:[String:Any]) throws -> Bool {
    guard let fresh = current["revision"] as? String else { return false }
    if fresh == revision { return true }
    // Ordinary appends after the selected cutoff don't change the rows
    // about to expire. Require the full intervening journal and compare
    // every field except the generation, including the existing policy.
    let prior = revision.split(separator:".",omittingEmptySubsequences:false)
    let expected = fresh.split(separator:".",omittingEmptySubsequences:false)
    guard let cutoff = current["cutoff"] as? Int, cutoff > 0,
          expected.count == prior.count, prior.first == expected.first,
          prior.dropFirst(2) == expected.dropFirst(2),
          let then = Int(prior[1],radix:36), then > 0, then < (try generation()),
          try scalar("SELECT 1 FROM index_changes WHERE generation=\(then)") != nil else { return false }
    let first = try scalar("SELECT MIN(affected) FROM index_changes WHERE generation>\(then)")
    return first.map { $0 >= cutoff } ?? true
  }

  func retention(_ days:Int?, at now:Int, apply:Bool, revision:String? = nil,
                 checkpoint:() throws -> Void = {}) throws -> [String:Any] {
    if let days, !(1...36500).contains(days) { throw EngineFailure("Expected days between 1 and 36500 or all.") }
    if !apply { return try withSnapshot { try retentionPreview(days,at:now) } }
    guard version == IndexSchema.version else { throw EngineFailure("Update the index before changing retention.",2) }
    return try withTransaction {
      var result = try retentionPreview(days,at:now)
      if let revision {
        guard try matchesPreview(revision,result) else {
          let selection = days.map(String.init) ?? "all"
          throw EngineFailure("History or retention selection changed. Preview again with agentmeter index retention --days \(selection) --json.",2)
        }
        // BEGIN IMMEDIATE excludes other writers. This separate reader sees
        // exactly the checked state because this transaction has not written
        // anything yet. A failed backup aborts the entire operation.
        let original = try IndexDatabase(url:url)
        result["backup"] = try IndexBackup.capture(original,kind:"retention",checkpoint:checkpoint)
      }
      try checkpoint()
      try run("DELETE FROM index_state WHERE key IN ('retentionDays','retentionCutoff')")
      if let days {
        try set("retentionDays",days)
        _ = try advanceRetention(at:now)
      }
      try IndexSchema.markChanged(self,dirty:0)
      try checkpoint()
      result["applied"] = true
      return result
    }
  }

  @discardableResult
  func advanceRetention(at now:Int) throws -> Int {
    let options = try settings()
    guard let days = options["retentionDays"] else { return 0 }
    guard (1...36500).contains(days) else { throw Failure.incompatible }
    let floor = midnight(now,1-days)
    if let old = options["retentionCutoff"], old >= floor { return old }
    // Keep cursors so expiration never turns a restart into a full replay.
    for table in ["helper_links", "telemetry", "tool_calls", "response_turns"] {
      try run("DELETE FROM \(table) WHERE (src,eid) IN (SELECT src,eid FROM events WHERE t<\(floor))")
    }
    for table in ["events", "machine", "lab_events", "quota_samples"] {
      try run("DELETE FROM \(table) WHERE t<\(floor)")
    }
    try run("""
      DELETE FROM turns WHERE (ended IS NOT NULL AND ended<\(floor))
        OR (ended IS NULL AND started<\(floor));
      UPDATE turns SET started=NULL WHERE started<\(floor);
      DELETE FROM names WHERE (src,session) NOT IN (SELECT src,session FROM events);
      """)
    try set("retentionCutoff",floor)
    return floor
  }
}
