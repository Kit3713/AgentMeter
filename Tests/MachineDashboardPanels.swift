import SwiftUI

/// An injected transport for the real dashboard and its offscreen previews.
/// These identities, rates and storage measurements are entirely synthetic.
final class MachineDashboardPanels {
  let now = epoch()
  let id = String(repeating:"a",count:32)
  let replacement = String(repeating:"b",count:32)
  let linux = String(repeating:"c",count:32)
  var access = "authorized"
  var replaced = false
  var offline = false
  var noCache = false
  var wrongResult = false
  var drop = false
  var failLive = false
  var denyLive = false
  var omitStorageRange = false
  private let lock = NSLock()
  private var log = [[String]]()
  var requests:[[String]] {
    lock.lock()
    defer { lock.unlock() }
    return log
  }
  var storage:ObjectMap = [:]
  var live:Int { requests.filter { $0.contains("--source") && $0.contains("live") && $0.dropLast().last == "live" }.count }

  func row(_ alias:String, platform:String, identity:String?, managed:Bool, stale:Bool = false) -> ObjectMap {
    let at = now - (stale ? 480 : 12)
    let state = stale ? "stale" : "fresh"
    let route = managed ? "ssh" : (identity == nil ? "folder" : "hub:studio")
    let key = identity ?? "legacy:" + alias + ":" + route + ":" + platform
    let recent = !stale && managed
    let source = platform == "Windows" ? "process transfers" : "process storage"
    let host = FleetTimeline.Host(id:alias,machineID:identity,platform:platform,timestamp:at,state:state,
                                  version:identity == nil ? "0.4.0":"0.8.1",route:route,cached:true)
    let preview = FleetDashboardPreview(host:host,report:nil,now:now,fresh:!stale)
    var metrics:ObjectMap = ["fresh":!stale,"timestamp":at,"ageSeconds":now-at,"platform":platform,
        "busy":3,"jobs":5,"workers":2,"linked":7,"writeBasis":source,"aiCPUPercent":11.3,
        "systemCPUPercent":27.1,"aiMemoryBytes":3_400_000_000,"writeBytesPerSecond":5_800_000,
        "directWriteBytesPerSecond":800_000,"childWriteBytesPerSecond":5_000_000,
        "diskWriteBytesPerSecond":9_000_000,"totalTokens":820_000,"measured":7,"sampleSeconds":5.0,
        "history":[[at-120,100,2_900_000_000,5_000_000,12],[at-60,158,3_200_000_000,6_100_000,35],
                   [at,113,3_400_000_000,5_800_000,24]]]
    if platform == "Linux" {
      metrics["totalTokens"] = 1_245_600
      metrics["readBytesPerSecond"] = 4_500_000
      metrics["runtimeMemoryBytes"] = 2_080_000_000
      metrics["aiMemoryBytes"] = 6_520_000_000
      metrics["aiCPUPercent"] = 28.6
      metrics["history"] = [[at-180,182,4_070_000_000,3_200_000,83],[at-120,241,5_180_000_000,5_000_000,112],
                             [at-60,326,6_720_000_000,6_100_000,175],[at,286,6_520_000_000,5_800_000,142]]
    } else if identity == nil {
      metrics["totalTokens"] = 240_000
      metrics["aiMemoryBytes"] = 1_200_000_000
      metrics["aiCPUPercent"] = 3.4
      metrics["writeBytesPerSecond"] = 610_000
      metrics["directWriteBytesPerSecond"] = 490_000
      metrics["childWriteBytesPerSecond"] = 120_000
      metrics["diskWriteBytesPerSecond"] = 1_650_000
      metrics["history"] = [[at-120,18,900_000_000,840_000,0],[at-60,51,1_240_000_000,970_000,0],
                             [at,34,1_200_000_000,610_000,0]]
    }
    var pages = ObjectMap()
    for name in FleetDashboard.primary {
      var page = preview.page(name,shared:metrics,subtitle:platform + " · " + alias)
      let query = FleetDashboard.query(name)
      page["tool"] = name.rawValue
      page["permission"] = name.permission.rawValue
      page["arguments"] = query.arguments
      page["automatic"] = recent && ["authorized","unknown"].contains(access)
      page["access"] = managed ? access : "blocked"
      if name.titles.area == "Usage" { page["usage"] = MachineUsagePanel.shared(page:name.titles.page,report:metrics) }
      if [.agents,.tree,.impactLive,.diskLive].contains(name) {
        page["activity"] = FleetActivityPresentation.shared(name,report:metrics)
      }
      page["system"] = FleetSystemPresentation.shared(name,report:metrics)
      pages[name.titles.area + "/" + name.titles.page] = page
    }
    return ["host":alias,"label":alias,"platform":platform,"state":state,"timestamp":at,"connection":route,
            "detail":platform + " · " + FleetDashboard.source(route),"overview":preview.overview(metrics),
            "version":host.version ?? "","local":false,"machineID":identity as Any? ?? NSNull(),"selectionKey":key,
            "mode":managed ? "managed" : "report","enrolled":managed,"role":"operator","controlRoute":recent,
            "readRoute":recent,"sharedReport":metrics,"pages":pages]
  }

