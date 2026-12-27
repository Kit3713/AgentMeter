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
  struct Deferred: Codable {
    var root:Int
    var path:[String]
    var unfinished:Int
    var unreadable:Int
    var oversized:Int
  }
  var roots: Int
  var root: Int
  var path: [String]
  var unfinished: Int
  var unreadable: Int
  var oversized: Int
  var offline: Int?
  var deferred: Deferred?
  var started: Int?

  // Only bookmark ancestors must skip earlier names. The first surviving
  // sibling at or after the saved name is also correct after a rotation.
  func firstIndex(in names:[String], root:Int, under parent:[String]) -> Int {
    guard root == self.root, parent.count < path.count, path.starts(with:parent) else { return 0 }
    let target = path[parent.count]
    var low = 0, high = names.count
    while low < high {
      let mid = low + (high-low)/2
      if names[mid] < target { low = mid+1 }
      else { high = mid }
    }
    return low
  }
}
