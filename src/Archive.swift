import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

// One background writer and independent read-only clients. Log positions and usage commit together.
final class Archive {
  enum Failure: Error { case database }
  static let file = support.appendingPathComponent("activity.sqlite")
  private var db: OpaquePointer?
  private var hasHelpers = false
  private var hasTelemetry = false
  private var ids = [Int: Int]()
  private var lookup = [Int: Int]()
  private var parents = [Int:[String:String]]()
  private var visible: String { ids.values.map(String.init).joined(separator: ",") }
  private let copyText = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
  private func run(_ sql: String) throws {
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure.database }
  }
  private func prepare(_ sql: String) throws -> OpaquePointer {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
      throw Failure.database
    }
    return stmt
  }
  private func bind(_ stmt: OpaquePointer, _ i: Int32, _ value: String) {
    _ = sqlite3_bind_text(stmt, i, value, -1, copyText)
  }
  private func bind(_ stmt: OpaquePointer, _ i: Int32, _ value: Int?) {
    if let value { sqlite3_bind_int64(stmt, i, Int64(value)) } else { sqlite3_bind_null(stmt, i) }
  }
  private func int(_ s: OpaquePointer, _ i: Int32) -> Int { Int(sqlite3_column_int64(s, i)) }
  private func string(_ s: OpaquePointer, _ i: Int32) -> String {
    guard let p = sqlite3_column_text(s, i) else { return "" }
    return String(cString: p)
  }
  private func step(_ stmt: OpaquePointer) throws {
    guard sqlite3_step(stmt) == SQLITE_DONE else { throw Failure.database }
    sqlite3_reset(stmt)
  }
  private func rows(_ sql: String, _ visit: (OpaquePointer) -> Void) throws {
    let stmt = try prepare(sql)
    defer { sqlite3_finalize(stmt) }
    var rc = sqlite3_step(stmt)
    while rc == SQLITE_ROW {
      visit(stmt)
      rc = sqlite3_step(stmt)
    }
    if rc != SQLITE_DONE { throw Failure.database }
  }
  init(write: Bool = false, url: URL = Archive.file, resolveSessions: Bool = true) throws {
    let flags = write ? SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY
    guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK else { throw Failure.database }
    sqlite3_busy_timeout(db, 600)
    if write {
      try run(
        """
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=NORMAL;
        CREATE TABLE IF NOT EXISTS profiles(id INTEGER PRIMARY KEY, identity TEXT UNIQUE);
        CREATE TABLE IF NOT EXISTS events(src INTEGER, eid TEXT, t INTEGER, model TEXT, session TEXT, fresh INTEGER, cached INTEGER, output INTEGER, w INTEGER, r INTEGER, UNIQUE(src,eid));
        CREATE TABLE IF NOT EXISTS helper_links(src INTEGER,eid TEXT,parent TEXT,helper TEXT,PRIMARY KEY(src,eid)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS telemetry(src INTEGER, eid TEXT, data TEXT, PRIMARY KEY(src,eid)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS tool_calls(src INTEGER,eid TEXT,call INTEGER,PRIMARY KEY(src,eid,call)) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS eventTime ON events(t);
        CREATE TABLE IF NOT EXISTS cursors(key TEXT PRIMARY KEY,pos INTEGER);
        CREATE TABLE IF NOT EXISTS names(src INTEGER, session TEXT, title TEXT, UNIQUE(src,session));
        CREATE TABLE IF NOT EXISTS machine(t INTEGER PRIMARY KEY,data BLOB);
        """)
    }
    try rows("SELECT 1 FROM sqlite_master WHERE type='table' AND name='telemetry'") { _ in hasTelemetry = true }
    try rows("SELECT 1 FROM sqlite_master WHERE type='table' AND name='helper_links'") { _ in hasHelpers = true }
    for i in sources.indices where sources[i].enabled {
      let identity = "\(sources[i].kind)|\(sources[i].path)"
      if write {
        let insert = try prepare("INSERT OR IGNORE INTO profiles(identity) VALUES(?)")
        defer { sqlite3_finalize(insert) }
        bind(insert, 1, identity)
        try step(insert)
      }
      let st = try prepare("SELECT id FROM profiles WHERE identity=?")
      defer { sqlite3_finalize(st) }
      bind(st, 1, identity)
      if sqlite3_step(st) == SQLITE_ROW {
        let key = int(st, 0)
        ids[i] = key
        lookup[key] = i
      }
    }
    // Earlier versions indexed subagents by filename. Resolve them from existing
    // cursor metadata without discarding history or rereading transcripts.
    let claude = ids.keys.filter { sources[$0].kind == 1 }
    if resolveSessions && !claude.isEmpty {
      try rows("SELECT key FROM cursors WHERE key LIKE 'j1:%/subagents/%.jsonl'") { stmt in
        let path = String(string(stmt,0).dropFirst(3))
        guard let index = claude.first(where: { path.hasPrefix(sources[$0].url.path + "/") }) else { return }
        let file = URL(fileURLWithPath:path)
        let child = String(file.deletingPathExtension().lastPathComponent.suffix(10))
        let parent = sessionID(file,1)
        if let prior = parents[index]?[child], prior != parent {
          parents[index]?[child] = child
        } else { parents[index,default:[:]][child] = parent }
      }
    }
  }
  deinit { sqlite3_close(db) }
  func positions() throws -> [String: Int] {
    var result = [String: Int]()
    try rows("SELECT key,pos FROM cursors") { result[string($0, 0)] = int($0, 1) }
    return result
  }
  func save(_ batch: [(String, Fact)], changes: [String: Int], samples: [Load],
    names: [String: String] = [:], timings: [(Int,String,[String:Int])] = [], toolCalls: [(Int,String,Set<Int>)] = [],
    helperLinks: [(Int,String,String,String)] = []
  ) throws {
    if batch.isEmpty && changes.isEmpty && samples.isEmpty && names.isEmpty && timings.isEmpty && toolCalls.isEmpty && helperLinks.isEmpty { return }
    try run("BEGIN IMMEDIATE")
    do {
      let event = try prepare("INSERT OR IGNORE INTO events VALUES(?,?,?,?,?,?,?,?,?,?)")
      defer { sqlite3_finalize(event) }
      let extra = try prepare("INSERT OR IGNORE INTO telemetry(src,eid,data) VALUES(?,?,?)")
      defer { sqlite3_finalize(extra) }
      let encoder = JSONEncoder()
      func persist(_ profile: Int, _ id: String, _ fields: [String:Int]) throws {
        bind(extra, 1, profile)
        bind(extra, 2, id)
        bind(extra, 3, String(decoding:try encoder.encode(fields), as:UTF8.self))
        try step(extra)
      }
      for (id, f) in batch {
        guard let profile = ids[f.source] else { continue }
        bind(event, 1, profile)
        bind(event, 2, id)
        bind(event, 3, f.time)
        bind(event, 4, f.model)
        bind(event, 5, String(f.session.drop(while: { $0 != "-" }).dropFirst()))
        bind(event, 6, f.counts.fresh)
        bind(event, 7, f.counts.cached)
        bind(event, 8, f.counts.output)
        bind(event, 9, f.counts.write)
        bind(event, 10, f.counts.reasoning)
        try step(event)
        if let fields = f.counts.telemetry, !fields.isEmpty { try persist(profile,id,fields) }
      }
      for (source,id,fields) in timings {
        if let profile = ids[source] { try persist(profile,id,fields) }
      }
      // Merge split assistant blocks in the same transaction as their file cursor.
      if !toolCalls.isEmpty {
        let call = try prepare("INSERT OR IGNORE INTO tool_calls VALUES(?,?,?)")
        defer { sqlite3_finalize(call) }
        let update = try prepare("""
          INSERT INTO telemetry(src,eid,data)
          VALUES(?1,?2,json_object('tool-calls',(SELECT count(*) FROM tool_calls WHERE src=?1 AND eid=?2)))
          ON CONFLICT(src,eid) DO UPDATE SET data=json_set(telemetry.data,'$.tool-calls',
            max(coalesce(json_extract(telemetry.data,'$.tool-calls'),0),json_extract(excluded.data,'$.tool-calls')))
          """)
        defer { sqlite3_finalize(update) }
        for (source,id,calls) in toolCalls {
          guard let profile = ids[source] else { continue }
          var changed = false
          for token in calls {
            bind(call,1,profile); bind(call,2,id); bind(call,3,token)
            try step(call)
            if sqlite3_changes(db)>0 { changed = true }
          }
          if changed {
            bind(update,1,profile); bind(update,2,id)
            try step(update)
          }
        }
      }
      if !helperLinks.isEmpty {
        // One owner per deduplicated response. Conflicting helper IDs are ambiguous.
        let link = try prepare("""
          INSERT INTO helper_links(src,eid,parent,helper)
          SELECT ?1,?2,?3,?4 WHERE EXISTS(SELECT 1 FROM events WHERE src=?1 AND eid=?2 AND session=?3)
          ON CONFLICT(src,eid) DO UPDATE SET helper=NULL WHERE helper<>excluded.helper
          """)
        defer { sqlite3_finalize(link) }
        for (source,id,parent,helper) in helperLinks {
          guard let profile = ids[source] else { continue }
          bind(link,1,profile); bind(link,2,id)
          bind(link,3,String(parent.dropFirst(keys[source].count+1))); bind(link,4,helper)
          try step(link)
        }
      }
      let cursor = try prepare("INSERT OR REPLACE INTO cursors VALUES(?,?)")
      defer { sqlite3_finalize(cursor) }
      for (k, n) in changes {
        bind(cursor, 1, k)
        bind(cursor, 2, n)
        try step(cursor)
      }
      let title = try prepare("INSERT OR REPLACE INTO names VALUES(?,?,?)")
      defer { sqlite3_finalize(title) }
      for (session, text) in names {
        let parts = session.split(separator: "-", maxSplits: 1)
        guard parts.count == 2, let i = keys.firstIndex(of: String(parts[0])), let profile = ids[i]
        else { continue }
        bind(title, 1, profile)
        bind(title, 2, String(parts[1]))
        bind(title, 3, text)
        try step(title)
      }
      let load = try prepare("INSERT OR REPLACE INTO machine VALUES(?,?)")
      defer { sqlite3_finalize(load) }
      for l in samples {
        bind(load, 1, l.t)
        bind(load, 2, String(decoding: try JSONEncoder().encode(l), as: UTF8.self))
        try step(load)
      }
      try run("COMMIT")
    } catch {
      try? run("ROLLBACK")
      throw error
    }
  }
  // Titles are optional. An index written by an earlier version has no names table.
  func names() -> [String: String] {
    var result = [String: String]()
    try? rows("SELECT src,session,title FROM names WHERE src IN (\(visible))") { s in
      if let i = lookup[int(s, 0)] { result[keys[i] + "-" + string(s, 1)] = string(s, 2) }
    }
    return result
  }
  func visit(_ start: Int, _ end: Int, only: Set<Int>? = nil, helpers: Bool = false, _ block: (String, Fact) -> Void) throws {
    // Resolve indices through this archive's profile map before decoding any telemetry.
    let selected = only.map { $0.compactMap { ids[$0] }.map(String.init).joined(separator:",") } ?? visible
    if selected.isEmpty { return }
    var join = hasTelemetry ? " LEFT JOIN telemetry USING(src,eid)" : ""
    var field = hasTelemetry ? "telemetry.data" : "NULL"
    if helpers && hasHelpers {
      join += " LEFT JOIN helper_links USING(src,eid)"
      field += ",helper_links.helper"
    }
    let decoder = JSONDecoder()
    try rows(
      "SELECT src,eid,t,model,session,fresh,cached,output,w,r,\(field) FROM events\(join) WHERE t>=\(start) AND t<\(end) AND src IN (\(selected)) ORDER BY t"
    ) { s in
      guard let i = lookup[int(s, 0)] else { return }
      var c = Counts(
        fresh: int(s, 5), cached: int(s, 6), output: int(s, 7),
        write: sqlite3_column_type(s, 8) == SQLITE_NULL ? nil : int(s, 8),
        reasoning: sqlite3_column_type(s, 9) == SQLITE_NULL ? nil : int(s, 9))
      if sqlite3_column_type(s,10) != SQLITE_NULL {
        c.telemetry = try? decoder.decode([String:Int].self,from:Data(string(s,10).utf8))
      }
      let session = string(s,4)
      let parent = parents[i]?[session] ?? session
      let child = helpers && hasHelpers ? string(s,11) : ""
      block(
        string(s, 1),
        Fact(
          time: int(s, 2), source: i, model: string(s, 3), session: keys[i] + "-" + parent,
          counts: c, helper: child.isEmpty ? (parent != session ? session : nil) : child))
    }
  }
  func loads(_ start: Int, _ end: Int) throws -> [Load] {
    var result = [Load]()
    let decoder = JSONDecoder()
    try rows("SELECT data FROM machine WHERE t>=\(start) AND t<\(end) ORDER BY t") { s in
      if let item = try? decoder.decode(Load.self, from: Data(string(s, 0).utf8)) {
        result.append(item)
      }
    }
    return result
  }
  // Bucket each event once so all periods use the same SQLite snapshot.
  func costBuckets(_ indices: [Int], today: Int, week: Int, now: Int,
                   threshold: Int, visit: (Int, Bool, Counts, Int, Int) -> Void) throws {
    let list = indices.compactMap { ids[$0] }.map(String.init).joined(separator: ",")
    guard !list.isEmpty else { return }
    try rows("""
      SELECT CASE WHEN t >= \(today) THEN 0 WHEN t >= \(week) THEN 1 ELSE 2 END,
             (fresh + cached > \(threshold)), SUM(fresh), SUM(cached), SUM(output), MIN(t), COUNT(*)
      FROM events WHERE src IN (\(list)) AND t >= 0 AND t <= \(now)
      GROUP BY 1, 2
      """) { s in
        visit(int(s,0), int(s,1) != 0, Counts(fresh:int(s,2),cached:int(s,3),output:int(s,4)), int(s,5), int(s,6))
    }
  }
}
