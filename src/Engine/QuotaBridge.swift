import Foundation
import AgentMeterCore

/// Each window is independent. A partial update can never renew another window
/// or replace a more recent observation. Old Qt receipt keys stay readable.
enum QuotaPolicy {
  static let windows = [300, 10080]
  static let lastTimestamp = 253_402_300_799

  /// Preserve the exact decimal boundary in provider percentages. For
  /// example, plain binary subtraction makes 8.2 − 7.2 fall just below
  /// the one-point gate and 100 − 90.9 satisfy a strict "below 9.1" wait.
  /// Use exact integer units only when both inputs round-trip. A provider
  /// with finer precision keeps its original values.
  static func amounts(from start:Double,to end:Double) -> (spent:Double,left:Double,scale:Double) {
    let scale = 100_000_000.0
    let a = (start*scale).rounded(), b = (end*scale).rounded()
    guard a/scale == start,b/scale == end else { return (end-start,100-end,1) }
    return (b-a,100*scale-b,scale)
  }
  static func points(from start:Double,to end:Double) -> Double {
    let change = amounts(from:start,to:end)
    return change.spent/change.scale
  }

  static func validReset(_ reset:Int,after time:Int) -> Bool {
    time > 0 && reset > time && reset <= lastTimestamp
  }

  static func index(_ value: String) -> Int? {
    ProfileSettings.resolve(value,in:sources)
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
      windows.contains(row.minutes) && (0...100).contains(row.used) && validReset(row.reset,after:row.time)
  }

  static func latest(_ values: [Sample], now: Int, allowStale: Bool = false) -> [String: Sample] {
    var rows = [String: Sample]()
    for row in values where valid(row) {
      let name = QuotaBridge.key(row.provider, row.minutes)
      if let prior = rows[name] {
        // A corrected, earlier reset can invalidate an older reading that
        // still looks usable. Never revive it after the newer reset passes.
        if (prior.time > now+5) != (row.time > now+5) {
          if prior.time <= now+5 { continue }
        } else if prior.time > row.time { continue }
      }
      rows[name] = row
    }
    return allowStale ? rows : rows.filter { $0.value.valid(now) }
  }

