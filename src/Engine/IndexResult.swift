import Foundation

/// Counts are scoped to this pass, not the complete history. Bytes are
/// newly consumed JSONL bytes (including skipped lines), not physical disk I/O.
struct IndexResult {
  var now: Int
  var generation = 0
  var localOnly = false
  var resume: IndexBookmark?
  var oversized = 0
  var busy = false
  var files = 0
  var events = 0
  var bytes = 0
  var unreadable = 0
  var offline = 0
  var unfinished = 0
  var exhausted = false
  var partial: Bool { busy || offline > 0 || exhausted || oversized > 0 || unreadable > 0 || unfinished > 0 }
  var json: [String:Any] {
    ["at":now,"localOnly":localOnly,"oversized":oversized, "generation":generation, "busy":busy, "files":files, "events":events, "bytes":bytes, "unreadable":unreadable,"offline":offline,
     "unfinished":unfinished, "budgetExhausted":exhausted, "partial":partial]
  }
}

/// The next directory entry is local-only, retained in the same transaction
/// as its cursor, and intentionally absent from command output.
struct IndexBookmark: Codable {
  var roots: Int
  var root: Int
  var path: [String]
  var unfinished: Int
  var unreadable: Int
  var oversized: Int
  var offline: Int?
}
