import SwiftUI

// Run the real dashboard state and background history reader with a temporary HOME.
// No application delegate, provider login, polling or desktop windows are started.
@main struct DashboardTests {
  static func accessibility() {
    typealias Preferences = ViewerAccessibility
    let minimum = CGSize(width:890,height:610)
    for value in [0,99,100,114,115,130,175] {
      let scale = CGFloat(value == 115 || value == 130 ? value : 100)/100
      let small = Preferences.Viewport(size:minimum,minimum:minimum,percent:value)
      precondition(small.scale == scale && small.layout == minimum)
      precondition(small.axes.contains(.horizontal) == (scale > 1))
      precondition(small.axes.contains(.vertical) == (scale > 1))
      precondition(small.rendered.width == minimum.width*scale)
      let wide = Preferences.Viewport(size:CGSize(width:1600,height:980),minimum:minimum,percent:value)
      precondition(wide.axes.isEmpty && abs(wide.rendered.width-1600) < 0.001)
      precondition(abs(wide.rendered.height-980) < 0.001)
    }
    let spoken = Preferences.row("Monday",columns:["This computer","Lab"],values:["0","—"],note:"Partial day")
    precondition(spoken == "Monday, This computer 0, Lab unavailable, Partial day")
    precondition(Preferences.row("Friday",columns:["Host"],values:[]) == "Friday, Host unavailable")
    precondition(Preferences.redraw(quiet:false,previous:100,next:101))
    precondition(Preferences.redraw(quiet:true,previous:nil,next:100))
    precondition(!Preferences.redraw(quiet:true,previous:100,next:129))
    precondition(Preferences.redraw(quiet:true,previous:100,next:130))
    precondition(Preferences.redraw(quiet:true,previous:100,next:99))
    let store = Store()
    let prefs = UserDefaults(suiteName:"app.agentmeter.testing." + UUID().uuidString)!
    prefs.setVolatileDomain([Preferences.quiet:true],forName:UserDefaults.argumentDomain)
    store.settings = prefs
    var capture = History().snapshot()
    let start = 1_800_000_000
    capture.meter.updated = start
    store.displayReading(capture)
    capture.meter.updated += 5
    store.displayReading(capture)
    precondition(store.data?.meter.updated == start)
    capture.timers = TimerSummary(asOf:start+5,active:0,expired:1,earliestExpired:start+4)
    store.displayReading(capture)
    precondition(store.data?.timers?.expired == 1 && store.data?.meter.updated == start+5)
    capture.meter.updated += 30
    store.displayReading(capture)
    precondition(store.data?.meter.updated == start+35)
    prefs.removeVolatileDomain(forName:UserDefaults.argumentDomain)
    print("PASS • dashboard scaling, named readings and quiet display cadence")
  }
  static func navigation() {
    accessibility()
    MachineDashboardPanels.verifyPrivacyDisplay()
    let primary = DashboardArea.primary
    // Every local page has a managed destination. The two Fleet pages are
    // controller operations themselves and never recurse through inspect.
    let local = Set(DashboardPage.allCases.map { $0.area.title + "/" + $0.title })
    // Security explicitly uses the scoped doctor report, with no automatic inspection.
    var destinations: Set<String> = ["Fleet/Machines", "Fleet/Management","Security & Privacy/Security & Privacy"]
    for name in FleetToolQuery.Name.allCases {
      let route = name.titles
      destinations.insert(route.area + "/" + route.page)
    }
    precondition(local == destinations,
      "SwiftUI and Fleet routes differ: \(local.symmetricDifference(destinations).sorted())")
    precondition(primary.map(\.title) == ["Activity","Usage","Performance","Storage","Local AI","Fleet","Diagnostics","Security & Privacy"])
    let pages = primary.flatMap(\.pages)
    precondition(pages.map(\.rawValue) == [2,11,0,9,3,12,1,10,5,7,13,8,14,4,15,16])
    precondition(pages.count == DashboardPage.allCases.count - 1)
    for area in primary {
      for page in area.pages {
        precondition(page.area == area && DashboardPage.launch(page.rawValue) == page)
        precondition(page.adjacent(1).adjacent(-1) == page)
      }
      precondition(area.pages.first!.adjacent(-1) == area.pages.last!)
    }
    precondition(DashboardPage.launch(6) == .agents && DashboardPage.launch(100) == .agents)
    let store = Store()
    precondition(store.page == .agents)
    store.show(9)
    precondition(store.page == .analytics && store.page.area == .usage)
    store.cycleSection(1)
    precondition(store.page == .quotas)
    store.navigate(.storage)
    precondition(store.page.area == .storage && !store.isResourcePage)
    store.cycleSection(1)
    precondition(store.page == .liveIO && store.tab == 5 && store.isResourcePage &&
                 store.span == "Live" && store.sorting == "Writes")
    store.frozen = History().snapshot()
    store.cycleSection(-1)
    precondition(store.page == .storage && store.frozen == nil)
    store.show(1)
    precondition(store.sorting == "CPU")
    store.navigate(.settings)
    store.cycleSection(1)
    precondition(store.tab == 6)
    store.requestSessionSearch()
    precondition(store.page == .agents && store.findRequested)
    store.navigate(.storage)
    precondition(!store.findRequested)
    let inspector = Store()
    inspector.group = "Live agents"
    store.inspector = inspector
    store.requestSessionSearch()
    precondition(inspector.findRequested && store.inspector === inspector && !store.findRequested)
    inspector.group = "Models"
    store.requestSessionSearch()
    precondition(store.inspector == nil && store.findRequested && store.page == .agents)
    print("PASS • stable launch IDs, contextual navigation, keyboard search, cycling and separate Storage / Live I/O")
  }
  @MainActor static func storageDisplays() throws {
    let folderID = UUID().uuidString.lowercased()
    var chosen: [String: Any] = ["id":folderID,"workingDirectoryEnabled":false]
    precondition(StorageWorkingDirectoryControl(folder:chosen).action == nil)
    chosen["workingDirectorySupported"] = true
    precondition(StorageWorkingDirectoryControl(folder:chosen).action ==
      ["folders","context","--id",folderID,"--working-directory","on","--apply"])
    chosen["workingDirectoryEnabled"] = true
    precondition(StorageWorkingDirectoryControl(folder:chosen).action ==
      ["folders","context","--id",folderID,"--working-directory","off","--apply"])
    chosen["workingDirectorySupported"] = false
    precondition(StorageWorkingDirectoryControl(folder:chosen).action == nil)
    let url = URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent("storage-panel.fixture")
    guard let report = try JSONSerialization.jsonObject(with:Data(contentsOf:url)) as? [String:Any],
          let hardware = report["devices"] as? [String:Any],
          var device = (hardware["devices"] as? [[String:Any]])?.first,
          var delta = device["change"] as? [String:Any], var observed = delta["observed"] as? [String:Any]
    else { fatalError("Storage panel fixture is incomplete") }
    StorageEvidencePanels.run(report)
    let display = StorageDriveDisplay(item:device)
    precondition(display.status.contains(DiskFormat.percent(8)))
    precondition(display.interval?.contains(DiskFormat.bytes(368_000_000_000)) == true)
    let values = Dictionary(uniqueKeysWithValues:display.observationRows)
    precondition(values["Host writes"]?.contains(DiskFormat.bytes(367_000_000_000)) == true)
    precondition(values["AI process writes"]?.contains(DiskFormat.bytes(187_000_000_000)) == true)
    precondition(values["AI process writes"]?.contains(DiskFormat.percent(84.79)) == true)
    precondition(values["Direct apps"] == DiskFormat.bytes(153_000_000_000))
    precondition(values["Child processes"] == DiskFormat.bytes(34_000_000_000))
    precondition(display.observationNote.contains("Partial") && display.observationNote.contains("Wear cannot be assigned"))
    device["percentUsed"] = 255
    device["percentUsedAtLeast"] = true
    observed["ioKind"] = "transfer"
    delta["observed"] = observed
    device["change"] = delta
    let fallback = StorageDriveDisplay(item:device)
    precondition(fallback.endurance == "≥" + DiskFormat.percent(255))
    precondition(fallback.observationRows.contains { $0.0 == "AI transfers" } && fallback.observationNote.contains("network"))
    device["state"] = "stale"
    device["health"] = "unknown"
    device["observedHealth"] = "warning"
    delta["state"] = "historical"
    device["change"] = delta
    let prior = StorageDriveDisplay(item:device)
    precondition(prior.historical && prior.needsAttention && prior.status.contains("Warning at last check"))
    precondition(prior.status.contains(DiskFormat.date(device["sampledAt"])))
    precondition(prior.interval?.contains("Last interval") == true && !prior.observationRows.isEmpty)
    let alerts = StorageDriveDisplay.alerts(["alerts":["current":1,"historical":2]])
    precondition(alerts?.contains("1 current") == true && alerts?.contains("2 historical") == true)
    precondition(StorageDriveDisplay.alerts(["alerts":["current":0,"historical":0]]) == nil)
    delta["state"] = "counter-reset"
    device["change"] = delta
    let reset = StorageDriveDisplay(item:device)
    precondition(reset.interval == nil && reset.observationRows.isEmpty && reset.comparisonNote != nil)

    // No system probe. A single explicit consent gates each query, and the
    // native cancel button must stop the same worker as a closed sheet.
    func wait(_ ready: () -> Bool) {
      let limit = Date(timeIntervalSinceNow:5)
      while !ready() && Date() < limit { RunLoop.main.run(until:Date(timeIntervalSinceNow:0.01)) }
      precondition(ready())
    }
    guard let writers = report["writerDetails"] as? [String:Any],
          let route = StorageWriterRoute(report),
          let finding = report["writerFinding"] as? [String:Any],
          let first = (report["series"] as? [[String:Any]])?.first,
          let period = StorageWriterRoute(first) else { fatalError("Missing writer fixture") }
    let root = ["storage","writers","--since","1797811200","--until","1798416000","--by"]
    let end = ["--labels","--limit","100","--json"]
    precondition(route.arguments == root + ["chain"] + end)
    precondition(period.from == 1797811200 && period.until == 1797897600)
    let utc = StorageDates(["selections":["--timezone":"UTC"]])
    let central = StorageDates(["timeZone":"America/Chicago"])
    let monday = Date(timeIntervalSince1970:Double(period.from))
    precondition(utc.period(period.from,period.until-1).hasSuffix(" · UTC"))
    precondition(utc.zone.secondsFromGMT(for:monday) == 0 && central.zone.secondsFromGMT(for:monday) == -6*3600)
    precondition(utc.stamp(period.from) != central.stamp(period.from))
    precondition(utc.label(monday,hourly:false,shortRange:true,detailed:false) !=
                 central.label(monday,hourly:false,shortRange:true,detailed:false))
    precondition(StorageDates(["timeZone":"private-name"]).name == nil)
    let dueRule: [String:Any] = ["state":"enabled","everyHours":6,"lastAttempt":period.from,
                                 "nextAt":period.from + 21_600]
    let saved = utc.scheduleRows(dueRule)
    precondition(saved.map { $0.1 } == ["Every 6 hours",utc.stamp(period.from + 21_600),utc.stamp(period.from)])
    precondition(utc.scheduleRows(["state":"manual"]).first?.1 == "Manual only")
    precondition(utc.scheduleRows(["state":"unavailable"]).first?.1 == "Unavailable")
    precondition(utc.scheduleRows([:]).isEmpty)
    var earlier = writers
    earlier["summary"] = ["comparison":"inclusive-children"]
    precondition(StorageWriterDocument(earlier,route:route)?.caveat.contains("count child writes twice") == true)
    precondition(StorageWriterDocument(writers,route:period) == nil)
    let cached = StorageWriterModel(route:route,cached:writers) { _ in fatalError("Unexpected reread") }
    cached.load(route)
    precondition(!cached.busy && cached.report?.rows.count == 2)
    precondition(StorageWriterRoute(report,finding:finding)?.remoteArguments ==
      root + ["chain","--limit","100","--json","--filter-by","tool","--filter","1234567890abcdef"])
    precondition(route.focusing(["key":"--labels"]) == nil && StorageWriterRoute.Group.allCases.count == 8)
    let queries = DispatchSemaphore(value:0)
    let writerView = StorageWriterModel(route:route) { args in
      precondition(!Thread.isMainThread && args.contains("--labels"))
      var result = writers
      result["by"] = args[7]
      queries.signal()
      return result
    }
    writerView.load(route)
    wait { !writerView.busy }
    guard let rows = writerView.report?.rows, rows.count == 2,
          let focus = route.focusing(rows[1]) else { fatalError("Missing writer rows") }
    precondition(queries.wait(timeout:.now()) == .success)
    precondition(focus.arguments == root + ["run"] + end + ["--filter-by","chain","--filter","0026ff3035d8a2f3"])
    writerView.selected = 1
    writerView.load(focus)
    wait { !writerView.busy }
    precondition(queries.wait(timeout:.now()) == .success && writerView.route == focus)
    writerView.back()
    precondition(!writerView.busy && writerView.route == route && writerView.selected == 1)
    precondition(queries.wait(timeout:.now()) == .timedOut)
    var remote: [[String]] = []
    var transfer = writers
    transfer["ioKind"] = "transfer"
    let snapshot = StorageWriterModel(snapshot:transfer) { remote.append($0) }
    precondition(snapshot.report?.caveat.contains("network") == true)
    snapshot.selected = 1
    snapshot.load(route)
    precondition(remote.isEmpty)
    snapshot.group(.job)
    precondition(remote == [root + ["job","--limit","100","--json"]] && snapshot.route == route)
    precondition(queries.wait(timeout:.now()) == .timedOut)
    print("PASS • writer filters, time boundaries, cached backtracking and immutable Fleet reports")

    let audit = StorageAuditController()
    audit.start { _ in fatalError("No consent") }
    precondition(audit.started == nil)
    audit.allowed = true
    audit.seconds = 12
    audit.start { args in
      precondition(args == ["storage","audit","--seconds","12","--start","--json"] && !Thread.isMainThread)
      return ["state":"partial","elapsedMs":12000,"observedWriteBytes":30_000_000,
              "controllerWriteBytes":NSNull(),"aiWriteBytes":20_000_000,
              "directWriteBytes":0,"childWriteBytes":20_000_000,"notes":["Incomplete"]]
    }
    wait { audit.started == nil }
    guard let result = audit.result else { fatalError("No disk result") }
    precondition(!audit.allowed && result.status.contains("Partial") && result.notes == ["Incomplete"])
    precondition(result.readings.map(\.value).suffix(5) == [DiskFormat.bytes(30_000_000),"—",DiskFormat.bytes(20_000_000),
                                                          DiskFormat.bytes(0),DiskFormat.bytes(20_000_000)])
    audit.start { _ in fatalError("Consent reused") }
    audit.allowed = true
    audit.showNames = true
    audit.start { args in
      precondition(args.last == "--labels")
      let linked: [String:Any] = ["provider":"Claude","chain":["Claude","clang"],"writeBytes":318000,"samples":5]
      return ["state":"reported","writers":[linked]]
    }
    wait { audit.started == nil }
    precondition(!audit.showNames && audit.result?.writers.first?.label.contains("Claude → clang") == true)
    precondition(audit.result?.writers.first?.value.contains(DiskFormat.bytes(318000)) == true)
    let started = DispatchSemaphore(value:0)
    audit.allowed = true
    audit.start { args in
      precondition(!args.contains("--labels"))
      started.signal()
      let limit = Date(timeIntervalSinceNow:5)
      while !Task.isCancelled && Date() < limit { Thread.sleep(forTimeInterval:0.005) }
      precondition(Task.isCancelled)
      return ["state":"reported","observedWriteBytes":500]
    }
    precondition(started.wait(timeout:.now()+5) == .success)
    audit.stop()
    wait { audit.started == nil }
    precondition(audit.result?.status.contains("cancelled") == true && audit.result?.readings.isEmpty == true)
    print("PASS • Storage device changes, matched process evidence, audit consent and cancellation")
  }
  static func offlineActivity(_ fixture:URL) throws {
    let root = fixture.appendingPathComponent("offline-activity")
    let context = EngineContext(home:root,support:root.appendingPathComponent("storage"),sources:Source.defaults)
    try EngineContext.$active.withValue(context) {
      try ensureSupport()
      let now = epoch()
      let writer = try Archive(write:true)
      let closed = ExecutionTurn(source:0,session:"CX-closed",key:ExecutionTurn.key("closed")!,
                                 started:now-80,ended:now-12,aborted:false)
      let open = ExecutionTurn(source:0,session:"CX-open",key:ExecutionTurn.key("open")!,
                               started:now-90,aborted:false)
      let completed = Fact(time:now-5,source:0,model:"demo",session:closed.session,
                           counts:Counts(fresh:13),turnKey:closed.key)
      let running = Fact(time:now-6,source:0,model:"demo",session:open.session,
                         counts:Counts(fresh:17),turnKey:open.key)
      let helper = Fact(time:now-10,source:1,model:"demo",session:"CC-parent",counts:Counts(fresh:5))
      try writer.save([("finished",completed),("busy",running),("child",helper)],changes:[:],samples:[],
                      helperLinks:[(1,"child","CC-parent","worker")],turns:[closed,open])
      let earlier = History()
      earlier.tick(now-30)
      earlier.turn(closed.session,0,now-80,true,archivedKey:closed.key)
      try JSONEncoder().encode(earlier.snapshot().meter).write(to:cache)
      let collector = Collector()
      try collector.queue.sync {
        try EngineContext.$active.withValue(context) {
          guard try collector.claimWriter() else { fatalError("Missing activity test lease") }
          try collector.restore()
          let h = collector.h
          precondition(h.lastSeen[closed.session]?.signal == "Codex turn ended")
          precondition(h.lastSeen[open.session]?.busySince == open.started)
          precondition(h.snapshot().meter.busyCount == 1)
          precondition(h.children["CC-parent"]?["worker"]?.time == helper.time)
          precondition(h.pending.isEmpty && h.turns.isEmpty)
          let comparison = History()
          comparison.tick(h.now)
          try writer.visit(h.since,h.now+1,helpers:true) { id, f in
            comparison.record(id,f.source,f.model,f.session,f.time,f.counts,turnKey:f.turnKey)
            if let helper = f.helper { comparison.child(f.session,helper,f.time,f.model) }
          }
          _ = try DesktopSession.applySignals(comparison,db:writer,signals:[],impact:nil)
          let native = h.snapshot().meter, portable = comparison.snapshot().meter
          precondition(native.estimatedByProvider == portable.estimatedByProvider)
          precondition(native.totalToday == portable.totalToday && native.childCount == portable.childCount)
        }
      }
    }
    print("PASS • native and portable restore agree on finished, running and helper activity with logs offline")
  }

