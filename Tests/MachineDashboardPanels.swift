import AppKit
import SwiftUI
import AgentMeterCore

/// An injected transport for the real dashboard and its offscreen previews.
/// These identities, rates and storage measurements are entirely synthetic.
final class MachineDashboardPanels {
  let now = epoch()
  let id = String(repeating:"a",count:32)
  let replacement = String(repeating:"b",count:32)
  let linux = String(repeating:"c",count:32)
  var access = "authorized"
  var supportsExplanation = true
  var wrongExplanation = false
  var wrongTimerScopes = false
  var includeTimers = false
  var supportsTimers = true
  var simulateDownloads = false
  var simulateToolStart = false
  var handoffState = "started"
  var quotaRefilled = false
  var quotaRevision:String { quotaRefilled ? "34b5" : "6e27" }
  var replaced = false
  var offline = false
  var noCache = false
  var wrongResult = false
  var drop = false
  var failLive = false
  var denyLive = false
  var omitStorageRange = false
  var emptyProcessScan:Bool?
  var includeService = false
  var includePower = false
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
                                  version:identity == nil ? "0.4.0":String(AM_VERSION),route:route,cached:true)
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
      metrics["aiCPUPercent"] = 18.6
      metrics["history"] = [[at-180,182,4_070_000_000,3_200_000,83],[at-120,241,5_180_000_000,5_000_000,112],
                             [at-60,326,6_720_000_000,6_100_000,175],[at,186,6_520_000_000,5_800_000,142]]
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
    metrics["physicalBytes"] = 16_000_000_000
    metrics["availableBytes"] = 6_720_000_000
    metrics["diskReadBytesPerSecond"] = 24_000_000
    metrics["freshUntil"] = at+151
    metrics["systemHistory"] = Self.systemHistory(at)
    if includePower {
      let loads = Self.powerLoads(at)
      var hour = PowerEnergy(from:at+1-3600,until:at+1)
      for load in loads { hour.add(load) }
      metrics["power"] = loads.last?.power?.json
      metrics["powerEnergy"] = hour.json
      metrics["powerHistory"] = loads.compactMap { MachineReport.powerPoint($0.power,at:$0.t) }
    }
    if let complete = emptyProcessScan {
      for key in ["aiCPUPercent","aiMemoryBytes","readBytesPerSecond","writeBytesPerSecond","runtimeMemoryBytes",
                  "directWriteBytesPerSecond","childWriteBytesPerSecond","history"] { metrics[key] = nil }
      for key in ["busy","jobs","workers","linked","measured"] { metrics[key] = 0 }
      metrics["noAIDetected"] = complete
      if includeService {
        metrics["services"] = [["id":"ollama.service","cpuPercent":4.1,"memoryBytes":2_800_000_000,
                                 "readBps":21_000,"writeBps":16_000] as ObjectMap]
      }
    }
    let waiting:ObjectMap = stale ? ["state":"stale","count":NSNull()] :
      ["state":"current","count":2,"observed":at,"validUntil":at+91,"oldestWaitSince":at-90,
       "summary":"Claude · 2 waiting · oldest 1m 42s"]
    var pages = ObjectMap()
    for name in FleetDashboard.primary {
      var page = preview.page(name,shared:metrics,subtitle:platform + " · " + alias)
      let query = FleetDashboard.query(name)
      page["tool"] = name.rawValue
      page["permission"] = name.permission.rawValue
      page["arguments"] = query.arguments
      page["automatic"] = recent && ["authorized","unknown"].contains(access)
      page["access"] = managed ? access : "blocked"
      if name == .agents { page["waiting"] = waiting }
      if name.titles.area == "Usage" { page["usage"] = MachineUsagePanel.shared(page:name.titles.page,report:metrics) }
      if [.agents,.tree,.impactLive,.diskLive].contains(name) {
        page["activity"] = FleetActivityPresentation.shared(name,report:metrics)
      }
      page["system"] = FleetSystemPresentation.shared(name,report:metrics)
      pages[name.titles.area + "/" + name.titles.page] = page
    }
    pages["Security & Privacy/Security & Privacy"] = ["tool":"doctor","arguments":["doctor"],"automatic":false] as ObjectMap
    var result:ObjectMap = ["host":alias,"label":alias,"platform":platform,"state":state,"timestamp":at,"connection":route,
            "detail":platform + " · " + FleetDashboard.source(route),"overview":preview.overview(metrics),
            "version":host.version ?? "","local":false,"machineID":identity as Any? ?? NSNull(),"selectionKey":key,
            "mode":managed ? "managed" : "report","enrolled":managed,"role":"operator","controlRoute":recent,
            "readRoute":recent,"sharedReport":metrics,"pages":pages,"waiting":waiting,"quotaRevision":quotaRevision]
    if includeTimers,identity != nil { result["timers"] = TimerSummary(Self.timerRows(at:at),now:at).json }
    return result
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
    if simulateToolStart,args.starts(with:["update","--start"]) {
      let remote = args.contains("--machine")
      let expected = ["update","--start","claude","--json"] + (remote ? ["--machine",id]:[])
      if args == expected { return toolReview(remote:remote) }
      guard args == expected + ["--review",String(repeating:"3",count:32),"--apply"] else {
        throw EngineFailure("Unexpected fixture handoff.")
      }
      return toolReview(remote:remote,state:handoffState)
    }
    if simulateDownloads,args.first == "update" {
      // Exercise the review controller without opening files or dispatching
      // any real package, handoff or removal request.
      guard let center = checks(remote:false)["updateCenter"] as? ObjectMap,
            var item = (center["history"] as? [ObjectMap])?.first,let key = item["id"] as? String,
            args.count >= 4,["--discard","--resume"].contains(args[1]),
            args == ["update",args[1],key,"--json"] + (args.last == "--apply" ? ["--apply"]:[]) else {
        throw EngineFailure("Unexpected simulated update request.")
      }
      let discard = args[1] == "--discard"
      item["state"] = args.last == "--apply" ? (discard ? "discarded":"verified"):"preview"
      item["operation"] = discard ? "discard":"resume"
      item["title"] = discard ? "Removed fixture":"Verified fixture"
      item["action"] = discard ? "Remove download":"Resume"
      return item
    }
    if args.first == "doctor" {
      var options = args.filter { !["--machine",id].contains($0) }
      if options.dropLast().last == "--monitor" {
        precondition(options.contains("--privacy") && UUID(uuidString:options.last!) != nil)
        options.removeLast(2)
      }
      let remote = args.contains("--machine")
      precondition(!remote || args.contains(id))
      precondition([["doctor","--json"],["doctor","--inspect","--json"],["doctor","--privacy","--json"],
                    ["doctor","--privacy","--inspect","--json"],["doctor","--json","--refresh"],
                    ["doctor","--json","--refresh","--tool","codex"]].contains(options))
      var reply = checks(remote:remote)
      if args.contains("--inspect"),!args.contains("--privacy") {
        reply["source"] = remote ? "live":"local"
        reply["asOf"] = epoch()
      }
      if args.contains("--privacy") {
        reply["privacy"] = Self.privacyReport(managed:remote,at:now)
        if remote { reply["privacyPermissions"] = FleetInspection.privacyScopes }
      }
      return reply
    }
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
        if !supportsExplanation && name == .quotas {
          tool["unavailableSwitches"] = ["--explain":FleetTools.explanationRequirement]
        }
        if !supportsTimers && name == .timers {
          tool["access"] = "blocked"
          tool["unsupportedReason"] = FleetTools.timerRequirement
          tool["description"] = FleetTools.timerRequirement
        }
        if omitStorageRange && name == .storage { tool["range"] = false }
        if access == "authorized" { tool["expiresAt"] = now+600 }
        return tool
      }
      let actions = FleetChange.Operation.allCases.map { operation -> ObjectMap in
        ["name":operation.rawValue,"required":operation.scope.rawValue,"eligibleRole":true,
         "requiresPreview":true,"requiresAll":operation.requiresAll]
      }
      return ["host":"msi","machineID":replaced ? replacement:id,"tools":tools,"actions":actions,
              "controlRoute":!offline,"enrolled":true,"reason":offline ? "Cached reports only." : "",
              "quotaRevision":quotaRevision]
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
    var meta:ObjectMap = ["host":"msi","machineID":wrongResult ? replacement:id,"platform":"Windows",
        "version":supportsExplanation ? String(AM_VERSION):"0.8.1","sampledAt":sampled,"freshUntil":sampled+151,"expiresAt":now+600,
        "source":source,"permission":query.permission.rawValue,"stale":source == "cached","quotaRevision":quotaRevision]
    var report:ObjectMap = [:]
    if query.name == .timers {
      let selected = query.selections?["--timer"]
      let rows = Self.timerRows(at:sampled).filter {
        (query.timerDetails || $0.watch == nil) && (selected == nil || selected == $0.id)
      }
      let offset = query.selections?["--offset"].flatMap(Int.init) ?? 0
      let payload:ObjectMap = ["asOf":sampled,"summary":TimerSummary(rows,now:sampled).json,"matches":rows.count,
          "rows":rows.dropFirst(offset).prefix(query.limit).map { $0.json(at:sampled) }]
      report = try FleetToolTimers.project(payload,query:query,at:sampled)
      FleetToolTimers.present(&report,query:query,at:now,stale:source == "cached")
      meta["freshUntil"] = FleetToolTimers.cutoff(report,until:sampled+91)
      meta["permissions"] = wrongTimerScopes ? ["timers"] : query.combinedScopes
    }
    else if query.name == .storage { report = storage }
    else if query.name == .writers { report = storage["writerDetails"] as? ObjectMap ?? [:] }
    else if [.diskLive,.impactLive].contains(query.name) {
      report["asOf"] = sampled
      if includePower { report["power"] = Self.powerLoads(sampled).last?.power?.json }
      report["sampleSeconds"] = 5
      report["cores"] = 8
      report["impact"] = ["cpuPct":11.3,"memoryBytes":3_400_000_000,"directWriteBps":800_000,
                          "childWriteBps":5_000_000,"writeBps":5_800_000,"diskWriteBps":9_000_000,
                          "readBps":3_200_000,"cpuSamples":2,"writeSamples":2,"linkedProcesses":2,
                          "systemCPUPercent":27.1,"availableBytes":6_720_000_000,"physicalBytes":16_000_000_000,
                          "diskReadBps":24_000_000]
      report["rows"] = [["name":"codex","provider":"Codex","child":false,"writeBps":800_000,"cpuPct":3.1,
                         "memoryBytes":1_300_000_000,"readBps":1_000_000,"read":5_000_000,"written":4_000_000],
                        ["name":"rustc","provider":"Codex","child":true,"writeBps":5_000_000,"cpuPct":8.2,
                         "memoryBytes":2_100_000_000,"readBps":2_200_000,"read":11_000_000,"written":25_000_000]]
      if let complete = emptyProcessScan {
        report["impact"] = ["systemCPUPercent":27.1,"availableBytes":6_720_000_000,
                            "physicalBytes":16_000_000_000,"diskReadBps":24_000_000,"diskWriteBps":9_000_000,
                            "linkedProcesses":0,"cpuSamples":0,"noAIDetected":complete] as ObjectMap
        report["rows"] = [ObjectMap]()
      }
    }
    if query.name.titles.area == "Usage" { report = Self.usage(query.name,now:sampled) }
    if query.name == .diagnose {
      report["asOf"] = sampled
      report["monitor"] = ["cpuPct":0.27,"memoryBytes":52_100_000,"writeBps":8800]
      report["readErrors"] = 0
      report["diagnostics"] = [["check":"High AI memory","severity":"warning"]]
      report["memoryBytes"] = 13_180_000_000
      report["linkedProcesses"] = 7
    }
    if query.name == .quotas {
      report["selections"] = wrongExplanation ? [:] : query.selections
      if quotaRefilled, var windows = report["windows"] as? [ObjectMap] {
        let refill = Sample(provider:0,minutes:300,used:0,reset:sampled+5700,time:sampled-25,profileKey:keys[0])
        windows[0]["usedPct"] = refill.used
        windows[0]["remainingPct"] = refill.leftPct
        windows[0]["pace"] = QuotaPace.estimate([refill],through:refill,at:sampled)?.json
        report["windows"] = windows
      }
      if let account = query.selections?["--account"], let windows = report["windows"] as? [ObjectMap] {
        report["windows"] = windows.filter { $0["account"] as? String == account }
      }
      if query.explainQuota, let account = query.selections?["--account"],
         let windows = report["windows"] as? [ObjectMap] {
        let span = query.by == "5h" ? 300:10080
        var focused = windows.filter { $0["account"] as? String == account && $0["minutes"] as? Int == span }
        for i in focused.indices { focused[i]["account"] = focused[i]["provider"] as? String == "Codex" ? "CX":"CC" }
        QuotaExplanation.attach(&focused,at:sampled,readings:QuotaReadings([0,1],now:sampled,latest:false,explaining:true))
        for i in focused.indices { focused[i]["account"] = account }
        report["windows"] = focused
      }
      FleetQuotaPace.present(&report,at:now,stale:source == "cached",freshUntil:sampled+151)
      FleetQuotaPace.plans(&report,at:now)
    }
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
    if includePower {
      local.trend = Self.powerLoads(now)
      local.impact = Impact(load:local.trend.last!,rows:[],notes:[])
    }
    if let complete = emptyProcessScan {
      local.trend = Self.systemHistory(now).map { point -> Load in
        var sample = Load(t:point[0],seconds:5,cores:8,physical:16_000_000_000,
                          systemCPU:Double(point[1])/10.0,swap:0,thermal:"Nominal",
                          direct:nil,children:nil,other:nil,visible:21,sampled:15)
        sample.diskRead = point[3]*5
        sample.diskWrite = point[4]*5
        sample.measuredCPU = 0
        sample.linked = 0
        sample.availableMemory = point[2]
        sample.processScopeComplete = complete
        return sample
      }
      local.impact = Impact(load:local.trend.last!,rows:[],notes:[])
    }
    store.data = local
    store.dashboardVisible = true
    store.machineQuery = query
    store.machines.replace(roster(),now:now)
    if let machine { store.chooseMachine(store.machines.rows.first { $0.host == machine }!.id) }
    store.navigate(page)
    return store
  }

  static func systemHistory(_ at:Int) -> [[Int]] {
    var result = [[Int]]()
    for index in 0..<22 {
      let cpu = [128,192,358,420,288,166,185,243,336,240,249,271][index%12]
      let available = 6_720_000_000 + (index%7)*42_000_000
      let reads = 24_000_000 + (index%3)*17_000_000
      result.append([at-(21-index)*60,cpu,available,reads,9_000_000+(index%5)*4_000_000])
    }
    result[21] = [at,271,6_720_000_000,24_000_000,9_000_000]
    return result
  }

  static func powerLoads(_ at:Int) -> [Load] {
    (0..<16).reversed().map { i -> Load in
      var load = Load(t:at-i*60,seconds:60,cores:8,physical:16_000_000_000,
        systemCPU:27.1,swap:0,thermal:"Nominal",cpu:90.4,memory:3_400_000_000,
        direct:48_000_000,children:300_000_000,other:nil,visible:21,sampled:15)
      load.linked = 2
      load.measuredCPU = 2
      load.availableMemory = 6_720_000_000
      load.read = 192_000_000
      load.written = 348_000_000
      load.diskRead = 1_440_000_000
      load.diskWrite = 540_000_000
      load.power = PowerSample(systemW:Double(41+(i*11)%13),source:.modeled,localW:8,clientW:2,
                               localChildW:1,clientChildW:2)
      return load
    }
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
  /// The selected instant lies 73 / 250 = 29.2% across the chart.
  /// Its readings land at one quarter and three quarters of the height.
  static func powerPin(_ now:Int) -> (panel:ObjectMap,time:Int) {
    var history = [[Int]]()
    var latest:PowerSample?
    let end = now-now%60
    for i in 0...25 where !(13...15).contains(i) {
      let at = end-1500+(i == 7 ? 438:i*60)
      let system = i == 0 ? 100 : i == 7 ? 75 : 48 + (i*17)%36
      let ai = i == 7 ? 25 : i == 25 ? 0 : 8 + (i*7)%24
      let sample = PowerSample(systemW:Double(system),source:.device,localW:Double(ai),clientW:0,
                               localChildW:0,clientChildW:0,systemSensor:.appleSMC)
      history.append(MachineReport.powerPoint(sample,at:at)!)
      latest = sample
    }
    return (PowerPresentation.current(latest!,at:end,seconds:10,history:history)!,end-1500+438)
  }

  @MainActor static func verifyPowerSelection(at now:Int) {
    let fixture = powerPin(now)
    let points = PerformancePoint.readings(fixture.panel["chart"] as? ObjectMap)
    let bucket = PlotBucket(fixture.panel["chart"] as? ObjectMap)
    precondition(bucket?.seconds == 60 && bucket?.origin == 0)
    let trace = PerformanceTrace(samples:points,color:palette[0],paired:true,selection:fixture.time,bucket:bucket)
    precondition(abs(trace.axis.fraction(7)-0.292) < 1e-9)
    precondition(trace.nearest(at:95.52,width:320) == fixture.time)
    precondition(trace.nearest(at:0,width:320) == points.first?.time && trace.nearest(at:320,width:320) == points.last?.time)
    precondition(trace.nearest(at:5+310*0.56,width:320) == nil)

    func render<V:View>(_ view:V,width:CGFloat = 320) -> NSBitmapImageRep {
      let renderer = ImageRenderer(content:view.frame(width:width,height:110).background(Color.black))
      renderer.scale = 2
      guard let image = renderer.cgImage else { preconditionFailure("Unable to draw the selected power sample") }
      return NSBitmapImageRep(cgImage:image)
    }
    func pixel(_ image:NSBitmapImageRep,_ x:Int,_ y:Int) -> NSColor {
      image.colorAt(x:x,y:y)!.usingColorSpace(.sRGB)!
    }
    // 5 pt margins leave a 620 px plot at 2x. The line and both marker
    // centers must be on pixel 10 + 620*0.292, never 310 pixels farther on.
    let image = render(trace)
    precondition(image.pixelsWide == 640 && image.pixelsHigh == 220)
    for y in [22,95,179] {
      precondition(pixel(image,191,y).redComponent > 0.5 && pixel(image,501,y).redComponent < 0.4)
    }
    let dots = [60,160].map { pixel(image,191,$0) }
    precondition(dots.contains { $0.blueComponent > 0.9 && $0.redComponent < 0.4 })
    precondition(dots.contains { $0.greenComponent > $0.blueComponent && $0.redComponent < 0.4 })
    for y in [60,160] {
      for x in [184,197] { precondition(pixel(image,x,y).redComponent > 0.6) }
    }
    let end = render(PerformanceTrace(samples:points,color:palette[0],paired:true,selection:points.last?.time))
    precondition([10,210].contains { pixel(end,636,$0).redComponent > 0.55 })
    let series = PlotSeries(points.map { ($0.time,$0.value) },bars:false,percent:false)
    let overlay = render(PlotSelection(series:series,pinned:7,cursor:7),width:315)
    precondition(pixel(overlay,186,100).redComponent > 0.5 && pixel(overlay,496,100).redComponent < 0.2)
    precondition(pixel(overlay,180,100).greenComponent > 0.1 && pixel(overlay,193,100).greenComponent > 0.1)
    precondition(pixel(overlay,174,100).greenComponent < 0.1 && pixel(overlay,198,100).greenComponent < 0.1)
    // Three readings occupy the first display column. Its high is 100
    // but the outgoing segment must start at the final reading, 8.
    let crowded = PlotSeries([(0,0),(1,100),(2,8),(3000,8)],bars:false,percent:false,
                             bucket:PlotBucket(["bucketOrigin":0,"bucketSeconds":3600]))
    let reduced = render(PlotSurface(series:crowded,color:.green),width:315)
    let stroke = (0..<reduced.pixelsHigh).filter { y in
      let c = pixel(reduced,315,y)
      return c.greenComponent > 0.45 && c.greenComponent > c.redComponent*1.2
    }
    // At 2×, 5 px margins and a 210 px plot put 8% at 198.2 px
    // from the top. NSBitmapImageRep can also expose a bottom origin.
    precondition(!stroke.isEmpty && stroke.allSatisfy { abs($0-198)<5 || abs($0-22)<5 })
    let bars = PerformanceTrace(samples:points,color:palette[0],paired:true,bars:true)
    for i in points.indices {
      let center = bars.axis.fraction(i), half = bars.axis.width(i)/2
      precondition(center-half >= -1e-9 && center+half <= 1+1e-9)
      precondition(bars.nearest(at:5+center*310,width:320) == points[i].time)
      if i > 0 { precondition(center-half >= bars.axis.fraction(i-1)+bars.axis.width(i-1)/2-1e-9) }
    }
    print("PASS • 2× power pin and markers at 29.2%, full edge dot, plot band, missed intervals and bar centers")
  }

  @MainActor static func verifyChartReadings() {
    let buckets = PlotBucket(["bucketOrigin":17,"bucketSeconds":60])
    let consecutive = PlotTimeAxis([17,136],bars:false,bucket:buckets) { $0 }
    precondition(consecutive.connected(0,1) && consecutive.nearest(0.5) != nil)
    let missed = PlotTimeAxis([76,137],bars:false,bucket:buckets) { $0 }
    precondition(!missed.connected(0,1) && missed.nearest(0.5) == nil)
    precondition(missed.nearest(0) == 0 && missed.nearest(1) == 1)
    let sparseBars = PlotTimeAxis([76,137],bars:true,bucket:buckets) { $0 }
    precondition(sparseBars.nearest(0.5) == nil)
    // The first bar is centered one second before its bucket ends.
    precondition(sparseBars.nearest(sparseBars.fraction(0)+0.4*sparseBars.width(0)) == 0)
    precondition(sparseBars.nearest(sparseBars.fraction(1)-0.38*sparseBars.width(1),barFill:0.78) == 1)
    precondition(ChartGeometry.height(nil,peak:10,extent:50) == nil)
    precondition(ChartGeometry.height(-1,peak:10,extent:50) == nil)
    precondition(ChartGeometry.height(0,peak:0,extent:50) == 0)
    precondition(ChartGeometry.height(0.125,peak:10,extent:50) == 0.625)
    precondition(ChartGeometry.height(50,peak:100,extent:50) == 25)
    precondition(ChartGeometry.heat(nil,peak:1) == nil && ChartGeometry.heat(0,peak:0) == 0.18)
    precondition(ChartGeometry.heat(0.25,peak:0.25) == 1)
    precondition(abs(ChartGeometry.heat(0.25,peak:1)!-0.59) < 1e-9)
    for i in 0..<24 {
      precondition(ChartGeometry.slot(CGFloat(i*10+5),width:240,count:24) == i)
    }
    precondition(ChartGeometry.slot(240,width:240,count:24) == 23)
    precondition(ChartGeometry.slot(0,width:0,count:24) == nil)
    precondition(ChartGeometry.slot(.nan,width:240,count:24) == nil)
    precondition(PlotBucket(["bucketOrigin":17,"bucketSeconds":0]) == nil)
    let uneven = PlotTimeAxis([1,11,21,31,41,51,101],bars:false) { $0 }
    precondition(uneven.labels == [0,6,5])
    let sparse = PlotTimeAxis([1,11,21,81,91,101],bars:false) { $0 }
    precondition(sparse.labels == [0,5] && sparse.nearest(0.5) == nil)
    let single = PlotTimeAxis([100],bars:false) { $0 }
    precondition(single.fraction(0) == 0.5 && single.labels == [0])
    let lab = Plot("Queue · ms",accent,[],"number")
    precondition(PlotSeries([(1,0.625)],bars:true,percent:false).high == 0.625)
    precondition(PlotSeries([(1,0)],bars:true,percent:false).high == 1)
    precondition(PlotSeries([(1,100.6)],bars:false,percent:true).high == 100.6)
    precondition(lab.label(0.625) == LabFormat.number(0.625) && lab.label(0.625) != "0")
    precondition(lab.label(0.001).hasPrefix("<") && lab.label(-1) == "Unknown")
    precondition(Plot("IO",accent,[],"B/s").label(0.5) == LabFormat.number(0.5,suffix:" B/s"))
    precondition(Plot("Wh",accent,[],"Wh").label(1500) == PowerPresentation.energy(1500))
    let store = Store()
    var period = Period()
    period.step = 60
    for time in [1_800_000_000,1_800_000_120] {
      period.add(Fact(time:time,source:0,model:"fixture",session:"CX-fixture",counts:Counts(fresh:10,output:2)))
    }
    let history = HistoryView(store:store)
    store.value = "Mean turn (ms)"
    precondition(history.plot(period).map(\.1) == [-1,-1,-1])
    store.value = "Total"
    precondition(history.plot(period).map(\.1) == [12,0,12])
    verifyChartCounterexamples(history,period.overall)
    print("PASS • Mac elapsed labels, occupied buckets, optional metrics, fractional lab values and rates")
  }

  @MainActor static func verifyChartCounterexamples(_ history:HistoryView,_ usage:Report.Values) {
    // Exact left edges, including 140/200 of 90 intervals, belong to
    // the later interval. Test only positions integral in logical pixels.
    var checked = 0
    for count in [7,24,30,48,60,90] {
      for width in 200..<1600 {
        for i in 1..<count where (i*width)%count == 0 {
          precondition(ChartGeometry.slot(CGFloat(i*width/count),width:CGFloat(width),count:count) == i)
          checked += 1
        }
      }
    }
    precondition(checked == 30_516)
    let hour = MachineHourCell.slot(CGPoint(x:185,y:50),size:CGSize(width:280,height:160))
    precondition(hour == 38)
    precondition(MachineHourCell.missing(38,days:["Mon","Tue","Wed","Thu","Fri","Sat","Sun"]) ==
                 "Tue 14:00  ·  No reading on this page")
    for (name,duration) in [("Asia/Kathmandu",3600),("Australia/Lord_Howe",1800)] {
      var cal = Calendar(identifier:.gregorian)
      cal.timeZone = TimeZone(identifier:name)!
      let day = stamp(cal.date(from:DateComponents(year:2026,month:10,day:4))!)
      let next = midnight(day,1,using:cal)
      let interval = ChartGeometry.usageInterval(next-1,step:3600,daily:false,using:cal)
      precondition(interval.lowerBound == next-duration && interval.upperBound == next)
      var p = Period(window:day..<(next+3600))
      p.hours = [interval.lowerBound:usage,next:usage]
      precondition(history.plot(p,using:cal).map(\.0) == [interval.lowerBound,next])
    }
    var samples = Array(powerLoads(1_800_000_000).suffix(3))
    samples[0].read = 1
    samples[0].seconds = 10
    samples[1].read = nil
    samples[2].read = 0
    let system = SystemView(store:history.store,d:History().snapshot(),disk:true)
    let data = system.series(samples,\.read)
    precondition(data.map(\.1) == [0.1,-1,0])
    let trace = PlotSeries(data,bars:false,percent:false,bucket:PlotBucket.minute)
    precondition(!trace.connected(0,1) && !trace.connected(1,2))
    precondition(ChartGeometry.rateLabel(1,10) == LabFormat.number(0.1,suffix:" B"))
    precondition(ChartGeometry.rate(8,nil) == nil && ChartGeometry.rate(8,0) == nil)
    precondition(ChartGeometry.writeShares(samples) == nil)
    samples[0].written = 60
    samples[0].direct = 45
    samples[0].children = 15
    samples[0].other = 40
    let parts = ChartGeometry.writeShares([samples[0]])!
    precondition(parts.direct == 0.45 && parts.child == 0.15 && parts.other == 0.4)
    precondition(ChartGeometry.writeShares(samples) == nil)
    var partial = samples[0], evidence = StorageEvidence()
    evidence.observed = 10
    partial.storage = evidence
    partial.seconds = 60
    precondition(system.series([partial],\.written).first?.1 == 6)
    precondition(ChartGeometry.writeShares([partial]) == nil)
    let limits = [0.0,0.49,1,99,99.99,100]
    precondition(limits.map { ChartGeometry.allowanceLabel($0) } == ["0%","<1%","1%","99%",">99%","100%"])
    let panel:ObjectMap = ["points":[["time":100,"value":40,"linked":41,"text":"Synthetic label"]]]
    let sanitized = PerformancePoint.readings(panel)
    precondition(sanitized.count == 1 && sanitized[0].value == 40 && sanitized[0].linked == nil)
    var maximum = 0.0, probes = 0
    for origin in [0,17,1_800_000_017] {
      for step in [60,61,300,720,5040,10080] {
        let grid = PlotBucket(["bucketOrigin":origin,"bucketSeconds":step])
        let points = (0..<120).compactMap { i -> Int? in
          if i%7 == 3 { return nil }
          return origin+step*i+(19*i+5)%step
        }
        for bars in [false,true] {
          let axis = PlotTimeAxis(points,bars:bars,bucket:grid) { $0 }
          for width in [100.0,219,288.5,341,578,932.5,1256,2880] {
            for i in points.indices {
              let ratio = axis.fraction(i)
              let x = 5+(width-10)*ratio
              let inverse = (x-5)/(width-10)
              maximum = max(maximum,abs(axis.start+inverse*axis.span-Double(points[i])))
              precondition(axis.nearest(inverse) == i)
              if bars,i>0 { precondition(axis.fraction(i-1)+axis.width(i-1)/2 <= ratio-axis.width(i)/2+1e-9) }
              probes += 1
            }
          }
        }
      }
    }
    precondition(probes == 29_664 && maximum < 1e-6)
    print("PASS • \(checked) exact slot boundaries and \(probes) time round trips, maximum error \(maximum) s")
  }

  @MainActor static func verifyPowerLabels(live:ObjectMap,period:ObjectMap,gap:ObjectMap) {
    // The live reading and the timestamped energy supplement have independent
    // evidence. A new sensor reading must not relabel the entire prior hour.
    var sample = PowerSample(systemW:41,source:.device,localW:8,clientW:2,
                             localChildW:1,clientChildW:2,systemSensor:.appleSMC)
    let sensor = PowerPresentation.current(sample,at:1_800_000_000,seconds:10)!
    var hour:ObjectMap = ["energyLabel":"Last hour · mixed","energy":"12.6 Wh"]
    let combined = MachinePowerSummary(power:sensor,sharedPower:hour).figures
    precondition(combined.count == 3 && combined[0].label == "System sensor" && combined[0].value == "41 W")
    precondition(combined[1].label.hasPrefix("AI estimate · ") && combined[1].value == "13 W")
    precondition(combined[2].label == "Shared · Last hour · mixed" && combined[2].value == "12.6 Wh")
    precondition(MachinePowerSummary(power:gap,sharedPower:hour).figures.isEmpty)
    sample.systemSensor = nil
    sample.source = .battery
    var battery = PowerPresentation.current(sample,at:1_800_000_000,seconds:10)!
    battery["energy"] = "4 Wh"
    battery["energyLabel"] = "Last hour · sensor"
    let current = MachinePowerSummary(power:battery,sharedPower:hour).figures
    precondition(current.first?.label == "Battery draw" && current.last?.label == "Last hour · sensor")
    precondition(current.last?.value == "4 Wh")
    var history = period
    history["systemLabel"] = "Mixed sources"
    history["aiLabel"] = "AI estimate"
    let archive = MachinePowerSummary(power:history,historical:true).figures
    precondition(archive[0].label == "Mixed sources" && archive[0].value == period["energy"] as? String)
    precondition(archive[1].label.hasPrefix("AI estimate") && archive[1].value.hasSuffix(" Wh"))
    precondition(archive[2].label == "Power" && archive[2].value == period["watts"] as? String)
    let legacy = live.filter { !["systemLabel","aiLabel","energyLabel"].contains($0.key) }
    hour["energyLabel"] = nil
    let old = MachinePowerSummary(power:legacy,sharedPower:hour).figures
    precondition(old[0].label == "System" && old[1].label.hasPrefix("AI share") && old[2].label == "Shared energy")
    print("PASS • Mac system sensor, estimated AI, battery, mixed history, older reports and unpaired readings")
  }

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
    verifyAllowances(at:demo.now)
    verifyFinanceAmounts(at:demo.now)
    try verifyDayHistory(demo)
    try verifyWatchdogs()
    verifyDeveloperChecks()
    verifyUpdateCenter()
    verifyToolStart()
    verifyUpdateActions()
    try verifyUpdatePreferences(demo)
    let account = String(repeating:"1",count:32)
    let quotaDemo = MachineDashboardPanels()
    let quotaStore = quotaDemo.dashboard(.quotas)
    let quotaModel = open(quotaStore.machines.active!,store:quotaStore,fixture:quotaDemo)
    let ticket = quotaModel.generation
    precondition(quotaModel.canExplainQuota && !quotaDemo.requests.contains { $0.contains("--explain") })
    quotaModel.reviewQuotaChange(demo.id,minutes:300,generation:ticket)
    precondition(quotaModel.review == nil)
    quotaModel.reviewQuotaChange(account,minutes:300,generation:ticket)
    precondition(quotaModel.review?.arguments.contains("--explain") == true)
    quotaModel.review = nil
    precondition(quotaModel.snapshot != nil && quotaModel.path.isEmpty && quotaDemo.live == 1)
    quotaModel.reviewQuotaChange(account,minutes:300,generation:ticket)
    quotaModel.confirm(quotaModel.review!)
    settle(quotaModel)
    precondition(quotaDemo.live == 2 && quotaModel.path.count == 1 && !quotaModel.automaticRead(at:quotaDemo.now))
    let explained = quotaModel.snapshot?["windows"] as? [ObjectMap] ?? []
    precondition(explained.count == 1 && explained[0]["account"] as? String == account)
    precondition(explained[0]["explanationDisplay"] is ObjectMap && explained[0]["planGuidance"] is ObjectMap)
    quotaModel.goBack()
    settle(quotaModel)
    quotaModel.reviewQuotaChange(account,minutes:10080,generation:ticket)
    precondition(quotaModel.review == nil)
    quotaModel.reviewQuotaChange(account,minutes:10080,generation:quotaModel.generation)
    precondition(quotaModel.review?.arguments.contains("7d") == true)
    quotaDemo.wrongExplanation = true
    quotaModel.confirm(quotaModel.review!)
    settle(quotaModel)
    precondition(quotaModel.snapshot == nil && quotaModel.message.contains("explanation"))
    quotaDemo.wrongExplanation = false
    quotaDemo.supportsExplanation = false
    let legacy = open(quotaStore.machines.active!,store:quotaStore,fixture:quotaDemo)
    precondition(!legacy.canExplainQuota && legacy.snapshot != nil)
    let renewal = MachineDashboardPanels()
    let renewalStore = renewal.dashboard(.quotas)
    let renewalModel = open(renewalStore.machines.active!,store:renewalStore,fixture:renewal)
    renewalModel.reviewQuotaChange(account,minutes:300,generation:renewalModel.generation)
    renewalModel.confirm(renewalModel.review!)
    settle(renewalModel)
    let originalRequests = renewal.requests.count
    renewalModel.quotaChanged(renewal.quotaRevision)
    precondition(renewal.requests.count == originalRequests)
    renewal.quotaRefilled = true
    renewalStore.machines.replace(renewal.roster(),now:renewal.now)
    let updatedHost = renewalStore.machines.active!
    renewalModel.quotaChanged(updatedHost.quotaRevision,observedAt:updatedHost.timestamp)
    precondition(renewalModel.snapshot == nil && renewalModel.selection.filters["--explain"] == nil)
    settle(renewalModel)
    let renewed = (renewalModel.snapshot?["windows"] as? [ObjectMap])!.first!
    precondition(renewed["remainingPct"] as? Double == 100 && renewed["explanationDisplay"] == nil)
    precondition(PlanPaceText.reported(renewed,at:renewal.now)?.state == "insufficient")
    precondition(renewal.requests.dropFirst(originalRequests).allSatisfy { !$0.contains("--explain") })
    print("PASS • managed early refill replaces the forecast without replaying the explanation")
    print("PASS • explicit account explanation, cancellation, changed report, wrong response and older reporter")
    let store = demo.dashboard(.storage)
    verifyReporterSetup(store.data!.impact!,at:demo.now)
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
      if page == .security {
        let plan = msi.display(page)!
        precondition(plan["tool"] as? String == "doctor" && plan["automatic"] as? Bool == false)
        precondition(DeveloperCheckTarget(store)?.machine == msi.id)
        continue
      }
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
    let powerLoads = Self.powerLoads(demo.now)
    let energy = PowerPresentation.history(powerLoads,from:demo.now+1-3600,until:demo.now+1)!
    precondition((energy["energy"] as? String)?.hasSuffix(" Wh") == true)
    precondition((energy["chart"] as? ObjectMap)?["style"] as? String == "W")
    precondition((energy["rows"] as? [ObjectMap])?.contains { $0["title"] as? String == "Other system" } == true)
    precondition(PowerPresentation.history([],from:demo.now-3600,until:demo.now) == nil)
    let instantaneous = PowerPresentation.local(powerLoads.last!,now:demo.now)!
    precondition(instantaneous["watts"] as? String == "41 W" && instantaneous["local"] as? String == "9 W")
    var baseline = powerLoads.last!
    baseline.seconds = 0
    baseline.power = nil
    let gap = PowerPresentation.local(baseline,now:demo.now)!
    precondition((gap["source"] as? String)?.contains(PowerPresentation.pairingNote) == true)
    precondition(gap["watts"] == nil && gap["energy"] == nil && gap["chart"] == nil)
    precondition(gap["local"] as? String == "—")
    verifyPowerLabels(live:instantaneous,period:energy,gap:gap)
    verifyPowerSelection(at:demo.now)
    verifyChartReadings()
    precondition(Plot("Power",accent,[],"W").label(41) == "41 W")
    let powered = MachineDashboardPanels()
    powered.includePower = true
    let powerStore = powered.dashboard(.performance)
    let installed = powerStore.machines.active!
    let localPanel = FleetActivityPresentation.local(powerStore.data!.impact!,platform:"macOS",disk:false,
                                                     at:powered.now,history:powerStore.data!.trend)!
    let powerModel = open(installed,store:powerStore,fixture:powered)
    let managedPanel = (powerModel.snapshot?["display"] as? ObjectMap)?["activity"] as? ObjectMap
    let sharedPanel = powerStore.machines.rows[1].display(.performance)?["activity"] as? ObjectMap
    for panel in [localPanel,managedPanel,sharedPanel] {
      let reading = panel?["power"] as? ObjectMap
      precondition(reading?["watts"] as? String == "41 W")
      precondition((reading?["rows"] as? [ObjectMap])?.contains { $0["value"] as? String == "28 W" } == true)
      let figures = MachinePowerSummary(power:reading!).figures
      precondition(figures[0].label == "System estimate" && figures[1].label.hasPrefix("AI estimate"))
    }
    for panel in [localPanel,sharedPanel] {
      let reading = panel?["power"] as? ObjectMap
      precondition(reading?["energy"] as? String == energy["energy"] as? String)
      precondition(((reading?["chart"] as? ObjectMap)?["points"] as? [ObjectMap])?.count == 16)
    }
    var selectedPower = installed.decorate(powerModel.snapshot!,page:.performance)
    let supplement = MachineResourcePlots.source(managedPanel!,report:selectedPower,now:powered.now)
    precondition((supplement["sharedEnergy"] as? String)?.contains("Shared energy") == true)
    precondition(MachineResourcePlots.source(managedPanel!,report:selectedPower,now:powered.now+91).isEmpty)
    selectedPower["summaryMachineID"] = powered.replacement
    precondition(MachineResourcePlots.source(managedPanel!,report:selectedPower,now:powered.now).isEmpty)
    powerModel.stop()
    let securityFixture = MachineDashboardPanels()
    let securityPage = securityFixture.dashboard(.machines,machine:nil)
    let selectedReporter = securityPage.machines.rows[1].id
    securityPage.showSecurity(on:selectedReporter)
    precondition(securityPage.page == .security && securityPage.machines.active?.id == selectedReporter)
    precondition(securityFixture.requests.isEmpty && securityPage.machines.consent == nil)
    securityPage.navigate(.machines)
    securityPage.showSecurity(on:nil)
    precondition(securityPage.page == .security && securityPage.machines.local && securityFixture.requests.isEmpty)
    let waits = MachineDashboardPanels()
    let waiting = waits.dashboard(.machines,machine:nil)
    let observer = waiting.machines.rows[1]
    waiting.showWaiting(on:observer.id,now:waits.now+100)
    precondition(waiting.page == .machines)
    waiting.showWaiting(on:observer.id,now:waits.now)
    precondition(waiting.page == .agents && waiting.machines.active?.id == observer.id && waits.requests.isEmpty)
    precondition(DashboardWait(observer.display(.agents)?["waiting"])?.count == 2)
    waiting.navigate(.machines)
    let remote = waiting.machines.rows[0]
    waiting.showWaiting(on:remote.id,now:waits.now)
    let decisions = open(remote,store:waiting,fixture:waits)
    let args = ["manage","inspect","msi","agents","--by","waiting","--details","--expected-id",waits.id]
    precondition(waits.requests.last == args + ["--source","live","--json"])
    precondition(decisions.selection.group == "waiting" && waiting.page == .agents)
    decisions.stop()
    waiting.navigate(.performance)
    precondition(waiting.machines.waitingTarget == nil)
    waiting.navigate(.machines)
    waiting.machines.localWaiting = remote.waiting
    waiting.showWaiting(on:nil,now:waits.now)
    precondition(waiting.showingLocalPage && waiting.page == .agents && waiting.agentView == "waiting")
    for complete in [true,false] {
      let hostOnly = MachineDashboardPanels()
      hostOnly.emptyProcessScan = complete
      for section in [DashboardPage.performance,.liveIO] {
        let screen = hostOnly.dashboard(section)
        let host = screen.machines.active!
        let model = open(host,store:screen,fixture:hostOnly)
        let report = host.decorate(model.snapshot!,page:section)
        let scoped = (report["display"] as! ObjectMap)["activity"] as! ObjectMap
        let shared = screen.machines.rows[1].display(section)!["activity"] as! ObjectMap
        let local = FleetActivityPresentation.local(screen.data!.impact!,platform:"macOS",disk:section == .liveIO,
                                                   at:hostOnly.now,history:screen.data!.trend)!
        for panel in [local,shared,scoped] {
          let cards = panel["metrics"] as! [ObjectMap]
          precondition(cards.filter { $0["scope"] as? String == "host" }.count == 4)
          let ai = cards.filter { $0["scope"] as? String == "ai" }
          precondition(ai.count == 4 && ai.allSatisfy { ($0["value"] as? String == "—") != complete })
          precondition((panel["attribution"] as? String)?.hasPrefix("No AI detected") == complete)
        }
        let history = MachineResourcePlots.source(scoped,report:report,now:hostOnly.now)
        let hostPlots = (history["charts"] as! [ObjectMap]).filter { $0["scope"] as? String == "host" }
        precondition(hostPlots.count == 4 && hostPlots.allSatisfy { ($0["points"] as? [ObjectMap])?.count == 22 })
        precondition(MachineResourcePlots.source(scoped,report:report,now:hostOnly.now+151).isEmpty)
        var old = scoped
        old["historical"] = true
        precondition(MachineResourcePlots.source(old,report:report,now:hostOnly.now).isEmpty)
        model.stop()
      }
    }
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
    precondition(switched.machines.active?.pages.count == 15 && switched.machines.rows[0].pages.isEmpty)
    precondition(lean.requests.suffix(2).elementsEqual([
      ["manage","list","--dashboard","--selected","msi","--json"],
      ["manage","list","--dashboard","--selected","builder","--json"]]))
    print("PASS • Mac machine picker, 14 scoped routes, retained sections, shared reporters, grant review and identity changes")
  }
}

