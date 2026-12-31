import Foundation

/// Projection of the same power samples used by Performance. This query
/// never starts a second sampler unless the local user requests --sample.
enum PowerCommand {
  static let help = """
    agentmeter power [--sample] [--json]
    agentmeter power --since 1h|24h|7d|month|all [--until YYYY-MM-DD] [--details] [--json]
    agentmeter power --at UNIX [--json]
    agentmeter power [--fleet | --machine HOST] [--json]
    Show watts for this machine and the portion estimated for local runtimes, other AI clients and children.
    A system sensor or battery discharge supplies the total where available. Check systemMeasured,
    power.systemSensor and the source label. A component meter alone cannot measure the whole host.
    Historical watt-hours integrate covered intervals only. AI shares are always estimates.
    Generic models have low confidence. Power on a provider's servers is excluded.
    Fleet reads cached snapshots and excludes stale readings from live totals. Use manage inspect
    with impact or impact live for scoped historical or current readings on an enrolled reporter.
    """
  static func sample(_ p:PowerSample,host:String,at t:Int,duration:Double,now:Int,source:String,
                     fresh:Bool,hour:PowerEnergy? = nil,history:[[Int]] = []) -> ObjectMap {
    var row:ObjectMap = ["host":host,"source":source,"asOf":t,"ageSeconds":max(0,now-t),
                         "sampleSeconds":duration,"fresh":fresh,"scope":"on-device","estimatedAI":true,
                         "power":p.json,"partial":p.partial,"systemW":p.systemW]
    row["systemMeasured"] = p.systemMeasured
    row["powerBasis"] = PowerPresentation.basis(p)
    row["taskCPUW"] = p.taskCPUW
    row["aiW"] = p.aiW
    row["otherW"] = p.otherW
    row["localTotalW"] = p.localTotalW
    row["childrenW"] = p.childrenW
    row["powerEnergy"] = hour?.json
    row["display"] = PowerPresentation.current(p,at:t,seconds:duration,history:history,hour:hour)
    return row
  }

  static func live(_ capture:ResourceCapture,now:Int) throws -> ObjectMap {
    if let load = capture.impact?.load, !(0.1...95).contains(load.seconds) {
      throw EngineFailure(PowerPresentation.pairingNote,2)
    }
    guard let load = capture.impact?.load, let power = load.power, power.valid else {
      throw EngineFailure("No power reading. Allow the collector to finish a paired sample or run agentmeter power --sample.",2)
    }
    var row = sample(power,host:"This computer",at:load.t,duration:load.seconds,now:now,source:capture.source,
                     fresh:ExecutionSnapshot.state(load.t,now:now) == "fresh")
    row["schema"] = 1
    return row
  }

  // "unavailable" remains the existing status for older readers. Preserve
  // the provenance of the observation separately, without publishing watts.
  private static func unavailable(host:String,now:Int,reason:String,at:Int? = nil,
                                  source:String? = nil,seconds:Double? = nil) -> ObjectMap {
    var row:ObjectMap = ["host":host,"source":"unavailable","fresh":false,"reason":reason]
    if let at, (1...4_102_444_800).contains(at) {
      row["asOf"] = at
      row["ageSeconds"] = max(0,now-at)
    }
    row["observationSource"] = source
    if let seconds, (0...160).contains(seconds) { row["sampleSeconds"] = seconds }
    return row
  }

  static func localFleet(now:Int) -> ObjectMap {
    let host = "This computer"
    guard let observation = ResourceCapture.savedObservation(at:now) else {
      return unavailable(host:host,now:now,reason:"No readable resource snapshot. Check the local collector.")
    }
    let load = observation.impact.load
    func missing(_ reason:String) -> ObjectMap {
      unavailable(host:host,now:now,reason:reason,at:load.t,source:observation.source,seconds:load.seconds)
    }
    switch ExecutionSnapshot.state(load.t,now:now) {
    case "fresh": break
    case "clock-skew": return missing("The resource timestamp is ahead of this computer’s clock.")
    default: return missing("The last local resource snapshot is stale.")
    }
    guard (0.1...95).contains(load.seconds) else {
      return missing(PowerPresentation.pairingNote)
    }
    guard let power = load.power else {
      return missing(load.systemCPU == nil ? "No paired system CPU or usable power sensor reading." :
        "The resource snapshot contains no power reading.")
    }
    guard power.valid else { return missing("The saved power reading failed validation.") }
    var row = sample(power,host:host,at:load.t,duration:load.seconds,now:now,
                     source:observation.source,fresh:true)
    row["schema"] = 1
    return row
  }

