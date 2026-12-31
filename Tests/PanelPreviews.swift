import AppKit
import SwiftUI

/// Real native events stay inside this fixture window. The adjacent action
/// only increments a counter and has no connection to an update controller.
@MainActor private final class DisclosureProbe:ObservableObject {
  @Published var expanded = false
  var toggles = 0
  var starts = 0

  func verify() throws {
    let window = NSWindow(contentRect:NSRect(x:-16000,y:-16000,width:460,height:44),
                          styleMask:[.borderless],backing:.buffered,defer:false)
    let host = NSHostingView(rootView:DisclosureProbeView(state:self))
    window.contentView = host
    window.orderBack(nil)
    defer { window.orderOut(nil); window.contentView = nil }
    func settle() {
      RunLoop.main.run(until:Date(timeIntervalSinceNow:0.08))
      host.layoutSubtreeIfNeeded()
    }
    settle()
    func click(_ x:CGFloat,_ y:CGFloat) throws {
      for down in [true,false] {
        guard let event = NSEvent.mouseEvent(with:down ? .leftMouseDown:.leftMouseUp,
          location:NSPoint(x:x,y:y),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
          windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:down ? 1:0)
          else { throw PanelPreviews.Failure.bitmap("disclosure event") }
        window.sendEvent(event)
      }
      settle()
    }
    for (index,point) in [(18,22),(170,22),(299,22),(1,1),(319,43)].enumerated() {
      try click(CGFloat(point.0),CGFloat(point.1))
      guard toggles == index+1, expanded == index.isMultiple(of:2), starts == 0 else {
        throw PanelPreviews.Failure.bitmap("disclosure heading")
      }
    }
    try click(325,22)
    guard toggles == 5,expanded,starts == 0 else { throw PanelPreviews.Failure.bitmap("disclosure gap") }
    try click(395,22)
    guard toggles == 5,expanded,starts == 1 else { throw PanelPreviews.Failure.bitmap("adjacent update button") }
    print("PASS • 44 pt disclosure text, center, chevron, edges and independent update button")
  }
}

private struct DisclosureProbeView:View {
  @ObservedObject var state:DisclosureProbe
  var body:some View {
    HStack(spacing:10) {
      DiagnosticDisclosureHeader(expanded:state.expanded,toggle:{
        state.expanded.toggle()
        state.toggles += 1
      }) { Text("Details & options") }.frame(width:320)
      Button("Push update…") { state.starts += 1 }.controlSize(.large).frame(width:130)
    }.frame(width:460,height:44)
  }
}

/// Snapshot only views backed by a disposable index. This target never starts
/// the app, a collector, an SSH watcher or a provider check.
@main struct PanelPreviews {
  enum Failure: Error { case profile, records, bitmap(String) }