extension MachineDashboardPanels {
  func toolReview(remote:Bool,state:String = "preview") -> ObjectMap {
    let receipt = ToolUpdateCommand.Receipt(id:String(repeating:"3",count:32),tool:"claude",installed:"2.1.12",
      method:"claude-update",revision:"",issued:now,state:.init(rawValue:state)!)
    var result = ToolUpdateCommand.render(receipt,host:remote ? "msi":"This computer",
                                         machine:remote ? id:nil,expires:now+60)
    result["retryAt"] = nil // Exercise compatible receipts without a retry timestamp.
    return result
  }

  func checks(remote:Bool) -> ObjectMap {
    var next = ReleaseVersion.components(String(AM_VERSION)) ?? [0,9,0]
    next[next.count-1] += 1
    let version = next.map(String.init).joined(separator:".")
    let asset = AppUpdate.asset(version:version,cli:false)!
    let system = remote ?
      DeveloperSystem(platform:"Windows",architecture:"x86_64",release:"10.0",build:"26100",
        drivers:[.init(kind:"nvidia",version:"32.0.15.7283")],cuda:"12.4") :
      DeveloperSystem(platform:"macOS",architecture:"arm64",release:"26.1",build:"25B78",metalPlugin:true)
    let payload:ObjectMap = ["platform":system.platform,"version":String(AM_VERSION),"asOf":now-12,"system":system.json,
      "tools":["claude":"2.1.12","codex":"0.89.0","ollama":"0.12.1"],
      "counters":["observed":now-18,"diskCapacity":1_000_000_000_000,"diskAvailable":87_000_000_000,
                  "physicalBytes":32_000_000_000,"availableBytes":19_600_000_000]]
    let versions = ["agentmeter":version,"claude":simulateToolStart ? "2.1.13":"2.1.12","codex":"0.90.0","ollama":"0.12.1"]
    let release = ReleaseCatalog(asOf:now-180,versions:versions,assets:[asset:String(repeating:"7",count:64)])
    let scope = remote ? "cached":"local"
    var result:ObjectMap = ["doctor":payload,"asOf":now-12,"source":scope]
    if remote {
      result["host"] = "msi"
      result["machineID"] = id
      result["expiresAt"] = now+600
      result["freshUntil"] = now+120
    }
    let context = UpdateCenter.Context(result,catalog:release,now:now)
    var center = StorageDevices.$offline.withValue(true) { context.render(now:now) }
    if simulateToolStart,var entries = center["items"] as? [ObjectMap],
       let i = entries.firstIndex(where:{ $0["id"] as? String == "claude" }) {
      entries[i]["canStart"] = true
      entries[i]["startLabel"] = remote ? "Push update…":"Update…"
      entries[i]["startHint"] = "Review the built-in updater for Claude Code."
      center["items"] = entries
    }
    var display = DeveloperDiagnostics.render(payload,now:now,catalog:versions)
    DeveloperDiagnostics.decorate(&display,center:&center,raw:payload,scope:scope,historical:false,at:now)
    result["display"] = display
    result["update"] = context.review
    let saved:ObjectMap = ["id":"00112233-4455-6677-8899-AABBCCDDEEFF","title":"AgentMeter \(version)",
      "detail":"Verified download. Review the file before continuing.","version":version,"asset":asset,
      "sha256":String(repeating:"7",count:64),"at":now-150,"state":"verified","canResume":true,"canDiscard":true]
    if !remote {
      center["history"] = [saved]
      var older = toolReview(remote:false,state:"started")
      older["id"] = String(repeating:"5",count:32)
      center["toolHistory"] = [older]
    }
    result["updateCenter"] = center
    result["privacy"] = Self.privacyReport(managed:remote,detailed:false,at:now)
    return result
  }