  /// A recent weekly receipt cannot conceal a short-window reset. An
  /// enabled account check can yield to local receipts only when all
  /// applicable windows are still covered by the same profile.
  static func coveredByReceipts(_ index:Int,five:Sample?,week:Sample?,now:Int,cadence:Int) -> Bool {
    func recent(_ row:Sample?,duration:Int) -> Bool {
      guard let row, row.provider == index, row.minutes == duration, row.feed == nil,
            row.valid(now), now-row.time < min(120,cadence) else { return false }
      return true
    }
    return recent(week,duration:10080) && (recent(five,duration:300) ||
      noFiveHourCap(index,five:five,week:week,now:now) != nil)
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

  // Comparisons across sources need the reset time even after it passes. An
  // older source may still claim that the same window has time remaining.
  static func observations(_ input: [String: Any]) -> [Sample] {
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
        if QuotaPolicy.valid(sample) { result.append(sample) }
      }
    }
    return result
  }

  static func samples(_ input: [String: Any], now: Int) -> [Sample] {
    observations(input).filter { $0.valid(now) }
  }

  static func windows(_ values: [Sample], now: Int, history:History? = nil,
                      retaining prior:[ObjectMap] = []) -> [String: Any] {
    let latest = QuotaPolicy.latest(values, now:now)
    var result = [String: Any]()
    for (name, value) in latest {
      var row: [String: Any] = [
        "provider": displayName(value.provider), "minutes": value.minutes, "usedPct": value.used,
        "remainingPct": value.leftPct, "reset": value.reset, "observed": value.time, "source": value.origin
      ]
      row["validUntil"] = value.quotaDeadline
      var pace = history?.pace(value,at:now)
      // A Qt refresh can merge a receipt with the desktop's newer view.
      // Keep only a verified match and always regenerate its display text.
      if history == nil {
        for source in prior {
          guard let previous = source[name] as? ObjectMap, previous["source"] as? String == value.origin,
                previous["plan"] as? String == value.weeklyOnlyPlan,
                QuotaPolicy.number(previous["minutes"]) as? Int == value.minutes,
                QuotaPolicy.number(previous["observed"]) as? Int == value.time,
                QuotaPolicy.number(previous["reset"]) as? Int == value.reset,
                QuotaPolicy.number(previous["usedPct"])?.doubleValue == value.used,
                let raw = previous["pace"] as? ObjectMap,
                let retained = QuotaPace.checked(raw,window:row,at:now),
                retained.validUntil <= (value.quotaDeadline ?? 0) else { continue }
          pace = retained
          break
        }
      }
      if let pace {
        row["pace"] = pace.json
        row["paceDisplay"] = pace.display(at:now)
        if let forecast = GlanceForecast.window(pace,at:now) {
          row["forecast"] = forecast.text
          row["forecastUntil"] = forecast.validUntil
        }
      }
      if value.minutes == 10080,
         let plan = QuotaPolicy.noFiveHourCap(value.provider, five:nil, week:value, now:now) {
        row["plan"] = plan
        let five = key(value.provider,300)
        if latest[five] == nil { result[five] = ["plan":plan,"uncapped":true] as ObjectMap }
      }
      result[name] = row
    }
    if history != nil || !prior.isEmpty {
      for provider in Set(latest.values.map(\.provider)) {
        let names = QuotaPolicy.windows.map { key(provider,$0) }
        let windows:[ObjectMap] = zip(names,QuotaPolicy.windows).compactMap { name, minutes in
          guard var row = result[name] as? ObjectMap else { return nil }
          row["minutes"] = minutes
          row["provider"] = displayName(provider)
          return row
        }
        guard let plan = QuotaGuidance.plan(windows,at:now) else { continue }
        for name in names {
          guard var row = result[name] as? ObjectMap, row["usedPct"] != nil else { continue }
          row["planGuidance"] = plan
          result[name] = row
        }
      }
    }
    return result
  }

  static func receiptFile(_ provider: Int, directory: URL) -> URL {
    let suffix = provider == 1 ? "" : "-" + keys[provider]
    return directory.appendingPathComponent("claude-windows" + suffix + ".json")
  }

  // Native and Qt clients can coexist on one host. Qt supplies its exact
  // storage location when present. Standalone readers use the previous
  // installation's standard application directory without creating it.
  static var receiptDirectory: URL {
    if let folder = EngineContext.active?.quotaStorage { return folder }
    #if os(Linux)
    if EngineContext.active == nil, let path = ProcessInfo.processInfo.environment["XDG_DATA_HOME"],
       path.hasPrefix("/") {
      return URL(fileURLWithPath:path, isDirectory:true).appendingPathComponent("AgentMeter/AgentMeterDesktop")
    }
    #endif
    return support.appendingPathComponent("AgentMeterDesktop")
  }

  static func receipts(_ i: Int, now: Int) -> [Sample] {
    guard QuotaPolicy.supported(i), sources[i].kind == 1 else { return [] }
    var values = [Sample]()
    // Qt can run alongside a native Mac collector. The default account's
    // callback cannot describe a different CLAUDE_CONFIG_DIR.
    if i != 1 || sources[i].path == Source.defaults[1].path || EngineContext.active?.quotaStorage == nil {
      values = ClaudeFeed.readings(i)
    }
    let file = receiptFile(i, directory:receiptDirectory)
    if let info = try? file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]),
       info.isRegularFile == true, info.isSymbolicLink == false, (info.fileSize ?? Int.max) <= 8192,
       let bytes = try? Data(contentsOf:file), bytes.count <= 8192,
       let map = try? JSONSerialization.jsonObject(with:bytes) as? ObjectMap {
      values += receiptSamples(map, provider:i, now:now)
    }
    return values
  }

  static func localReceipts(at now:Int) -> [Sample] {
    sources.indices.filter { sources[$0].kind == 1 && sources[$0].enabled }
      .flatMap { receipts($0,now:now) }
  }

  static func local(_ input: [String: Any], now: Int, samples incoming: [Sample] = [],
                    history: History? = nil, receipts captured:[Sample]? = nil) throws -> [String: Any] {
    // A live account check can correct an indexed value in the same second.
    var values = incoming + observations(input)
    values += captured ?? localReceipts(at:now)
    var selected = QuotaPolicy.latest(values, now:now, allowStale:true).values.filter { $0.time <= now+5 }
    // Persist expired corrections in the snapshot, never as live percentages.
    if let history {
      selected = selected.map { sample in
        let key = "\(sample.provider)-\(sample.minutes)"
        // A corrected deadline may have passed before a different feed
        // refreshes. The older, longer-lived reading must stay retired.
        if let prior = history.quotas[key]?.last, prior.time > sample.time, prior.time <= now+5 { return prior }
        history.observe(sample)
        return history.quotas[key]?.last ?? sample
      }
    }
    return windows(selected, now:now,history:history,retaining:[input])
  }
}