  func roster() -> ObjectMap {
    var rows:[ObjectMap] = [["local":true,"host":"@local","selectionKey":"@local"]]
    if !drop { rows.append(row("msi",platform:"Windows",identity:replaced ? replacement : id,managed:true,stale:offline)) }
    rows.append(row("builder",platform:"Linux",identity:linux,managed:false))
    rows.append(row("archive",platform:"Windows",identity:nil,managed:false,stale:true))
    return ["dashboard":rows]
  }

  func query(_ args:[String]) throws -> ObjectMap {
    lock.lock()
    log.append(args)
    lock.unlock()
    if args.starts(with:["manage","list","--dashboard"]) {
      let selected = args.count == 6 && args[3] == "--selected" ? args[4] : nil
      precondition(args == ["manage","list","--dashboard"] + (selected.map { ["--selected",$0] } ?? []) + ["--json"])
      let rows = roster()["dashboard"] as! [ObjectMap]
      return ["dashboard":rows.map { row -> ObjectMap in
        if row["host"] as? String == selected { return row }
        return row.filter { !["pages","sharedReport"].contains($0.key) }
      }]
    }
    precondition(args.first == "manage" && args.last == "--json" && args[2] == "msi")
    precondition(Set(args).isDisjoint(with:["--apply","--scan","--start","--labels","--path","--refresh"]))
    if args[1] == "tools" {
      let tools = FleetToolQuery.Name.allCases.map { name -> ObjectMap in
        var tool = name.catalog
        tool["access"] = access
        if omitStorageRange && name == .storage { tool["range"] = false }
        if access == "authorized" { tool["expiresAt"] = now+600 }
        return tool
      }
      let actions = FleetChange.Operation.allCases.map { operation -> ObjectMap in
        ["name":operation.rawValue,"required":operation.scope.rawValue,"eligibleRole":true,
         "requiresPreview":true,"requiresAll":operation.requiresAll]
      }
      return ["host":"msi","machineID":replaced ? replacement:id,"tools":tools,"actions":actions,
              "controlRoute":!offline,"enrolled":true,"reason":offline ? "Cached reports only." : ""]
    }
    precondition(args[1] == "inspect")
    let options = try FleetControlCommand.Options(Array(args.dropFirst()))
    let query = try FleetToolQuery(options,now:now)
    let source = options.values["--source"] ?? ""
    precondition(["live","cached"].contains(source) && options.values["--expected-id"] == id)
    if access != "authorized" && source == "cached" || noCache && source == "cached" { throw FleetTools.cacheMiss }
    if denyLive && source == "live" { throw FleetOperator.denied }
    if failLive && source == "live" { throw EngineFailure("No connection.") }
    let sampled = source == "live" ? now : now-180
    let meta:ObjectMap = ["host":"msi","machineID":wrongResult ? replacement:id,"platform":"Windows",
        "version":"0.8.1","sampledAt":sampled,"freshUntil":sampled+151,"expiresAt":now+600,
        "source":source,"permission":query.permission.rawValue,"stale":source == "cached"]
    var report:ObjectMap = [:]
    if query.name == .storage { report = storage }
    else if query.name == .writers { report = storage["writerDetails"] as? ObjectMap ?? [:] }
    else if [.diskLive,.impactLive].contains(query.name) {
      report["sampleSeconds"] = 5
      report["cores"] = 8
      report["impact"] = ["cpuPct":11.3,"memoryBytes":3_400_000_000,"directWriteBps":800_000,
                          "childWriteBps":5_000_000,"writeBps":5_800_000,"diskWriteBps":9_000_000,
                          "readBps":3_200_000,"cpuSamples":2,"writeSamples":2,"linkedProcesses":2]
      report["rows"] = [["name":"codex","provider":"Codex","child":false,"writeBps":800_000,"cpuPct":3.1,
                         "memoryBytes":1_300_000_000,"readBps":1_000_000,"read":5_000_000,"written":4_000_000],
                        ["name":"rustc","provider":"Codex","child":true,"writeBps":5_000_000,"cpuPct":8.2,
                         "memoryBytes":2_100_000_000,"readBps":2_200_000,"read":11_000_000,"written":25_000_000]]
    }
    if query.name.titles.area == "Usage" { report = Self.usage(query.name,now:sampled) }
    report["tool"] = query.name.rawValue
    report["fleet"] = meta
    var display = FleetToolDisplay(query:query,result:report)
    report["display"] = display.render(stale:source == "cached",platform:"Windows")
    return report
  }