  static func verifyDeveloperChecks() {
    let demo = MachineDashboardPanels()
    let screen = demo.dashboard(.diagnostics,machine:nil)
    let local = DeveloperCheckTarget(screen)!
    precondition(local.arguments(refresh:false) == ["doctor","--json"])
    let raw = demo.checks(remote:false)
    let panel = DeveloperCheckReport(raw,target:local,at:demo.now)!
    precondition(panel.sections.contains("AI tools") && panel.rows.contains { $0.state == "update" })
    precondition(panel.rows.contains { $0.section == "Drivers" && $0.title == "Metal" })
    let offer = panel.update!
    precondition(offer.arguments(on:local) == ["update","--version",offer.version,"--sha256",offer.digest,"--apply","--json"])
    precondition(!offer.matches(["state":"verified","version":offer.version,"asset":offer.asset]))
    var invalid = raw["update"] as! ObjectMap
    invalid["sha256"] = "invalid"
    precondition(DeveloperUpdate(invalid,target:local) == nil)
    screen.chooseMachine(screen.machines.rows[0].id)
    let target = DeveloperCheckTarget(screen)!
    precondition(target != local && offer.arguments(on:target) == nil)
    precondition(target.arguments(refresh:true) == ["doctor","--json","--refresh","--machine",demo.id])
    precondition(DeveloperCheckReport(raw,target:target,at:demo.now) == nil)
    var receipt = demo.checks(remote:true)
    receipt["update"] = raw["update"]
    let verified = DeveloperCheckReport(receipt,target:target,at:demo.now)!
    precondition(verified.update == nil && verified.expiresAt == demo.now+600)
    precondition(verified.rows.contains { $0.section == "Drivers" && $0.value == "32.0.15.7283" })
    precondition(!verified.rows.contains { $0.title == "Metal" })
    precondition(DeveloperCheckReport(receipt,target:target,at:demo.now+600) == nil)
    let renamed = receipt.merging(["host":"alternate"]) { _,value in value }
    precondition(DeveloperCheckReport(renamed,target:target,at:demo.now) != nil)
    precondition(DeveloperCheckReport(receipt.filter { $0.key != "expiresAt" },target:target,at:demo.now) == nil)
    var grant:ObjectMap = ["host":"msi","machineID":demo.id,"enrolled":true,
      "tools":[["permission":"insights","access":"authorized","expiresAt":demo.now+600] as ObjectMap]]
    precondition(target.authorized(grant,through:demo.now+600))
    grant["tools"] = []
    precondition(!target.authorized(grant,through:demo.now+600))
    receipt["machineID"] = demo.replacement
    precondition(DeveloperCheckReport(receipt,target:target,at:demo.now) == nil)
    screen.chooseMachine(screen.machines.rows[2].id)
    let legacy = DeveloperCheckTarget(screen)!
    precondition(legacy.arguments(refresh:false) == ["doctor","--json","--machine","archive"])
    var shared = receipt.filter { !["expiresAt","machineID"].contains($0.key) }
    shared["source"] = "shared"
    precondition(DeveloperCheckReport(shared,target:legacy,at:demo.now) == nil)
    screen.navigate(.agents)
    precondition(DeveloperCheckTarget(screen) == nil && demo.requests.isEmpty)
    print("PASS • Developer checks bind the host, reject expired or revoked access and keep updates local")
  }

