import Foundation

/// A normal query reads one dashboard cutoff. An explicit latest query may
/// include a newer receipt. Waiting also requires a current producer heartbeat
/// for archived rows, so an old snapshot cannot unblock an automation.
struct QuotaReadings {
  let snapshot: Meter?
  let status: String
  var active: Meter? { status == "fresh" ? snapshot : nil }
  let values: [String:Sample]
  let warnings: [String]
  let indexed: Bool

  init(_ profiles:[Int], now:Int, latest:Bool, waiting:Bool = false) {
    let cached = ExecutionSnapshot.read(Meter.self,cache)
    snapshot = cached.flatMap { $0.matchesProfiles ? $0 : nil }
    status = ExecutionSnapshot.state(snapshot?.updated,now:now)
    let current = status == "fresh" ? snapshot : nil
    var records = current?.limits ?? []
    var messages = current?.problems ?? []
    var available = false
    if latest || current == nil {
      if current == nil { records += Self.legacy(now:now) }
      if let db = try? Archive(resolveSessions:false) {
        do {
          try db.withSnapshot {
            let heartbeat = waiting ? try db.settings()["lastIndexed"] : nil
            if !waiting || ExecutionSnapshot.state(heartbeat,now:now) == "fresh" {
              records += try db.quotaSamples(now-1800,now+6)
              available = true
            }
          }
        } catch { messages.append("Could not read indexed plan windows.") }
      }
      for index in profiles where sources[index].kind == 1 {
        records += QuotaBridge.receipts(index,now:now)
      }
    }
    if cached != nil && snapshot == nil {
      messages.append("Ignoring a snapshot from another profile configuration.")
    }
    let selected = Set(profiles)
    values = QuotaPolicy.latest(records.filter { selected.contains($0.provider) },now:now,allowStale:!waiting)
    indexed = available
    warnings = messages
  }

  /// Older Qt builds publish only this local summary. Keep only the allowlisted
  /// quota observations, and reject an absent profile list for a custom setup.
  private static func legacy(now:Int) -> [Sample] {
    guard let directory = EngineContext.active?.quotaStorage else { return [] }
    let url = directory.appendingPathComponent("desktop-summary.json")
    guard let info = try? url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]),
          info.isRegularFile == true, info.isSymbolicLink == false, (info.fileSize ?? Int.max) <= 4_194_304,
          let bytes = try? Data(contentsOf:url), bytes.count <= 4_194_304,
          let document = try? JSONSerialization.jsonObject(with:bytes) as? ObjectMap,
          let at = QuotaPolicy.number(document["asOf"]) as? Int, ExecutionSnapshot.state(at,now:now) == "fresh",
          let rows = document["quotas"] as? ObjectMap else { return [] }
    let expected = sources.indices.filter(QuotaPolicy.supported).map { keys[$0] }
    if let catalog = document["profileKeys"] {
      guard catalog as? [String] == expected else { return [] }
    } else if expected.count != 4 { return [] }
    return QuotaBridge.samples(rows,now:now)
  }
}
