import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// A direct check or a headless status receipt is past evidence only. Earlier
/// clients decode ordinary Sample rows and safely skip this private envelope.
struct QuotaPatternReceipt:Codable {
  let reading:Sample
  let binding:String

  // The same sorted encoder writes both formats. Keep the direct checks
  // out of the older clients' Sample decoder and avoid two parses per row.
  static func unpack(_ data:Data,binding:String,decoder:JSONDecoder) -> (point:Sample, evidence:Bool)? {
    if data.starts(with:"{\"binding\":".utf8) {
      guard let receipt = try? decoder.decode(Self.self,from:data), receipt.binding == binding else { return nil }
      return (receipt.reading,true)
    }
    guard let sample = try? decoder.decode(Sample.self,from:data) else { return nil }
    return (sample,false)
  }
}

/// The training archive never supplies the current reading. The caller must
/// obtain that separately from the provider or an eligible live snapshot.
enum QuotaPatternHistory {
  static let days = 84
  static let maxGap = 3_600
  static let bucket = 600
  static let rowLimit = 131_072
  static let pointLimit = 25_000
  static let byteLimit = 32 * 1024 * 1024

  /// Only local observations already available to the collector. Session
  /// quotas are committed with their log cursor and take precedence there.
  static func evidence(_ input:ObjectMap = [:],receipts:[Sample],now:Int) -> [Sample] {
    let checks = QuotaBridge.observations(input).filter { row in
      guard row.valid(now), let value = input[QuotaBridge.key(row.provider,row.minutes)] as? ObjectMap,
            value["source"] as? String == row.origin else { return false }
      if let tier = row.weeklyOnlyPlan,
         QuotaPolicy.noFiveHourCap(row.provider,five:nil,week:row,now:now) != tier { return false }
      switch (sources[row.provider].kind,row.origin) {
      case (0,"Codex account"), (1,"Claude /usage"), (2,"agy usage"), (3,"agy usage"): return true
      default: return false
      }
    }
    return checks + receipts.filter { $0.valid(now) && sources[$0.provider].kind == 1 && $0.origin == "Claude status line" }
  }

  static func training(through sample:Sample, at now:Int) -> [Sample] {
    guard sample.valid(now), let db = try? Archive(resolveSessions:false) else { return [] }
    return (try? db.withSnapshot {
      var samples = try cache.past(db,through:sample).0
      let today = try db.patternReadings(provider:sample.provider,minutes:sample.minutes,
                                         through:sample.time,from:midnight(sample.time)) {
        samples.removeAll()
      }
      samples.append(contentsOf:today)
      return Array(samples.suffix(pointLimit))
    }) ?? []
  }

  /// The current day must not influence the model for this day. A zero
  /// revision requests a one-shot computation with no secondary cache.
  static func past(through sample:Sample, at now:Int) -> (samples:[Sample],revision:UInt64) {
    guard sample.valid(now), let db = try? Archive(resolveSessions:false) else { return ([],0) }
    return (try? db.withSnapshot {
      try cache.past(db,through:sample)
    }) ?? ([],0)
  }

  private struct Key:Hashable {
    let url:URL
    let inode:Int
    let source:Int
    let provider:Int
    let profile:String
    let binding:String
    let minutes:Int
    let origin:String
    let plan:String?
    let zone:String
  }
  private struct Entry {
    let generation:Int
    let from:Int
    let day:Int
    let revision:UInt64
    let samples:[Sample]
  }
  private static let cache = Cache()

  static func committed(_ edits:[(generation:Int,earliest:Int)],at url:URL) {
    guard !edits.isEmpty, let identity = IndexMetadata(url.path), identity.inode != 0 else { return }
    cache.remember(edits,at:url.standardizedFileURL,inode:identity.inode)
  }

  /// Store only the reduced endpoints. A read holds its own SQLite snapshot
  /// and never retains a connection, lock file or provider payload here.
  private final class Cache:@unchecked Sendable {
    private let lock = NSLock()
    private var revision:UInt64 = 0
    private var entries = [Key:Entry]()
    private struct Changes {
      let url:URL, inode:Int
      var byGeneration:[Int:Int]
    }
    private var local:Changes?

