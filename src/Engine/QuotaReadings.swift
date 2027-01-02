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
  private let earlier:[String:[Sample]]

  func pace(_ sample:Sample, at now:Int) -> QuotaPace? {
    guard QuotaPolicy.valid(sample) else { return nil }
    let key = QuotaBridge.key(sample.provider,sample.minutes)
    guard let selected = values[key], QuotaPace.sameReading(selected,sample) else { return nil }
    return QuotaPace.resolve(earlier[key] ?? [],through:sample,meter:snapshot,at:now)
  }

  /// Watches compare the measured rate only. They never load the separate
  /// weekday model, and a recently reported correction overrides old evidence.
  func timerPace(_ sample:Sample,at now:Int) -> QuotaPace? {
    guard sample.valid(now) else { return nil }
    let key = QuotaBridge.key(sample.provider,sample.minutes)
    guard let chosen = values[key], QuotaPace.sameReading(chosen,sample) else { return nil }
    var history = earlier[key] ?? []
    if let active, let previous = active.limit(sample.provider,sample.minutes),
       previous.time <= sample.time, previous.time <= active.updated+5, active.matchesQuotaBinding(previous) {
      if QuotaPace.sameReading(previous,sample), sample.beginsPaceInterval != true,
         let latest = active.pace(sample.provider,sample.minutes,at:now) { return latest }
      history += active.retainedQuotaSamples(previous)
      history.append(previous)
    }
    return QuotaPace.recent(history,through:sample,at:now)
  }

  /// The timer engine only needs recent, already loaded observations to
  /// check for a correction between evaluations. No forecast is consulted.
  func timerHistory(_ sample:Sample,since:Int) -> [Sample] {
    let key = QuotaBridge.key(sample.provider,sample.minutes)
    var rows = (earlier[key] ?? []).filter { $0.time >= since && $0.time <= sample.time }
    if let active, let last = active.limit(sample.provider,sample.minutes),
       last.time <= sample.time, last.time <= active.updated+5, active.matchesQuotaBinding(last) {
      rows += active.retainedQuotaSamples(last)
      rows.append(last)
    }
    return rows
  }

  func dayChange(_ provider:Int,pace:QuotaPace,at now:Int) -> ObjectMap? {
    let key = QuotaBridge.key(provider,pace.minutes)
    guard let sample = values[key] else { return nil }
    var history = earlier[key] ?? []
    if let snapshot, let last = snapshot.limit(provider,pace.minutes), last.time <= sample.time {
      history += snapshot.retainedQuotaSamples(last)
    }
    return pace.dayChange(history,through:sample,at:now)
  }

  init(_ profiles:[Int], now:Int, latest:Bool, waiting:Bool = false, explaining:Bool = false) {
    let cached = ExecutionSnapshot.read(Meter.self,cache)
    snapshot = cached.flatMap { $0.matchesProfiles ? $0 : nil }
    status = ExecutionSnapshot.state(snapshot?.updated,now:now)
    let current = status == "fresh" ? snapshot : nil
    var records = current.map { meter in meter.limits.filter(meter.matchesQuotaBinding) } ?? []
    var messages = current?.problems ?? []
    var available = false
    var history = [Sample]()
    let independent = latest || current == nil
    if independent || (!waiting && (explaining || current?.quotaPace == nil) && !records.isEmpty) {
      if current == nil { records += Self.legacy(now:now) }
      if let db = try? Archive(resolveSessions:false) {
        do {
          try db.withSnapshot {
            let heartbeat = waiting ? try db.settings()["lastIndexed"] : nil
            if !waiting || ExecutionSnapshot.state(heartbeat,now:now) == "fresh" {
              if waiting { records += try db.quotaSamples(now-1800,now+6) }
              else {
                let series = try db.quotaSeries(profiles,now:now)
                history = series.observations + series.evidence
                // Older observations inform a trend only. A normal query
                // still has the exact cutoff of its dashboard snapshot.
                if independent { records += series.observations.filter { $0.time >= now-1800 } }
              }
              available = true
            }
          }
        } catch { messages.append("Could not read indexed plan windows.") }
      }
      if independent {
        for index in profiles where sources[index].kind == 1 {
          records += QuotaBridge.receipts(index,now:now)
        }
      }
    }
    if cached != nil && snapshot == nil {
      messages.append("Ignoring a snapshot from another profile configuration.")
    }
    let selected = Set(profiles)
    values = QuotaPolicy.latest(records.filter { selected.contains($0.provider) },now:now,allowStale:!waiting)
    earlier = Dictionary(grouping:history) { QuotaBridge.key($0.provider,$0.minutes) }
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
    return QuotaBridge.observations(rows)
  }
}