  @MainActor static func verifyToolStart() {
    for remote in [false,true] {
      let fixture = MachineDashboardPanels()
      fixture.simulateToolStart = true
      fixture.handoffState = remote ? "uncertain":"started"
      let store = fixture.dashboard(.diagnostics,machine:remote ? "msi":nil)
      store.openDiagnostics(.updates)
      let target = DeveloperCheckTarget(store)!
      let checks = DiagnosticsModel(store:store,target:target)
      func settle() {
        let end = Date().addingTimeInterval(4)
        while checks.busy && Date() < end { RunLoop.main.run(until:Date(timeIntervalSinceNow:0.01)) }
        precondition(!checks.busy && checks.error.isEmpty)
      }
      checks.start()
      settle()
      let report = checks.report!
      let tool = report.center!.tools.first { $0.id == "claude" }!
      precondition(checks.canStart(tool) && !checks.canStart(report.center!.app!))
      let args = ["update","--start","claude","--json"] + (remote ? ["--machine",fixture.id]:[])
      precondition(target.updateTool(tool) == args)
      let parsed = try! ToolUpdateCommand.Options(Array(args.dropFirst()))
      precondition(parsed.tool == "claude" && parsed.machine == target.machine?.installation && parsed.review == nil)
      for (key,version) in [("grok","Unknown"),("agy","Unknown"),("codex","123456.210.403")] {
        let additional = UpdateSource(["id":key,"name":key,"state":"unchecked","status":"Review",
          "detected":true,"installed":version,"canStart":true,"startLabel":"Update…"])!
        precondition(target.updateTool(additional)?[2] == key)
      }
      let blocked = UpdateSource(["id":"claude","name":"Claude Code","state":"unknown","status":"Review",
        "detected":false,"installed":"2.1.12","canStart":true,"startLabel":"Update…"])!
      precondition(target.updateTool(blocked) == nil)
      var installer:ObjectMap = ["id":"ollama","name":"Ollama","state":"available","status":"Review",
        "detected":true,"guideLabel":"Get installer…","guideURL":UpdateCenter.guideURL("ollama")!]
      precondition(UpdateSource(installer)?.guideOnRow == true)
      installer["state"] = "current"
      precondition(UpdateSource(installer)?.guideOnRow == false)
      let data = fixture.toolReview(remote:remote)
      for (key,value) in ["host":"other","machineID":fixture.replacement,"tool":"codex","method":"other",
                          "installed":"1.2.3","expiresAt":fixture.now,"id":"invalid","state":"started"] as ObjectMap {
        var invalid = data
        invalid[key] = value
        precondition(ToolUpdateReview(invalid,target:target,report:report,item:tool,at:fixture.now) == nil)
      }
      checks.prepareStart(tool)
      settle()
      let expired = checks.review!
      precondition(fixture.requests.last == args && expired.expires == fixture.now+60)
      checks.tick(at:expired.expires)
      precondition(checks.review == nil && !fixture.requests.contains(where:{ $0.contains("--apply") }))
      checks.prepareStart(tool)
      settle()
      let review = checks.review!
      guard case .start(let start) = review.action else { preconditionFailure("Expected a tool review") }
      precondition(start.arguments(on:target,report:report,at:expired.expires) == nil)
      var altered = fixture.toolReview(remote:remote,state:"started")
      altered["method"] = "other"
      precondition(!start.matches(altered))
      checks.confirm(review)
      settle()
      let applied = args + ["--review",start.id,"--apply"]
      precondition((try! ToolUpdateCommand.Options(Array(applied.dropFirst()))).review == start.id)
      precondition(fixture.requests.contains(applied) && !checks.canStart(tool))
      precondition(checks.toolResults[tool.id]?.stage == (remote ? .uncertain:.requested))
      checks.confirm(review)
      precondition(fixture.requests.filter { $0 == applied }.count == 1)
      checks.recheck()
      if remote { checks.confirm(checks.review!) }
      settle()
      precondition(checks.toolResults[tool.id]?.stage == .observed && checks.canStart(tool))
      if remote {
        checks.prepareStart(tool)
        settle()
        let changed = checks.review!
        store.chooseMachine(nil)
        checks.confirm(changed)
        precondition(fixture.requests.filter { $0 == applied }.count == 1)
      }
      checks.stop()
    }
    print("PASS • local and selected update starts, changed identity, timeout, one-use approval and uncertain result")
  }