    // The importer can invalidate every token bucket on a metadata edit.
    // Keep the precise quota floor for its last 64 committed broad edits.
    // Another writer or an expired entry falls back to the archive journal.
    func remember(_ edits:[(generation:Int,earliest:Int)],at url:URL,inode:Int) {
      lock.lock()
      defer { lock.unlock() }
      if local?.url != url || local?.inode != inode { local = Changes(url:url,inode:inode,byGeneration:[:]) }
      for edit in edits { local?.byGeneration[edit.generation] = edit.earliest }
      while let count = local?.byGeneration.count, count > 64, let oldest = local?.byGeneration.keys.min() {
        local?.byGeneration[oldest] = nil
      }
    }

    func past(_ db:Archive,through sample:Sample) throws -> ([Sample],UInt64) {
      guard db.version > 0, let id = db.profileID(sample.provider),
            let file = IndexMetadata(db.url.path), file.kind == .file else { return ([],0) }
      let key = Key(url:db.url.standardizedFileURL,inode:file.inode,source:id,provider:sample.provider,
                    profile:keys[sample.provider],binding:QuotaBridge.binding(sample.provider),
                    minutes:sample.minutes,origin:sample.origin,plan:sample.weeklyOnlyPlan,
                    zone:calendar.timeZone.identifier)
      let generation = try db.generation()
      let day = midnight(sample.time)
      let floor = max(midnight(sample.time,-days),try db.scalar(
        "SELECT value FROM index_state WHERE key='retentionCutoff'") ?? 0)
      guard floor < day else { return ([],0) }
      lock.lock()
      let old = entries[key]
      let precise = local?.url == key.url && local?.inode == key.inode ? local?.byGeneration : nil
      lock.unlock()
      var start = floor
      if let old, db.version >= 2, old.generation > 0, old.generation <= generation,
         old.day <= day, old.from <= floor {
        if generation == old.generation {
          start = old.day
        } else if try db.scalar("SELECT 1 FROM index_changes WHERE generation=\(old.generation)") != nil {
          // affected includes quota corrections as well as usage imports.
          start = old.day
          try db.rows("SELECT generation,affected FROM index_changes WHERE generation>\(old.generation)") { row in
            guard let affected = db.optionalInt(row,1) else { return }
            start = min(start,affected == 0 ? precise?[db.int(row,0)] ?? 0 : affected)
          }
        }
        if start == day, old.day == day, old.from == floor {
          if generation != old.generation {
            store(Entry(generation:generation,from:floor,day:day,revision:old.revision,samples:old.samples),for:key)
          }
          return (old.samples,old.revision)
        }
        start = max(floor,start-start%bucket)
      }
      var samples = start > floor ? old?.samples.filter { $0.time >= floor && $0.time < start } ?? [] : []
      let tail = try db.patternReadings(provider:sample.provider,minutes:sample.minutes,through:day-1,from:start) {
        samples.removeAll()
      }
      samples.append(contentsOf:tail)
      if samples.count > pointLimit { samples.removeFirst(samples.count-pointLimit) }
      lock.lock()
      revision &+= 1
      let ticket = revision
      lock.unlock()
      store(Entry(generation:generation,from:floor,day:day,revision:ticket,samples:samples),for:key)
      return (samples,ticket)
    }

    private func store(_ value:Entry,for key:Key) {
      lock.lock()
      defer { lock.unlock() }
      if let current = entries[key], current.generation > value.generation { return }
      entries[key] = value
      var total = entries.values.reduce(0) { $0 + $1.samples.count }
      while entries.count > 32 || total > 100_000 {
        guard let victim = entries.filter({ $0.key != key }).min(by:{ $0.value.revision < $1.value.revision }) else { break }
        total -= victim.value.samples.count
        entries[victim.key] = nil
      }
    }
  }
}

extension Archive {
  /// Joining the resumable importer delays publication until SQLite commits.
  func finishQuotaChanges(committed:Bool) {
    if committed { QuotaPatternHistory.committed(pendingQuotaChanges,at:url) }
    pendingQuotaChanges.removeAll(keepingCapacity:true)
  }