  // Use the actual writer lease and collector queue with a disposable archive.
  // Do not start monitoring, file watchers or provider checks.
  static func retention(_ fixture: URL) throws {
    let context = EngineContext(home: fixture, support: fixture.appendingPathComponent("retention"), sources: Source.defaults)
    try EngineContext.$active.withValue(context) {
      try ensureSupport()
      let now = epoch()
      let expired = midnight(now) - 10
      let old = Fact(time: expired, source: 0, model: "demo", session: "CX-a", counts: Counts(fresh: 5))
      let today = Fact(time: now, source: 0, model: "demo", session: "CX-b", counts: Counts(fresh: 2))
      try Archive(write: true).save([("old", old), ("today", today)], changes: ["cursor": 10], samples: [])
      let collector = Collector()
      try collector.queue.sync {
        try EngineContext.$active.withValue(context) {
          guard try collector.claimWriter() else { fatalError("Missing test writer lease") }
          try collector.restore()
          precondition(collector.h.snapshot().meter.week[0].total == 7)
          let command = ["retention", "--days", "1"]
          let preview = try IndexCommand.run(command, now: now)
          guard let revision = preview["revision"] as? String else { fatalError("Retention preview missing") }
          precondition(preview["eventsToExpire"] as? Int == 1)
          do {
            _ = try IndexCommand.run(command + ["--backup-first", "--revision", revision, "--apply"], now: now)
            fatalError("A competing retention writer acquired the native collector's lease")
          } catch let error as EngineFailure { precondition(error.code == 2) }
          let result = try collector.applyRetention(1, revision: revision)
          guard let backup = result["backup"] as? String else { fatalError("Retention backup missing") }
          precondition(IndexBackup.list(Archive.file).contains(backup))
          let cached = collector.h.snapshot(reuseTimeline: true)
          precondition(cached.meter.week[0].total == 2 && cached.meter.today[0].total == 2)
          precondition(cached.time.days.dropLast().allSatisfy { $0.dropFirst().allSatisfy { $0 == 0 } })
          collector.h.record("late", 0, "demo", "CX-a", expired, Counts(fresh: 13))
          precondition(collector.h.pending.isEmpty)
          let saved = try Archive()
          let count = try saved.eventCount(0, now + 1, limit: 3)
          let positions = try saved.positions()
          precondition(count == 1 && positions["cursor"] == 10)
        }
      }
    }
    print("PASS • native collector retention, writer exclusion, backup and live history refresh")
  }

