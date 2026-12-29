import Foundation
import AgentMeterCore

/// Keep at most one small native log and one imported log. Correlation is
/// possible only within a source and for a unique, verified local device.
struct StorageDeviceHistory: Codable {
  typealias Reading = StorageDeviceReading
  static let limit = 128
  var schema = 1
  var sampledAt: Int
  var current: [Reading]
  var earlier = [Reading]()
  var denied = 0
  var unavailable = 0
  var truncated = false
  var timedOut = false

  var valid: Bool {
    schema == 1 && (1...4_102_444_800).contains(sampledAt) && current.count <= Int(AM_STORAGE_DEVICE_LIMIT)
      && earlier.count <= Self.limit && (0...1000).contains(denied) && (0...1000).contains(unavailable)
      && current.allSatisfy { $0.valid && ($0.sampledAt == sampledAt ||
         (($0.source == .imported || $0.source == .smartd) && $0.sampledAt < sampledAt)) }
      && earlier.allSatisfy { $0.valid && $0.localTag != nil && $0.sampledAt < sampledAt }
  }

  mutating func include(_ old: Self?) {
    // Duplicate vendor serials cannot establish a unique lifetime.
    let tags = Dictionary(grouping:current.compactMap(\.localTag),by:{ $0 })
    for i in current.indices {
      if let tag = current[i].localTag, tags[tag]?.count != 1 { current[i].localTag = nil }
    }
    guard let old, old.valid else { return }
    let older = (old.current + old.earlier).filter { prior in
      guard let tag = prior.localTag, (tags[tag]?.count ?? 0) <= 1,
            prior.sampledAt < sampledAt else { return false }
      return !current.contains { $0.localTag == tag && $0.sampledAt <= prior.sampledAt }
    }
    earlier = Array(older.sorted { $0.sampledAt > $1.sampledAt }.prefix(Self.limit))
  }

  func snapshot(_ sample: Reading, now: Int) -> ObjectMap {
    let matches = earlier.filter {
      sample.localTag != nil && $0.localTag == sample.localTag &&
        $0.source == sample.source && $0.transport == sample.transport
    }
    var row = sample.json(now:now,previous:matches.first)
    // Enumeration order can change on each refresh. Provide a separate
    // display token only when this source can distinguish the device. Never
    // publish the local matching tag or use a display token to pair samples.
    if let tag = sample.localTag, tag.count == 32,
       current.lazy.filter({ $0.localTag == tag }).prefix(2).count == 1 {
      let domain = "AgentMeter/drive-display/v1/" + sample.source.rawValue + "/" + sample.transport.rawValue
      if let digest = try? FleetPrivacy.mac(key:Array(tag),input:Array(domain.utf8)) {
        row["driveID"] = digest.prefix(16).map { String(format:"%02x",$0) }.joined()
      }
    }
    if sample.fresh(now), sample.localTag != nil, matches.isEmpty,
       earlier.contains(where: { $0.source == sample.source && $0.localTag != nil }) {
      row["change"] = ["state":"different-device"]
    }
    var recent = sample
    var history = [ObjectMap]()
    for old in matches {
      guard old.sampledAt < recent.sampledAt, !recent.decreased(from:old) else { break }
      var point: ObjectMap = ["sampledAt":old.sampledAt, "health":old.health]
      point["percentUsed"] = old.percentUsed as Any? ?? NSNull()
      point["hostBytesWritten"] = old.unitsWritten.flatMap { Int($0.bytes) } as Any? ?? NSNull()
      point["hostBytesWrittenExact"] = old.unitsWritten?.bytes as Any? ?? NSNull()
      point["mediaErrors"] = old.mediaErrors.flatMap { Int($0.text) } as Any? ?? NSNull()
      history.append(point)
      recent = old
    }
    row["history"] = Array(history.reversed())
    return row
  }

  func status(_ now: Int, imported: Bool) -> ObjectMap {
    let state: String
    if sampledAt > now || (current.isEmpty ? now-sampledAt > (imported ? 86_400 : 900)
                           : !current.contains { $0.fresh(now) }) { state = "stale" }
    else if current.isEmpty { state = timedOut ? "timeout" : denied > 0 ? "denied" : "unavailable" }
    else if denied > 0 || unavailable > 0 || truncated || timedOut ||
      current.contains(where:{ !$0.fresh(now) }) { state = "partial" }
    else { state = "fresh" }
    return ["state":state, "sampledAt":sampledAt, "readings":current.count, "denied":denied,
            "unavailable":unavailable, "truncated":truncated, "timedOut":timedOut]
  }
}

