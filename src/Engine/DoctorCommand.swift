import Foundation
import AgentMeterCore

extension DeveloperDiagnostics {
  static func run(_ flags:[String],now:Int,updatesOnly:Bool = false) throws -> ObjectMap {
    let query = try DeveloperCheckOptions(flags,updatesOnly:updatesOnly)
    do { return try evaluate(query,now:now,updatesOnly:updatesOnly) }
    catch {
      if let id = query.monitor { PrivacyMonitor.shared.forget(id) }
      throw error
    }
  }

  private static func evaluate(_ query:DeveloperCheckOptions,now:Int,updatesOnly:Bool) throws -> ObjectMap {
    let start = ProcessInfo.processInfo.systemUptime
    #if os(macOS)
    if AppleAgyVersion.requested(query) { AppleAgyVersion.recheck() }
    #endif
    func observedTime() -> Int { now+max(0,Int(ProcessInfo.processInfo.systemUptime-start)) }
    var report = try observe(machine:query.machine,refresh:query.inspect || query.refresh,now:now,
                             privacy:query.privacy,pull:query.inspect,inspectAgy:query.inspectAgy,
                             watching:query.monitor != nil)
    var notes = [String]()
    if query.refresh {
      // The selected computer only supplies fixed inventory fields, never
      // publisher URLs. Check all fixed sources unless one was named.
      if let id = query.tool,!ReleaseCatalog.comparable(id,platform:(report.data["doctor"] as? ObjectMap)?["platform"] as? String) {
        notes.append("This version is checked through its publisher on the selected computer.")
      } else {
        do { _ = try ReleaseCatalog.check(now:observedTime(),only:query.tool) }
        catch { notes.append("Could not refresh public versions. Check the connection and try again.") }
      }
      if let machine = query.machine {
        // Access or identity can change while a public response is pending.
        let checked = try observe(machine:machine,refresh:false,now:observedTime())
        guard checked.data["machineID"] as? String == report.data["machineID"] as? String,
              checked.data["host"] as? String == report.data["host"] as? String else {
          throw EngineFailure("The selected installation changed. Select it again.",2)
        }
        report = checked
      }
    }
    var result = report.data
    let at = observedTime()
    let catalog = UpdateCenter.catalog(at:at)
    let raw = result["doctor"] as? ObjectMap ?? [:]
    let scope = query.machine == nil ? "local" : result["source"] as? String ?? "shared"
    let shared = scope == "shared"
    if let reason = result["requirement"] as? String { notes.append(reason) }
    var context = UpdateCenter.Context(result,catalog:catalog,now:at)
    var center = context.render(now:at,only:updatesOnly ? query.tool:nil)
    if let change = query.change {
      let operation = try query.preview(change,context:context,center:center,at:at)
      result["preference"] = operation
      if change.apply {
        context = UpdateCenter.Context(result,catalog:catalog,now:at)
        center = context.render(now:at)
      }
    }
    if let tool = query.tool { result["tool"] = tool }
    if query.tool == nil || query.tool == "agentmeter" || !updatesOnly { result["update"] = context.review }
    if let stamp = center["checkedAt"] as? Int { result["checkedAt"] = stamp }
    else { notes.append("Check public releases to compare versions. Opening Diagnostics is offline.") }
    var versions = [String:String]()
    let platform = raw["platform"] as? String
    for id in UpdateCenter.sources where ReleaseCatalog.comparable(id,platform:platform) {
      guard let key = ReleaseCatalog.channel(id,installed:context.installed[id],doctor:raw),
            catalog?.failedAt(key) == nil else { continue }
      versions[key] = catalog?.versions[key]
    }
    var panel = render(raw,now:at,catalog:context.historical ? [:]:versions)
    if let host = result["host"] as? String {
      panel["source"] = host + " · " + (panel["source"] as? String ?? "Unknown")
    }
    if shared {
      panel["summary"] = context.historical ? "Historical shared observations" : "Shared observations only"
      panel["rows"] = (panel["rows"] as? [ObjectMap] ?? []).filter { $0["section"] as? String != "AI tools" }
    }
    if !notes.isEmpty,query.refresh { center["note"] = notes.joined(separator:" ") }
    if let explanation = center["note"] as? String,!notes.contains(explanation) { notes.append(explanation) }
    panel["notes"] = notes + (panel["notes"] as? [String] ?? [])
    decorate(&panel,center:&center,raw:raw,scope:scope,historical:context.historical,at:at)
    result["updateCenter"] = center
    if !updatesOnly {
      let platform = raw["platform"] as? String ?? ""
      let stamp = result["asOf"] as? Int ?? at
      let evidence:AIPrivacyEvidence
      if scope == "local" {
        evidence = AIPrivacyEvidence.capture(now:at,details:query.privacy)
      } else {
        // A selected host must never inherit this viewer’s files or
        // operating-system settings, even when its inventory is incomplete.
        evidence = report.activity
      }
      let authorized = query.privacy && (scope == "local" || result["privacyPermissions"] != nil)
      let coverage = AIObserverCoverage(sample:report.sample,
        observedAt:(raw["counters"] as? ObjectMap)?["observed"] as? Int,
        asOf:stamp,now:at,historical:context.historical,review:authorized ? evidence:nil).json
      AIObserverCoverage.append(coverage,to:&panel)
      result["observerCoverage"] = coverage
      let review = AIPrivacyReport(evidence:evidence,platform:platform,scope:scope,asOf:stamp,now:at,
        historical:context.historical,detailed:query.privacy,tools:raw["tools"] as? [String:String] ?? [:],
        observerCoverage:coverage)
      var privacy = review.json
      if let id = query.monitor {
        privacy["monitor"] = PrivacyMonitor.shared.observe(id,report:review,context:result,
          apps:privacy["apps"] as? [ObjectMap] ?? [],authorized:authorized)
      }
      result["privacy"] = privacy
    }
    result["display"] = panel
    result["ageSeconds"] = max(0,at-((result["asOf"] as? Int) ?? at))
    return result
  }

