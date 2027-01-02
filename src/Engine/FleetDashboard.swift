import Foundation
import AgentMeterCore

/// Controller-side navigation and read-only previews. The current host report
/// supplies measurements only. Tool selections and labels come from this app.
struct FleetDashboard {
  typealias Name = FleetToolQuery.Name
  typealias Host = FleetTimeline.Host
  let now:Int
  let inventory:MachineReport.Inventory
  let peers:[FleetPeer]
  let policy:FleetPolicy?

  var local:ObjectMap {
    var result:ObjectMap = ["host":"@local","label":"This computer","local":true,"selectionKey":"@local",
     "waiting":FleetWaiting.local(now:now),
     "machineID":policy?.publicID as Any? ?? NSNull(),"platform":FleetInspection.platformName,
     "version":AM_VERSION,"state":"local","connection":"local","fresh":true,"partial":false,
     "timestamp":NSNull(),"ageSeconds":NSNull(),"mode":"local","enrolled":false,"controlRoute":false,
     "overview":"Open local measurements","detail":"This computer’s own dashboard.","pages":ObjectMap()]
    result["timers"] = TimerStore.peek(now:now)?.json
    return result
  }

  // Every non-Fleet dashboard section has one default typed query. Additional
  // choices stay discoverable through manage tools. No fresh device probes,
  // credential requests, combined scopes or control operations are permitted.
  static let primary:[Name] = [.agents,.tree,.history,.analytics,.quotas,.finance,
                               .impactLive,.storage,.diskLive,.savings,.lab,.diagnose,.incidents,.settings]
  static func query(_ name:Name) -> FleetToolQuery {
    var query = FleetToolQuery(name:name)
    if primary.contains(name), name.switches.contains("--details") { query.selections = ["--details":""] }
    if name == .quotas { query.selections = ["--latest":""] }
    return query
  }

  static func route(_ value:String?) -> String {
    guard let value else { return "history" }
    if ["ssh","folder","hub"].contains(value) { return value }
    if value.hasPrefix("hub:"), MachineReport.validName(String(value.dropFirst(4))) { return value }
    return "history"
  }
  static func source(_ route:String) -> String {
    switch route {
    case "ssh": return "Direct SSH"
    case "folder": return "Shared folder"
    case "hub": return "Linked hub"
    case "history": return "Retained history"
    default: return "Via hub " + route.dropFirst(4)
    }
  }

  /// MachineReport.combined has already validated every file or hub item.
  /// The timeline only consumes identity, coverage and resource history.
  /// Leave the detailed arrays in the original for the one selected page.
  static func timelineInput(_ source:MachineReport.Inventory) -> MachineReport.Inventory {
    var result = source
    for i in result.items.indices {
      result.items[i].readings = nil
      result.items[i].launches = nil
      result.items[i].localUsage = nil
      result.items[i].models = nil
    }
    return result
  }

  func machines(_ entries:[Host], options:FleetControlCommand.Options) -> [ObjectMap] {
    let own = HubRole.load()?.name.lowercased()
    let saved = inventory.items.filter { policy?.accepts($0) != false }
    var hosts = entries
    // A selected reports folder can retain a valid snapshot past the timeline
    // retention limit. It is still a read-only historical source.
    for item in saved where item.timestamp < now - FleetTimeline.retention && item.valid {
      if let index = hosts.firstIndex(where:{ $0.key == item.historyKey && $0.timestamp == nil }) {
        hosts.remove(at:index)
      }
      hosts.append(Host(id:item.id,machineID:item.machineID,platform:item.platform,timestamp:item.timestamp,
                        partial:item.partial,state:"stale",version:item.agentMeterVersion,
                        route:inventory.connections[item.id.lowercased()],cached:true))
    }
    var seen = Set<String>(), names = Set<String>()
    var expanded = false
    let ordered = hosts.sorted { a,b in
      if a.cached != b.cached { return a.cached }
      return a.id.lowercased() < b.id.lowercased()
    }
    let rows = ordered.compactMap { host -> ObjectMap? in
      let alias = host.id.lowercased()
      guard MachineReport.validName(host.id), alias != own, host.state != "revoked",
            host.machineID.map(FleetID.valid) != false,
            host.machineID == nil || host.machineID != policy?.machineID else { return nil }
      if let pin = policy?.devices[alias], pin.revoked || pin.machineID != host.machineID { return nil }
      let pin = policy?.devices.first(where:{ $0.value.machineID == host.machineID })
      guard pin?.value.revoked != true else { return nil }
      let record = saved.first { $0.id.lowercased() == alias && $0.machineID == host.machineID }
      // Preserve a direct enrollment when another alias for the same
      // installation wins deduplication. Never infer it from a folder or hub.
      let management = pin?.key ?? alias
      let peer = peers.first { $0.id == management && $0.hub != true }
      var binding:FleetTools.Binding?
      if let pin, peer != nil {
        guard let verified = try? FleetTools.Binding(management,expected:pin.value.machineID),
              verified.device == pin.value, verified.actor == policy?.publicID else { return nil }
        binding = verified
      }
      let name = binding?.alias ?? host.id
      if let wanted = options.values["--host"]?.lowercased(),
         wanted != alias && wanted != name.lowercased() && wanted != host.machineID { return nil }
      if let group = options.values["--group"], group != pin?.value.group { return nil }
      if let tag = options.values["--tag"], pin?.value.tags.contains(tag) != true { return nil }
      guard seen.insert(host.key).inserted, names.insert(name.lowercased()).inserted else { return nil }
      let selected = !expanded && (options.values["--host"] != nil ||
                                    options.values["--selected"]?.lowercased() == name.lowercased())
      if selected { expanded = true }
      return machine(host,name:name,report:record,binding:binding,selected:selected)
    }
    return rows.sorted { ($0["host"] as? String ?? "").lowercased() < ($1["host"] as? String ?? "").lowercased() }
  }