  @MainActor static func verifyUpdateActions() {
    for remote in [false,true] {
      let fixture = MachineDashboardPanels()
      let store = fixture.dashboard(.diagnostics,machine:remote ? "msi":nil)
      store.openDiagnostics(.updates)
      let target = DeveloperCheckTarget(store)!
      let host = remote ? "msi":"This computer"
      let tool = remote ? "agy":"grok"
      var installed = "1.2.3", opened = [URL](), starts = [[String]]()
      var refused = true, cached = remote, retryExpired = false
      let deadline = fixture.now + 45
      let failure = "The installed updater declined this request."
      let key = String(repeating:"4",count:32)
      let expected = ["update","--start",tool,"--json"] + (remote ? ["--machine",fixture.id]:[])
      store.machineQuery = { args in
        if args.first == "update" {
          starts.append(args)
          let apply = args.contains("--apply")
          precondition(args == expected + (apply ? ["--review",key,"--apply"]:[]))
          if apply && refused { throw EngineFailure(failure,2) }
          let receipt = ToolUpdateCommand.Receipt(id:key,tool:tool,installed:installed,method:tool+"-update",
            revision:"",issued:fixture.now,state:apply ? (remote ? .uncertain:.started):.preview)
          var result = ToolUpdateCommand.render(receipt,host:host,machine:remote ? fixture.id:nil)
          if apply { result["retryAt"] = deadline }
          return result
        }
        var raw = try fixture.query(args)
        guard args.first == "doctor",var center = raw["updateCenter"] as? ObjectMap else { return raw }
        raw["source"] = remote ? (cached ? "cached":"live"):"local"
        raw["asOf"] = epoch()
        center["checkHint"] = "Compare releases across the selected public catalogs."
        if !remote,refused,starts.contains(where:{ $0.contains("--apply") }) {
          // A generic history record must not erase the actual rejection.
          let record = ToolUpdateCommand.Receipt(id:key,tool:tool,installed:installed,method:tool+"-update",
            revision:"",issued:fixture.now,state:.blocked)
          center["toolHistory"] = [ToolUpdateCommand.render(record)]
        }
        var rows = [[String:Any]]()
        for id in [tool,"chatgpt","ollama","codex-desktop","cursor","gemini","copilot"] {
          var row:ObjectMap = ["id":id,"name":DeveloperDiagnostics.names[id] ?? id,"detected":true,
            "state":id == "gemini" ? "unchecked":"available","status":"Review",
            "installed":id == tool ? installed:"1.0.0","latest":"1.2.4","canCheck":true,
            "guideLabel":remote ? "Publisher guide":"Get installer…",
            "checkHint":"Check the channels for " + id,
            "updateReason":"Use the installed channel on " + host + "."]
          row["guideURL"] = UpdateCenter.guideURL(id)
          if id == "copilot" { row["guideURL"] = "https://invalid.example/installer" }
          if id == tool || id == "cursor" {
            row["canStart"] = true
            row["startLabel"] = remote ? "Push update…":"Update…"
          }
          if id == "cursor",!retryExpired {
            row["canStart"] = false
            row["canStartAfterRetry"] = true
            row["retryAt"] = deadline
          }
          rows.append(row)
        }
        center["items"] = rows
        raw["updateCenter"] = center
        return raw
      }
      let checks = DiagnosticsModel(store:store,target:target,openPublisher:{ opened.append($0); return true })
      func settle() {
        let end = Date().addingTimeInterval(5)
        while checks.busy && Date() < end { RunLoop.main.run(until:Date(timeIntervalSinceNow:0.01)) }
        precondition(!checks.busy && checks.error.isEmpty)
      }
      func find(_ id:String) -> UpdateSource { checks.report!.center!.tools.first { $0.id == id }! }
      func inspect() {
        checks.recheck()
        if remote { checks.confirm(checks.review!) }
        settle()
      }
      checks.start()
      settle()
      precondition(starts.isEmpty && opened.isEmpty)
      precondition(checks.report?.center?.checkHint?.contains("catalogs") == true)
      for id in ["chatgpt","ollama","codex-desktop","gemini"] {
        let item = find(id)
        precondition(item.checkHint?.contains(id) == true && item.updateReason.contains(host))
        precondition(checks.rowAction(item) == .guide)
        checks.perform(.guide,for:item)
        precondition(opened.last?.absoluteString == UpdateCenter.guideURL(id))
        precondition(checks.toolResults[id]?.detail.contains(host) == true)
      }
      checks.perform(.guide,for:find("copilot"))
      precondition(opened.count == 4 && starts.isEmpty)
      let recent = find("cursor")
      let invalid: ObjectMap = ["id":"cursor","name":"Cursor","installed":"1.2.3","state":"available",
        "status":"Review","detected":true,"canStartAfterRetry":true,"startLabel":"Update…","retryAt":true]
      precondition(UpdateSource(invalid)?.canStart == false)
      precondition(checks.rowAction(recent) == .recheck && !checks.canStart(recent))
      precondition(target.updateTool(recent,at:deadline-1) == nil)
      precondition(checks.rowAction(recent,at:deadline) == .start)
      let item = find(tool)
      precondition(checks.rowAction(item) == .start)
      checks.perform(.start,for:item)
      settle()
      precondition(starts == [expected] && checks.review != nil)
      checks.confirm(checks.review!)
      settle()
      precondition(checks.toolResults[tool]?.detail.contains(failure) == true)
      precondition(checks.toolResults[tool]?.stage == (remote ? .uncertain:.blocked))
      precondition(checks.rowAction(item) == (remote ? .recheck:.guide))
      if remote {
        inspect()
        precondition(checks.toolResults[tool]?.stage == .uncertain)
        cached = false
      }
      inspect()
      refused = false
      checks.perform(.start,for:find(tool))
      settle()
      checks.confirm(checks.review!)
      settle()
      precondition(checks.rowAction(find(tool)) == .recheck && checks.retryDate(find(tool)) == deadline)
      checks.perform(.start,for:find(tool))
      precondition(starts.count == 4 && checks.review == nil)
      installed = "1.2.4"
      inspect()
      precondition(checks.toolResults[tool]?.title.contains(installed) == true)
      precondition(checks.toolResults[tool]?.detail.contains("1.2.3") == true)
      precondition(checks.rowAction(find(tool),at:deadline-1) == .recheck)
      let before = fixture.requests.count
      retryExpired = true
      checks.tick(at:deadline)
      settle()
      precondition(fixture.requests.count == before+1 && fixture.requests.last == target.arguments(refresh:false))
      precondition(find("cursor").retryAt == nil && checks.rowAction(find("cursor")) == .start)
      precondition(starts.count == 4 && opened.count == 4)
      checks.stop()
      checks.guide(item)
      precondition(opened.count == 4)
    }
    print("PASS • per-app publisher links, local and managed review, blocked and uncertain receipts, retry and version verification")
  }

  @MainActor static func verifyUpdateCenter() {
    let demo = MachineDashboardPanels()
    let screen = demo.dashboard(.diagnostics,machine:nil)
    let target = DeveloperCheckTarget(screen)!
    for section in [DiagnosticsDestination.updates,.system,.incidents,.overview] {
      screen.cycleSection(1)
      precondition(screen.diagnosticsSection == section && screen.page == section.page)
    }
    screen.cycleSection(-1)
    precondition(screen.page == .incidents)
    screen.openDiagnostics(.updates)
    precondition(screen.page == .diagnostics && screen.diagnosticsSection == .updates)
    let raw = demo.checks(remote:false)
    let report = DeveloperCheckReport(raw,target:target,at:demo.now)!
    let center = report.center!
    precondition(center.toolHistory.count == 1 && center.toolHistory.first?.state == .started)
    precondition(ToolUpdateHistoryEntry(demo.toolReview(remote:true,state:"started")) == nil)
    precondition(ToolUpdateHistoryEntry(demo.toolReview(remote:false)) == nil)
    precondition(ToolUpdateHistoryEntry(demo.toolReview(remote:false,state:"blocked"))?.state == .blocked)
    precondition(center.tools.map(\.id) == ["codex","claude","ollama"] && center.other.contains { $0.id == "gemini" })
    precondition(center.items.first?.app == true && center.support.contains("System checks"))
    let codex = center.tools[0]
    let postpone = target.preference(codex)
    precondition(postpone == ["doctor","--defer","codex","--version","0.90.0","--apply","--json"])
    let entries = (raw["updateCenter"] as! ObjectMap)["items"] as! [ObjectMap]
    var altered = entries[1]
    altered["guideURL"] = "https://example.invalid/guide"
    altered["deferredUntil"] = demo.now+86400
    let deferred = UpdateSource(altered)!
    precondition(deferred.guideURL == nil && codex.guideURL?.absoluteString == UpdateCenter.guideURL("codex"))
    precondition(target.preference(deferred)?.contains("--restore") == true)
    let saved = center.history.first!
    precondition(saved.preview(.resume,on:target) == ["update","--resume",saved.id,"--json"])
    var preview:ObjectMap = ["state":"preview","operation":"resume","id":saved.id,"title":saved.title,
      "detail":saved.detail,"action":"Review download","version":saved.version,"asset":saved.asset,"sha256":saved.digest!]
    let resume = DeveloperUpdate(preview,target:target,record:saved,operation:.resume)!
    precondition(resume.arguments(on:target) == ["update","--resume",saved.id,"--json","--apply"])
    precondition(DeveloperUpdate(preview,target:target,record:saved,operation:.discard) == nil)
    preview["state"] = "verified"
    precondition(resume.matches(preview))
    preview["sha256"] = String(repeating:"9",count:64)
    precondition(!resume.matches(preview))
    preview["state"] = "preview"
    precondition(DeveloperUpdate(preview,target:target,record:saved,operation:.resume) == nil)
    let remote = demo.dashboard(.diagnostics)
    let host = DeveloperCheckTarget(remote)!
    precondition(host.preference(codex) == ["doctor","--machine",demo.id,"--defer","codex","--version","0.90.0","--apply","--json"])
    precondition(saved.preview(.discard,on:host) == nil && resume.arguments(on:host) == nil)
    var response = demo.checks(remote:true)
    response["updateCenter"] = raw["updateCenter"]
    response["update"] = raw["update"]
    let received = DeveloperCheckReport(response,target:host,at:demo.now)!
    precondition(received.center?.history.isEmpty == true && received.center?.toolHistory.isEmpty == true && received.update == nil)
    response["source"] = "shared"
    response["expiresAt"] = nil
    let shared = DeveloperCheckReport(response,target:host,at:demo.now)!
    precondition(shared.center?.tools.isEmpty == true && shared.historical(at:demo.now+180))
    let controller = DiagnosticsModel(store:remote,target:host)
    var inventory:[[String]] { demo.requests.filter { $0.first == "doctor" } }
    func settle(_ model:DiagnosticsModel? = nil) {
      let active = model ?? controller
      let end = Date().addingTimeInterval(4)
      while active.busy && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
      precondition(!active.busy && active.error.isEmpty)
    }
    controller.start()
    settle()
    let previousSummary = controller.summary
    precondition(!previousSummary.isEmpty && previousSummary != center.support)
    precondition(inventory == [host.arguments(refresh:false)])
    let remoteCodex = controller.report!.center!.tools.first { $0.id == "codex" }!
    controller.request(.check(remoteCodex))
    let expired = controller.review!
    controller.tick(at:expired.expires)
    precondition(controller.review == nil && inventory.count == 1)
    controller.request(.check(remoteCodex))
    controller.confirm(controller.review!)
    settle()
    precondition(inventory.last == host.arguments(refresh:true,tool:"codex"))
    remote.navigate(.security)
    precondition(!controller.current)
    controller.stop()
    let security = DiagnosticsModel(store:remote,target:DeveloperCheckTarget(remote)!)
    precondition(security.privacyVisible && security.target != host)
    security.start()
    settle(security)
    let summary = privacyReport(managed:true,at:demo.now)["support"] as? String
    precondition(!security.summary.isEmpty && security.summary == summary && inventory.last == host.privacy(inspect:false))
    security.recheck()
    precondition(security.review != nil && inventory.last == host.privacy(inspect:false))
    security.confirm(security.review!)
    settle(security)
    precondition(inventory.last == host.privacy(inspect:true))
    security.watch(true)
    settle(security)
    let session = security.monitor!
    let observed = inventory.count
    precondition(inventory.last == host.privacy(inspect:false,monitor:session))
    security.tick(at:epoch()+31)
    settle(security)
    precondition(inventory.count == observed+1 && inventory.last == host.privacy(inspect:false,monitor:session))
    security.watch(false)
    settle(security)
    precondition(security.monitor == nil && inventory.last == host.privacy(inspect:false))
    security.watch(true)
    settle(security)
    precondition(security.monitor != nil && security.monitor != session)
    let watched = inventory.count
    demo.access = "denied"
    security.tick(at:epoch()+16)
    let revoked = Date().addingTimeInterval(4)
    while security.report != nil && Date() < revoked { RunLoop.main.run(until:Date(timeIntervalSinceNow:0.01)) }
    precondition(security.report == nil && security.monitor == nil && !security.error.isEmpty)
    security.tick(at:epoch()+32)
    precondition(inventory.count == watched)
    demo.access = "authorized"
    security.start()
    settle(security)
    security.watch(true)
    settle(security)
    remote.navigate(.diagnostics)
    security.tick(at:epoch()+32)
    precondition(!security.current && security.monitor == nil && security.report == nil)
    controller.start()
    settle()
    precondition(!controller.privacyVisible && controller.summary == previousSummary)
    controller.request(.check(nil))
    let request = controller.review!
    let prior = inventory.count
    remote.chooseMachine(remote.machines.rows[1].id)
    controller.confirm(request)
    precondition(controller.review == nil && inventory.count == prior)
    controller.stop()
    precondition(controller.report == nil && !demo.requests.contains(where:{ $0.contains("--apply") }))
    remote.chooseMachine(remote.machines.rows[0].id)
    controller.start()
    settle()
    demo.access = "denied"
    controller.tick(at:epoch()+16)
    let end = Date().addingTimeInterval(4)
    while controller.report != nil && Date() < end { RunLoop.main.run(until:Date(timeIntervalSinceNow:0.01)) }
    precondition(controller.report == nil && controller.review == nil && !controller.error.isEmpty)
    let simulation = MachineDashboardPanels()
    simulation.simulateDownloads = true
    let localScreen = simulation.dashboard(.diagnostics,machine:nil)
    localScreen.openDiagnostics(.updates)
    let localController = DiagnosticsModel(store:localScreen,target:DeveloperCheckTarget(localScreen)!)
    func settleDownload() {
      let until = Date().addingTimeInterval(4)
      while localController.busy && Date() < until { RunLoop.main.run(until:Date(timeIntervalSinceNow:0.01)) }
      precondition(!localController.busy && localController.error.isEmpty)
    }
    localController.start()
    settleDownload()
    localController.request(.package(localController.report!.update!))
    precondition(localController.review != nil && simulation.requests.allSatisfy { $0.first == "doctor" })
    localController.review = nil
    for operation in [UpdateRecord.Operation.resume,.discard] {
      let item = localController.report!.center!.history.first!
      let read = item.preview(operation,on:localController.target)!
      let before = simulation.requests.count
      localController.prepare(operation,record:item)
      settleDownload()
      precondition(simulation.requests.count == before+1 && simulation.requests.last == read)
      localController.confirm(localController.review!)
      settleDownload()
      let applied = Array(simulation.requests.suffix(2))
      precondition(applied[0] == read + ["--apply"] && applied[1] == ["doctor","--json"])
      precondition(localController.outcome.hasPrefix(operation == .resume ? "Verified fixture":"Removed fixture"))
    }
    localController.stop()
    print("PASS • Update Center navigation, official guides, deferred versions, saved downloads and explicit privacy scope")
  }