  static func seed(_ now: Int) throws {
    guard !fm.fileExists(atPath: Archive.file.path), !fm.fileExists(atPath: Source.file.path) else {
      throw Failure.profile
    }
    try ensureSupport()
    let local = Source(label: "Local AI", key: "P8", kind: 6, path: "~/local", enabled: true)
    try JSONEncoder().encode(Source.defaults + [local]).write(to: Source.file, options: .withoutOverwriting)
    guard keys == ["CX", "CC", "AGG", "AGC", "GR", "P8"] else { throw Failure.profile }

    let db = try Archive(write: true)
    var rows = [(String, Fact)]()
    // Same 124 records and totals as the Qt workspace, starting from the
    // typed archive API here and replaying raw JSONL in PanelTests.cpp.
    for i in 0..<10 {
      for j in 0..<5 {
        let counts = Counts(fresh: i == 0 ? 52_000 : 500, cached: i == 0 ? 0 : 28_000,
                            output: 600, telemetry: ["finish-code": i == 0 ? 5 : 1, "cache-observed": 1])
        rows.append(("response-\(i)-\(j)", Fact(time: now - i * 900 - j * 30, source: 1,
          model: "claude-opus-5-6", session: "CC-task", counts: counts)))
      }
    }
    rows.append(("child", Fact(time: now, source: 1, model: "claude-opus-5-6", session: "CC-task",
      counts: Counts(fresh: 500, cached: 28_000, output: 600, telemetry: ["finish-code": 1]))))
    rows.append(("sample", Fact(time:max(midnight(now),now-90), source: 0, model: "gpt-6.3-astra", session: "CX-orchard",
      counts: Counts(fresh: 300, cached: 1200, output: 200))))
    let lab = LabEvidence(runtime: "ollama", hostID: "1234567890abcdef", platform: "linux",
      runtimeVersion: "1.0", modelRevision: "rev1", quantization: "Q4", context: 4096, concurrent: 1, state: .warm)
    for i in 0..<72 {
      let age = i < 30 ? i * 65 : (i - 29) * 3 * 3600
      let counts = Counts(fresh: 402, cached: 110, output: 100, telemetry: [
        "eval-ms": i < 14 ? 2500 : 1000, "prefill-ms": 100, "prefill-count": 402,
        "ttft-ms": 80 + ((i * 11) % 13) * 15], lab: lab)
      rows.append(("\(i)", Fact(time: now - age, source: 5, model: "Demo-8B", session: "P8-local", counts: counts)))
    }
    let samples = (0..<90).map { i -> Load in
      var load = Load(t: now - i * 60, seconds: 60, cores: 8, physical: 16_000_000_000,
        systemCPU: 40, swap: 0, thermal: "Nominal", cpu: 125, memory: 400_000_000,
        written: 360_000, direct: 250_000, children: 110_000, other: nil, visible: 5, sampled: 4)
      load.monitorCPU = 1.6
      load.monitorMemory = 48_000_000
      load.monitorWrites = 144_000
      return load
    }
    try db.save(rows, changes: [:], samples: samples, helperLinks: [(1, "child", "CC-task", "worker")],
                index: IndexResult(now: now))
    var total = 0
    try db.visit(0, now + 1) { _, fact in total += fact.counts.total }
    guard db.inserted == 124, total == 1_647_364 else { throw Failure.records }
    let job = TerminalJob(id: "compile", pid: 23, start: now - 30, tools: [], processBorn: 101)
    var meter = MachineDashboardPanels.allowanceMeter(at:now)
    for (_,fact) in rows {
      meter.week[fact.source] += fact.counts
      if fact.time >= midnight(now) { meter.today[fact.source] += fact.counts }
      if fact.time >= now-18_000 { meter.fiveHourTokens?[fact.source] += fact.counts }
    }
    let plans = FinanceSettings(plans:[
      .init(id:"Studio Codex",accounts:["CX"],monthlyCents:2_000),
      .init(id:"Studio Claude",accounts:["CC"],monthlyCents:2_000)
    ])
    try plans.validate()
    try fm.createDirectory(at:FinanceSettings.file.deletingLastPathComponent(),withIntermediateDirectories:true)
    try JSONEncoder().encode(plans).write(to:FinanceSettings.file,options:.withoutOverwriting)
    meter.recent = [Agent(jobs: [job], processBorn: 100, busySince: now - 45, processID: 22,
      id: "CC-task", provider: 1, model: "claude-opus-5-6", last: now, running: true)]
    var current = samples[0]
    current.linked = 2
    current.measuredCPU = 2
    let impact = Impact(load: current, rows: [
      ImpactRow(born: 100, id: 22, parent: 1, root: 22, name: "claude", provider: "Claude",
                child: false, cpu: 75, memory: 320_000_000, read: 100_000, written: 250_000),
      ImpactRow(born: 101, id: 23, parent: 22, root: 22, name: "sh", provider: "Claude",
                child: true, cpu: 50, memory: 80_000_000, read: 42_000, written: 110_000),
    ], notes: [])
    try JSONEncoder().encode(meter).write(to: cache, options: .withoutOverwriting)
    try JSONEncoder().encode(impact).write(to: Impact.file, options: .withoutOverwriting)
    var demo = MachineReport(name: "demo", platform: "Linux", sample: Impact(load: samples[0], rows: [], notes: []))
    demo.machineID = String(repeating: "1", count: 32)
    demo.tools = []
    guard demo.valid else { throw Failure.records }
    try fm.createDirectory(at: MachineReport.direct, withIntermediateDirectories: true)
    try JSONEncoder().encode(demo).write(to: MachineReport.direct.appendingPathComponent("demo.agentmeter.json"),
                                         options: .withoutOverwriting)
  }

