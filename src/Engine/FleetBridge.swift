import Foundation
import AgentMeterCore

/// Internal Qt adapter. The CLI supplies no payload. A host command can
/// select a known operation, never arbitrary shell text or a private path.
enum FleetBridge {
  private static let invalid = EngineFailure("Invalid fleet engine request.")
  private static let unavailable = EngineFailure("No valid fleet measurement is available.", 2)

  private static func object<T: Encodable>(_ value: T) throws -> [String: Any] {
    let data = try JSONEncoder().encode(value)
    guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw invalid }
    return fields
  }

  private static func decode<T: Decodable>(_ type: T.Type, _ input: Any?) throws -> T {
    guard let input, JSONSerialization.isValidJSONObject(input) else { throw invalid }
    return try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: input))
  }

  private static func report(_ payload: [String: Any]) throws -> MachineReport {
    let r = try decode(MachineReport.self, payload["report"])
    guard r.valid else { throw unavailable }
    return r
  }

  static func respond(_ payload: [String: Any], now: Int) throws -> [String: Any] {
    switch payload["fleetAction"] as? String {
    case "localPresentation":
      guard let raw = payload["impact"] as? ObjectMap, let t = payload["timestamp"] as? Int,
            let cores = payload["cores"] as? Int, (1...65_536).contains(cores),
            let platform = payload["platform"] as? String, ["Linux","Windows","macOS"].contains(platform),
            let disk = payload["disk"] as? Bool else { throw invalid }
      let sample = Impact.desktop(raw,at:t,cores:cores)
      guard var result = FleetActivityPresentation.local(sample,platform:platform,disk:disk,at:now) else {
        throw unavailable
      }
      if !disk, let p = sample.load.power, let prior = payload["powerSamples"] as? [ObjectMap] {
        var timeline = [Int:[Int]](), previous = 0
        var energy = PowerEnergy(from:max(0,t+1-3600),until:t+1)
        for item in prior.suffix(3600) {
          guard let end = QuotaPolicy.number(item["timestamp"]) as? Int, (t-3599..<t).contains(end),
                end > previous,
                let seconds = QuotaPolicy.number(item["sampleSeconds"])?.doubleValue,
                (0.1...95).contains(seconds), let sample = PowerSample.checked(item["power"]),
                let point = MachineReport.powerPoint(sample,at:end) else { continue }
          previous = end
          timeline[end/60] = point
          energy.add(sample,at:end,seconds:seconds)
        }
        energy.add(sample.load)
        timeline[t/60] = MachineReport.powerPoint(p,at:t)
        let points = timeline.keys.sorted().suffix(60).compactMap { timeline[$0] }
        result["power"] = PowerPresentation.current(p,at:t,seconds:sample.load.seconds,history:points,
                                                     hour:energy.samples > 1 ? energy : nil)
      }
      return result
    case "machineHelp":
      if payload["json"] as? Bool == true {
        let schema = Report.commandSchema(compact:payload["compact"] as? Bool == true,desktop:true)
        return ["text":try EngineRouter.output(["--json"], result:schema)]
      }
      return ["text":MachineCommand.guide]
    case "machines":
      guard let args = payload["arguments"] as? [String], args.first == "machines",
            args.count <= 8 else { throw EngineFailure(MachineCommand.guide) }
      return ["text":try MachineCommand.inventory(MachineCommand.Options(args),now:now)]
    case "command":
      guard let args = payload["arguments"] as? [String], args.count <= 32,
            args.allSatisfy({ !$0.utf8.contains(0) && $0.utf8.count <= 1024 }) else { throw invalid }
      if args.first == "help" || args.contains("--help") { return ["help": FleetHub.guide] }
      let response = try FleetHub.response(args, now: now)
      return ["result": response, "exit": FleetHub.refreshFailed(args, response) ? 2 : 0]
    case "poll":
      guard let id = payload["id"] as? String,
            let peer = FleetHub.list().first(where: { $0.id == id }) else { throw invalid }
      switch FleetHub.pull(peer, automatic: payload["automatic"] as? Bool == true) {
      case .success: return ["status": "ok"]
      case .failure(let reason):
        var reply:ObjectMap = ["status":reason.rawValue]
        if reason == .missing { reply["cliMissing"] = true }
        if reason == .deferred { reply["deferred"] = true }
        if reason == .revoked { reply["revoked"] = true }
        return reply
      }
    case "recordFolder":
      if let folder = MachineReport.folder { try FleetTimeline.recordFolder(folder, now: now) }
      return ["recorded": true]
    case "watchHistory":
      let partial = payload["indexedPartial"] as? Bool
      guard let reading = try? decode(Impact.self,payload["impact"]) else {
        return FleetSync.observe(try? decode(Load.self,payload["load"]),now:now,indexedPartial:partial)
      }
      return FleetSync.observe(impact:reading,now:now,indexedPartial:partial) {
        if payload["meter"] != nil { return try? decode(Meter.self,payload["meter"]) }
        // A hub already collected the corresponding local evidence. Never
        // substitute a different poll if that capture failed or was stale.
        guard partial == nil, payload["localEvidence"] as? Bool == true else { return nil }
        return StorageWatchMeter.local(reading)
      }
    case "inventory":
      return try summary(MachineReport.combined(MachineReport.folder, now: now), now: now,
                         decorated: payload["decorated"] as? Bool == true)
    case "read":
      guard let path = payload["folder"] as? String, !path.isEmpty, !path.utf8.contains(0) else { throw invalid }
      let directory = URL(fileURLWithPath: path, isDirectory: true)
      let shared = MachineReport.scan(directory)
      guard !shared.unavailable else { throw unavailable }
      var direct = MachineReport.Inventory()
      if let p = payload["direct"] as? String, !p.isEmpty, !p.utf8.contains(0) {
        direct = MachineReport.scan(URL(fileURLWithPath: p, isDirectory: true))
      }
      return try summary(MachineReport.merge(direct, shared, now: now, policy: try FleetPolicy.load(),
                                              pauses:FleetHub.Pauses()), now: now,
                         decorated: payload["decorated"] as? Bool == true)
    case "report":
      return try object(capture(payload,now:now))
    case "decode":
      var row = try report(payload)
      if payload["snapshot"] as? Bool != true {
        row.readings = nil
        row.truncated = nil
        row.waiting = nil
        row.serviceMetrics = nil
        row.timers = nil
        row.powerEnergy = nil
      }
      let total = FleetSummary([row], now: row.timestamp)
      return ["report": try object(row), "tokens": total.tokens, "agents": total.estimatedAgents]
    case "history":
      var row = try report(payload)
      let limit = payload["limit"] as? Int ?? 16_384
      guard [16_384, 524_288].contains(limit) else { throw invalid }
      var history = payload["history"] as? [[Int]] ?? []
      guard history.count <= 60, history.allSatisfy({ $0.count == 5 }) else { throw invalid }
      var system = payload["systemHistory"] as? [[Int]] ?? []
      guard system.count <= 60, system.allSatisfy({ $0.count == 5 }) else { throw invalid }
      var watts = payload["powerHistory"] as? [[Int]] ?? []
      guard watts.count <= 60, watts.allSatisfy({ $0.count == 5 }) else { throw invalid }
      row.includeHistory(&history)
      row.includeSystemHistory(&system)
      row.includePowerHistory(&watts)
      guard row.valid else { throw invalid }
      while history.count > 1 {
        if try JSONEncoder().encode(row).count <= limit { break }
        history.removeFirst()
        row.history = history
        if system.count > 1 { system.removeFirst(); row.systemHistory = system }
        if watts.count > 1 { watts.removeFirst(); row.powerHistory = watts }
      }
      return ["history": history,"systemHistory":system,"powerHistory":watts]
    case "publish":
      let row = try report(payload)
      guard let role = HubRole.load(), role.name == row.id, row.fresh(now) else { throw unavailable }
      let bytes = try JSONEncoder().encode(row)
      guard bytes.count <= 524_288, HubRole.load() == role else { throw unavailable }
      try HubRole.write(bytes, HubRole.local)
      return ["saved": true]
    case "phone":
      guard let role = HubRole.load(), role.phone else { throw unavailable }
      let result = Aggregator.phone(role.inventory(linked:true,now:now),now:now)
      guard HubRole.load() == role,
            let body = try JSONSerialization.jsonObject(with: result) as? [String: Any] else { throw unavailable }
      return body
    default: throw invalid
    }
  }

  private static func capture(_ payload: [String: Any], now:Int) throws -> MachineReport {
    guard let name = payload["name"] as? String, MachineReport.validName(name),
          let os = payload["platform"] as? String, let at = payload["timestamp"] as? Int,
          let seconds = payload["sampleSeconds"] as? Double, seconds >= 0.1, seconds <= 95,
          let cores = payload["cores"] as? Int, (1...65_536).contains(cores) else { throw invalid }
    let models = payload["models"] as? Bool == true
    let snapshot = payload["snapshot"] as? Bool == true
    let hasCounters = payload["impact"] != nil
    let impact: Impact
    if hasCounters {
      impact = try decode(Impact.self, payload["impact"])
      // A top-level report duration cannot turn a baseline into an interval
      // or change the denominator of an already paired process reading.
      guard impact.load.t == at, impact.load.cores == cores,
            (0.1...95).contains(impact.load.seconds),
            abs(impact.load.seconds - seconds) < 0.000001 else { throw unavailable }
    } else {
      // Resource-only adapters can legitimately lack a second sample. The
      // v1 transport requires row counts, but no counter is treated as zero.
      let load = Load(t: at, seconds: seconds, cores: cores, physical: 0, systemCPU: nil, swap: nil,
                      thermal: "Unknown", diskRead: nil, diskWrite: nil, direct: nil, children: nil,
                      other: nil, visible: 0, sampled: 0)
      impact = Impact(load: load, rows: [], notes: [])
    }
    var row = MachineReport(name: name, platform: os, sample: impact)
    if snapshot { row.includeHourEnergy() }
    row.setCollection(source:payload["desktop"] as? Bool == true ? "desktop" : "on-demand",snapshot:snapshot)
    row.tokensPartial = payload["partial"] as? Bool == true || payload["meter"] == nil
    if let input = payload["meter"] {
      let meter = try decode(Meter.self, input)
      guard meter.updated == at, MachineReport.currentMeter(meter,now:now) else { throw unavailable }
      row.enrich(impact, meter: meter, shareModels: models)
      if snapshot { row.capture(impact, meter, models) }
    }
    if row.tokensPartial != true { row.localUsage = payload["localUsage"] as? [[String:Int]] }
    guard row.valid else { throw unavailable }
    return row
  }

  static func summary(_ inventory: MachineReport.Inventory, now: Int, decorated: Bool = false) throws -> [String: Any] {
    let reports = inventory.items
    let total = FleetSummary(reports, now: now)
    var document = try object(total)
    document["ignored"] = inventory.ignored
    if inventory.unavailable { document["incomplete"] = true }
    let (local, count, _) = MachineReport.comparison(reports, now)
    if count > 0 { document["localUsage"] = local.numeric }
    document["savingsHosts"] = count
    if decorated {
      document["accounts"] = FleetAccount.rollup(reports, now).map(\.fields)
      document["estimatedLabel"] = total.apiLabel
      if count > 0 { document["localComparison"] = local.comparison(display: true) }
    }
    document["machines"] = try reports.map { r -> [String: Any] in
      var copy = r
      if let quotas = copy.readings?["quotas"] {
        copy.readings?["quotas"] = quotas.filter { $0.current(now) }
      }
      if decorated {
        copy.tools = copy.tools?.map(\.withMeasuredCPU)
        if let processes = copy.readings?["processes"] {
          copy.readings?["processes"] = processes.map(\.withMeasuredCPU)
        }
      }
      var fields = try object(copy)
      fields["connection"] = inventory.connections[r.id.lowercased()]
      fields["fresh"] = r.fresh(now)
      if r.routePaused { fields["paused"] = true }
      fields["ageSeconds"] = max(0,now - r.timestamp)
      if decorated {
        fields["aiCPUPercent"] = MachineReport.cpu(r.aiCPUPercent)
        fields["systemCPUPercent"] = MachineReport.cpu(r.systemCPUPercent)
        fields["runtimeCPUPercent"] = MachineReport.cpu(r.runtimeCPUPercent)
        fields["history"] = r.history?.map(MachineReport.measuredPoint)
        fields["freshUntil"] = r.routePaused ? min(now,r.timestamp+151) : r.timestamp+151
        if r.fresh(now), let usage = r.savings { fields["localComparison"] = usage.comparison(display: true) }
        fields["diagnostics"] = r.diagnostics(at: now).map { diagnostic -> [String:Any] in
          var row = diagnostic.fields(true)
          row["rank"] = diagnostic.rank
          return row
        }
      }
      return fields
    }
    return document
  }
}