  // Keep the typed input out of JSON result dictionaries. Ordinary diagnostics
  // may summarize an existing shared report, never request private app data.
  private struct Observation {
    var data:ObjectMap
    var activity = AIPrivacyEvidence()
    var sample:AIObserverCoverage.Sample?
  }

  static func observation(machine:String?,refresh:Bool,now:Int) throws -> ObjectMap {
    try observe(machine:machine,refresh:refresh,now:now).data
  }

  private static func observe(machine:String?,refresh:Bool,now:Int,privacy:Bool = false,pull:Bool = false,
                              inspectAgy:Bool = false,watching:Bool = false) throws -> Observation {
    guard let machine else {
      var sample:AIObserverCoverage.Sample?
      let raw = capture(now:now,privacyWatch:watching) { sample = $0 }
      guard checked(raw,at:now) != nil else { throw EngineFailure("The local system report is incomplete.",2) }
      return Observation(data:["schema":1,"host":"This computer","asOf":now,"source":"local","doctor":raw],sample:sample)
    }
    let inventory = MachineReport.combined(MachineReport.folder,now:now)
    let exact = inventory.items.contains { $0.machineID == machine }
    let matches = inventory.items.filter { exact ? $0.machineID == machine : $0.id.lowercased() == machine }
    guard matches.count == 1, let host = matches.first, host.valid, host.timestamp <= now+10 else {
      throw EngineFailure("No permitted report for the selected installation. Refresh Fleet and retry.",2)
    }
    let route = inventory.connections[host.id.lowercased()]
    let paused = FleetHub.Pauses().contains(host.id,via:route)
    if pull,!paused,route == "ssh",!StorageDevices.isolated,
       let peer = FleetHub.list().first(where:{ $0.id == host.id.lowercased() && $0.hub != true }) {
      let start = ProcessInfo.processInfo.systemUptime
      let response = FleetHub.pull(peer)
      let finish = now+max(0,Int(ProcessInfo.processInfo.systemUptime-start))
      let live:Bool
      if case .success = response { live = true } else { live = false }
      var read = try observe(machine:machine,refresh:live,now:finish,privacy:privacy,pull:false,inspectAgy:inspectAgy)
      guard read.data["machineID"] as? String == host.machineID, read.data["host"] as? String == host.id else {
        throw EngineFailure("The reporting installation changed. Check the connection and select it again.",2)
      }
      if !live {
        read.data["fresh"] = false
        read.data["requirement"] = "The reporter did not answer. Showing the last permitted observation."
      }
      return read
    }
    let fresh = host.fresh(now) && !paused
    var result:ObjectMap = ["schema":1,"host":host.id,"source":"shared","asOf":host.timestamp,
                            "fresh":fresh,"ageSeconds":max(0,now-host.timestamp)]
    result["machineID"] = host.machineID
    result["freshUntil"] = host.timestamp+151
    var activity = AIPrivacyEvidence.shared(host)
    if let id = host.machineID, fresh || privacy, let policy = try FleetPolicy.load(),
       let alias = policy.devices.first(where:{ $0.value.machineID == id && !$0.value.revoked })?.key {
      let source = fresh && refresh && !StorageDevices.isolated ? "live" : "cached"
      let flags = ["inspect",alias,"doctor","--expected-id",id,"--source",source]
      if let scoped = try? FleetTools.inspect(FleetControlCommand.Options(flags),now:now,includePrivacy:privacy,
                                             inspectAgy:inspectAgy && source == "live"),
         let meta = scoped["fleet"] as? ObjectMap, meta["stale"] as? Bool == false || (privacy && source == "cached"),
         let expires = meta["expiresAt"] as? Int, expires > now,
         let observed = meta["observedAt"] as? Int,
         let doc = checked(scoped["doctor"],at:observed),
         doc["platform"] as? String == host.platform, doc["version"] as? String == host.agentMeterVersion {
        if privacy,let snapshot = AIPrivacyEvidence.checked(scoped["aiPrivacy"],platform:host.platform,now:observed) {
          activity = snapshot
          result["privacyPermissions"] = FleetInspection.privacyScopes
        }
        result["fresh"] = fresh && meta["stale"] as? Bool == false
        result["doctor"] = doc
        result["source"] = source
        result["expiresAt"] = expires
        result["freshUntil"] = min(host.timestamp+151,(meta["freshUntil"] as? Int) ?? expires)
        result["asOf"] = doc["asOf"]
        result["ageSeconds"] = max(0,now-observed)
        let marker = (scoped["observerCoverage"] as? ObjectMap)?["sample"] as? String
        return Observation(data:result,activity:activity,sample:marker.flatMap(AIObserverCoverage.Sample.init(rawValue:)))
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
    return Observation(data:result,activity:activity)
  }

  static func text(_ result:ObjectMap) -> String {
    if (result["privacy"] as? ObjectMap)?["detailed"] as? Bool == true { return AIPrivacyReport.text(result) }
    guard let display = result["display"] as? ObjectMap else { return "Developer checks unavailable." }
    var lines = ["source","summary"].compactMap { display[$0] as? String }
    for row in display["rows"] as? [ObjectMap] ?? [] {
      lines.append(["section","title","value","note"].compactMap { row[$0] as? String }.joined(separator:" · "))
    }
    if let preference = result["preference"] as? ObjectMap,let title = preference["title"] as? String { lines.append(title) }
    if let privacy = result["privacy"] as? ObjectMap, let summary = privacy["summary"] as? String {
      lines.append("AI privacy · "+summary+" · Use doctor --privacy to review access.")
    }
    return (lines + (display["notes"] as? [String] ?? [])).joined(separator:"\n")
  }
}
