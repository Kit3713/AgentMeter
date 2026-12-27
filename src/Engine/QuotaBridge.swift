import Foundation
import AgentMeterCore

/// Each window is independent. A partial update can never renew another window
/// or replace a more recent observation. Old Qt receipt keys stay readable.
enum QuotaPolicy {
  static let windows = [300, 10080]

  static func index(_ value: String) -> Int? {
    let alias = ["claude":"CC", "codex":"CX", "gemini":"AGG"][value.lowercased()] ?? value
    if let i = keys.firstIndex(where: { $0.caseInsensitiveCompare(alias) == .orderedSame }) { return i }
    let hits = providers.indices.filter { providers[$0].caseInsensitiveCompare(value) == .orderedSame }
    return hits.count == 1 ? hits[0] : nil
  }

  static func supported(_ i: Int) -> Bool {
    sources.indices.contains(i) && sources[i].enabled && (0...3).contains(sources[i].kind)
  }

  static func number(_ value: Any?) -> NSNumber? {
    guard let number = value as? NSNumber, !isBoolean(number),
          number.doubleValue.isFinite else { return nil }
    return number
  }

  static func valid(_ row: Sample) -> Bool {
    supported(row.provider) && (row.profileKey == nil || row.profileKey == keys[row.provider]) &&
      windows.contains(row.minutes) && (0...100).contains(row.used) && row.time > 0 && row.reset > row.time
  }

  static func latest(_ values: [Sample], now: Int, allowStale: Bool = false) -> [String: Sample] {
    var rows = [String: Sample]()
    for row in values where valid(row) && (allowStale || row.valid(now)) {
      let name = QuotaBridge.key(row.provider, row.minutes)
      if let prior = rows[name] {
        // Prefer a usable receipt over future-dated or expired evidence.
        if prior.valid(now) != row.valid(now) {
          if prior.valid(now) { continue }
        } else if prior.time > row.time { continue }
      }
      rows[name] = row
    }
    return rows
  }

  static func noFiveHourCap(_ index: Int, five: Sample?, week: Sample?, now: Int) -> String? {
    guard supported(index), five?.valid(now) != true,
          let week, week.provider == index, week.minutes == 10080,
          valid(week), week.valid(now), let plan = week.weeklyOnlyPlan, !plan.utf8.contains(0),
          am_weekly_plan(Int32(sources[index].kind), plan) else { return nil }
    return plan
  }
}

enum QuotaBridge {
  static func key(_ p: Int, _ minutes: Int) -> String {
    (p < 4 ? String(p) : keys[p]) + "/" + String(minutes)
  }

  static func displayName(_ i: Int) -> String {
    i < 4 ? providers[i] : (sources[i].kind == 1 ? "Claude Code / " : "Codex / ") + providers[i]
  }

  static func samples(_ input: [String: Any], now: Int) -> [Sample] {
    var result = [Sample]()
    for i in sources.indices where QuotaPolicy.supported(i) {
      for m in QuotaPolicy.windows {
        guard let row = input[key(i, m)] as? ObjectMap,
              let used = QuotaPolicy.number(row["usedPct"])?.doubleValue,
              let reset = QuotaPolicy.number(row["reset"]) as? Int,
              let at = QuotaPolicy.number(row["observed"]) as? Int else { continue }
        let source = row["source"] as? String ?? ""
        let allowed = ["Claude status line","Claude /usage","Codex account","Codex session","Mac collector","agy usage"]
        let tier = row["plan"] as? String
        let sample = Sample(provider:i, minutes:m, used:used, reset:reset, time:at,
            feed:allowed.contains(source) ? source : nil, weeklyOnlyPlan:m == 10080 ? tier : nil,
            profileKey:keys[i])
        if QuotaPolicy.valid(sample), sample.valid(now) { result.append(sample) }
      }
    }
    return result
  }

  static func windows(_ values: [Sample], now: Int) -> [String: Any] {
    let latest = QuotaPolicy.latest(values, now:now)
    var result = [String: Any]()
    for (name, value) in latest {
      var row: [String: Any] = [
        "provider": displayName(value.provider), "minutes": value.minutes, "usedPct": value.used,
        "remainingPct": value.leftPct, "reset": value.reset, "observed": value.time, "source": value.origin
      ]
      if value.minutes == 10080,
         let plan = QuotaPolicy.noFiveHourCap(value.provider, five:nil, week:value, now:now) {
        row["plan"] = plan
        let five = key(value.provider,300)
        if latest[five] == nil { result[five] = ["plan":plan,"uncapped":true] as ObjectMap }
      }
      result[name] = row
    }
    return result
  }

  static func receiptFile(_ provider: Int, directory: URL) -> URL {
    let suffix = provider == 1 ? "" : "-" + keys[provider]
    return directory.appendingPathComponent("claude-windows" + suffix + ".json")
  }

  static func receipts(_ i: Int, now: Int) -> [Sample] {
    guard QuotaPolicy.supported(i), sources[i].kind == 1 else { return [] }
    var values = [Sample]()
    // Qt can run alongside a native Mac collector. The default account's
    // callback cannot describe a different CLAUDE_CONFIG_DIR.
    if i != 1 || sources[i].path == Source.defaults[1].path || EngineContext.active?.quotaStorage == nil {
      values = ClaudeFeed.readings(i)
    }
    if let directory = EngineContext.active?.quotaStorage {
      let file = receiptFile(i, directory: directory)
      if let info = try? file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]),
         info.isRegularFile == true, info.isSymbolicLink == false, (info.fileSize ?? Int.max) <= 8192,
         let bytes = try? Data(contentsOf:file), bytes.count <= 8192,
         let map = try? JSONSerialization.jsonObject(with:bytes) as? ObjectMap {
        values += receiptSamples(map, provider:i, now:now)
      }
    }
    return values
  }

  static func local(_ input: [String: Any], now: Int, samples incoming: [Sample] = []) throws -> [String: Any] {
    var values = samples(input, now:now) + incoming
    for i in sources.indices where sources[i].kind == 1 && sources[i].enabled {
      values += receipts(i, now:now)
    }
    return windows(values, now:now)
  }
}