  /// The primary key is (src, minutes, t). Reading backwards limits work
  /// even if a log emits a quota point every second. Keep both ends of each
  /// ten-minute bucket including flat confirmations and every discontinuity.
  func patternReadings(provider:Int, minutes:Int, through:Int, from:Int? = nil,
                       onLimit:() -> Void = {}) throws -> [Sample] {
    guard version > 0, QuotaPolicy.supported(provider), QuotaPolicy.windows.contains(minutes),
          (1...253_402_300_799).contains(through), let profile = profileID(provider) else { return [] }
    let lower = max(1,midnight(through,-QuotaPatternHistory.days),from ?? 0,
                    try scalar("SELECT value FROM index_state WHERE key='retentionCutoff'") ?? 0)
    guard lower <= through else { return [] }
    let statement = try prepare("""
      SELECT t,data FROM quota_samples WHERE src=?1 AND minutes=?2 AND t>=?3 AND t<=?4
        ORDER BY t DESC LIMIT ?5
      """)
    defer { sqlite3_finalize(statement) }
    try check(bind(statement,1,profile))
    try check(bind(statement,2,minutes))
    try check(bind(statement,3,lower))
    try check(bind(statement,4,through))
    try check(bind(statement,5,QuotaPatternHistory.rowLimit+1))
    let decoder = JSONDecoder()
    let binding = QuotaBridge.binding(provider)
    var result = [Sample]()
    var first = 0
    func decode(_ s:OpaquePointer) -> Sample? {
      guard sqlite3_column_type(s,0) == SQLITE_INTEGER, sqlite3_column_type(s,1) == SQLITE_TEXT,
            (1...4096).contains(sqlite3_column_bytes(s,1)), let bytes = sqlite3_column_text(s,1) else { return nil }
      let data = Data(bytes:bytes,count:Int(sqlite3_column_bytes(s,1)))
      guard var point = QuotaPatternReceipt.unpack(data,binding:binding,decoder:decoder)?.point else { return nil }
      // Numeric slots can change. The archive profile is bound to the
      // provider directory, and keyed rows must also match the current key.
      guard point.time == int(s,0), point.minutes == minutes,
            point.provider >= 0,
            point.reset <= 253_402_300_799, point.reset > point.time,
            point.reset-point.time <= minutes*60+90 else { return nil }
      point.provider = provider
      guard QuotaPolicy.valid(point) else { return nil }
      if let plan = point.weeklyOnlyPlan {
        guard minutes == 10080, QuotaPolicy.noFiveHourCap(provider,five:nil,week:point,now:point.time) == plan else { return nil }
      }
      switch (sources[provider].kind, point.origin) {
      case (0,"Codex account"), (0,"Codex session"), (1,"Claude status line"), (1,"Claude /usage"),
           (2,"agy usage"), (3,"agy usage"): break
      default: return nil
      }
      point.profileKey = keys[provider]
      return point
    }
    enum Stop:Error { case limited }
    var inspected = 0, bytesLeft = QuotaPatternHistory.byteLimit
    do {
      try rows(statement) { s in
        inspected += 1
        bytesLeft -= Int(sqlite3_column_bytes(s,1))
        guard inspected <= QuotaPatternHistory.rowLimit, bytesLeft >= 0,
              result.count < QuotaPatternHistory.pointLimit else { throw Stop.limited }
        guard let point = decode(s) else {
          if !result.isEmpty { result[result.count-1].beginsPaceInterval = true }
          return
        }
        if let newer = result.last {
          if newer.time-point.time > QuotaPatternHistory.maxGap || QuotaPace.newInterval(newer,after:point) {
            result[result.count-1].beginsPaceInterval = true
          } else if newer.time/QuotaPatternHistory.bucket == point.time/QuotaPatternHistory.bucket,
                    newer.used < 100 || point.used == 100 {
            // Preserve the first exhaustion point. Time already spent at
            // 100% tells us nothing about how fast the allowance was used.
            if first < result.count-1 { result[result.count-1] = point }
            else { result.append(point) }
            return
          }
        }
        first = result.count
        result.append(point)
      }
    } catch Stop.limited {
      onLimit()
      if !result.isEmpty { result[result.count-1].beginsPaceInterval = true }
    }
    return result.reversed()
  }
}