enum StorageDeviceStore {
  static var directory: URL { support.appendingPathComponent("StorageHealth",isDirectory:true) }
  static var keyFile: URL { directory.appendingPathComponent("correlation.key") }
  static func file(imported: Bool) -> URL {
    directory.appendingPathComponent(imported ? "imported.json" : "native.json")
  }
  static let failure = EngineFailure("Unable to access the private storage health cache.",2)

  private static func ready() throws {
    try ensureSupport()
    try HubRole.privateDirectory(directory)
    try checkPrivate(directory,.typeDirectory)
  }

  private static func checkPrivate(_ url: URL, _ expected: FileAttributeType) throws {
    let attrs = try fm.attributesOfItem(atPath:url.path)
    guard attrs[.type] as? FileAttributeType == expected else { throw failure }
    #if !os(Windows)
    guard let mode = attrs[.posixPermissions] as? NSNumber, mode.intValue & 0o077 == 0,
          let owner = attrs[.ownerAccountID] as? NSNumber, owner.uint32Value == getuid() else { throw failure }
    #endif
  }

  // Deliberately independent of Fleet policy, credentials and sharing keys.
  static func key() -> [UInt8]? {
    do {
      try ready()
      if !fm.fileExists(atPath:keyFile.path) {
        var random = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in:.min ... .max,using:&random) }
        // Concurrent initializations must not overwrite the first winner.
        try? FinanceFile.write(Data(bytes),to:keyFile,backup:true)
      }
      try checkPrivate(keyFile,.typeRegular)
      guard let data = HubRole.limited(keyFile,32), data.count == 32 else { return nil }
      return Array(data)
    } catch { return nil }
  }

  static func read(imported: Bool) throws -> StorageDeviceHistory? {
    let url = file(imported:imported)
    guard fm.fileExists(atPath:url.path) else { return nil }
    try checkPrivate(directory,.typeDirectory)
    try checkPrivate(url,.typeRegular)
    guard let data = HubRole.limited(url,262_144) else { throw failure }
    let log = try FinanceFile.decode(StorageDeviceHistory.self,from:data)
    guard log.valid, (log.current + log.earlier).allSatisfy({ ($0.source == .imported) == imported }),
          !imported || log.current.map(\.sampledAt).max() == log.sampledAt else { throw failure }
    return log
  }

  static func save(_ snapshot: StorageDeviceHistory, imported: Bool) throws {
    do {
      try ready()
      let url = file(imported:imported)
      // A dashboard check can finish after a scheduled check or CLI refresh.
      // Serialize the merge and replacement and never roll a native clock back.
      try IndexLease.withLock(url) {
        var value = snapshot
        let existing = try? read(imported:imported)
        if let existing, !imported, existing.sampledAt > value.sampledAt {
          throw EngineFailure("An earlier drive reading cannot replace a later one. Check the clock and refresh.",2)
        }
        if imported, let existing {
          for sample in value.current {
            if let tag = sample.localTag, (existing.current + existing.earlier).contains(where:{
              $0.localTag == tag && $0.sampledAt > sample.sampledAt
            }) {
              throw EngineFailure("A report predates its stored sample. Choose a newer report or clear the imported history first.",2)
            }
          }
        }
        value.include(existing)
        guard value.valid else { throw failure }
        try HubRole.write(JSONEncoder().encode(value),url)
      }
    } catch let error as EngineFailure { throw error }
    catch IndexDatabase.Failure.busy { throw EngineFailure("Another drive check is being saved. Try again.",2) }
    catch { throw failure }
  }

  static func clearImport(matching: ((StorageDeviceHistory) throws -> Bool)? = nil) throws {
    let url = file(imported:true)
    guard fm.fileExists(atPath:directory.path) else {
      if matching != nil { throw FleetOperator.changed }
      return
    }
    do {
      try ready()
      try IndexLease.withLock(url) {
        if let matching {
          guard let current = try read(imported:true), try matching(current) else { throw FleetOperator.changed }
        } else if !fm.fileExists(atPath:url.path) { return }
        guard try fm.attributesOfItem(atPath:url.path)[.type] as? FileAttributeType == .typeRegular else { throw failure }
        try fm.removeItem(at:url)
      }
    } catch let error as EngineFailure { throw error }
    catch IndexDatabase.Failure.busy { throw EngineFailure("An import is being saved. Try again.",2) }
    catch { throw failure }
  }
}
