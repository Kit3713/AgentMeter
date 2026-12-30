import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif
#if os(macOS)
import Darwin
#endif

/// Confine each connection to a single operation or serial queue. SQLite owns
/// statement lifetimes until the caller finalizes them. No SQL or file paths
/// leave the engine when an operation fails.
class IndexDatabase {
  enum Failure: Error { case database, busy, incompatible, backup }
  private(set) var db: OpaquePointer?
  let url: URL
  private let copyText = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

  static func ensureDirectory(_ url:URL) throws {
    if !fm.fileExists(atPath:url.path) {
      #if os(Windows)
      try fm.createDirectory(at:url,withIntermediateDirectories:true)
      #else
      try fm.createDirectory(at:url,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
      #endif
    }
    guard try fm.attributesOfItem(atPath:url.path)[.type] as? FileAttributeType == .typeDirectory else {
      throw Failure.database
    }
  }

  init(url: URL, write: Bool = false, create: Bool = false) throws {
    self.url = url
    guard url.isFileURL, !url.path.utf8.contains(0), write || !create else { throw Failure.database }
    if let attrs = try? fm.attributesOfItem(atPath:url.path), attrs[.type] as? FileAttributeType != .typeRegular {
      throw Failure.database
    }
    let flags = write ? SQLITE_OPEN_READWRITE | (create ? SQLITE_OPEN_CREATE : 0) : SQLITE_OPEN_READONLY
    guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK else { throw Failure.database }
    sqlite3_busy_timeout(db, 600)
    try run("PRAGMA trusted_schema=OFF")
    #if os(macOS)
    if !write, !fm.fileExists(atPath:url.path+"-wal") || !fm.fileExists(atPath:url.path+"-shm") {
      try prepareReadOnlyWAL()
    }
    #endif
  }

  #if os(macOS)
  // The system SQLite can refuse a checkpointed WAL file copied without its
  // sidecars. Ask SQLite to provision *only* its own companion files through
  // a short-lived query-only handle. Never disable locking or ignore a WAL.
  private func prepareReadOnlyWAL() throws {
    sqlite3_busy_timeout(db,0)
    defer { sqlite3_busy_timeout(db,600) }
    do { _ = try scalar("PRAGMA schema_version") }
    catch Failure.database where sqlite3_errcode(db) == SQLITE_CANTOPEN {
      let companion = try IndexDatabase(url:url,write:true,create:false)
      try companion.run("PRAGMA query_only=ON")
      _ = try companion.scalar("PRAGMA schema_version")
      try withExtendedLifetime(companion) {
        _ = try scalar("PRAGMA schema_version")
      }
    }
  }
  #endif

  deinit { sqlite3_close(db) }

  func check(_ rc: Int32) throws {
    if rc == SQLITE_BUSY || rc == SQLITE_LOCKED { throw Failure.busy }
    if rc != SQLITE_OK { throw Failure.database }
  }

  func run(_ sql: String) throws {
    try check(sqlite3_exec(db, sql, nil, nil, nil))
  }

  func prepare(_ sql: String) throws -> OpaquePointer {
    var stmt: OpaquePointer?
    try check(sqlite3_prepare_v2(db, sql, -1, &stmt, nil))
    guard let stmt else { throw Failure.database }
    return stmt
  }

  @discardableResult
  func bind(_ stmt: OpaquePointer, _ i: Int32, _ value: String) -> Int32 {
    // Explicit length preserves embedded null bytes in a provider event ID.
    sqlite3_bind_text(stmt, i, value, Int32(clamping:value.utf8.count), copyText)
  }
  @discardableResult
  func bind(_ stmt: OpaquePointer, _ i: Int32, _ value: Int?) -> Int32 {
    if let value { return sqlite3_bind_int64(stmt, i, Int64(value)) }
    return sqlite3_bind_null(stmt, i)
  }
  func int(_ s: OpaquePointer, _ i: Int32) -> Int { Int(sqlite3_column_int64(s, i)) }
  func optionalInt(_ s: OpaquePointer, _ i: Int32) -> Int? {
    sqlite3_column_type(s, i) == SQLITE_NULL ? nil : int(s,i)
  }
  func string(_ s: OpaquePointer, _ i: Int32) -> String {
    guard let p = sqlite3_column_text(s, i) else { return "" }
    let bytes = UnsafeBufferPointer(start:p, count:Int(sqlite3_column_bytes(s,i)))
    return String(decoding:bytes, as:UTF8.self)
  }

  func step(_ stmt: OpaquePointer) throws {
    let rc = sqlite3_step(stmt)
    if rc != SQLITE_DONE { try check(rc); throw Failure.database }
    try check(sqlite3_reset(stmt))
  }

  func rows(_ sql: String, _ visit: (OpaquePointer) throws -> Void) throws {
    let stmt = try prepare(sql)
    defer { sqlite3_finalize(stmt) }
    try rows(stmt, visit)
  }
  func rows(_ stmt: OpaquePointer, _ visit: (OpaquePointer) throws -> Void) throws {
    var rc = sqlite3_step(stmt)
    while rc == SQLITE_ROW {
      try visit(stmt)
      rc = sqlite3_step(stmt)
    }
    if rc != SQLITE_DONE { try check(rc); throw Failure.database }
    try check(sqlite3_reset(stmt))
  }

  func scalar(_ sql:String) throws -> Int? {
    var result: Int?
    try rows(sql) { result = optionalInt($0, 0) }
    return result
  }

  func withTransaction<T>(joiningImport:Bool = false, _ body: () throws -> T) throws -> T {
    // Only the resumable importer can group multiple parser chunks. In that
    // case IndexScan owns rollback and discards the entire failed reader.
    if joiningImport {
      guard sqlite3_get_autocommit(db) == 0 else { throw Failure.database }
      return try body()
    }
    try run("BEGIN IMMEDIATE")
    return try finishTransaction(body)
  }

  /// A nested range query shares its caller's snapshot. A plain read does
  /// not reserve the writer, so a WAL collector can continue to append.
  func withSnapshot<T>(_ body: () throws -> T) throws -> T {
    if sqlite3_get_autocommit(db) == 0 { return try body() }
    try run("BEGIN")
    return try finishTransaction(body)
  }
  private func finishTransaction<T>(_ body: () throws -> T) throws -> T {
    do {
      let result = try body()
      try run("COMMIT")
      return result
    } catch {
      try? run("ROLLBACK")
      throw error
    }
  }
}

/// An independent lock database guards multi-step operations including
/// read-modify-write of a separate preferences file. An abandoned transaction
/// is released by the OS on process exit. Never delete a live lock file.
enum IndexLease {
  static func withLock<T>(_ url: URL, waitMilliseconds:Int = 0, _ body: () throws -> T) throws -> T {
    let lock = try IndexDatabase(url:url.appendingPathExtension("lock"), write:true, create:true)
    sqlite3_busy_timeout(lock.db, 0)
    // This empty sidecar stores no records. SQLite's file lock is sufficient,
    // and a transient journal avoids a disk write on every idle poll. The
    // actual history database always retains its normal WAL durability.
    // Most callers need an immediate answer. Independent timer processes may
    // arrive in a burst. Keep one connection and stagger the retries so they
    // do not all compete for exactly the same release of the writer lease.
    let stop = waitMilliseconds > 0 ? ProcessInfo.processInfo.systemUptime + Double(waitMilliseconds)/1000 : nil
    var delay = 0.004
    while true {
      do {
        try lock.run("PRAGMA journal_mode=MEMORY; BEGIN EXCLUSIVE")
        break
      } catch IndexDatabase.Failure.busy {
        guard let stop, sqlite3_get_autocommit(lock.db) != 0 else { throw IndexDatabase.Failure.busy }
        let remaining = stop - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { throw IndexDatabase.Failure.busy }
        // Give an older waiter more chances than a stream of new arrivals
        // near its deadline. Keep at least a 2 ms pause even during a burst.
        let ceiling = min(delay,max(0.004,remaining/50))
        Thread.sleep(forTimeInterval:min(remaining,Double.random(in:(ceiling/2)...ceiling)))
        delay = min(0.04,delay*2)
      }
    }
    // Once acquired, always run the operation exactly once, even on a busy
    // error from a different database accessed inside the operation.
    defer { try? lock.run("ROLLBACK") }
    return try body()
  }

  static func withWriter<T>(_ url: URL, _ body: () throws -> T) throws -> T {
    #if os(macOS)
    // Existing Mac versions coordinate with flock on this inode. Participating
    // here also protects upgrades when the pre-engine app is still running.
    let path = url.deletingLastPathComponent().appendingPathComponent("collector.lock")
    let fd = open(path.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw IndexDatabase.Failure.database }
    defer { close(fd) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw IndexDatabase.Failure.busy }
    #endif
    return try withLock(url, body)
  }
}