  /// Read and change only a temporary viewer preference. No application,
  /// download, publisher or real computer is contacted by this test.
  static func verifyUpdatePreferences(_ fixture:MachineDashboardPanels) throws {
    let root = home.appendingPathComponent("update-center-fixture")
    let context = EngineContext(home:root,support:root.appendingPathComponent("storage"),sources:Source.defaults)
    let now = fixture.now
    try EngineContext.$active.withValue(context) {
      try StorageDevices.$offline.withValue(true) {
        try ensureSupport()
        try fixture.seedDayReports()
        let screen = fixture.dashboard(.diagnostics,machine:nil)
        let local = DeveloperCheckTarget(screen)!
        let preview = DeveloperCheckReport(fixture.checks(remote:false),target:local,at:now)!.update!
        let receipt = ReleaseCatalog(asOf:now,versions:["agentmeter":preview.version],assets:[preview.asset:preview.digest])
        try JSONEncoder().encode(receipt).write(to:ReleaseCatalog.file,options:.withoutOverwriting)
        let demoFolder = root.appendingPathComponent(".codex")
        try fm.createDirectory(at:demoFolder,withIntermediateDirectories:true)
        let settings = "approval_policy = 'on-request'\nsandbox_mode = 'read-only'\nmodel = 'fixture-only-value'\n"
        try Data(settings.utf8).write(to:demoFolder.appendingPathComponent("config.toml"),options:.withoutOverwriting)
        func evaluate(_ target:DeveloperCheckTarget,_ args:[String]) throws -> DeveloperCheckReport {
          precondition(args.first == "doctor" && !args.contains("--refresh"))
          return DeveloperCheckReport(try EngineRouter.query(args,now:now),target:target,at:now)!
        }
        let inventory = try evaluate(local,local.arguments(refresh:false))
        let app = inventory.center!.app!
        precondition(inventory.update == preview && app.canDefer && app.deferredUntil == nil)
        precondition(inventory.privacy?["detailed"] as? Bool == false)
        precondition(AIPrivacyDisplay(inventory.privacy!,managed:false).tools.isEmpty)
        let detailed = try evaluate(local,local.privacy(inspect:false)).privacy!
        let device = AIPrivacyDisplay(detailed,managed:false)
        let codex = device.tools.first { $0.id == "codex" }!
        precondition(codex.sections.map(\.id) == ["settings","activity","permissions"])
        precondition(codex.section("settings")!.rows.contains { $0.title == "File access" && $0.value == "Read only" })
        precondition(codex.section("permissions")!.rows.contains { $0.control == .files })
        precondition(!(detailed["support"] as! String).contains("Codex"))
        let representation = String(decoding:try JSONSerialization.data(withJSONObject:detailed),as:UTF8.self)
        precondition(!representation.contains("fixture-only-value") && !representation.contains(root.lastPathComponent))
        let hidden = try evaluate(local,local.preference(app)!)
        let item = hidden.center!.app!
        precondition(item.deferredUntil == now+UpdateDeferral.window && hidden.center!.available == 0)
        screen.chooseMachine(screen.machines.rows[0].id)
        let selected = DeveloperCheckTarget(screen)!
        let remote = try evaluate(selected,selected.arguments(refresh:false))
        precondition(remote.center?.app?.deferredUntil == nil && remote.update == nil && remote.center?.history.isEmpty == true)
        let saved = try evaluate(selected,selected.privacy(inspect:false)).privacy!
        let shared = AIPrivacyDisplay(saved,managed:true)
        precondition(saved["platform"] as? String == "Windows")
        let remoteAgent = shared.tools.first { $0.id == "codex" }!
        precondition(remoteAgent.section("settings")!.rows.contains { $0.state == "unknown" })
        precondition(remoteAgent.sections.flatMap(\.rows).allSatisfy { $0.control == nil && $0.value != "Read only" })
        screen.chooseMachine(nil)
        let restored = try evaluate(local,local.preference(item)!)
        precondition(restored.center?.app?.deferredUntil == nil && restored.center?.available == 1)
      }
    }
    print("PASS • offline Update Center uses real per-installation set-aside and restore commands")
    print("PASS • explicit AI privacy reads stay on their machine with redacted summaries and local-only controls")
  }

  static func timerRows(at now:Int) -> [WatchdogTimer] {
    let countdown = WatchdogTimer(id:String(repeating:"2",count:32),name:"Review batch",mode:"countdown",
      createdAt:now-120,checkedAt:now-120,durationSeconds:900,deadline:now+780,generation:1,state:"active")
    let expired = WatchdogTimer(id:String(repeating:"3",count:32),mode:"heartbeat",createdAt:now-720,
      checkedAt:now-720,durationSeconds:600,deadline:now-120,generation:1,state:"expired")
    let quota = TimerWatch(metric:"quota-5h",above:80,provider:"CX",atLeast:true)
    let rule = WatchdogTimer(id:String(repeating:"4",count:32),mode:"condition",watch:quota,
      createdAt:now-90,checkedAt:now-90,durationSeconds:0,deadline:nil,generation:1,state:"active",
      observation:TimerObservation(state:"clear",through:now-5,value:72,source:"quota",reset:now+5400))
    return WatchdogTimer.ordered([countdown,expired,rule])
  }

  @MainActor func timerModel(_ screen:Store) -> FleetToolModel {
    let host = screen.machines.rows[0]
    screen.showTimers(on:host.id)
    let launch = FleetToolLaunch(host:host.host,page:screen.page,machine:host)
    let model = FleetToolModel(launch,dashboard:screen,query:query)
    model.start()
    Self.settleTimer(model)
    return model
  }

  @MainActor static func settleTimer(_ model:FleetToolModel) {
    let end = Date().addingTimeInterval(5)
    while !model.busy.isEmpty && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
    precondition(model.busy.isEmpty)
  }

  @MainActor static func verifyWatchdogs() throws {
    let demo = MachineDashboardPanels()
    demo.includeTimers = true
    let now = demo.now
    let timers = timerRows(at:now)
    let named = TimerCommand.list(timers,now:now,includeName:true)
    let list = WatchdogList(named,local:true)!
    precondition(list.rows == timers && WatchdogList(named,local:false) == nil)
    precondition(list.summary.expired == 1 && list.summary.active == 2 && list.summary.nextDeadline == now+780)
    precondition(list.summary.status(at:now,quiet:true).contains("Next at"))
    precondition(list.summary.status(at:now+800,historical:true).contains("Next at capture"))
    var draft = WatchdogDraft()
    draft.name = "Local only"
    for choice in TimerWatch.choices {
      draft.preset(choice.id)
      let local = draft.review(local:true)!, managed = draft.review(local:false)!
      precondition(local.values.suffix(2) == ["--name",draft.name] && !managed.values.contains("--name"))
      precondition(managed.proposal?.timerWatch?.metric == choice.id && managed.proposal?.valid == true)
      precondition(managed.values.contains(draft.interval) == choice.requiresDuration)
    }
    draft.preset("tokens-minute")
    draft.sustained = true
    draft.provider = "LOCAL"
    draft.inclusive = false
    precondition(draft.review(local:false)?.values == ["15m","--watch","tokens-minute","--above","10000","--provider","LOCAL"])
    draft.above = "1.2"
    precondition(draft.review(local:true) == nil && draft.issue(local:true).contains("whole number"))
    draft.mode = "countdown"
    draft.interval = "31d"
    precondition(draft.review(local:true) == nil)
    let root = home.appendingPathComponent("timer-fixture")
    let context = EngineContext(home:root,support:root.appendingPathComponent("storage"),sources:Source.defaults)
    try EngineContext.$active.withValue(context) {
      try ensureSupport()
      draft.interval = "2s"
      try LocalWatchdogs.apply(draft.review(local:true)!,at:now)
      let active = try TimerStore.rows(now:now).first!
      precondition(active.name == draft.name && active.deadline == now+2)
      let restart = WatchdogReview("check-in",timer:active,at:now+1)!
      try LocalWatchdogs.apply(restart,at:now+1)
      precondition((try? LocalWatchdogs.apply(restart,at:now+1)) == nil)
      let renewed = try TimerStore.rows(now:now+2).first!
      precondition(renewed.generation == 2 && renewed.deadline == now+3)
      precondition(WatchdogReview("cancel",timer:renewed,at:now+3) == nil)
      let overdue = try TimerStore.rows(now:now+3).first!
      precondition(overdue.availableActions == ["acknowledge"])
      try LocalWatchdogs.apply(WatchdogReview("acknowledge",timer:overdue,at:now+3)!,at:now+3)
      let final = try TimerStore.rows(now:now+3).first!
      precondition(final.state == "acknowledged" && final.availableActions.isEmpty)
    }
    let screen = demo.dashboard(.machines,machine:nil)
    precondition(screen.timerAlerts(at:now,fleet:true) == 2 && screen.timerAlerts(at:now+480,fleet:true) == 0)
    let model = demo.timerModel(screen)
    precondition(model.selection.tool == "timers" && !model.automaticRead(at:now) && demo.live == 0)
    let cached = model.snapshot!
    let old = WatchdogList(cached,local:false)!.rows.first!
    precondition(FleetToolAction(timer:WatchdogReview("acknowledge",timer:old,at:now)!,report:cached) == nil)
    model.preview()
    precondition(model.review?.consent(liveOnly:false).contains("insights") == false)
    model.confirm(model.review!)
    settleTimer(model)
    let result = model.snapshot!
    let scoped = WatchdogList(result,local:false)!
    precondition(demo.live == 1 && scoped.rows.count == 2 && scoped.rows.allSatisfy { $0.name == nil && $0.watch == nil })
    let current = scoped.rows.last!
    let stop = WatchdogReview("cancel",timer:current,at:now)!
    let action = FleetToolAction(timer:stop,report:result,now:now)!
    precondition(FleetToolAction(shortcut:"timer-cancel",host:"msi",target:demo.id) == nil)
    let form:ObjectMap = ["arguments":["preview","msi","timer-cancel"],"fields":[["label":"Timer ID"]]]
    var controls:ObjectMap = ["id":"msi","machineID":demo.id,"actions":[form],"role":"viewer"]
    precondition(action.prefill(controls,now:now) == nil)
    controls["role"] = "operator"
    let locked = action.prefill(controls,now:now)!
    precondition((locked["fields"] as? [ObjectMap])?.first?["locked"] as? Bool == true)
    precondition(action.prefill(controls,now:now+152) == nil)
    let evidence = FleetTimerEvidence(id:current.id,mode:current.mode,durationSeconds:current.durationSeconds,
      watch:nil,beforeState:"active",beforeGeneration:current.generation,beforeCheckedAt:current.checkedAt,
      beforeDeadline:current.deadline,beforeReset:nil,afterState:"canceled")
    var response:ObjectMap = ["host":"msi","target":demo.id,"operation":"timer-cancel","required":"timer-control",
      "timer":evidence.json,"value":current.id]
    precondition(FleetToolAction.matchesPreview(response,form:locked,input:[current.id]))
    response["timer"] = evidence.json.merging(["beforeGeneration":2]) { _,next in next }
    precondition(!FleetToolAction.matchesPreview(response,form:locked,input:[current.id]))
    var details = model.selection
    details.filters["--details"] = ""
    model.select(details)
    settleTimer(model)
    precondition(model.timerDetails && demo.live == 1)
    model.preview()
    precondition(model.review?.consent(liveOnly:false).contains("timers and insights") == true)
    model.confirm(model.review!)
    settleTimer(model)
    let verified = model.snapshot!
    let rule = WatchdogList(verified,local:false)!.rows.first { $0.mode == "condition" }!
    let check = WatchdogReview("check-in",timer:rule,at:now)!
    precondition(FleetToolAction(timer:check,report:verified,now:now) != nil)
    demo.wrongTimerScopes = true
    model.cached()
    settleTimer(model)
    precondition(model.snapshot == nil && model.message.contains("scope"))
    let shared = screen.machines.rows[1].id
    screen.chooseMachine(shared)
    screen.showTimers(on:shared)
    precondition(screen.machines.active?.id == shared && screen.machines.timerTarget == nil)
    model.stop()
    let older = MachineDashboardPanels()
    older.supportsTimers = false
    let oldScreen = older.dashboard(.machines,machine:nil)
    let olderModel = older.timerModel(oldScreen)
    olderModel.preview()
    precondition(!olderModel.canContact && olderModel.review == nil && older.live == 0)
    precondition(olderModel.chosen?.unsupportedReason == FleetTools.timerRequirement)
    olderModel.stop()
    print("PASS • Mac watch presets, local check-in and expiry, scoped timer reads, stale cache and verified action review")
  }

  /// Build the public day-to-date reports a controller would have received.
  /// The dashboard reads the real receipts and local archive in the fixture.
  func seedDayReports() throws {
    try fm.createDirectory(at:MachineReport.direct,withIntermediateDirectories:true)
    for (name,platform,identity,scale) in [("msi","Windows",id,317),("builder","Linux",linux,149)] {
      var prior:MachineReport?
      for day in (0...13).reversed() {
        let start = midnight(now,-day)
        let at = day == 0 ? now:start+16*3600
        let load = Load(t:at,seconds:5,cores:8,physical:16_000_000_000,systemCPU:27.1,swap:0,
                        thermal:"Nominal",direct:nil,children:nil,other:nil,visible:12,sampled:10)
        var next = MachineReport(name:name,platform:platform,sample:Impact(load:load,rows:[],notes:[]))
        let count = scale * (100 + (day * scale) % 47)
        next.machineID = identity
        next.usageDayStart = start
        next.tools = [FleetTool(id:"Codex",input:count,cached:count*2,output:count,records:20,cacheKnown:20)]
        precondition(next.valid)
        if let prior { ActivityReceipts.record(prior,replacingWith:next) }
        prior = next
      }
      let file = MachineReport.direct.appendingPathComponent(name + MachineReport.suffix)
      try JSONEncoder().encode(prior!).write(to:file,options:.withoutOverwriting)
    }
  }