  // Alternate the real native scheduler and the portable reader on one set
  // of cursors. Trigger the missed-notification path without starting FSEvents.
  static func collectorHandoff(_ fixture:URL) throws {
    let root = fixture.appendingPathComponent("handoff")
    let log = root.appendingPathComponent(".codex/sessions/project.jsonl")
    try fm.createDirectory(at:log.deletingLastPathComponent(),withIntermediateDirectories:true)
    let context = EngineContext(home:root,support:root.appendingPathComponent("storage"),sources:Source.defaults)
    let now = epoch()
    func record(_ id:String) throws -> Data {
      let usage = ["input_tokens":12,"cached_input_tokens":3,"output_tokens":2]
      let payload:[String:Any] = ["response_id":id,"model":"demo","usage":usage]
      let row:[String:Any] = ["type":"token_usage_record","payload":payload,
                              "timestamp":ISO8601DateFormatter().string(from:dateAt(now-5))]
      return try JSONSerialization.data(withJSONObject:row) + Data([10])
    }
    func append(_ data:Data) throws {
      let file = try FileHandle(forWritingTo:log)
      defer { try? file.close() }
      _ = try file.seekToEnd()
      try file.write(contentsOf:data)
    }
    func native(_ body:(Collector) throws -> Void) throws {
      let collector = Collector()
      try collector.queue.sync {
        try EngineContext.$active.withValue(context) {
          guard try collector.claimWriter() else { fatalError("Missing native test writer lease") }
          try collector.restore()
          collector.scan()
          try body(collector)
        }
      }
    }
    try EngineContext.$active.withValue(context) {
      let a = try record("a"), b = try record("b"), c = try record("c")
      try (a + b.dropLast()).write(to:log)
      let initial = try UsageIndex.update(now:now,budgetMS:0)
      precondition(initial.events == 1 && initial.unfinished == 1)
      try native { collector in
        precondition(collector.queueFiles.isEmpty)
        collector.commit()
        let db = try Archive()
        let first = try db.coverage()
        precondition(first["unfinished"] as? Int == 1)
        try append(Data([10]))
        collector.followRecent()
        precondition(collector.changed.remove(log.path) != nil)
        collector.read(log)
        collector.commit()
        let second = try db.coverage()
        precondition(second["partial"] as? Bool == false)
        precondition(collector.h.snapshot().meter.week[0].total == 28)
        try append(c.dropLast())
        collector.read(log)
        collector.commit()
        let third = try db.coverage()
        precondition(third["unfinished"] as? Int == 1)
      }
      try append(Data([10]))
      let completed = try UsageIndex.update(now:now,budgetMS:0)
      precondition(completed.events == 1 && completed.bytes == c.count && !completed.partial)
      try native { collector in
        precondition(collector.queueFiles.isEmpty && collector.h.snapshot().meter.week[0].total == 42)
        try record("d").write(to:log,options:.atomic)
        let sample:[String:Any] = ["type":"event_msg","payload":["type":"token_count",
          "rate_limits":["primary":["window_minutes":300,"used_percent":17,"resets_at":now+86400]]],
          "timestamp":ISO8601DateFormatter().string(from:dateAt(now-9*86400))]
        try append(JSONSerialization.data(withJSONObject:sample) + Data([10]))
        collector.scan()
        precondition(collector.queueFiles.map(\.path) == [log.path])
        collector.batch()
        precondition(collector.h.snapshot().meter.week[0].total == 56)
      }
      let check = try UsageIndex.update(now:now,budgetMS:0)
      precondition(check.events == 0 && check.bytes == 0 && !check.partial)
      let archived = try Archive().quotaSamples(0,now)
      precondition(archived.count == 1 && archived.first?.used == 17)
    }
    print("PASS • native and portable handoff, partial lines, missed file events and rotation")
  }