  static func current(_ report:MachineReport,now:Int,route:String,paused:Bool) -> ObjectMap {
    let valid = report.valid
    guard valid, let power = report.power else {
      var row = unavailable(host:report.id,now:now,
        reason:"Power needs a recent reading from AgentMeter 0.9.0 or newer.",at:report.timestamp,
        source:valid ? report.collectorState ?? "report" : nil,seconds:report.sampleSeconds)
      row["connection"] = route
      return row
    }
    var row = sample(power,host:report.id,at:report.timestamp,duration:report.sampleSeconds,now:now,
                     source:report.collectorState ?? "report",fresh:!paused && report.fresh(now),
                     hour:report.powerEnergy,history:report.powerHistory ?? [])
    row["connection"] = route
    row["partial"] = report.partial || power.partial
    if paused { row["reason"] = "Collection paused." }
    return row
  }

  static func combined(_ rows:[ObjectMap],now:Int) -> ObjectMap {
    let current = rows.filter { $0["fresh"] as? Bool == true }
    var result:ObjectMap = ["schema":1,"asOf":now,"scope":"fleet","hosts":rows,
      "reporting":current.count,"partial":current.count < rows.count || current.contains { $0["partial"] as? Bool == true }]
    let sensorHosts = current.filter { $0["systemMeasured"] as? Bool == true }
    result["systemMeasuredHosts"] = sensorHosts.count
    result["estimatedAI"] = true
    if !sensorHosts.isEmpty {
      result["measuredSystemW"] = sensorHosts.compactMap { $0["systemW"] as? Double }.reduce(0,+)
    }
    for key in ["systemW","aiW","localTotalW","childrenW","otherW"] {
      let measured = current.compactMap { $0[key] as? Double }
      result[key+"Hosts"] = measured.count
      if !measured.isEmpty { result[key] = measured.reduce(0,+) }
    }
    return result
  }

  static func run(_ args:[String],now:Int) throws -> ObjectMap {
    let flags = Array(args.dropFirst()).filter { $0 != "--json" }
    if flags == ["--fleet"] || flags.first == "--machine" {
      let inventory = MachineReport.combined(MachineReport.folder,now:now)
      let own = HubRole.load()?.name.lowercased()
      let peer = inventory.items.filter { $0.id.lowercased() != own && $0.valid }
      let paused = FleetHub.Pauses()
      func reading(_ host:MachineReport) -> ObjectMap {
        let route = FleetDashboard.route(inventory.connections[host.id.lowercased()])
        return current(host,now:now,route:route,paused:paused.contains(host.id,via:route))
      }
      if flags.first == "--machine" {
        guard flags.count == 2 else { throw EngineFailure(help) }
        let name = flags[1].lowercased()
        let exact = peer.contains { $0.machineID == name }
        let alternate = inventory.directAliases[name]
        let hits = peer.filter { host in
          if exact { return host.machineID == name }
          if let alternate { return host.machineID == alternate }
          return host.id.lowercased() == name
        }
        guard hits.count == 1, let host = hits.first else { throw EngineFailure("No unique permitted Fleet report for this machine.",2) }
        var row = reading(host)
        row["schema"] = 1
        return row
      }
      var result = combined([localFleet(now:now)] + peer.map(reading),now:now)
      if inventory.unavailable { result["partial"] = true }
      return result
    }
    let options = try ResourceOptions(args,now:now)
    guard options.historical else {
      return try live(ResourceCapture.local(now:now,options:options),now:now)
    }
    let data = try ProcessReport.history(options,now:now)
    if let time = data["sampleEnd"] as? Int, let seconds = data["seconds"] as? Double,
       let measurement = PowerSample.checked(data["power"]) {
      var row = sample(measurement,host:"This computer",at:time,duration:seconds,now:now,source:"archive",fresh:false)
      row["schema"] = 1
      return row
    }
    guard let from = data["from"] as? Int, let until = data["until"] as? Int,
          let total = PowerEnergy.checked(data["powerEnergy"],from:from,until:until) else {
      throw EngineFailure("No power samples cover that period. Earlier archives may lack energy estimates.",2)
    }
    let series:[ObjectMap] = (data["series"] as? [ObjectMap] ?? []).compactMap { item in
      guard item["systemW"] != nil else { return nil }
      return item.filter { ["sampleEnd","systemW","aiW"].contains($0.key) }
    }
    var row:ObjectMap = ["schema":1,"host":"This computer","from":from,"until":until,"scope":"on-device",
      "source":"archive","powerEnergy":total.json,"estimatedAI":true,"partial":total.partial,
      "display":PowerPresentation.history(total,series:series)]
    row["powerBasis"] = PowerPresentation.basis(total)
    row["systemWh"] = total.systemWh
    row["taskCPUWh"] = total.taskCPUWh
    row["aiWh"] = total.aiWh
    row["childrenWh"] = total.childrenWh
    row["localWh"] = total.localWh
    row["otherWh"] = total.otherWh
    if options.details { row["series"] = series }
    return row
  }