  static func verifyDayHistory(_ demo:MachineDashboardPanels) throws {
    let screen = demo.dashboard(.agents,machine:nil)
    precondition(DashboardReportScope(screen)?.arguments(28) == ["days","--days","28"])
    let selected = screen.machines.rows[0].id
    screen.chooseMachine(selected)
    let target = DashboardReportScope(screen)
    precondition(target?.arguments(7) == ["days","--days","7","--machine",demo.id])
    screen.navigate(.machines)
    precondition(target != DashboardReportScope(screen))
    precondition(DashboardReportScope(screen)?.arguments(84) == ["days","--days","84","--fleet"])
    screen.navigate(.agents)
    let archive = screen.machines.rows[2].id
    screen.chooseMachine(archive)
    precondition(DashboardReportScope(screen)?.arguments(28).last == archive.host)
    screen.machines.rows.removeAll { $0.id == archive }
    precondition(DashboardReportScope(screen) == nil)
    let root = home.appendingPathComponent("calendar-fixture")
    let context = EngineContext(home:root,support:root.appendingPathComponent("storage"),sources:Source.defaults)
    try EngineContext.$active.withValue(context) {
      try ensureSupport()
      try demo.seedDayReports()
      try StorageDevices.$offline.withValue(true) {
        let check = demo.dashboard(.diagnostics,machine:nil)
        func read(_ screen:Store) throws -> DeveloperCheckReport {
          let target = DeveloperCheckTarget(screen)!
          let raw = try EngineRouter.query(target.arguments(refresh:false),now:demo.now)
          return DeveloperCheckReport(raw,target:target,at:demo.now)!
        }
        let local = try read(check)
        precondition(local.rows.contains { $0.section == "AgentMeter" } && local.update == nil)
        check.chooseMachine(check.machines.rows[0].id)
        let shared = try read(check)
        precondition(shared.update == nil && shared.expiresAt == nil && shared.requirement != nil)
        precondition(!shared.rows.contains { $0.section == "AI tools" })
      }
      let db = try Archive(write:true)
      let sample = Fact(time:demo.now,source:0,model:"demo",session:"CX-day",counts:Counts(fresh:110,output:39))
      try db.save([("daily",sample)],changes:[:],samples:[])
      func view(_ store:Store,_ days:Int) throws -> DayHistoryPanel {
        let scope = DashboardReportScope(store)!
        return DayHistoryPanel(try ActivityDays.run(scope.arguments(days),now:demo.now))!
      }
      let next = demo.dashboard(.agents,machine:nil)
      let local = try view(next,7)
      precondition(local.dates.count == 7 && local.dates[0].cells.first == 149.formatted())
      next.chooseMachine(next.machines.rows[0].id)
      let original = DashboardReportScope(next)!
      let msi = try view(next,28)
      precondition(msi.dates[0].cells.first == 126_800.formatted() && msi.dates[1].bars[0] > 0)
      next.chooseMachine(next.machines.rows[1].id)
      precondition(!original.matches(next))
      let builder = try view(next,7)
      precondition(builder.dates[0].cells.first == 59_600.formatted())
      let selected = DashboardReportScope(next)!
      next.navigate(.machines)
      precondition(!selected.matches(next))
      let fleet = try view(next,84)
      precondition(fleet.columns.first == "Fleet" && fleet.weekdays.count == 7 && fleet.dates.count == 84)
      precondition(fleet.dates[0].cells.first == 186_549.formatted())
      precondition(fleet.dates.last?.bars.last == -1 && fleet.dates.last?.cells.last == "—")
    }
    print("PASS • real Activity and Fleet day history, two synthetic machines, switching, invalidation and missing dates")
  }

  static var budgetInputs:ObjectMap {
    ["apiBudget":NSNull(), "monthlyKWhBudget":120.5,"usdPerKWh":0.15,"idleWatts":41,"loadWatts":192,
     "electricityBudget":["limitCents":2500,"warnPct":80],"localBudget":["limitCents":4200,"warnPct":80]]
  }

  static func verifyFinanceAmounts(at now:Int) {
    let values = budgetInputs
    precondition(FinanceAmount.energy.current(values) == 120.5.formatted())
    precondition(FinanceAmount.rate.current(["usdPerKWh":0]) == 0.formatted())
    precondition(FinanceAmount.electricity.current(values)?.hasPrefix("25") == true)
    precondition(FinanceAmount.operating.current(values)?.hasPrefix("42") == true)
    precondition(FinanceAmount.api.current(values) == "Off" && FinanceAmount.energy.current([:]) == nil)
    var draft = FinanceAmountDraft()
    precondition(draft.options.isEmpty)
    draft.entries = [.api:" ",.energy:"120.5",.electricity:"25.00",.operating:"42",.rate:"0.15"]
    precondition(draft.options == ["--kwh-budget","120.5","--electricity-budget","25.00",
                                  "--local-budget","42","--kwh-usd","0.15"])
    let target = String(repeating:"7",count:32)
    for field in FinanceAmount.allCases {
      let operation = FleetChange.Operation(rawValue:field.rawValue)!
      precondition(operation.scope == .costControl && FleetChange(operation:operation,value:"off").valid)
      let intent = FleetToolAction(shortcut:field.rawValue,host:"studio",target:target,now:now)!
      let form:ObjectMap = ["arguments":["preview","studio",field.rawValue],"fields":[["label":field.label]]]
      let row:ObjectMap = ["id":"studio","machineID":target,"actions":[form]]
      precondition(intent.prefill(row,now:now)?["expectedTarget"] as? String == target)
      precondition(intent.prefill(row,now:now+121) == nil)
      draft.clear.insert(field)
    }
    precondition(draft.options == FinanceAmount.allCases.flatMap { [$0.option,"off"] })
    var calibration = FinanceCalibration()
    precondition(!calibration.changed && calibration.localArguments.isEmpty)
    calibration.idle = "40"
    precondition(!calibration.valid && calibration.fleetArguments.isEmpty)
    calibration.load = "38"
    precondition(!calibration.valid)
    calibration.load = "125.5"
    precondition(calibration.localArguments == ["--idle-watts","40","--load-watts","125.5"])
    precondition(calibration.fleetArguments == ["40","125.5"])
    calibration.remove = true
    precondition(calibration.localArguments == ["--idle-watts","off","--load-watts","off"])
    precondition(calibration.fleetArguments == ["off"])
    print("PASS • Mac local and managed budget and rate editing, unchanged inputs, removals and expiring review")
  }

  /// Pure form transitions only. No installation, SSH or watcher execution.
  static func verifyReporterSetup(_ sample:Impact,at now:Int) {
    let peer = FleetPeer(host:"studio-linux",windows:false,models:false)
    var report = MachineReport(name:peer.id,platform:"Linux",sample:sample)
    report.agentMeterVersion = "0.8.1"
    var inventory = MachineReport.Inventory(items:[report],connections:[peer.id:"ssh"])
    let current = ReporterSetupTarget(peer:peer,inventory:inventory)
    precondition(current.current(at:now) && current.os == "linux")
    precondition(current.status(at:now).contains("0.8.1") && current.status(at:now).contains("unconfirmed"))
    precondition(!current.current(at:now+151) && current.status(at:now+151).contains("Last report"))
    let reuse = SetupForm(target:current)
    precondition(reuse.plan.host.isEmpty && !reuse.plan.start && !reuse.plan.history && !reuse.plan.install)
    reuse.plan.host = peer.host
    reuse.plan.install = true
    precondition(!reuse.canReview(at:now))
    reuse.identify([peer],inventory:inventory,failures:[:])
    precondition(!reuse.plan.install && reuse.canReview(at:now))
    let generic = SetupForm()
    generic.plan.host = peer.host
    generic.identify([peer],inventory:inventory,failures:[:])
    precondition(generic.alreadyInstalled(at:now))
    generic.plan.host = "different"
    generic.identify([peer],inventory:inventory,failures:[:])
    precondition(generic.target.observed == nil)
    inventory.connections[peer.id] = "folder"
    precondition(ReporterSetupTarget(peer:peer,inventory:inventory).observed == nil)
    inventory.connections[peer.id] = "hub:lab"
    precondition(ReporterSetupTarget(peer:peer,inventory:inventory).observed == nil)
    inventory.connections[peer.id] = "ssh"
    let missing = ReporterSetupTarget(peer:peer,inventory:inventory,failure:.missing)
    precondition(!missing.current(at:now) && missing.status(at:now).contains("No AgentMeter CLI"))
    let revoked = SetupForm(target:ReporterSetupTarget(peer:peer,inventory:inventory,failure:.revoked))
    revoked.plan.host = peer.host
    precondition(!revoked.canReview(at:now))
    let install = SetupForm(target:missing)
    install.plan.host = "installer"
    install.plan.install = true
    install.start(true)
    precondition(install.plan.command != nil && !install.plan.preview.contains("watch --history"))
    install.plan.history = true
    install.reviewed()
    precondition(install.reviewedPlan?.preview.contains("fleet watch --history") == true)
    precondition(install.reviewedPlan?.preview.contains("CLI only") == true)
    precondition(!install.working && !install.completed && install.plan.target.models == false)
    let viewing = FleetForm(after:install.plan)
    precondition(viewing.name.isEmpty && !viewing.models && viewing.os == "linux")
    install.edit()
    install.start(false)
    precondition(install.reviewedPlan == nil && !install.plan.history)
    report.collectorState = "on-demand"
    inventory.items = [report]
    precondition(ReporterSetupTarget(peer:peer,inventory:inventory).status(at:now).contains("On-demand"))
    report.collectorState = "history"
    report.lastHistoryAt = now-20
    inventory.items = [report]
    precondition(ReporterSetupTarget(peer:peer,inventory:inventory).status(at:now).contains("Last history"))
    print("PASS • Mac reporter setup, separate viewing alias, direct-only evidence and opt-in history preview")
  }

  /// Drive the provider, quota and machine screens from the same sample
  /// history. The only source of times and rates is the production estimator.
  static func allowanceMeter(at now:Int) -> Meter {
    var meter = History().snapshot().meter
    meter.updated = now
    meter.limits = []
    meter.quotaPace = [:]
    func add(_ provider:Int,_ minutes:Int,_ used:[Double],every:Int,resetIn:Int) {
      let rows = used.enumerated().map { index,value in
        Sample(provider:provider,minutes:minutes,used:value,reset:now+resetIn,
               time:now-25-every*(used.count-1-index),profileKey:keys[provider])
      }
      let sample = rows.last!
      meter.limits.append(sample)
      meter.quotaPace?["\(provider)-\(minutes)"] = QuotaPace.estimate(rows,through:sample,at:now)
    }
    add(0,300,[70.25,74,80.25],every:900,resetIn:5700)
    add(0,10080,[57,57.9,58.8],every:10_800,resetIn:215_000)
    add(1,300,[73,73,73],every:900,resetIn:1860)
    add(1,10080,[14],every:0,resetIn:310_000)
    if let pace = meter.quotaPace?["0-300"] {
      let prior = QuotaPattern(from:pace.asOf-28*86400,asOf:pace.asOf,days:28,
        matchingDays:4,observedSeconds:56*3600,usedPoints:640,remainingAtResetPct:0,remainingSeconds:2700,matchedSeconds:2700)
      meter.quotaPace?["0-300"] = pace.withPattern(prior)
    }
    return meter
  }