  static func settle(_ state:Store) {
    let deadline = Date().addingTimeInterval(8)
    while state.loading && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
    precondition(!state.loading && state.period.notice.isEmpty)
  }
  static func cacheDisplays() {
    let now = midnight(epoch()) + 12 * 3600
    let history = History()
    history.tick(now)
    let missing = Counts(fresh:10)
    let zero = Counts(fresh:10,telemetry:["cache-observed":1])
    let reads = Counts(fresh:10,cached:30)
    history.record("missing",0,"model","CX-active",now-80,missing)
    var data = history.snapshot()
    precondition(Glance.reading(27,data) == "—")
    precondition(UsageRow(label:"Legacy",c:missing,color:.white).cache.label == "—")
    precondition(UsageRow(label:"Legacy",c:reads,color:.white).cache.label == "30*")
    history.record("explicit",1,"model","CC-zero",now-60,zero)
    data = history.snapshot()
    precondition(Glance.reading(27,data) == "0*")
    precondition(UsageRow(label:"Measured",c:data.meter.today[1],color:.white).cache.label == "0")
    history.record("reads",0,"model","CX-active",now-75,reads)
    data = history.snapshot()
    precondition(Glance.reading(27,data) == "30*")
    precondition(Glance.reading(7,data) == "50.0%*")
    let store = Store()
    let tiles = SessionView(store:store,d:data)
    precondition(tiles.detail(7) == "2 / 3 reporting" && tiles.detail(27) == tiles.detail(7))
    for window in ["Today","5h","7 days"] {
      let values = UsageComparison.Values(data.meter,window:window,metric:"Cache reads",visible:[0,1])
      precondition(values.totalLabel == "30*" && values.share(0) == 1 && values.share(1) == 0)
      precondition(values.cacheHints[0]?.hasPrefix(window + " · 1 of 2") == true)
      precondition(values.difference(0,from:1) == "—")
      let full = UsageComparison.Values(data.meter,window:window,metric:"Input",visible:[0,1])
      precondition(full.total == 30 && full.difference(0,from:1) == "+10")
    }
    let activity = data.activity["CX-active"]!
    let trend = AgentDetail.trend(activity,metric:"Cache reads",now:now)
    precondition(trend.partial == [now-120])
    precondition(trend.points.last?.1 == -1 && trend.points[28].1 == 30)
    let chart = Plot("Cache reads",.white,trend.points,"n",bars:true,partial:trend.partial)
    precondition(chart.pointLabel((now-120,30)).contains("partial"))
    precondition(chart.pointLabel((now,-1)) == "Unknown")
    let empty = Plot("Cache reads",.white,[(now,-1)],"n",bars:true)
    precondition(empty.peakLabel == "Unknown")
    precondition(empty.nextIndex(from:nil,forward:false) == 0)
    precondition(Plot("Missing",.white,[],"n").nextIndex(from:nil,forward:true) == nil)
    let gaps = Plot("Activity",.white,[(2,5),(3,7),(100,10)],"n",selected:3)
    precondition(gaps.nextIndex(from:nil,forward:false) == 0)
    precondition(gaps.nextIndex(from:nil,forward:true) == 2)
    precondition(gaps.nextIndex(from:2,forward:true) == 2)
    precondition(gaps.nextIndex(from:0,forward:false) == 0)
    store.value = "Cache reads"
    let view = HistoryView(store:store)
    var period = Period()
    period.step = 60
    func add(_ c:Counts,_ at:Int) {
      period.add(Fact(time:at,source:0,model:"test",session:"CX-test",counts:c))
    }
    add(missing,now-180)
    add(zero,now-120)
    add(missing,now)
    add(reads,now)
    precondition(view.plot(period).map { $0.1 } == [-1,0,-1,30])
    precondition(view.partialSlots(period) == [now])
    precondition(view.score(period.hours[now-180]!) == -1)
    let row = UsageRow(label:"Test",c:period.overall.counts,color:.white,coverage:period.overall)
    precondition(row.cache.label == "30*" && row.cache.known == 2 && row.cache.records == 4)
    store.value = "Records with reads"
    precondition(view.score(period.hours[now-180]!) == -1 && view.score(period.overall) == 1)
    print("PASS • native cache evidence in widgets, usage tables, provider comparisons and chart labels")
  }
  static func main() throws {
    let fixture = URL(fileURLWithPath:CommandLine.arguments[1]).resolvingSymlinksInPath()
    precondition(home.resolvingSymlinksInPath().path == fixture.path)
    try ensureSupport()
    navigation()
    MainActor.assumeIsolated {
      PrivateReviewViewTests.run()
      SecurityAlertsMacTests.run()
      AgentAccessMacTests.run()
      GlanceMacTests.run()
      ForecastMacTests.run()
    }
    try MainActor.assumeIsolated { try managedTools() }
    try MainActor.assumeIsolated { try MachineDashboardPanels.verify() }
    try MainActor.assumeIsolated { try storageDisplays() }
    cacheDisplays()
    try retention(fixture)
    try offlineActivity(fixture)
    try collectorHandoff(fixture)
    try collectorTiming(fixture)
    precondition(FleetPeer.aliases("Host lab msi *.company\n# Host blocked\nHost -V") == ["lab","msi"])
    for os in ["macos","linux","windows"] {
      let draft = FleetForm(after:RemoteSetup(host:"installer",os:os,install:true,windows:os != "windows"))
      precondition(draft.windows == (os == "windows") && !draft.models && draft.name.isEmpty && !draft.hub)
    }
    for host in ["-v","name;exit","spaces here","@x","a/b","*.local","x\n",""] {
      precondition(FleetPeer(host:host,windows:true,models:false).arguments==nil)
    }
    let remote=FleetPeer(host:"lab",windows:false,models:false)
    precondition(remote.arguments?.last?.contains("--models")==false)
    let now=epoch()
    let response=Data(#"{"version":1,"id":"lab","platform":"Linux","sampleSeconds":1,"cores":4,"timestamp":\#(now),"linked":0,"measured":0,"runtimes":[],"models":[],"private":"discard"}"#.utf8)
    guard let remoteReport=remote.accept(response,now:now) else { fatalError("Invalid host report") }
    precondition(remoteReport.models==nil && remote.accept(response,now:now+200)==nil)
    precondition(remote.accept(Data(count:16385),now:now)==nil)
    precondition(FleetPeer(host:"other",windows:false,models:true).accept(response,now:now)==nil)
    precondition(FleetPeer(host:"lab",windows:true,models:true).accept(response,now:now)==nil)
    let window=FleetReading(tool:"Claude",values:["sourceIndex":1,"minutes":300,"usedPct":0,"remainingPct":100,"observed":Double(now),"reset":Double(now+5)])
    precondition(window.valid("quotas") && window.current(now) && !window.current(now+5))
    try FleetHub.add(remote)
    precondition(FleetHub.list()==[remote])
    var detail=remoteReport
    detail.readings=["quotas":[window],"agents":[FleetReading(tool:"Claude",model:"opus",values:["total":300])]]
    let snapshotData=try JSONEncoder().encode(detail)
    guard let stripped=remote.accept(snapshotData,now:now) else { fatalError("Missing detailed report") }
    precondition(stripped.readings?["agents"]?.first?.model==nil)
    try FleetHub.save(stripped,for:remote)
    precondition(MachineReport.read(FleetHub.file(remote))?.history?.count==1)
    try FleetHub.remove(remote)
    do { try FleetHub.save(stripped,for:remote); fatalError("Reconnected after removal") } catch {}
    precondition(!fm.fileExists(atPath:FleetHub.file(remote).path))
    precondition(remote.accept(Data(count:524289),now:now)==nil)
    let encoded=try JSONEncoder().encode(remoteReport)
    precondition(!String(decoding:encoded,as:UTF8.self).contains("private"))
    try fm.createDirectory(at:MachineReport.direct,withIntermediateDirectories:true)
    try encoded.write(to:MachineReport.direct.appendingPathComponent("lab.agentmeter.json"))
    try encoded.write(to:fixture.appendingPathComponent("lab.agentmeter.json"))
    let combined=MachineReport.combined(fixture)
    precondition(combined.items.count==1 && combined.ignored==1)
    precondition(combined.connections["lab"]=="ssh")
    var localCost=Savings()
    for i in localCost.periods.indices {
      localCost.periods[i].counts=Counts(fresh:180000,cached:20001,output:2000)
      localCost.periods[i].longCounts=Counts(fresh:90000,cached:10001,output:1000)
      localCost.periods[i].records=2
      localCost.periods[i].longRecords=1
    }
    detail.localUsage=localCost.numeric
    precondition(detail.valid)
    let (cost,covered,hosts)=MachineReport.comparison([detail],now)
    precondition(covered==1 && hosts==1 && abs(ClaudePrice.list[2].estimate(cost.periods[0])-0.05760005)<1e-10)
    let stale=try JSONDecoder().decode(MachineReport.self,from:Data(String(decoding:response,as:UTF8.self).replacingOccurrences(of:String(now),with:String(now-200)).utf8))
    let fallback=MachineReport.merge(.init(items:[stale]),.init(items:[detail]),now:now)
    precondition(fallback.items.count==1 && fallback.connections["lab"]=="folder")
    detail.localUsage?[0]["longInput"]=999999
    precondition(!detail.valid)
    print("PASS • SSH aliases, host binding, expiry, size, privacy and direct / shared duplicates")
    var interval = Load(t:100, seconds:10, cores:8, physical:1000, systemCPU:nil, swap:nil,
      thermal:"Unknown", diskRead:nil, diskWrite:nil, direct:nil, children:nil, other:nil, visible:0, sampled:0)
    interval.runtimeObservedSeconds=0
    var pieces = Array(repeating:interval,count:6)
    pieces[0].runtimeObservedSeconds=10
    pieces[0].runtimeCPU=100
    let sparse = Collector.average(pieces)
    precondition(sparse.runtimeCPU==100 && sparse.runtimeObservedSeconds==10 && sparse.seconds==60)
    for i in 1..<6 { pieces[i].runtimeObservedSeconds=10; pieces[i].runtimeCPU=0 }
    let full = Collector.average(pieces)
    precondition(full.runtimeObservedSeconds==60 && abs((full.runtimeCPU ?? 0)*0.6-10)<0.001)
    let pricing = PriceEditor()
    pricing.select("")
    precondition(pricing.values[0] == "0.0")
    pricing.changeID("   CLAUDE-opus-5-6 ")
    precondition(pricing.values.count == 8 && pricing.values[0] == "4.0")
    pricing.values[0] = "-1"
    pricing.update(remove:false)
    precondition(pricing.saved.isEmpty)
    pricing.values[0] = "12.75"
    pricing.changeID("Claude-Opus-5-6  ")
    precondition(pricing.values[0] == "12.75")
    pricing.update(remove:false)
    let overrides = try PriceBook.load()
    precondition(overrides["claude-opus-5-6"]?.first == 12.75)
    pricing.changeID("brand-new")
    precondition(pricing.values[0] == "0.0")
    pricing.changeID(" CLAUDE-OPUS-5-6 ")
    precondition(pricing.saved[pricing.modelID] != nil && pricing.values[0] == "12.75")
    pricing.update(remove:true)
    let restored = try PriceBook.load()
    precondition(restored.isEmpty && pricing.values[0] == "4.0")
    let db = try Archive(write:true)
    // History captures its clock at initialization. Reading wall time again here can
    // put the fixture one second ahead of the live meter but inside the SQL query.
    let history = History()
    let time = history.now
    let future = History()
    future.tick(time - 1)
    future.record("boundary",1,"claude-opus-5-6","CC-boundary",time,Counts(fresh:2,cached:0,output:3))
    precondition(future.pending.count == 1 && future.snapshot().meter.apiCost.micro == nil)
    future.tick(time)
    precondition(future.snapshot().meter.apiCost.micro == 68)
    history.record("1",0,"shared","CX-one",time,Counts(fresh:20,cached:80,output:4))
    history.record("2",1,"shared","CC-two",time,Counts(fresh:25,cached:25,output:8))
    history.record("3",1,"claude-opus-5-6","CC-three",time,Counts(fresh:2,cached:0,output:3))
    history.record("4",4,"grok","GR-four",time,Counts(fresh:1,cached:0,output:1))
    try db.save(history.pending,changes:[:],samples:[])
    interval.t=time
    let traffic = try SampleUsage(interval,db:db)
    precondition(traffic.from==time-9 && traffic.until==time+1)
    precondition(traffic.tokens==169 && traffic.records==4 && traffic.byModel.count==4)
    let resource = Store()
    resource.span="Live"
    var view = history.snapshot()
    view.impact=Impact(load:interval,rows:[],notes:[])
    var countsFixture = view
    var written = interval
    written.direct = 7_847_936
    let client = ImpactRow(id:10,parent:1,root:10,name:"codex",provider:"Codex",child:false,written:written.direct)
    let tool = ImpactRow(id:11,parent:10,root:10,name:"swift",provider:"Codex",child:true)
    countsFixture.impact=Impact(load:written,rows:[client,tool],notes:[])
    precondition(Glance.reading(18,countsFixture)=="2")
    countsFixture.impact?.load.linked = 4
    precondition(Glance.reading(18,countsFixture)=="4")
    precondition(Glance.reading(18,view)=="0")
    countsFixture.impact=nil
    precondition(Glance.reading(18,countsFixture)=="—")
    resource.data=view
    precondition(Glance.labels.count==Glance.short.count)
    let preferences=UserDefaults.standard
    preferences.set(14,forKey:"dashboardSlot0")
    preferences.set(14,forKey:"dashboardSlot1")
    preferences.set(999,forKey:"dashboardSlot2")
    preferences.set(15,forKey:"dashboardSlot3")
    precondition(Glance.selection("dashboard")==[13,14])
    precondition(Glance.reading(14,view)==view.meter.apiCost.label)
    for k in Glance.labels.indices { precondition(!Glance.reading(k,view).isEmpty) }
    preferences.set("preserve",forKey:"sourceFixture")
    Glance.reset(preferences)
    precondition(Glance.selection("dashboard").isEmpty && preferences.string(forKey:"sourceFixture")=="preserve")
    print("PASS • appearance reset, metric selection, missing readings and source preference preservation")
    resource.selectResource(interval)
    precondition(resource.selectedImpact?.load.t==time)
    resource.span="Today"
    precondition(resource.selectedLoad==nil && resource.selectedImpact==nil)
    let root = Store()
    root.data = history.snapshot()
    let inspect=Store()
    var sample=history.snapshot()
    sample.agents[0].running=true
    sample.agents[0].jobs=(1...31).map { TerminalJob(id:"job-\($0)",pid:4100+$0,start:time,tools:["Codex"]) }
    sample.agents[0].children=[ChildActivity(id:"child-x",time:time,model:"model-x")]
    sample.agents[1].counts=Counts(fresh:1000)
    let table=LiveTable(store:inspect,d:sample)
    inspect.order=3
    inspect.agentView="recent"
    inspect.busyFirst=true
    precondition(table.visibleAgents.first?.id==sample.agents[0].id)
    inspect.busyFirst=false
    precondition(table.visibleAgents.first?.id==sample.agents[1].id)
    inspect.filter="4131"
    precondition(table.visibleAgents.map(\.id)==[sample.agents[0].id])
    inspect.filter="child-x"
    precondition(table.visibleAgents.count==1)
    var waiting = sample
    let session = sample.agents.first { $0.provider == 1 }!
    waiting.applyWaiting([Agent(signal:"Permission",processID:8500,id:session.id,
                                provider:session.provider,model:session.model,last:time)])
    inspect.filter = ""
    inspect.agentView = "waiting"
    let waits = LiveTable(store:inspect,d:waiting)
    precondition(waits.visibleAgents.map(\.id) == [session.id])
    precondition(waits.visibleAgents.first?.activityState(now:time) == "waiting")
    precondition(waits.visibleAgents.first?.counts.total == session.counts.total)
    inspect.agentView = "recent"
    precondition(!waits.visibleAgents.contains { $0.id == session.id })
    print("PASS • 31 terminal jobs, child search, verified waits and optional busy-first ranking")
    root.show(3)
    root.compare("Providers")
    let all = root.comparison!
    settle(all)
    precondition(all.period.overall.counts.total == 169 && all.period.families.count == 3)
    precondition(all.period.overall.cacheRate == 100.0 * 105 / 153)
    precondition(all.period.overall.cost.priced == 1)
    precondition(all.period.overall.cost.records == 4)
    precondition(all.period.overall.cost.micro == 68 && root.data?.meter.apiCost.micro == 68)
    precondition(Collector.terminalJobs(pid:Int32(getpid()),session:"test") == nil)
    root.openSource(1)
    let claude = root.inspector!
    settle(claude)
    precondition(claude.period.overall.counts.total == 63 && claude.period.models.count == 2)
    precondition(claude.period.sessions.count == 2 && claude.period.days.count == 1)
    precondition(claude.data!.meter.providerPreview(1).contains("63 tokens"))
    claude.modelFilter = "shared"
    claude.reload()
    settle(claude)
    precondition(claude.period.overall.counts.total == 58)
    let profile = claude.period.models.values.first!
    precondition(profile.distribution(0)?.volume.first == 50)
    precondition(profile.distribution(1)?.maximum == 8)
    precondition(profile.distribution(3) == nil)
    claude.inspect(time..<(time+1))
    settle(claude)
    precondition(claude.narrowed.overall.counts.total == 58)
    precondition(claude.narrowed.models.values.first?.distribution(2)?.volume.first == 33)
    claude.period.window = time..<(time+1)
    claude.inspect((time-60)..<(time+60))
    settle(claude)
    precondition(claude.timeFilter == time..<(time+1) && claude.narrowed.overall.counts.total == 58)
    root.openSource(4)
    settle(root.inspector!)
    precondition(root.inspector!.period.overall.counts.total == 2)
    root.inspector = nil
    precondition(root.tab == 3 && root.comparison === all && all.period.overall.counts.total == 169)
    root.show(1)
    precondition(root.comparison == nil && root.inspector == nil)
    let main = PanelSpot.Display(id: "main", frame: NSRect(x: 0, y: 0, width: 1512, height: 982),
      visible: NSRect(x: 0, y: 48, width: 1512, height: 900))
    let side = PanelSpot.Display(id: "side", frame: NSRect(x: 1512, y: -98, width: 1920, height: 1080),
      visible: NSRect(x: 1512, y: -98, width: 1920, height: 1080))
    let left = PanelSpot.earlier("2656 -23 320 939 1512 -98 1920 1049 ", on: [main, side])!
    precondition(left.display == "side" && left.right == 1144 && left.down == 66)
    let kept = try! JSONDecoder().decode(PanelSpot.self, from: JSONEncoder().encode(left))
    // The height differs on each start, so the top left corner is what must match.
    precondition(kept.topLeft(NSSize(width: 320, height: 300), on: [main, side]) == NSPoint(x: 2656, y: 916))
    precondition(kept.topLeft(NSSize(width: 320, height: 300), on: [main]) == nil)
    precondition(PanelSpot.corner([main]) == NSPoint(x: 1188, y: 924))
    let moved = PanelSpot.Display(id: "side", frame: NSRect(x: -1920, y: 0, width: 1920, height: 1080), visible: side.visible)
    precondition(kept.topLeft(NSSize(width: 320, height: 300), on: [main, moved]) == NSPoint(x: -776, y: 1014))
    let small = PanelSpot.Display(id: "side", frame: NSRect(x: 1512, y: 0, width: 800, height: 600), visible: side.visible)
    precondition(kept.topLeft(NSSize(width: 320, height: 300), on: [main, small]) == NSPoint(x: 2272, y: 534))
    precondition(PanelSpot(NSRect(x: 9000, y: 0, width: 320, height: 300), on: [main, side]) == nil)
    print("PASS • Desktop panel display, restart, disconnected display and changed resolution")
    print("PASS • Quotas totals, weighted cache hit, shared model names, Claude drill-down, selection, Grok and return navigation")
  }
}

private extension DashboardTests {
  // No sampler, live process lookup, directory watcher or provider is started.
  static func collectorTiming(_ fixture:URL) throws {
    let start = 1_800_000_000
    let acquired = DispatchTime(uptimeNanoseconds:1_000_000_000)
    precondition(Collector.nextPoll(acquired:acquired,interval:15,now:acquired+8) == acquired+15)
    let delayed = acquired+75
    precondition(Collector.nextPoll(acquired:acquired,interval:15,now:delayed) == delayed)
    precondition(Collector.nextPoll(acquired:delayed,interval:15,now:delayed+1) == delayed+15)
    let root = fixture.appendingPathComponent("collector-timing",isDirectory:true)
    let directory = root.appendingPathComponent(".claude/sessions",isDirectory:true)
    try fm.createDirectory(at:directory,withIntermediateDirectories:true)
    try fm.createDirectory(at:root.appendingPathComponent(".claude/projects"),withIntermediateDirectories:true)
    let context = EngineContext(home:root,support:root.appendingPathComponent("state"),sources:Source.defaults)
    let collector = EngineContext.$active.withValue(context) { Collector() }
    try collector.queue.sync {
      try EngineContext.$active.withValue(context) {
        try ensureSupport()
        let history = collector.h
        history.tick(start)
        func status(_ id:String,_ state:String,pid:Int = 11,at:Int = 1_800_000_000) throws {
          let doc:ObjectMap = ["pid":pid,"sessionId":id,"status":state,"statusUpdatedAt":at*1000]
          try JSONSerialization.data(withJSONObject:doc).write(to:directory.appendingPathComponent(id+".json"))
        }
        var checked = [String]()
        func pass(_ limit:Int = 4,_ budget:Int = 2_000) -> Meter {
          checked = []
          collector.busy(limit:limit,budgetMS:budget) { pid,id in
            checked.append(id)
            guard pid == 11 else { return nil }
            return ([],false,UInt64(start-60)*1_000_000)
          }
          var data = history.snapshot()
          collector.applyWaiting(to:&data)
          return data.meter
        }
        try status("focus","busy")
        let first = pass()
        precondition(first.busyCount == 1 && first.waiting?.isEmpty == true)
        for i in 0..<9 { try status("old-\(i)","busy",pid:500+i) }
        var discovered = Set<String>()
        for _ in 0..<5 {
          let partial = pass()
          precondition(checked.count <= 4 && checked.first == "focus")
          precondition(partial.busyCount == 1 && partial.waiting == nil)
          discovered.formUnion(checked)
        }
        precondition(discovered.count == 10)
        try status("focus","waiting_for_permission")
        let waiting = pass()
        precondition(waiting.waiting?.first?.id == "CC-focus" && waiting.busyCount == 0)
        try status("focus","idle")
        let resolved = pass()
        precondition(resolved.waiting == nil && resolved.busyCount == 0)
        precondition(pass(4,0).waiting == nil && checked.isEmpty)
        try status("recycled","busy",at:start-120)
        let link = directory.appendingPathComponent("redirect.json")
        try fm.createSymbolicLink(at:link,withDestinationURL:directory.appendingPathComponent("focus.json"))
        try Data(repeating:0,count:131_073).write(to:directory.appendingPathComponent("large.json"))
        _ = pass(64)
        let malformed = pass(64)
        precondition(malformed.waiting == nil && malformed.busyCount == 0)
        precondition(checked.count == 11 && checked.filter { $0 == "focus" }.count == 1)

        // A temporary write problem must not discard the pending quota
        // snapshot or cause a full JSON retry on every short poll.
        let blocked = collector.qfile
        precondition(blocked.deletingLastPathComponent().path == context.support.path)
        try fm.createDirectory(at:blocked,withIntermediateDirectories:false)
        history.needsSave = true
        collector.persistQuotaSnapshot()
        precondition(history.needsSave && history.issues.contains("Cannot save quota history"))
        try fm.removeItem(at:blocked)
        history.tick(start+59)
        collector.persistQuotaSnapshot()
        precondition(history.needsSave && !fm.fileExists(atPath:blocked.path))
        history.tick(start+60)
        collector.persistQuotaSnapshot()
        precondition(!history.needsSave && fm.fileExists(atPath:blocked.path))
        precondition(!history.issues.contains("Cannot save quota history"))
        history.tick(start)
        func publish(_ offset:Int,_ dt:Double,_ low:Bool = true,failEncoding:Bool = false) -> Bool {
          history.tick(start+offset)
          var data = history.snapshot()
          var load = Load(t:start+offset,seconds:dt,cores:8,physical:16_000_000_000,systemCPU:20,
            swap:nil,thermal:"Nominal",direct:nil,children:nil,other:nil,visible:6,sampled:6)
          if dt > 0 { load.power = PowerSample(systemW:42,source:.modeled,partial:true) }
          if failEncoding { load.systemCPU = .nan }
          data.impact = Impact(load:load,rows:[],notes:[])
          return collector.publishSnapshots(data,lowWrite:low,cadence:6)
        }
        func pair(_ offset:Int,_ watts:Bool) {
          let meter = ExecutionSnapshot.read(Meter.self,cache)
          let impact = ExecutionSnapshot.read(Impact.self,Impact.file)
          precondition(meter?.updated == start+offset && impact?.load.t == meter?.updated)
          precondition((impact?.load.power?.valid == true) == watts)
        }
        precondition(publish(0,0))
        pair(0,false)
        precondition(!publish(6,6))
        pair(6,true)
        precondition(!publish(21,15))
        pair(6,true)
        precondition(publish(60,39))
        pair(60,true)
        precondition(!publish(66,6,false))
        pair(60,true)
        precondition(publish(75,9,false))
        // The snapshot is already readable before a possible archive stall.
        pair(75,true)
        precondition(publish(164,89.216))
        pair(164,true)
        precondition(PowerCommand.localFleet(now:start+239)["ageSeconds"] as? Int == 75)
        precondition(PowerCommand.localFleet(now:start+255)["systemW"] == nil)
        precondition(publish(320,0))
        pair(320,false)
        precondition(!publish(344,24))
        pair(344,true)
        precondition(publish(444,0))
        precondition(!publish(450,6,failEncoding:true))
        pair(444,false)
        precondition(history.issues.contains("Cannot save CLI snapshot"))
        precondition(!publish(456,6))
        pair(456,true)
        precondition(!history.issues.contains("Cannot save CLI snapshot") && collector.lastWrite == start+444)
      }
    }
    print("PASS • bounded status discovery, paired caches, skipped missed ticks and recovery after delayed archive work")
  }
}