  func dashboard(_ page:DashboardPage, machine:String? = "msi") -> Store {
    let store = Store()
    var local = History().snapshot()
    let load = Load(t:now,seconds:5,cores:8,physical:16_000_000_000,systemCPU:23.0,swap:0,thermal:"Nominal",
                    cpu:62.4,memory:2_400_000_000,written:4_850_000,direct:3_000_000,children:1_850_000,
                    other:nil,visible:12,sampled:10)
    local.impact = Impact(load:load,rows:[],notes:[])
    store.data = local
    store.dashboardVisible = true
    store.machineQuery = query
    store.machines.replace(roster(),now:now)
    if let machine { store.chooseMachine(store.machines.rows.first { $0.host == machine }!.id) }
    store.navigate(page)
    return store
  }

  func windowsExample(_ original:ObjectMap) -> ObjectMap {
    var example = original
    example["ioKind"] = "transfer"
    example["comparable"] = false
    example["ioSource"] = "Windows process transfers"
    example["diskSource"] = "Windows physical disks"
    var summary = original["summary"] as? ObjectMap ?? [:]
    for name in ["matchedSeconds","matchedHostWriteBytes","matchedAIWriteBytes","otherWriteBytes","aiSharePct"] {
      summary[name] = NSNull()
    }
    summary["comparison"] = "transfer"
    example["summary"] = summary
    if var finding = original["writerFinding"] as? ObjectMap {
      finding["detail"] = "Claude started four compiler runs. Inspect the process chains behind these transfers."
      example["writerFinding"] = finding
    }
    if var detail = original["writerDetails"] as? ObjectMap,
       var rows = detail["rows"] as? [ObjectMap], rows.count == 2 {
      rows[1]["title"] = "Claude → msbuild → clang"
      rows[1]["chain"] = ["Claude","msbuild","clang"]
      detail["rows"] = rows
      detail["ioKind"] = "transfer"
      example["writerDetails"] = detail
    }
    if var devices = original["devices"] as? ObjectMap, var rows = devices["devices"] as? [ObjectMap], !rows.isEmpty {
      rows[0]["source"] = "Windows NVMe SMART"
      devices["devices"] = rows
      example["devices"] = devices
    }
    return example
  }
}