  // Controller-side compatibility hints only. The private transport still
  // verifies current enrollment, identity, role and operator approval.
  static func alertSupport(version:String?) -> (manual:Bool,background:Bool) {
    guard let version, FleetID.validVersion(version),
          let manual = ReleaseVersion.compare(version,"0.9.5"),
          let background = ReleaseVersion.compare(version,"0.9.7") else { return (false,false) }
    return (manual >= 0,background >= 0)
  }

  private func machine(_ host:Host, name:String, report:MachineReport?, binding:FleetTools.Binding?,
                       selected:Bool) -> ObjectMap {
    let route = Self.route(host.route)
    let paused = report?.routePaused == true
    let platform = [report?.platform,host.platform,binding?.report?.platform].compactMap { $0 }
      .first(where:{ ["Linux","Windows","macOS"].contains($0) })
    let version = (report?.agentMeterVersion ?? host.version).flatMap { FleetID.validVersion($0) ? $0 : nil }
    let stamp = (report?.timestamp ?? host.timestamp ?? host.latestObserved).flatMap {
      (1...4_102_444_800).contains($0) ? $0 : nil
    }
    let skew = (stamp ?? now) > now + 10
    let fresh = report?.fresh(now) == true && host.cached && host.state != "stale" && !skew
    let partial = host.partial || report?.partial == true
    let state = skew ? "clock-skew" : stamp == nil ? "missing" : !fresh ? "stale" : partial ? "partial" : "fresh"
    let age = stamp.flatMap { skew ? nil : max(0,now-$0) }
    let when = skew ? "Check the reporter clock" : age.map { duration($0) + " ago" } ?? "No report yet"
    let active = fresh && route == "ssh" && binding?.live(now) == true && binding?.report?.agentMeterVersion != nil
    let stale = !fresh
    let mode = binding == nil ? "report" : "managed"
    let source = host.cached || stamp == nil ? Self.source(route) : "Retained history"
    var detail = [platform ?? "Unknown platform",source,when,stale ? "Historical or unavailable" :
                  partial ? "Partial report" : "Current report"]
    if binding == nil { detail.append("Read only") }
    else if binding?.needsUpdate == true { detail.append("Reporter update needed") }
    else if !active { detail.append("Cached reads only") }
    if paused { detail.append("Collection paused") }
    let selectionKey = binding.map { "managed:\($0.target):\($0.revision)" }
      ?? host.machineID.map { "machine:" + $0 } ?? "legacy:\(name.lowercased()):\(route):\(platform ?? "unknown")"
    let preview = FleetDashboardPreview(host:host,report:skew ? nil : report,now:now,fresh:fresh)
    let metrics = preview.metrics
    let waiting = FleetWaiting.remote(report,now:now,fresh:fresh,partial:partial)
    let controllable = active && binding?.report?.partial == false
    let alerts = Self.alertSupport(version:active && binding?.report?.agentMeterVersion == version ? version : nil)
    var row:ObjectMap = [
      "host":name,"label":name,"local":false,"machineID":host.machineID as Any? ?? NSNull(),
      "waiting":waiting,
      "selectionKey":selectionKey,"platform":platform as Any? ?? NSNull(),"version":version as Any? ?? NSNull(),
      "connection":route,"state":state,"timestamp":stamp as Any? ?? NSNull(),"ageSeconds":age as Any? ?? NSNull(),
      "fresh":fresh,"partial":partial,"enrolled":binding != nil,"controlRoute":controllable,
      "readRoute":active,"canPreview":controllable && binding?.device.role != .observer,
      "privateAlertsSupported":alerts.manual,"backgroundAlertsSupported":alerts.background,
      "freshUntil":stamp.map { paused ? min(now,$0+151) : $0+151 } as Any? ?? NSNull(),
      "role":binding?.device.role.rawValue ?? "observer","mode":mode,"detail":detail.joined(separator:" · "),
      "overview":preview.overview(metrics)
    ]
    if paused { row["paused"] = true }
    if fresh, let timers = report?.timers, timers.asOf <= now+10, now-timers.asOf <= 150,
       timers.nextDeadline.map({ $0 > now }) != false {
      row["timers"] = timers.json
    }
    // The switcher may show 64 computers at once. Build chart points, check
    // per-tool receipts and prepare page data only for the selected machine.
    guard selected else { return row }
    row["agentAccess"] = AgentAccess.remoteRequirement(version:version,fresh:fresh)
    row["quotaRevision"] = FleetQuotaFreshness.revision(binding?.report ?? report,at:now)
    let access = binding.flatMap { try? FleetToolCache.access($0,now:now) }
    let sharedReport = preview.sharedReport(metrics)
    var pages = ObjectMap()
    for name in Self.primary {
      let query = Self.query(name)
      let permission = query.permission
      let receipt = access?[permission]
      let allowed = binding.map { query.allowed(for:$0.device.role) } == true && access != nil
      let status = allowed ? (receipt?.state ?? "unknown") : "blocked"
      let auto = active && allowed && ["unknown","authorized"].contains(status) &&
        !query.liveOnly && query.valid(at:now)
      let titles = name.titles
      var page = preview.page(name,shared:sharedReport,subtitle:detail.joined(separator:" · "))
      if name == .agents {
        page["waiting"] = waiting
        page["waitingScope"] = FleetWaiting.scope
      }
      page["tool"] = name.rawValue
      page["arguments"] = query.arguments
      page["permission"] = permission.rawValue
      page["access"] = status
      page["expiresAt"] = receipt?.expiry
      page["automatic"] = auto
      page["choices"] = Name.allCases.filter {
        ($0.titles.area == titles.area && $0.titles.page == titles.page) ||
          (name == .history && ($0 == .query || $0 == .queryCosts))
      }.map { ["tool":$0.rawValue,"title":$0.titles.title,"permission":$0.permission.rawValue] }
      if titles.area == "Usage" { page["usage"] = MachineUsagePanel.shared(page:titles.page,report:sharedReport,at:now) }
      page["system"] = FleetSystemPresentation.shared(name,report:sharedReport)
      pages[titles.area + "/" + titles.page] = page
    }
    // A controller-side view of the existing typed doctor request. A
    // dashboard preview never initiates a privacy inspection or presumes
    // the second grant from the presence of an Insights receipt.
    let receipt = binding.flatMap { try? FleetToolCache.read($0,query:FleetToolQuery(name:.doctor),now:now) }
    let reviewAccess = receipt?.aiPrivacy == true ? "authorized" : binding == nil ? "blocked" : "unknown"
    var security:ObjectMap = [
      "title":"Security & Privacy","subtitle":detail.joined(separator:" · "),
      "rows":[ObjectMap](),"notes":["Shared activity only. Detailed review requires Insights and AI privacy access."],
      "partial":true,"automatic":false,"tool":"doctor","arguments":["doctor"],
      "access":reviewAccess,"permission":"insights","privacyPermissions":FleetInspection.privacyScopes,
      "choices":[ObjectMap]()
    ]
    if reviewAccess == "authorized" {
      security["expiresAt"] = receipt?.expiresAt
      security["notes"] = ["Open the saved privacy report to check its age and monitoring coverage."]
    }
    pages["Security & Privacy/Security & Privacy"] = security
    row["metrics"] = metrics
    row["sharedReport"] = sharedReport
    row["pages"] = pages
    return row
  }
}
