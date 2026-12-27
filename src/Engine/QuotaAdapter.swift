import Foundation

extension QuotaBridge {
  /// The Qt host keeps its existing atomic writer and receipt filenames so
  /// both an installed status line and a previous desktop can continue reading.
  /// Only selected counters pass through the C interface.
  private static func receipt(_ previous: ObjectMap, rates: ObjectMap, index: Int, now: Int) -> ObjectMap {
    let incoming = ClaudeFeed.parseRates(rates, now:now)
    guard !incoming.isEmpty else { return ["changed":false] }
    var old = receiptSamples(previous, provider:index, now:now)
    for i in old.indices { old[i].provider = 1 }
    let merged = ClaudeFeed.merged(old, incoming, now:now).map { row -> Sample in
      var next = row
      next.provider = index
      next.profileKey = keys[index]
      next.weeklyOnlyPlan = nil
      return next
    }
    var saved = windows(merged, now:now)
    saved["binding"] = binding(index)
    let unchanged = old.count == merged.count && old.allSatisfy { prior in
      merged.contains { row in
        prior.minutes == row.minutes && prior.used == row.used && prior.reset == row.reset &&
          prior.time <= row.time && row.time - prior.time < 60
      }
    }
    let summary = incoming.map {
      $0.window + " " + $0.leftPct.formatted(.number.precision(.fractionLength(0...4))) + "% left"
    }.joined(separator:"   ")
    return ["changed":!unchanged || previous["binding"] == nil, "summary":summary, "receipt":saved]
  }

  // A fixed default key can point at a new directory after an environment
  // change. Match the folder as well. Never put the path into a report.
  static func binding(_ i: Int) -> String {
    let path = sources[i].url.standardizedFileURL.path
    return String(UInt64(truncatingIfNeeded:LogReader.fingerprint(path.utf8)),radix:16)
  }

  static func receiptSamples(_ map: ObjectMap, provider: Int, now: Int) -> [Sample] {
    if map["binding"] != nil && map["binding"] as? String != binding(provider) { return [] }
    return samples(map, now:now).compactMap { value in
      guard value.provider == provider else { return nil }
      return Sample(provider:provider, minutes:value.minutes, used:value.used, reset:value.reset,
                    time:value.time, profileKey:keys[provider])
    }
  }

  /// Private in-process operations for platform adapters. They are deliberately
  /// absent from the public CLI table and cannot run via CLI requests.
  static func run(_ flags: [String], now: Int, payload: ObjectMap) throws -> ObjectMap {
    let invalid = EngineFailure("Invalid quota adapter request.")
    guard flags.count == 1, let action = flags.first else { throw invalid }
    let input = payload["windows"] as? ObjectMap ?? [:]
    let date = QuotaPolicy.number(payload["now"]) as? Int ?? now
    guard date > 0 && date < 32_503_680_000 else { throw invalid }
    let previous = samples(input, now:date)
    let index = (payload["account"] as? String).flatMap { keys.firstIndex(of:$0) }
    func checked(_ kind: Int) throws -> Int {
      guard let i = index, QuotaPolicy.supported(i), sources[i].kind == kind else { throw invalid }
      return i
    }
    func merge(_ incoming: [Sample], at: Int) -> ObjectMap {
      ["windows":windows(previous + incoming, now:at)]
    }
    switch action {
    case "fresh": return merge([],at:date)
    case "merge":
      guard let updates = payload["updates"] as? ObjectMap else { throw invalid }
      return merge(samples(updates,now:date),at:date)
    case "local":
      var values = [Sample]()
      #if os(macOS)
      if let meter = ExecutionSnapshot.read(Meter.self, cache),
         ExecutionSnapshot.state(meter.updated,now:date) == "fresh" {
        for q in meter.limits where q.provider >= 0 && q.provider < 4 &&
          sources[q.provider].path == Source.defaults[q.provider].path {
          values.append(q)
        }
      }
      #endif
      return ["windows":try local(input, now:date, samples:values)]
    case "receipt":
      guard let rates = payload["rates"] as? ObjectMap else { throw invalid }
      return receipt(input, rates:rates, index:try checked(1), now:now)
    case "observe":
      guard let i = index, QuotaPolicy.supported(i),
            let m = QuotaPolicy.number(payload["minutes"]) as? Int,
            let used = QuotaPolicy.number(payload["usedPct"])?.doubleValue,
            let reset = QuotaPolicy.number(payload["reset"]) as? Int,
            let t = QuotaPolicy.number(payload["observed"]) as? Int else { throw invalid }
      let row = Sample(provider:i, minutes:m, used:used, reset:reset, time:t,
                       weeklyOnlyPlan:payload["plan"] as? String)
      return merge([row],at:date)
    case "codex":
      let i = try checked(0)
      guard let plan = payload["plan"] as? ObjectMap,
            let observed = QuotaPolicy.number(payload["observed"]) as? Int else { throw invalid }
      let values = PlanParser.codexWindows(plan, account:payload["signedIn"] as? Bool == true, index:i, at:observed)
      return merge(values,at:date)
    case "request":
      return ["request":PlanProbe.codexRequest]
    case "response", "check":
      guard let raw = payload["tool"] as? String, let tool = PlanProbe.Tool(rawValue:raw) else { throw invalid }
      let i = tool == .agy ? nil : try checked(tool == .claude ? 1 : 0)
      var readings: [Sample]
      let failure: String?
      if action == "response" {
        guard let encoded = payload["bytes"] as? String, encoded.utf8.count <= PlanProbe.limit * 2,
              let bytes = Data(base64Encoded:encoded) else { throw invalid }
        (readings,failure) = PlanProbe.parse(tool, bytes:bytes, now:now)
      } else {
        guard let permission = payload["approved"] as? NSNumber, isBoolean(permission), permission.boolValue,
              ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] == nil,
              home.standardizedFileURL.path == EngineContext.defaultHome.standardizedFileURL.path else { throw invalid }
        let root = i.flatMap { sources[$0].configRoot }
        if i != nil && root == nil { throw invalid }
        (readings,failure) = PlanProbe.read(tool,root:root)
      }
      if let i {
        for n in readings.indices {
          readings[n].provider = i
          readings[n].profileKey = keys[i]
        }
      }
      var result = merge(readings,at:action == "check" ? epoch() : now)
      result["warning"] = failure
      return result
    default: throw invalid
    }
  }
}