  static func verifyAllowances(at now:Int) {
    var meter = allowanceMeter(at:now)
    let short = ProviderAllowance(meter,provider:0,minutes:300,at:now)
    let weekly = ProviderAllowance(meter,provider:0,minutes:10080,at:now)
    precondition(short.remaining == 19.75 && short.pace?.state == "projected" && short.reset != nil)
    precondition(short.pace?.pattern?.evidence.contains("28 observed days") == true)
    precondition(short.pace?.pattern?.title != short.pace?.title && weekly.pace?.learningPattern == true)
    let priorDays = QuotaDays.history(for:0,minutes:300,at:now)
    let dayTable = PlanDayTable(priorDays,minutes:300,reading:nil,at:now)
    precondition(dayTable?.weekdays.count == 7 && dayTable?.dates.isEmpty == false)
    precondition(PlanDayTable(priorDays,minutes:10080,reading:nil,at:now) == nil)
    let planSummary = meter.planGuidance(0,at:now)
    precondition(planSummary?["minutes"] as? Int == 300)
    precondition(PlanPaceText.guidance(planSummary,at:now)?.title.contains("5h") == true)
    precondition(PlanPaceText.guidance(planSummary,at:now+2000) == nil)
    let reading = short.pace!.reading!
    let details = QuotaExplanation.display(for:0,pace:reading,at:now)
    precondition(QuotaChangeText(details,for:reading,at:now) != nil)
    precondition(QuotaChangeText(details,for:reading,at:reading.validUntil) == nil)
    let prior = QuotaObservationKey.observations(meter)
    var replaced = meter
    replaced.limits[0].used = 0
    precondition(prior != QuotaObservationKey.observations(replaced))
    let early = ProviderAllowance(replaced,provider:0,minutes:300,at:now)
    precondition(early.remaining == 100 && early.pace == nil)
    replaced = meter
    replaced.limits[0].reset += 600
    precondition(prior != QuotaObservationKey.observations(replaced))
    precondition(ProviderAllowance(replaced,provider:0,minutes:300,at:now).pace == nil)
    var clock = FinancePlanClock()
    let cachedPlans:ObjectMap = ["sections":[["rows":[["windows":[["validUntil":now+90,"reset":now+200]]]]]]]
    clock.received(cachedPlans,ticket:clock.revision,at:now)
    precondition(clock.deadline == now+90)
    let obsolete = clock.revision
    clock.invalidate()
    clock.received(cachedPlans,ticket:obsolete,at:now)
    precondition(clock.pending && clock.deadline == nil)
    clock.received(cachedPlans,ticket:clock.revision,at:now)
    precondition(!clock.pending)
    precondition(weekly.pace?.state == "reset-first" && weekly.source.contains("Codex"))
    precondition(ProviderAllowance(meter,provider:1,minutes:300,at:now).pace?.state == "idle")
    precondition(ProviderAllowance(meter,provider:1,minutes:10080,at:now).pace?.state == "insufficient")
    let old = ProviderAllowance(meter,provider:0,minutes:300,at:now+2000)
    precondition(old.pace == nil && old.remaining == nil && old.reset == nil)
    let report = usage(.quotas,now:now)
    let quota = FleetDashboard.query(.quotas)
    func rows(_ document:ObjectMap?) -> [ObjectMap] {
      let sections = document?["sections"] as? [ObjectMap] ?? []
      return sections.compactMap { $0["paceRows"] as? [ObjectMap] }.first ?? []
    }
    let windows = rows(MachineUsagePanel.managed(query:quota,report:report,stale:false,at:now))
    precondition(windows.count == 4 && windows[3].isEmpty)
    let managed = ReportedPlanPace(windows[0],localPlan:false,at:now)
    precondition(managed?.pace.title == short.pace?.title && managed?.pace.detail == short.pace?.detail)
    precondition(managed?.source == short.source && managed?.reset == short.reset)
    precondition(ReportedPlanPace(windows[0],localPlan:false,at:now+151) == nil)
    precondition(rows(MachineUsagePanel.managed(query:quota,report:report,stale:true,at:now)).isEmpty)
    let columns = ["Account","Remaining","Used"]
    let cells = [["A","19.75%","80.25%"],["B","—","—"]]
    let evidence = [windows[0],windows[3]]
    let table = MachinePaceRows(columns:columns,cells:cells,windows:evidence,current:true,at:now)
    precondition(table.rows[0][2] == short.pace?.title && table.rows[1][2] == "—")
    precondition(table.details[0].contains(short.source) && table.details[0].contains(short.pace!.detail))
    let offline = MachinePaceRows(columns:columns,cells:cells,windows:evidence,current:false,at:now)
    precondition(offline.rows[0][1] == "19.75%" && offline.rows[0][2] == "Reading expired")
    let entry:ObjectMap = ["tool":"Codex","values":windows[0],"pace":windows[0]["pace"]!]
    let shared:ObjectMap = ["timestamp":now,"fresh":true,"freshUntil":now+45,
                            "readings":["quotas":[entry]]]
    let sharedRows = rows(MachineUsagePanel.shared(page:"Quotas",report:shared,at:now))
    precondition(sharedRows.first?["source"] as? String == "Shared report")
    precondition(PlanPaceText.reported(sharedRows[0],at:now)?.title == short.pace?.title)
    precondition(PlanPaceText.reported(sharedRows[0],at:now+45) == nil)
    var window = windows[0]
    window["paceDisplay"] = ["title":"Unverified text"]
    precondition(PlanPaceText.reported(window,at:now)?.title == short.pace?.title)
    window["usedPct"] = 0
    precondition(PlanPaceText.reported(window,at:now) == nil)
    window["pace"] = nil
    precondition(PlanPaceText.reported(window,at:now) == nil)
    let plan = FinancePlanPace.row(windows[0].merging(["state":"fresh"]) { _,b in b },label:"Demo",at:now)
    let local = ReportedPlanPace(plan,localPlan:true,at:now)
    precondition(local?.label == "5h" && local?.pace.title == short.pace?.title)
    let grouped:ObjectMap = ["minutes":300,"state":"fresh","paceIssue":"multiple-accounts"]
    precondition(ReportedPlanPace(grouped,localPlan:true,at:now)?.pace.state == "unavailable")
    meter.quotaPace = nil
    let legacy = ProviderAllowance(meter,provider:0,minutes:300,at:now)
    precondition(legacy.pace == nil && legacy.remaining == short.remaining && legacy.reset == short.reset)
    meter.limits.removeFirst()
    meter.limits[0].weeklyOnlyPlan = "Pro"
    let uncapped = ProviderAllowance(meter,provider:0,minutes:300,at:now)
    precondition(uncapped.balance == "Unlimited" && uncapped.pace == nil && uncapped.reset == nil)
    let extra = Source(label:"Studio",key:"P9",kind:0,path:"~/studio",enabled:true)
    let context = EngineContext(home:home,support:support,sources:Source.defaults+[extra])
    EngineContext.$active.withValue(context) {
      var named = allowanceMeter(at:now)
      let sample = Sample(provider:5,minutes:300,used:100,reset:now+900,time:now-10,profileKey:extra.key)
      named.limits.append(sample)
      named.quotaPace?["5-300"] = QuotaPace.estimate([sample],through:sample,at:now)
      let profile = ProviderAllowance(named,provider:5,minutes:300,at:now)
      precondition(profile.remaining == 0 && profile.pace?.state == "exhausted")
      precondition(ProviderAllowance(named,provider:0,minutes:300,at:now).pace?.state == "projected")
    }
    print("PASS • Mac provider, quota, plan and managed estimates, missing readings and independent expiry")
  }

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
      let meter = allowanceMeter(at:now)
      var windows:[ObjectMap] = meter.limits.prefix(3).map { sample in
        let codex = sample.provider == 0
        var row:ObjectMap = ["provider":codex ? "Codex":"Claude","account":codex ? first:second,
          "minutes":sample.minutes,"remainingPct":sample.leftPct,"usedPct":sample.used,
          "state":"fresh","observed":sample.time,"reset":sample.reset,"source":sample.origin,
          "paceValidUntil":now+151]
        if sample.minutes == 300 { row["last300CompleteMinutesTokens"] = codex ? 126_300:82_100 }
        row["pace"] = meter.pace(sample.provider,sample.minutes,at:now)?.json
        return row
      }
      windows.append(["provider":"Claude","account":second,"minutes":10_080,"state":"not reported"])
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

extension MachineDashboardPanels {
  /// Exercise the real display contract with a closed, synthetic evidence
  /// set. No process snapshots, app launches or permission files are needed.
  static func privacyReport(managed:Bool = false,historical:Bool = false,platform:String? = nil,
                            detailed:Bool = true,listener:Bool = false,at now:Int = epoch()) -> ObjectMap {
    let os = platform ?? (managed ? "Windows":"macOS")
    let stamp = now-(historical ? 3600:12)
    var evidence = AIPrivacyEvidence()
    evidence.observedAt = stamp
    evidence.usageAt = stamp
    evidence.activity["codex"] = .init(processes:2,children:1,readBps:18_400,writeBps:9100,
                                       helpers:["shell"],input:2300,cached:12400,output:810)
    if detailed {
      evidence.settings["codex"] = [
        "status":"configured","basis":"sandbox","mode":"workspace-write","extraDirectories":"empty",
        "sandboxNetwork":"disabled","web":"disabled","approval":"never","reviewer":"user",
        "mcp":"configured","plugins":"configured","apps":"enabled","hooks":"disabled","history":"save-all",
        "analytics":"disabled","feedback":"enabled","events":"none","metrics":"none","traces":"none",
        "prompts":"disabled","responses":"disabled","reviews":"disabled"
      ]
      evidence.networkAt = stamp
      evidence.activity["codex"]?.tcp = Int(AM_AI_TCP_OTHER) | (listener ? Int(AM_AI_LISTEN_OTHER):0)
      evidence.activity["codex"]?.tcpChecked = 2
      switch os {
      case "macOS": evidence.apps["codex-desktop"] = ["manifest":"matched","camera":"declared","documents":"declared"]
      case "Windows": evidence.apps["codex-desktop"] = ["metadata":"msix","camera":"declared"]
      case "Linux":
        evidence.apps["gpt4all"] = ["metadata":"flatpak","network":"requested"]
        evidence.activity["ollama"] = .init(service:true)
      default: preconditionFailure("Unexpected preview platform")
      }
    }
    precondition(AIPrivacyEvidence.checked(evidence.json,platform:os,now:stamp) == evidence)
    let coverage = AIObserverCoverage(sample:os == "Linux" ? .headlessPartial:.dashboard,
      observedAt:stamp,asOf:stamp,now:now,historical:historical,review:detailed ? evidence:nil).json
    return AIPrivacyReport(evidence:evidence,platform:os,scope:managed ? "cached":"local",asOf:stamp,now:now,
      historical:historical,detailed:detailed,tools:["codex":"0.89.0","claude":"2.1.12","ollama":"0.12.1"],
      observerCoverage:coverage).json
  }

  static func verifyPrivacyDisplay() {
    func controls(_ input:ObjectMap,_ managed:Bool = false) -> [AIPrivacyDisplay.Control] {
      AIPrivacyDisplay(input,managed:managed).tools.flatMap { $0.sections.flatMap { $0.rows.compactMap(\.control) } }
    }
    let current = privacyReport()
    var comparison = current
    comparison["monitor"] = ["summary":"First observation","rows":[ObjectMap]()] as ObjectMap
    let baseline = AIPrivacyDisplay(comparison,managed:false)
    precondition(baseline.monitor?.rows.isEmpty == true && baseline.monitorSummary == "First observation")
    comparison["monitor"] = ["title":"Changes","summary":"One observation","note":"Saved evidence",
      "rows":[["title":"Policy","value":"Updated","note":"After a refresh","control":"camera","action":"Open","state":"review"]]] as ObjectMap
    for managed in [true,false] {
      let result = AIPrivacyDisplay(comparison,managed:managed)
      precondition(result.monitor?.rows.first?.control == nil && result.monitor?.rows.first?.state == "review")
      precondition(result.monitor?.rows.first?.value == "Updated" && result.monitor?.note == "Saved evidence")
      precondition(AIPrivacyDisplay(comparison,managed:managed,historical:true).monitor == nil)
    }
    var legacy = current
    legacy["observerCoverage"] = nil
    precondition(AIPrivacyDisplay(legacy,managed:false).coverage.isEmpty)
    for managed in [false,true] {
      let report = managed ? privacyReport(managed:true,historical:true,platform:"Linux"):current
      let rows = AIPrivacyDisplay(report,managed:managed).coverage
      let supplied = (report["observerCoverage"] as? ObjectMap)?["rows"] as? [ObjectMap]
      precondition(!rows.isEmpty && rows.count == supplied?.count)
      for (reading,raw) in zip(rows,supplied ?? []) {
        precondition(reading.title == raw["title"] as? String && reading.value == raw["value"] as? String)
        precondition(reading.note == raw["note"] as? String && reading.control == nil)
      }
    }
    var empty = current
    empty["apps"] = [ObjectMap]()
    empty["observerCoverage"] = ["rows":[["title":"Missing value"],
      ["title":"Example","value":"Unknown","control":"camera","action":"Open","state":"review"]]]
    let coverageOnly = AIPrivacyDisplay(empty,managed:false)
    precondition(coverageOnly.tools.isEmpty && coverageOnly.coverage.count == 1)
    precondition(coverageOnly.coverage.first?.control == nil && coverageOnly.coverage.first?.state == "info")
    let tools = AIPrivacyDisplay(current,managed:false).tools
    precondition(tools.first?.id == "codex" && Set(tools.map(\.id)) == ["codex","claude","ollama"])
    precondition(tools[0].active == true && tools[1].active == nil)
    precondition(tools[0].sections.map(\.id) == ["settings","activity","permissions"])
    precondition(tools[0].section("settings",step:1)?.id == "activity")
    precondition(tools[0].section("settings",step:-1)?.id == "permissions")
    precondition(tools[0].section("permissions",step:1)?.id == "settings")
    precondition(tools[0].sections[0].rows.count >= 12)
    let settings = tools[0].sections[0]
    precondition(settings.reviews.count == 1 && settings.rows[settings.reviews[0]].value == "Never ask")
    precondition(tools[0].sections[1].reviews.isEmpty)
    precondition(tools[0].reviews.first?.section == "settings" && tools[0].reviews.first?.index == settings.reviews[0])
    precondition(tools[0].sections[1].rows.contains { $0.title == "Established TCP" })
    let flagged = AIPrivacyDisplay(privacyReport(managed:true,listener:true),managed:true).tools[0]
    precondition(flagged.reviews.map(\.section) == ["settings","activity"])
    precondition(Set(flagged.reviews.map(\.id)).count == 2)
    precondition([AIPrivacyDisplay.Control.files,.disk,.camera,.automation].allSatisfy(controls(current).contains))
    precondition(controls(current,true).isEmpty)
    for os in ["macOS","Windows","Linux"] {
      let report = privacyReport(managed:true,platform:os)
      let remote = AIPrivacyDisplay(report,managed:true).tools
      precondition(controls(report).isEmpty && controls(report,true).isEmpty)
      precondition(remote.first?.sections[0].rows.map(\.value) == tools[0].sections[0].rows.map(\.value))
      if os == "Linux" {
        precondition(remote.first { $0.id == "ollama" }?.active == true)
        precondition(remote.contains { $0.id == "gpt4all" })
      }
    }
    let expired = AIPrivacyDisplay(current,managed:false,historical:true)
    precondition(expired.tools.count == tools.count && expired.tools[0].sections[2].rows.allSatisfy { $0.control == nil })
    precondition(AIPrivacyDisplay(privacyReport(historical:true),managed:true).tools.count == tools.count)
    for (key,value) in ["historical":true,"detailed":false,"platform":"Linux","state":"historical"] as ObjectMap {
      var invalid = current
      invalid[key] = value
      precondition(controls(invalid).isEmpty)
    }
    var invalid = current
    invalid["historical"] = nil
    precondition(controls(invalid).isEmpty)
    var app:ObjectMap = ["id":"codex","name":"Codex","detected":true,"active":false]
    let rows:[ObjectMap] = [["title":"Files","value":"Unknown","control":"files"],
                            ["title":"Files","value":"Unknown","control":"other","action":"Open"]]
    app["sections"] = [["id":"permissions","title":"OS permissions","rows":rows] as ObjectMap]
    invalid = current
    invalid["apps"] = [app,app,["id":"ollama","name":"Ollama","detected":false] as ObjectMap]
    let partial = AIPrivacyDisplay(invalid,managed:false).tools
    precondition(partial.count == 1 && partial[0].active == false && controls(invalid).isEmpty)
    precondition(partial[0].section("activity")?.id == "permissions")
    invalid["detailed"] = false
    precondition(AIPrivacyDisplay(invalid,managed:false).tools.isEmpty)
    print("PASS • detected app settings, activity, unknown states and local-only permission guidance")
  }
}
