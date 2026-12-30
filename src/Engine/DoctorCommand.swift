import Foundation
import AgentMeterCore

extension DeveloperDiagnostics {
  // The CLI and UI reuse the same lookup. Only --refresh can request a
  // current scoped inspection, and only the viewer contacts publishers.
  static func run(_ flags:[String],now:Int) throws -> ObjectMap {
    var it = flags.makeIterator(), seen = Set<String>(), machine:String?
    while let flag = it.next() {
      guard seen.insert(flag).inserted else { throw EngineFailure(help) }
      switch flag {
      case "--json","--refresh": continue
      case "--machine":
        guard let value = it.next(), MachineReport.validName(value) || FleetID.valid(value) else {
          throw EngineFailure(help)
        }
        machine = value.lowercased()
      default: throw EngineFailure(help)
      }
    }
    let refresh = seen.contains("--refresh")
    let source = try observation(machine:machine,refresh:refresh,now:now)
    let raw = source["doctor"] as? ObjectMap ?? [:]
    var result = source
    var notes = [String]()
    if let reason = result["requirement"] as? String { notes.append(reason) }
    let catalog:ReleaseCatalog?
    if refresh {
      let recent = try? ReleaseCatalog.refresh(now:now)
      catalog = recent ?? ReleaseCatalog.saved(now:now)
      if recent == nil { notes.append("Could not refresh the release catalog. Check connectivity and try again.") }
    } else { catalog = ReleaseCatalog.saved(now:now) }
    if let receipt = catalog {
      result["checkedAt"] = receipt.asOf
      if machine == nil {
        result["update"] = try? UpdateCommand.review(receipt,asCLI:UpdateCommand.cli)
        if result["update"] == nil, let latest = receipt.versions["agentmeter"],
           ReleaseVersion.compare(AM_VERSION,latest) == -1 {
          notes.append("Version \(latest) is available. No verified download matches this installation. Check the official release page.")
        }
      }
      let date = dateAt(receipt.asOf).formatted(date:.abbreviated,time:.shortened)
      notes.append("Public versions checked \(date) · \(receipt.versions.count) of \(ReleaseHTTP.catalogs.count) sources answered.")
    } else {
      notes.append("Choose Check official releases… to compare versions. No publisher is contacted when you open this page.")
    }
    var panel = render(raw,now:now,catalog:catalog?.versions ?? [:])
    if let host = result["host"] as? String {
      panel["source"] = host + " · " + (panel["source"] as? String ?? "Unknown")
    }
    if machine != nil && result["expiresAt"] == nil {
      panel["summary"] = "Shared observations only"
      panel["rows"] = (panel["rows"] as? [ObjectMap] ?? []).filter { $0["section"] as? String != "AI tools" }
    }
    if machine != nil, let v = raw["version"] as? String, let latest = catalog?.versions["agentmeter"],
       ReleaseVersion.compare(v,latest) == -1 {
      notes.append("Use the selected computer’s own updater. Approved Linux CLI slots can also be activated in Fleet management.")
    }
    panel["notes"] = notes + (panel["notes"] as? [String] ?? [])
    result["display"] = panel
    return result
  }

  static func observation(machine:String?,refresh:Bool,now:Int) throws -> ObjectMap {
    guard let machine else {
      let raw = capture(now:now)
      guard checked(raw,at:now) != nil else { throw EngineFailure("The local system report is incomplete.",2) }
      return ["schema":1,"host":"This computer","asOf":now,"source":"local","doctor":raw]
    }
    let inventory = MachineReport.combined(MachineReport.folder,now:now)
    let exact = inventory.items.contains { $0.machineID == machine }
    let matches = inventory.items.filter { exact ? $0.machineID == machine : $0.id.lowercased() == machine }
    guard matches.count == 1, let host = matches.first, host.valid, host.timestamp <= now+10 else {
      throw EngineFailure("No permitted report for the selected installation. Refresh Fleet and retry.",2)
    }
    let fresh = host.fresh(now) && !FleetHub.Pauses().contains(host.id,via:inventory.connections[host.id.lowercased()])
    var result:ObjectMap = ["schema":1,"host":host.id,"source":"shared","asOf":host.timestamp,
                            "fresh":fresh,"ageSeconds":max(0,now-host.timestamp)]
    result["machineID"] = host.machineID
    if let id = host.machineID, fresh, let policy = try FleetPolicy.load(),
       let alias = policy.devices.first(where:{ $0.value.machineID == id && !$0.value.revoked })?.key {
      let source = refresh && !StorageDevices.isolated ? "live" : "cached"
      let flags = ["inspect",alias,"doctor","--expected-id",id,"--source",source]
      if let scoped = try? FleetTools.inspect(FleetControlCommand.Options(flags),now:now),
         let meta = scoped["fleet"] as? ObjectMap, meta["stale"] as? Bool == false,
         let expires = meta["expiresAt"] as? Int, expires > now,
         let observed = meta["observedAt"] as? Int,
         let doc = checked(scoped["doctor"],at:observed),
         doc["platform"] as? String == host.platform, doc["version"] as? String == host.agentMeterVersion {
        result["doctor"] = doc
        result["source"] = source
        result["expiresAt"] = expires
        result["freshUntil"] = meta["freshUntil"]
        result["asOf"] = doc["asOf"]
        result["ageSeconds"] = max(0,now-observed)
        return result
      }
    }
    var counters:ObjectMap = ["observed":host.timestamp]
    counters["systemCPUPercent"] = host.systemCPUPercent
    counters["availableBytes"] = host.availableBytes
    counters["physicalBytes"] = host.physicalBytes
    var raw:ObjectMap = ["schema":1,"asOf":host.timestamp,"platform":host.platform,"counters":counters]
    raw["version"] = host.agentMeterVersion
    result["doctor"] = raw
    result["requirement"] = fresh ?
      "Tool and driver versions need a current AgentMeter 0.9.0 or newer Insights report. Check the installation, enrollment and grant before refreshing." :
      "Historical snapshot. Reconnect the selected computer for a current report."
    return result
  }

  static func text(_ result:ObjectMap) -> String {
    guard let display = result["display"] as? ObjectMap else { return "Developer checks unavailable." }
    var lines = ["source","summary"].compactMap { display[$0] as? String }
    for row in display["rows"] as? [ObjectMap] ?? [] {
      lines.append(["section","title","value","note"].compactMap { row[$0] as? String }.joined(separator:" · "))
    }
    return (lines + (display["notes"] as? [String] ?? [])).joined(separator:"\n")
  }
}