  @MainActor static func capture(_ name: String, _ content: AnyView, destination: URL, padding:CGFloat = 16,
                                 sizes: [(String, Int, Int)] = [("narrow", 760, 650), ("wide", 1100, 800)],
                                 prepare:(() throws -> Void)? = nil) throws {
    let frame = NSRect(x: -16000, y: -16000, width: 760, height: 650)
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    let page = content.padding(padding).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(ink).preferredColorScheme(.dark).tint(accent)
    let view = NSHostingView(rootView: page)
    window.contentView = view
    window.orderBack(nil)
    defer { window.orderOut(nil); window.contentView = nil }
    var setup = prepare
    for (size, width, height) in sizes {
      window.setContentSize(NSSize(width: width, height: height))
      RunLoop.main.run(until: Date(timeIntervalSinceNow: size == "narrow" ? 1.2 : 0.3))
      if let prepare = setup {
        try prepare()
        setup = nil
        RunLoop.main.run(until:Date(timeIntervalSinceNow:0.35))
      }
      view.layoutSubtreeIfNeeded()
      guard view.bounds.width == CGFloat(width), view.bounds.height == CGFloat(height) else {
        print("Preview \(name) measured \(view.bounds.size), expected \(width) × \(height)")
        throw Failure.bitmap(name)
      }
      guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure.bitmap(name) }
      view.cacheDisplay(in: view.bounds, to: image)
      guard let png = image.representation(using: .png, properties: [:]), png.count > 8_192 else {
        throw Failure.bitmap(name)
      }
      try png.write(to: destination.appendingPathComponent("native-\(name)-\(size).png"), options: .atomic)
    }
  }

  @MainActor static func main() {
    do { try run() }
    catch {
      let reason = (error as? Failure).map { String(describing: $0) } ?? "unable to prepare fixture"
      FileHandle.standardError.write(Data(("Panel preview failed · " + reason + "\n").utf8))
      exit(1)
    }
  }

  @MainActor static func run() throws {
    let args = CommandLine.arguments
    if args.dropFirst().elementsEqual(["--execution-parity"]) { return try executionFinance() }
    guard args.count == 3, let id = UUID(uuidString: args[1]),
          home.lastPathComponent == id.uuidString, EngineContext.active == nil,
          ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] == nil,
          support.standardizedFileURL.path.hasPrefix(home.standardizedFileURL.path + "/"),
          (try? fm.contentsOfDirectory(atPath: home.path))?.isEmpty == true else { throw Failure.profile }
    let destination = URL(fileURLWithPath: args[2], isDirectory: true)
    try seed(epoch())
    // No host device probe, directory scan or saved preference is needed
    // to compare the same seven-day Storage report on both front ends.
    let storageFile = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("storage-panel.fixture")
    guard let example = try JSONSerialization.jsonObject(with: Data(contentsOf: storageFile)) as? [String: Any],
          (example["series"] as? [[String: Any]])?.count == 7 else { throw Failure.records }
    let storage = StorageView { args in
      guard args == ["storage", "--labels", "--json", "--since", "7d"] else { throw Failure.records }
      return example
    }
    guard let route = StorageWriterRoute(example), let writerReport = example["writerDetails"] as? [String: Any]
    else { throw Failure.records }
    let writers = StorageWriterView(route: route) { args in
      guard args == route.arguments else { throw Failure.records }
      return writerReport
    }
    func managedPage(_ example: ObjectMap, active: Bool) -> FleetToolsView {
      let platform = active ? "macOS" : "Linux"
      return FleetToolsView(launch:.init(host:"demo",page:.storage),query:{ args in
        let id = String(repeating:"1",count:32), now = epoch()
        if args == ["manage","list","--json"] {
          return ["rows":[["host":"demo","machineID":id,"platform":platform,"state":"fresh","role":active ? "operator" : "observer"]]]
        }
        if args == ["manage","tools","demo","--json"] {
          let catalog = FleetToolQuery.Name.allCases.map { item -> ObjectMap in
            var row = item.catalog
            row["access"] = "authorized"
            row["expiresAt"] = now+600
            return row
          }
          let action: ObjectMap = ["name":active ? "folder-scan" : "disk-audit","required":"storage-control",
                                   "eligibleRole":active,"requiresAll":["storage","storage-control"],"requiresPreview":true]
          return ["host":"demo","machineID":id,"tools":catalog,"enrolled":true,
                  "controlRoute":true,"unsupported":FleetTools.unsupported,"actions":[action]]
        }
        guard args == ["manage","inspect","demo","storage","--since","7d","--expected-id",id,
                       "--source","cached","--json"] else { throw Failure.records }
        var report = example
        report["tool"] = "storage"
        report["fleet"] = ["host":"demo","machineID":id,"platform":platform,"source":"cached","version":active ? "0.8.1" : "0.8.0",
                           "permission":"storage","sampledAt":active ? now : now-300,"expiresAt":now+600,"stale":!active]
        report["display"] = ["partial":true]
        return report
      },leave:{ _,_,_ in })
    }
    let managed = managedPage(example,active:false)
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    try DisclosureProbe().verify()
    let icon = URL(fileURLWithPath:args[0]).deletingLastPathComponent().appendingPathComponent("AgentMeter.icns")
    if let image = NSImage(contentsOf:icon) { app.applicationIconImage = image }
    for (name, page) in [
      ("analytics", AnyView(AnalyticsView())), ("execution", AnyView(ExecutionView())),
      ("finance", AnyView(FinanceView())), ("finance-pace", AnyView(FinanceView(initialSection:2))),
      ("incidents", AnyView(IncidentsView())),
      ("laboratory", AnyView(LabView())), ("management", AnyView(FleetControlView())),
      ("storage", AnyView(storage)),
      ("storage-writers", AnyView(writers)),
      ("managed-storage", AnyView(managed)),
    ] {
      try capture(name, page, destination: destination)
    }
    guard let local = StorageEvidencePanels.fixture(example,managed:false),
          let remote = StorageEvidencePanels.fixture(example,managed:true) else { throw Failure.records }
    let updated = StorageView { args in
      guard args == ["storage", "--labels", "--json", "--since", "7d"] else { throw Failure.records }
      return local
    }
    // Include the lower drive and build panels in the offscreen captures.
    let sizes = [("narrow", 600, 2000), ("wide", 1100, 1280)]
    try capture("storage-evidence",AnyView(updated),destination:destination,sizes:sizes)
    try capture("managed-storage-evidence",AnyView(managedPage(remote,active:true)),destination:destination,sizes:sizes)
    try MachineDashboardPanels.capture(remote,destination:destination)
    print("PASS • native panels and machine switching using synthetic readings")
  }
}