extension MachineDashboardPanels {
  @MainActor static func verify() throws {
    func settle(_ model:FleetToolModel) {
      let end = Date().addingTimeInterval(5)
      while !model.busy.isEmpty && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
      precondition(model.busy.isEmpty)
    }
    func open(_ host:DashboardMachine,store:Store,fixture:MachineDashboardPanels) -> FleetToolModel {
      let launch = FleetToolLaunch(host:host.host,page:store.page,machine:host)
      let model = FleetToolModel(launch,dashboard:store,query:fixture.query)
      model.start()
      settle(model)
      return model
    }
    let demo = MachineDashboardPanels()
    let store = demo.dashboard(.storage)
    let msi = store.machines.rows[0], builder = store.machines.rows[1], archive = store.machines.rows[2]
    precondition(store.machines.title == "msi" && !store.showingLocalPage && msi.managed)
    precondition(builder.host == "builder" && !builder.managed && builder.platform == "Linux")
    precondition(archive.status(at:demo.now) == "Stale" && archive.id.installation == nil)
    store.frozen = store.data
    store.inspector = Store()
    store.chooseMachine(builder.id)
    precondition(store.page == .storage && store.frozen == nil && store.inspector == nil)
    store.navigate(.performance)
    let search = MachineReportFind()
    search.attach(store)
    precondition(store.canFindSession)
    store.requestSessionSearch()
    precondition(search.requested && !store.findRequested && store.page == .performance)
    store.chooseMachine(msi.id)
    precondition(!store.canFindSession)
    let otherSearch = MachineReportFind()
    otherSearch.attach(store)
    search.detach(store)
    store.requestSessionSearch()
    precondition(otherSearch.requested && store.page == .performance)
    store.navigate(.storage)
    precondition(!store.canFindSession)
    store.chooseMachine(builder.id)
    let shared = builder.display(.storage)?["rows"] as? [ObjectMap] ?? []
    precondition(shared.contains { $0["title"] as? String == "Child tools" && $0["value"] as? String == "5.0 MB/s" })
    precondition(demo.requests.isEmpty)
    for page in DashboardPage.allCases where page.area != .fleet {
      store.navigate(page)
      store.chooseMachine(archive.id)
      precondition(!store.showingLocalPage && !store.loading && store.page == page)
      precondition(store.machines.active?.display(page) != nil)
      store.chooseMachine(msi.id)
      let model = open(msi,store:store,fixture:demo)
      let plan = msi.display(page)!
      let expected = plan["arguments"] as! [String]
      precondition(model.chosen?.id == plan["tool"] as? String)
      precondition(model.choices.allSatisfy {
        $0.area == page.area.title && ($0.page == page.title ||
          (page == .history && $0.page == "Analytics" && ["query","query costs"].contains($0.id)))
      })
      let args = ["manage","inspect","msi"] + expected + ["--expected-id",demo.id,"--source"]
      precondition(demo.requests.suffix(2).elementsEqual([args+["cached","--json"],args+["live","--json"]]))
      precondition(model.evidence?["source"] as? String == "live")
      precondition(model.evidence?["machineID"] as? String == demo.id)
      model.stop()
    }
    precondition(demo.live == FleetDashboard.primary.count && demo.live == 14)
    store.navigate(.liveIO)
    store.navigate(.machines)
    store.chooseMachine(builder.id)
    precondition(store.page == .liveIO && store.machines.active?.id == builder.id)
    store.chooseMachine(nil)
    precondition(store.showingLocalPage && store.page == .liveIO)
    store.navigate(.storage)
    store.chooseMachine(msi.id)
    demo.replaced = true
    let mismatch = open(msi,store:store,fixture:demo)
    precondition(mismatch.snapshot == nil && !mismatch.canContact && mismatch.machineID.isEmpty)
    store.machines.replace(demo.roster(),now:demo.now)
    precondition(store.machines.active == nil && !store.showingLocalPage && store.machines.selected == msi.id)
    demo.drop = true
    store.machines.replace(demo.roster(),now:demo.now)
    precondition(store.machines.active == nil && !store.machines.local && !store.showingLocalPage)
    store.chooseMachine(nil)
    precondition(store.showingLocalPage)
    let observed = MachineDashboardPanels()
    observed.access = "unknown"
    let dashboard = observed.dashboard(.storage)
    let chosen = dashboard.machines.active!
    let unknown = open(chosen,store:dashboard,fixture:observed)
    precondition(unknown.snapshot == nil && unknown.canContact && observed.live == 0)
    let expired = DashboardMachines.Consent(target:chosen.id,requested:observed.now-120)
    dashboard.machines.authorize(expired,now:observed.now)
    precondition(!unknown.automaticRead(at:observed.now))
    dashboard.machines.authorize(.init(target:chosen.id,requested:observed.now),now:observed.now)
    unknown.refreshReport()
    settle(unknown)
    precondition(observed.live == 1 && unknown.snapshot != nil)
    unknown.range("30d")
    settle(unknown)
    precondition(observed.live == 2 && unknown.selection.since == "30d")
    unknown.select(.init(tool:"finance"))
    precondition(unknown.selection.tool == "storage")
    dashboard.navigate(.performance)
    let resources = open(chosen,store:dashboard,fixture:observed)
    precondition(observed.live == 3)
    var single = resources.selection
    single.filters["--sample"] = ""
    resources.select(single)
    settle(resources)
    precondition(observed.live == 3 && resources.snapshot == nil)
    dashboard.chooseMachine(dashboard.machines.rows[1].id)
    precondition(dashboard.machines.consent == nil && unknown.activeMachine == nil)
    observed.access = "authorized"
    observed.offline = true
    let offline = observed.dashboard(.storage)
    let retained = open(offline.machines.active!,store:offline,fixture:observed)
    precondition(observed.live == 3 && retained.evidence?["source"] as? String == "cached")
    retained.tick(now:observed.now+601)
    precondition(retained.snapshot == nil)
    observed.offline = false
    observed.failLive = true
    let reconnect = observed.dashboard(.storage)
    let recovered = open(reconnect.machines.active!,store:reconnect,fixture:observed)
    precondition(observed.live == 4 && recovered.evidence?["source"] as? String == "cached")
    precondition(recovered.message.contains("No connection"))
    observed.failLive = false
    observed.wrongResult = true
    let wrong = open(reconnect.machines.active!,store:reconnect,fixture:observed)
    precondition(wrong.snapshot == nil && wrong.message.contains("did not match"))
    observed.wrongResult = false
    for access in ["denied","blocked","expired"] {
      observed.access = access
      let denied = observed.dashboard(.storage)
      let noRead = open(denied.machines.active!,store:denied,fixture:observed)
      precondition(observed.live == 4 && noRead.snapshot == nil && !noRead.automaticRead(at:observed.now))
    }
    // A verified refusal must survive a delayed catalog update and a filter
    // change, regardless of whether the previous selection had cached bytes.
    for (access,noCache) in [("authorized",false),("authorized",true),("unknown",true)] {
      let peer = MachineDashboardPanels()
      peer.access = access
      peer.noCache = noCache
      peer.denyLive = true
      let screen = peer.dashboard(.storage)
      let host = screen.machines.active!
      screen.machines.authorize(.init(target:host.id,requested:peer.now),now:peer.now)
      let rejected = open(host,store:screen,fixture:peer)
      precondition(peer.live == 1 && screen.machines.consent == nil && rejected.snapshot == nil)
      precondition(rejected.message == FleetOperator.denied.message && !rejected.automaticRead(at:peer.now))
      precondition(peer.requests.last == ["manage","tools","msi","--json"])
      rejected.range("30d")
      settle(rejected)
      precondition(peer.live == 1 && rejected.snapshot == nil)
    }
    let routes = MachineDashboardPanels()
    let screen = routes.dashboard(.storage)
    let report = open(screen.machines.active!,store:screen,fixture:routes)
    let first = report.selection
    var selected = first
    selected.since = "30d"
    report.select(selected,drill:true)
    settle(report)
    precondition(screen.previousReport === report && report.canExport)
    let savedRequest = routes.requests.suffix(2).first!
    routes.offline = true
    screen.machines.replace(routes.roster(),now:routes.now)
    report.refreshRoute()
    settle(report)
    precondition(report.selection == selected && report.path == [first] && !report.canContact)
    precondition(report.evidence?["source"] as? String == "cached" && routes.live == 2)
    precondition(routes.requests.suffix(2).elementsEqual([["manage","tools","msi","--json"],savedRequest]))
    routes.omitStorageRange = true
    report.refreshRoute()
    settle(report)
    precondition(report.snapshot == nil && routes.requests.last == ["manage","tools","msi","--json"])
    routes.omitStorageRange = false
    routes.offline = false
    screen.machines.replace(routes.roster(),now:routes.now)
    report.refreshRoute()
    settle(report)
    precondition(report.selection == selected && routes.live == 3)
    screen.goBack()
    settle(report)
    precondition(report.selection == first && screen.previousReport == nil && routes.live == 4)
    // Switching to Shared while a cache read is queued cancels its live
    // continuation. The next catalog read is a barrier on the same queue.
    report.range("30d")
    report.sharedOnly = true
    precondition(!report.canExport && report.snapshot == nil && !report.automaticRead(at:routes.now))
    report.refreshRoute()
    settle(report)
    precondition(report.sharedOnly && !report.canExport && routes.live == 4)
    report.sharedOnly = false
    report.select(selected,drill:true)
    settle(report)
    routes.replaced = true
    screen.machines.replace(routes.roster(),now:routes.now)
    report.refreshRoute()
    precondition(screen.previousReport == nil && report.selection.tool.isEmpty && report.path.isEmpty)
    precondition(report.snapshot == nil && report.machineID.isEmpty && routes.live == 5)
    let periodic = MachineDashboardPanels()
    let shown = periodic.dashboard(.liveIO)
    let current = shown.machines.active!
    let live = open(current,store:shown,fixture:periodic)
    live.showingResource = true
    live.refreshResourceIfDue(at:periodic.now+65)
    precondition(periodic.live == 1)
    shown.machines.authorize(.init(target:current.id,requested:periodic.now),now:periodic.now)
    live.refreshResourceIfDue(at:periodic.now+30)
    precondition(periodic.live == 1)
    live.refreshResourceIfDue(at:periodic.now+65)
    settle(live)
    precondition(periodic.live == 2)
    live.refreshResourceIfDue(at:periodic.now+70)
    precondition(periodic.live == 2)
    shown.dashboardVisible = false
    live.refreshResourceIfDue(at:periodic.now+130)
    precondition(periodic.live == 2)
    // Opening a menu needs only identities. A rapid second selection
    // must win even if the first asynchronous local read is in progress.
    let lean = MachineDashboardPanels()
    let switched = Store()
    switched.machineQuery = lean.query
    switched.dashboardVisible = true
    switched.machines.replace(try lean.query(["manage","list","--dashboard","--json"]),now:lean.now)
    precondition(switched.machines.rows.count == 3 && switched.machines.rows.allSatisfy { $0.pages.isEmpty })
    let pair = switched.machines.rows
    switched.chooseMachine(pair[0].id)
    switched.chooseMachine(pair[1].id)
    let deadline = Date().addingTimeInterval(5)
    while switched.machines.loading && Date() < deadline {
      RunLoop.main.run(until:Date().addingTimeInterval(0.01))
    }
    precondition(switched.machines.active?.id == pair[1].id)
    precondition(switched.machines.active?.pages.count == 14 && switched.machines.rows[0].pages.isEmpty)
    precondition(lean.requests.suffix(2).elementsEqual([
      ["manage","list","--dashboard","--selected","msi","--json"],
      ["manage","list","--dashboard","--selected","builder","--json"]]))
    print("PASS • Mac machine picker, 14 scoped routes, retained sections, shared reporters, grant review and identity changes")
  }
}