  static func text(_ result:ObjectMap) -> String {
    func missing(_ host:String, _ row:ObjectMap) -> String {
      var parts = [host,"unavailable"]
      if let source = row["observationSource"] as? String { parts.append(source) }
      if let age = row["ageSeconds"] as? Int { parts.append(duration(age) + " old") }
      parts.append(row["reason"] as? String ?? "No power reading available.")
      return parts.joined(separator:" · ")
    }
    if let hosts = result["hosts"] as? [ObjectMap] {
      var lines = ["Fleet · \(result["reporting"] as? Int ?? 0)/\(hosts.count) current · " +
        PowerPresentation.watts(result["systemW"] as? Double) + " system · " +
        PowerPresentation.watts(result["aiW"] as? Double) + " estimated AI",
        "Whole-system sensors or battery · \(result["systemMeasuredHosts"] as? Int ?? 0) of \(result["reporting"] as? Int ?? 0) current"]
      for host in hosts {
        let name = host["host"] as? String ?? "Host"
        let status = host["source"] as? String == "unavailable" ? "unavailable" :
          (host["fresh"] as? Bool == true ? "current" : "historical")
        let age = (host["ageSeconds"] as? Int).map { " · " + duration($0) + " old" } ?? ""
        if status == "unavailable" {
          lines.append(missing(name,host))
        } else {
          let basis = host["powerBasis"] as? String ?? "Source unavailable"
          lines.append("\(name) · \(status)\(age) · \(PowerPresentation.watts(host["systemW"] as? Double)) system · \(PowerPresentation.watts(host["aiW"] as? Double)) estimated AI · \(basis)")
        }
      }
      return lines.joined(separator:"\n")
    }
    let host = result["host"] as? String ?? "This computer"
    guard let panel = result["display"] as? ObjectMap else { return missing(host,result) }
    var parts = [host]
    if result["fresh"] as? Bool == false { parts.append("Historical") }
    if let age = result["ageSeconds"] as? Int { parts.append(duration(age) + " old") }
    parts += ["watts","energy","source"].compactMap { panel[$0] as? String }
    var lines = [parts.joined(separator:" · ")]
    lines += ["scope","coverage"].compactMap { panel[$0] as? String }
    for row in panel["rows"] as? [ObjectMap] ?? [] {
      lines.append(["title","value","note"].compactMap { row[$0] as? String }.joined(separator:" · "))
    }
    return (lines + (panel["notes"] as? [String] ?? [])).joined(separator:"\n")
  }
}