extension MachineDashboardPanels {
  @MainActor static func watchdogPreviews(_ destination:URL) throws {
    let fixture = MachineDashboardPanels()
    fixture.includeTimers = true
    let rows = Self.timerRows(at:fixture.now)
    for entry in rows.sorted(by:{ $0.createdAt < $1.createdAt }) {
      _ = try TimerStore.change("set",id:entry.id,durationSeconds:entry.durationSeconds,
        mode:entry.mode,watch:entry.watch,name:entry.name,now:entry.createdAt,apply:true)
    }
    let local = fixture.dashboard(.agents,machine:nil)
    local.data?.timers = TimerSummary(rows,now:fixture.now)
    try PanelPreviews.capture("watchdog",AnyView(WatchdogSheet(store:local,scope:.local)),destination:destination,
                              padding:0,sizes:[("local",712,536)])
    try PanelPreviews.capture("watchdog",AnyView(LocalWatchdogPanel(editing:true).frame(width:668,height:413)),destination:destination,
                              sizes:[("rule",700,445)])
    let fleet = fixture.dashboard(.machines,machine:nil)
    fleet.data?.timers = TimerStore.peek(now:epoch())
    let scope = DashboardReportScope(fleet)!
    try PanelPreviews.capture("watchdog",AnyView(WatchdogSheet(store:fleet,scope:scope)),destination:destination,
                              padding:0,sizes:[("fleet",712,536)])
    let managed = fixture.timerModel(fleet)
    var details = managed.selection
    details.filters["--details"] = ""
    managed.select(details)
    Self.settleTimer(managed)
    managed.preview()
    guard let review = managed.review else { throw PanelPreviews.Failure.records }
    managed.confirm(review)
    Self.settleTimer(managed)
    guard let snapshot = managed.snapshot,WatchdogList(snapshot,local:false)?.rows.count == 3 else {
      throw PanelPreviews.Failure.records
    }
    let view = ManagedWatchdogs(model:managed,report:snapshot,open:{ _ in })
    try PanelPreviews.capture("watchdog",AnyView(view.frame(width:644,height:388)),destination:destination,sizes:[("managed",676,420)])
    managed.stop()
    try PanelPreviews.capture("watchdog",AnyView(Dashboard(store:fleet)),destination:destination,
                              padding:0,sizes:[("header",890,610)])
  }

