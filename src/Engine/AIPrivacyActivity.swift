import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// Reuse the same per-response numeric metadata as Usage. A tool declaration
/// or a connected socket is weaker evidence than a recorded request. None of
/// these counters can establish that a tool succeeded or what it received.
struct AIPrivacyActivity:Codable,Equatable {
  static let window = 86_400
  static let maxRecords = 16_384
  static let perProfile = 4_096
  static let families = ["codex","claude","antigravity","antigravity","grok","api","local"]
  static func family(_ kind:Int) -> String? {
    guard families.indices.contains(kind), !families[kind].isEmpty else { return nil }
    return families[kind]
  }
  static let metrics = ["remote-execution","searches","fetches","tool-calls","audio-input","audio-output"]
  var records = 0
  var latest = 0
  var limited = false
  var sums = [String:Int]()
  var known = [String:Int]()

  mutating func add(_ fields:[String:Int],at stamp:Int,family:String) {
    records += 1
    latest = max(stamp,latest)
    for id in Self.metrics {
      guard let n = fields[id] else { continue }
      guard (0...1_000_000_000).contains(n) else { limited = true; continue }
      if id == "remote-execution" && (family != "local" || n != 1) { continue }
      sums[id,default:0] += n
      known[id,default:0] += 1
    }
  }

  func valid(_ family:String,at now:Int) -> Bool {
    guard !family.isEmpty,Self.families.contains(family),(1...Self.maxRecords).contains(records),
          latest > max(0,now-Self.window),latest <= now,!sums.isEmpty,
          Set(sums.keys) == Set(known.keys),Set(sums.keys).isSubset(of:Self.metrics) else { return false }
    for (id,value) in sums {
      guard let count = known[id],(1...records).contains(count),(0...count*1_000_000_000).contains(value) else { return false }
      if id == "remote-execution" && (family != "local" || value != count) { return false }
    }
    return true
  }

  /// Sample the newest indexed responses per enabled profile, using a
  /// private read-only handle. The SQL does not select session identifiers,
  /// model labels, file paths, account names or conversation text.
  static func read(at now:Int) throws -> [String:Self] {
    guard now > 0,IndexMetadata(Archive.file.path)?.kind == .file else { return [:] }
    let archive = try Archive(resolveSessions:false)
    guard archive.version > 0 else { return [:] }
    let profiles = sources.indices.compactMap { i -> (Int,String)? in
      guard sources[i].enabled,let family = family(sources[i].kind),
            let id = archive.profileID(i),id >= 0 else { return nil }
      return (id,family)
    }
    guard (1...128).contains(profiles.count) else { return [:] }
    let cap = min(perProfile,maxRecords/profiles.count)
    var result = [String:Self]()
    let decoder = JSONDecoder()
    let from = max(1,now-window+1)
    try archive.run("BEGIN")
    defer { try? archive.run("ROLLBACK") }
    for (id,family) in profiles {
      var report = result[family] ?? Self()
      var read = 0
      try archive.rows("""
        SELECT events.t,telemetry.data FROM events INDEXED BY profileTime
          LEFT JOIN telemetry USING(src,eid)
          WHERE events.src=\(id) AND events.t BETWEEN \(from) AND \(now)
          ORDER BY events.t DESC,events.rowid DESC LIMIT \(cap+1)
        """) { statement in
        guard read < cap else { report.limited = true; return }
        read += 1
        guard sqlite3_column_type(statement,0) == SQLITE_INTEGER else { report.limited = true; return }
        var values = [String:Int]()
        if sqlite3_column_type(statement,1) != SQLITE_NULL {
          if sqlite3_column_type(statement,1) == SQLITE_TEXT,
             (1...4096).contains(sqlite3_column_bytes(statement,1)),
             let bytes = sqlite3_column_text(statement,1),
             let fields = try? decoder.decode([String:Int].self,
                from:Data(bytes:bytes,count:Int(sqlite3_column_bytes(statement,1)))) {
            values = fields
          } else { report.limited = true }
        }
        report.add(values,at:archive.int(statement,0),family:family)
      }
      result[family] = report
    }
    return result.filter { $0.value.valid($0.key,at:now) }
  }

  var rows:[ObjectMap] {
    let descriptions = [
      ("remote-execution","Remote execution","The Local AI feed marked these requests as remote. The marker cannot identify a recipient or the data sent."),
      ("searches","Web searches","The provider reported search requests. Search terms and results are excluded."),
      ("fetches","Web page fetches","The provider reported page requests. Addresses, contents and outcomes are unknown."),
      ("tool-calls","Tool calls","Model responses requested tools. This count cannot confirm execution, success or data access."),
      ("audio-input","Audio input tokens","Audio input was counted. It may come from a recording or file. Microphone use is unknown."),
      ("audio-output","Audio output tokens","Audio output was counted. This cannot confirm playback or recording.")
    ]
    return descriptions.compactMap { id,title,detail in
      guard let n = sums[id],let k = known[id] else { return nil }
      let count = records.formatted()
      let line = id == "remote-execution" ? "\(k.formatted()) marked among \(count) indexed responses" :
        "\(k.formatted()) of \(count) indexed responses reported this counter"
      let note = "Last 24 h · \(line). " + (limited ? "Partial sample. " : "") +
        (n > 0 ? detail : "No calls or tokens in reporting records. Other records can omit this field.")
      return AIPrivacyReport.row(title,n.formatted(),note,id == "remote-execution" ? "review":"info")
    }
  }
}
