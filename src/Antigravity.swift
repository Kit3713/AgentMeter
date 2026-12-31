import Foundation
import AgentMeterCore
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

// Read only the numeric fields used by agy 1.6.3. Skip unknown fields and malformed rows.
struct Wire {
  var nums = [Int: Int](), blobs = [Int: Data]()
  private(set) var complete = false
  static func next(_ data: Data, _ pos: inout Int) -> Int? {
    var n = 0
    for i in 0..<10 {
      guard pos < data.endIndex else { return nil }
      let b = data[pos]
      pos += 1
      // Only nonnegative counters and lengths fit this reader. A tenth
      // nonzero byte would overflow Int and can wrap into a small count.
      guard i < 9 || b == 0 else { return nil }
      n |= Int(b & 127) << (i * 7)
      if b < 128 { return n }
    }
    return nil
  }
  init(_ d: Data?) {
    guard let d = d else { return }
    var pos = d.startIndex
    while pos < d.endIndex {
      guard let tag = Self.next(d, &pos), tag >= 8 else { return }
      let field = tag >> 3
      switch tag & 7 {
      case 0:
        guard let value = Self.next(d,&pos) else { return }
        nums[field] = value
      case 1:
        guard d.endIndex-pos >= 8 else { return }
        pos += 8
      case 2:
        guard let n = Self.next(d, &pos), n >= 0, n <= d.endIndex - pos else { return }
        blobs[field] = d[pos..<pos + n]
        pos += n
      case 5:
        guard d.endIndex-pos >= 4 else { return }
        pos += 4
      default: return
      }
    }
    complete = true
  }
  func string(_ i: Int) -> String? {
    guard let d = blobs[i], d.count < 90, let s = String(data: d, encoding: .utf8),
      s.range(of: "^[a-zA-Z0-9. ()_-]+$", options: .regularExpression) != nil
    else { return nil }
    return s
  }
}
func query(_ file: URL, _ sql: String, _ block: (OpaquePointer) -> Void) -> Bool {
  var db: OpaquePointer?
  var stmt: OpaquePointer?
  defer {
    sqlite3_finalize(stmt)
    sqlite3_close(db)
  }
  let uri =
    file.absoluteString
    + (fm.fileExists(atPath: file.path + "-wal") ? "?mode=ro" : "?mode=ro&immutable=1")
  guard
    sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX | SQLITE_OPEN_URI, nil)
      == SQLITE_OK,
    sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let st = stmt
  else { return false }
  var code = sqlite3_step(st)
  while code == SQLITE_ROW {
    block(st)
    code = sqlite3_step(st)
  }
  return code == SQLITE_DONE
}
func blob(_ st: OpaquePointer) -> Data? {
  guard let bytes = sqlite3_column_blob(st, 1) else { return nil }
  return Data(bytes: bytes, count: Int(sqlite3_column_bytes(st, 1)))
}
let agDir = home.appendingPathComponent(".gemini/antigravity-cli")
final class AGReader {
  var failures = Set<String>()
  var h: History, offsets = [String: Int]()
  init(_ history: History) { h = history }
  // A single conversation DB feeds both built-in groups. Keep the initial
  // all-enabled cursor format, but never reuse a filtered scan as a full scan.
  static func cursor(_ profile: Int, gemini: Bool = sources[2].enabled,
                     other: Bool = sources[3].enabled) -> String {
    if profile >= 5 { return "custom:\(sources[profile].url.path):" }
    return gemini && other ? "2" : (gemini ? "gemini:" : "other:")
  }
  static func cursorID(_ file: URL, _ profile: Int) -> String {
    cursor(profile) + file.deletingPathExtension().lastPathComponent
  }
  @discardableResult
  func read(_ f: URL, profile: Int = 2, rowLimit: Int? = nil) -> Bool {
    let uid = f.deletingPathExtension().lastPathComponent
    let id = Self.cursorID(f, profile)
    guard UUID(uuidString: uid) != nil else { return false }
    let start = offsets[id] ?? -1
    var times = [Int: Int]()
    var readFailed = false
    var fetched = 0
    let limit = rowLimit.map { " LIMIT " + String(max(1,$0)) } ?? ""
    let ok = query(f, "SELECT idx,data FROM gen_metadata WHERE idx > \(start) ORDER BY idx" + limit) { st in
      guard !readFailed else { return }
      let n = Int(sqlite3_column_int64(st, 0))
      fetched += 1
      // Skip unsupported rows once when backfilling. A transient SQLite error
      // must leave this row eligible to retry on the next pass.
      defer { if rowLimit != nil && !readFailed { offsets[id] = n } }
      let row = Wire(blob(st))
      let meta = Wire(row.blobs[1])
      let counters = Wire(meta.blobs[4])
      // A truncated trailing cache field is not evidence of zero reads.
      guard counters.complete else { return }
      let usage = counters.nums
      guard let i = usage[2], let o = usage[3], (0...100_000_000).contains(i),
        (0...100_000_000).contains(o)
      else { return }
      let model = meta.string(19) ?? meta.string(21) ?? "Antigravity"
      let p = profile >= 5 ? profile : (model.lowercased().contains("gemini") ? 2 : 3)
      guard sources[p].enabled else { return }
      let s = keys[p] + "-" + uid.suffix(10)
      var index = 0
      guard let steps = row.blobs[2] else { return }
      index = steps.startIndex
      guard let first = Wire.next(steps, &index), first >= 0 else { return }
      if times[first] == nil {
        let readStep = query(f, "SELECT idx,metadata FROM steps WHERE idx=\(first)") { r in
          times[first] = Wire(Wire(blob(r)).blobs[1]).nums[1]
        }
        // Never advance past a transient SQLite read error.
        if !readStep { readFailed = true; return }
      }
      guard let t = times[first] else { return }
      let cache = usage[5] ?? 0
      guard (0...100_000_000).contains(cache) else { return }
      var extra = [String:Int]()
      if usage[5] == 0 { extra["cache-observed"] = 1 }
      let write = usage[4].flatMap { (0...i).contains($0) ? $0:nil }
      if usage[4] != nil && write == nil { extra["cache-write-invalid"] = 1 }
      let reasoning = usage[9].flatMap { (0...o).contains($0) ? $0:nil }
      // Event uniqueness is already scoped by source. The legacy prefix 2
      // keeps initial imports idempotent even if the active reader changes.
      h.record(
        "2" + uid + "-\(n)", p, model, s, t,
        Counts(fresh:i,cached:cache,output:o,write:write,reasoning:reasoning,telemetry:extra.isEmpty ? nil:extra))
      offsets[id] = n
    }
    if !ok || readFailed { failures.insert(id) } else { failures.remove(id) }
    let notice = "AG • some local readings unavailable"
    if !failures.isEmpty { h.issues.insert(notice) } else { h.issues.remove(notice) }
    return ok && !readFailed && rowLimit.map { fetched == $0 } == true
  }
  func limits(_ text: String) {
    let limits = PlanParser.antigravity(text, now:epoch())
    for reading in limits { h.observe(reading) }
    if !limits.isEmpty {
      h.issues.remove("AG quota unavailable")
    } else {
      h.issues.insert("AG quota unavailable")
    }
  }
}
