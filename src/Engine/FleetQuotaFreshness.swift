import Foundation

/// Compare observations already delivered to this installation. A newer
/// receipt may suppress a forecast. It never supplies values to an older
/// account, nor does it authorize a new read.
enum FleetQuotaFreshness {
  struct Window {
    let account:String?
    let family:String?
    let minutes:Int
    let observed:Int
    let reset:Int?
    let used:Double?

    init?(_ row:ObjectMap,account:String?,family:String?) {
      guard let minutes = QuotaPolicy.number(row["minutes"]) as? Int,
            QuotaPolicy.windows.contains(minutes),
            let at = QuotaPolicy.number(row["observed"]) as? Int, at > 0 else { return nil }
      self.account = account
      self.family = family?.lowercased()
      self.minutes = minutes
      observed = at
      reset = QuotaPolicy.number(row["reset"]) as? Int
      used = QuotaPolicy.number(row["usedPct"])?.doubleValue
    }

    func supersedes(_ prior:Self) -> Bool {
      guard minutes == prior.minutes, observed >= prior.observed else { return false }
      if let account {
        guard account == prior.account else { return false }
      } else if let family, let other = prior.family, family != other { return false }
      return reset != prior.reset || used != prior.used
    }
  }

  /// Only public readings enter the change token. Elapsed time, unrelated
  /// host activity, private account identifiers and model names stay out.
  static func revision(_ report:MachineReport?,at now:Int) -> String {
    guard let report, report.fresh(now) else { return "offline" }
    let visible = (report.readings?["quotas"] ?? []).filter { $0.current(now) }
    guard !visible.isEmpty else { return "empty" }
    let keys = ["sourceIndex","minutes","usedPct","reset","uncapped"]
    let values = visible.map { reading in
      keys.map { key in String((reading.values[key] ?? -1).bitPattern,radix:16) }.joined(separator:"/")
    }.sorted().joined(separator:"|")
    return String(UInt64(truncatingIfNeeded:LogReader.fingerprint(values.utf8)),radix:16)
  }

  static func windows(_ report:ObjectMap) -> [Window] {
    func rows(_ item:ObjectMap) -> [Window] {
      (item["windows"] as? [ObjectMap] ?? []).compactMap {
        Window($0,account:($0["account"] ?? item["account"]) as? String,
               family:($0["provider"] ?? item["provider"]) as? String)
      }.filter { $0.account.map(FleetID.valid) == true }
    }
    return rows(report) + (report["accounts"] as? [ObjectMap] ?? []).flatMap(rows)
  }

  static func superseded(_ report:ObjectMap,at now:Int,receipt:FleetInspection,
                         binding:FleetTools.Binding) -> Set<String> {
    let original = windows(report)
    guard !original.isEmpty else { return [] }
    guard let current = try? FleetToolCache.quotaUpdates(binding,after:receipt,now:now) else {
      // A malformed or oversized sibling receipt cannot prove the old
      // estimate is still current. Leave its measured percentage readable.
      return Set(original.compactMap(\.account))
    }
    var shared = [Window]()
    if let latest = binding.report, latest.fresh(now), latest.timestamp >= receipt.sampledAt {
      // Shared references and grant-specific tokens are different. A changed
      // public balance can withdraw a result, never identify its owner.
      for reading in latest.readings?["quotas"] ?? [] where reading.current(now) {
        if let window = Window(reading.values as ObjectMap,account:nil,family:reading.tool) {
          shared.append(window)
        }
      }
    }
    return Set(original.compactMap { prior in
      if current.contains(where:{ $0.supersedes(prior) }) { return prior.account }
      // An unchanged current reading and another account's changed balance
      // can coexist on one host. Only withdraw when the prior balance is no
      // longer present among the comparable anonymous observations.
      let comparable = shared.filter {
        $0.minutes == prior.minutes && $0.observed >= prior.observed &&
          (prior.family == nil || $0.family == prior.family)
      }
      guard !comparable.isEmpty, comparable.allSatisfy({ $0.supersedes(prior) }) else { return nil }
      return prior.account
    })
  }
}