extension MachineDashboardPanels {
  /// Synthetic observations shaped like reporter projections, including
  /// measured zero, missing quotas and local requests without an API price.
  static func usage(_ name:FleetToolQuery.Name,now:Int) -> ObjectMap {
    let start = now-7*86_400
    let first = String(repeating:"1",count:32), second = String(repeating:"2",count:32)
    func series(_ key:String,_ input:Int,_ cached:Int,_ output:Int,_ count:Int,_ prior:Int) -> ObjectMap {
      let total = input+cached+output
      return ["key":key,"records":count,"known":count,"value":total,"total":total,
              "input":input,"cached":cached,"cacheKnown":count,"output":output,
              "previous":["value":prior,"state":"observed"] as ObjectMap,"delta":total-prior,"state":"observed"]
    }
    let overall = series("All",568_500,546_000,419_500,496,1_254_000)
    let providers = [series("Codex",310_000,250_000,152_400,214,589_700),
                     series("Claude",150_000,200_000,185_000,197,562_300),
                     series("Local AI",108_500,96_000,82_100,85,102_000)]
    switch name {
    case .analytics,.query:
      return ["from":start,"until":now,"overall":overall,"rows":providers,
              "comparison":["from":start-7*86_400,"until":start]]
    case .quotas:
      let windows:[ObjectMap] = [
        ["provider":"Codex","account":first,"minutes":300,"remainingPct":68.5,"usedPct":31.5,
         "state":"fresh","observed":now-25,"reset":now+5700,"last300CompleteMinutesTokens":126_300],
        ["provider":"Codex","account":first,"minutes":10_080,"remainingPct":41.2,"usedPct":58.8,
         "state":"fresh","observed":now-25,"reset":now+215_000],
        ["provider":"Claude","account":second,"minutes":300,"remainingPct":27,"usedPct":73,
         "state":"fresh","observed":now-45,"reset":now+1860,"last300CompleteMinutesTokens":82_100],
        ["provider":"Claude","account":second,"minutes":10_080,"state":"not reported"]
      ]
      return ["asOf":now,"windows":windows]
    case .history:
      let today = midnight(now)
      let data = [[96_000,50_000],[127_400,78_600],[63_000,32_000],[214_000,126_000],
                  [148_000,73_000],[210_000,147_000],[102_000,67_000]]
      let rows:[ObjectMap] = data.enumerated().map { index,counts in
        ["start":midnight(today,index-6),"counts":counts,"total":counts[0]+counts[1]]
      }
      return ["asOf":now,"keys":[first,second],"rows":Array(rows.reversed()),"sampleSource":"dashboard"]
    case .finance:
      let rows:[ObjectMap] = [
        ["key":"Codex","estimatedUSD":18.28,"pricedRecords":214,"unpricedRecords":0,"records":214,"total":712_400],
        ["key":"Claude","estimatedUSD":15.32,"pricedRecords":197,"unpricedRecords":0,"records":197,"total":535_000],
        ["key":"Local AI","estimatedUSD":NSNull(),"pricedRecords":0,"unpricedRecords":85,"records":85,"total":286_600]
      ]
      let calendar = Calendar(identifier:.gregorian)
      let firstDay = calendar.dateInterval(of:.month,for:dateAt(now))?.start ?? dateAt(start)
      let parts = calendar.dateComponents([.year,.month],from:firstDay)
      let month = String(format:"%04d-%02d",parts.year ?? 2000,parts.month ?? 1)
      let budget:ObjectMap = ["basis":"api","limitUSD":60,"usedUSD":33.60,"usedPct":56,"warnPct":80,"state":"below"]
      return ["from":stamp(firstDay),"until":now,"month":month,"rows":rows,
              "overall":["estimatedUSD":33.60,"pricedRecords":411,"unpricedRecords":85] as ObjectMap,
              "observed":["billedUSD":16.40,"entries":2] as ObjectMap,"subscriptions":["monthlyUSD":20],
              "local":["operatingUSD":5.76,"electricityUSD":3.26,"amortizationUSD":2.50],"budgets":[budget]]
    default: return [:]
    }
  }
}
