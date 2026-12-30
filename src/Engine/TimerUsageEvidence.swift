import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

// A status poll often sees exactly the same committed minute. Only a
// matching profile set, archive identity, generation and interval can reuse
// its scalar count. Missing or malformed reads are never cached.
private final class TimerTokenCache:@unchecked Sendable {
  struct Key:Hashable {
    let archive:URL
    let inode:Int
    let generation:Int
    let profiles:[Int]
    let from:Int
    let until:Int
  }
  static let shared = TimerTokenCache()
  private let lock = NSLock()
  private var totals = [Key:Int]()
  func value(_ key:Key) -> Int? {
    lock.lock()
    defer { lock.unlock() }
    return totals[key]
  }
  func keep(_ value:Int,key:Key) {
    lock.lock()
    defer { lock.unlock() }
    if totals.count >= 64, let oldest = totals.keys.min(by:{ $0.until < $1.until }) { totals[oldest] = nil }
    totals[key] = value
  }
}

/// Numeric archive reads only. The latest successful full-source pass is
/// separate from the last event, which may have occurred hours earlier.
extension Archive {
  func timerTokenCount(_ providers:[Int],from:Int,until:Int,generation:Int) throws -> Int? {
    let ids = Set(providers.compactMap(profileID)).sorted()
    guard version > 0, !ids.isEmpty, from > 0, until > from, until-from <= 27*3600 else { return nil }
    var key:TimerTokenCache.Key?
    if generation > 0, let file = IndexMetadata(url.path), file.kind == .file {
      let identity = TimerTokenCache.Key(archive:url.standardizedFileURL,inode:file.inode,generation:generation,
                                         profiles:ids,from:from,until:until)
      if let cached = TimerTokenCache.shared.value(identity) { return cached }
      key = identity
    }
    let list = ids.map(String.init).joined(separator:",")
    var result:Int?
    try rows("""
      SELECT count(*),sum(fresh),sum(cached),sum(output),
             sum(CASE WHEN typeof(fresh)='integer' AND typeof(cached)='integer' AND typeof(output)='integer'
                           AND fresh>=0 AND cached>=0 AND output>=0 THEN 0 ELSE 1 END)
        FROM (SELECT fresh,cached,output FROM events INDEXED BY profileTime
               WHERE src IN (\(list)) AND t>=\(from) AND t<\(until) LIMIT 100001)
      """) { row in
      let count = int(row,0)
      if count == 0 { result = 0; return }
      guard count <= 100_000, int(row,4) == 0 else { return }
      result = TimerEvidence.tokens(int(row,1),int(row,2),int(row,3))
    }
    if let result, let key { TimerTokenCache.shared.keep(result,key:key) }
    return result
  }

  func timerLastActivity(_ provider:Int,from:Int,through:Int) throws -> Int? {
    guard version > 0, let id = profileID(provider), from > 0, through >= from else { throw Failure.database }
    // The event time is sufficient. Never read model, session or event IDs.
    var last:Int?
    var count = 0
    try rows("""
      SELECT t,fresh,cached,output FROM events INDEXED BY profileTime
        WHERE src=\(id) AND t>=\(from) AND t<=\(through) ORDER BY t DESC LIMIT 64
      """) { row in
      guard last == nil else { return }
      count += 1
      guard sqlite3_column_type(row,0) == SQLITE_INTEGER, sqlite3_column_type(row,1) == SQLITE_INTEGER,
            sqlite3_column_type(row,2) == SQLITE_INTEGER, sqlite3_column_type(row,3) == SQLITE_INTEGER,
            let total = TimerEvidence.tokens(int(row,1),int(row,2),int(row,3)) else { throw Failure.database }
      if total > 0 { last = int(row,0) }
    }
    if last == nil && count == 64 { throw Failure.database }
    return last
  }

  /// An archived quiet interval needs a recent, paired usage heartbeat.
  /// Stop at the most recent sampling gap instead of counting offline time.
  func timerCoverageStart(from:Int,through:Int,paired:Int?) throws -> Int {
    guard version > 0, from > 0, through > from,
          let paired, paired <= through, through-paired <= 90 else { return through }
    struct Stamp:Decodable { let t:Int; let seconds:Double }
    let decoder = JSONDecoder()
    var start = through, first = true, gap = false
    try rows("""
      SELECT t,data FROM machine WHERE t>=\(from) AND t<=\(paired) ORDER BY t DESC LIMIT 512
      """) { row in
      guard !gap, start > from else { return }
      let t = int(row,0)
      guard t <= start+2, start-t <= (first ? 90 : 2),
            (1...2_097_152).contains(sqlite3_column_bytes(row,1)),
            let bytes = sqlite3_column_text(row,1),
            let sample = try? decoder.decode(Stamp.self,from:Data(bytes:bytes,count:Int(sqlite3_column_bytes(row,1)))),
            sample.t == t, (0.1...155).contains(sample.seconds) else { gap = true; return }
      start = max(from,t-Int(sample.seconds.rounded(.down)))
      first = false
    }
    return start
  }
}