  @MainActor static func capture(_ remote:ObjectMap,destination:URL) throws {
    let fixture = MachineDashboardPanels()
    fixture.simulateToolStart = true
    for host in ["local","msi"] {
      let selected = fixture.dashboard(.diagnostics,machine:host == "local" ? nil:host)
      for (name,section) in [("diagnostics",DiagnosticsDestination.overview),("updates",.updates),("system",.system)] {
        selected.openDiagnostics(section)
        try PanelPreviews.capture(name + "-" + host,AnyView(Dashboard(store:selected)),destination:destination,
                                  padding:0,sizes:[("narrow",890,610),("wide",1120,830)])
      }
      selected.openDiagnostics(.overview)
      try PanelPreviews.capture("app-access-" + host,AnyView(Dashboard(store:selected)),destination:destination,
                                padding:0,sizes:[("narrow",890,610),("wide",1120,830)]) {
        guard let checks = selected.diagnosticsController,checks.current,!checks.busy else {
          throw PanelPreviews.Failure.records
        }
        checks.showPrivacy()
      }
    }
    let updateScreen = fixture.dashboard(.diagnostics,machine:nil)
    updateScreen.openDiagnostics(.updates)
    let localTarget = DeveloperCheckTarget(updateScreen)!
    let checks = DiagnosticsModel(store:updateScreen,target:localTarget)
    let report = DeveloperCheckReport(fixture.checks(remote:false),target:localTarget,at:fixture.now)!
    let review = DiagnosticApproval(.package(report.update!),target:localTarget,at:fixture.now,expiry:nil)
    try PanelPreviews.capture("update",AnyView(DiagnosticReviewView(checks:checks,review:review)),
                              destination:destination,padding:0,sizes:[("review",562,350)])
    let software = fixture.dashboard(.diagnostics,machine:"msi")
    software.openDiagnostics(.updates)
    let host = DeveloperCheckTarget(software)!
    let inventory = DeveloperCheckReport(fixture.checks(remote:true),target:host,at:fixture.now)!
    guard let item = inventory.center?.tools.first(where:{ $0.id == "claude" }),
          let handoff = ToolUpdateReview(fixture.toolReview(remote:true),target:host,report:inventory,
                                         item:item,at:fixture.now) else { throw PanelPreviews.Failure.records }
    let selectedTool = DiagnosticApproval(.start(handoff),target:host,at:fixture.now,expiry:handoff.expiresAt)
    let prepared = DiagnosticsModel(store:software,target:host)
    try PanelPreviews.capture("update-tool",AnyView(DiagnosticReviewView(checks:prepared,review:selectedTool)),
                              destination:destination,padding:0,sizes:[("review",562,310)])
    fixture.simulateToolStart = false
    try watchdogPreviews(destination)
    let loads = Self.powerLoads(fixture.now)
    guard let energy = PowerPresentation.history(loads,from:fixture.now+1-3600,until:fixture.now+1) else {
      throw PanelPreviews.Failure.records
    }
    try PanelPreviews.capture("power-history",AnyView(ScrollView {
      MachinePowerSummary(power:energy,historical:true)
    }),destination:destination,sizes:[("narrow",580,560),("wide",1010,380)])
    let selectedPower = Self.powerPin(fixture.now)
    try PanelPreviews.capture("power-selection",AnyView(ScrollView {
      MachinePowerSummary(power:selectedPower.panel,pinnedTime:selectedPower.time)
    }),destination:destination,sizes:[("pinned",790,360)])
    let powerFixture = MachineDashboardPanels()
    powerFixture.includePower = true
    for (name,host) in [("local",""),("shared","builder"),("managed","msi")] {
      let selected = powerFixture.dashboard(.performance,machine:host.isEmpty ? nil : host)
      try PanelPreviews.capture("dashboard-power-"+name,AnyView(Dashboard(store:selected)),destination:destination,
                                padding:0,sizes:[("narrow",890,610),("wide",1120,870)])
      selected.navigate(.local)
      try PanelPreviews.capture("local-ai-power-"+name,AnyView(Dashboard(store:selected)),destination:destination,
                                padding:0,sizes:[("narrow",890,610)])
    }
    try fixture.seedDayReports()
    for (name,section,host) in [("activity",DashboardPage.agents,""),("selected",.agents,"msi"),("fleet",.machines,"msi")] {
      let selected = fixture.dashboard(section,machine:host.isEmpty ? nil:host)
      guard let scope = DashboardReportScope(selected) else { throw PanelPreviews.Failure.records }
      let report = try ActivityDays.run(scope.arguments(28),now:fixture.now)
      guard let panel = DayHistoryPanel(report), panel.dates.count == 28, panel.weekdays.count == 7,
            panel.dates.first?.bars.first ?? -1 >= 0 else { throw PanelPreviews.Failure.records }
      let sheet = DayHistorySheet(store:selected,target:scope)
      try PanelPreviews.capture("daily-"+name,AnyView(sheet),destination:destination,sizes:[("history",890,610)])
    }
    let target = ReporterSetupTarget(peer:FleetPeer(host:"studio-linux",windows:false,models:false),failure:.missing)
    let setup = RemoteSetupView(fleet:DirectFleet(),target:target)
    let amounts = FinanceAdjustment(inputs:budgetInputs,start:"2026-12") { _ in }
    try PanelPreviews.capture("finance-budgets",AnyView(amounts),destination:destination,sizes:[("edit",620,600)])
    try PanelPreviews.capture("reporter-setup",AnyView(setup),destination:destination,sizes:[("linux",580,570)])
    try PanelPreviews.capture("reporter-connect",AnyView(ConnectMachine(fleet:DirectFleet())),
                              destination:destination,sizes:[("new",550,510)])
    let local = fixture.dashboard(.quotas,machine:nil)
    guard let current = ExecutionSnapshot.read(Meter.self,cache) else { throw PanelPreviews.Failure.records }
    local.data?.meter = current
    let dimensions = [("narrow",890,610),("wide",1120,870)]
    try PanelPreviews.capture("quota-pace",AnyView(Dashboard(store:local)),destination:destination,padding:0,sizes:dimensions)
    for (provider,name) in [(0,"codex"),(1,"claude")] {
      local.openSource(provider)
      try PanelPreviews.capture("provider-pace-" + name,AnyView(Dashboard(store:local)),
                                destination:destination,padding:0,sizes:dimensions)
    }
    let explanation = try fixture.query(["manage","inspect","msi","quotas","--account",String(repeating:"1",count:32),
      "--by","5h","--explain","--latest","--expected-id",fixture.id,"--source","live","--json"])
    guard let display = explanation["display"] as? ObjectMap,
          let windows = explanation["windows"] as? [ObjectMap], windows.first?["explanationDisplay"] is ObjectMap
    else { throw PanelPreviews.Failure.records }
    let detail = MachineUsageContent(display:display,choose:nil,allowsPace:{ $0 < fixture.now + 151 })
    try PanelPreviews.capture("quota-explanation",AnyView(detail),destination:destination,sizes:[("managed",800,850)])
    fixture.storage = fixture.windowsExample(remote)
    let store = fixture.dashboard(.storage)
    let cases:[(String,DashboardPage,String)] = [
      ("dashboard-msi-storage",.storage,"msi"), ("dashboard-msi-io",.liveIO,"msi"),
      ("dashboard-msi-analytics",.analytics,"msi"), ("dashboard-msi-quotas",.quotas,"msi"),
      ("dashboard-msi-history",.history,"msi"), ("dashboard-msi-costs",.costs,"msi"),
      ("dashboard-shared-linux",.performance,"builder"), ("dashboard-older-windows",.storage,"archive"),
      ("dashboard-fleet",.machines,"msi")
    ]
    for (name,section,host) in cases {
      store.chooseMachine(store.machines.rows.first { $0.host == host }!.id)
      store.navigate(section)
      let narrow = [(String("narrow"),890,610)]
      let sizes = (section == .quotas || name == "dashboard-msi-storage" ? narrow : []) + [("wide",1120,870)]
      try PanelPreviews.capture(name,AnyView(Dashboard(store:store)),destination:destination,padding:0,sizes:sizes)
    }
    for (name,page,host,complete,service) in [
      ("dashboard-no-ai-host",DashboardPage.performance,"builder",true,false),
      ("dashboard-service-io",DashboardPage.liveIO,"builder",false,true),
      ("dashboard-no-ai-managed",DashboardPage.liveIO,"msi",true,false),
      ("dashboard-incomplete-host",DashboardPage.performance,"builder",false,false),
      ("dashboard-no-ai-local",DashboardPage.performance,"",true,false)
    ] {
      let machine = MachineDashboardPanels()
      machine.emptyProcessScan = complete
      machine.includeService = service
      let selected = machine.dashboard(page,machine:host.isEmpty ? nil : host)
      try PanelPreviews.capture(name,AnyView(Dashboard(store:selected)),destination:destination,padding:0,
                                sizes:[("narrow",890,610),("wide",1120,870)])
    }
    guard fixture.requests.contains(where:{ $0.starts(with:["manage","inspect","msi","storage"]) }),
          fixture.requests.contains(where:{ $0.starts(with:["manage","inspect","msi","disk","live"]) }) else {
      throw PanelPreviews.Failure.records
    }
  }
}
