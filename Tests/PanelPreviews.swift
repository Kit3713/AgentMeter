import AppKit
import SwiftUI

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
    rows.append(("sample", Fact(time: now, source: 0, model: "gpt-6.3-astra", session: "CX-orchard",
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
    var meter = History().snapshot().meter
    meter.updated = now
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
                                 sizes: [(String, Int, Int)] = [("narrow", 760, 650), ("wide", 1100, 800)]) throws {
    let frame = NSRect(x: -16000, y: -16000, width: 760, height: 650)
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    let page = content.padding(padding).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(ink).preferredColorScheme(.dark).tint(accent)
    let view = NSHostingView(rootView: page)
    window.contentView = view
    window.orderBack(nil)
    defer { window.orderOut(nil); window.contentView = nil }
    for (size, width, height) in sizes {
      window.setContentSize(NSSize(width: width, height: height))
      RunLoop.main.run(until: Date(timeIntervalSinceNow: size == "narrow" ? 1.2 : 0.3))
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
    let icon = URL(fileURLWithPath:args[0]).deletingLastPathComponent().appendingPathComponent("AgentMeter.icns")
    if let image = NSImage(contentsOf:icon) { app.applicationIconImage = image }
    for (name, page) in [
      ("analytics", AnyView(AnalyticsView())), ("execution", AnyView(ExecutionView())),
      ("finance", AnyView(FinanceView())), ("incidents", AnyView(IncidentsView())),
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
  @MainActor static func capture(_ remote:ObjectMap,destination:URL) throws {
    let fixture = MachineDashboardPanels()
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
      let sizes = (name == "dashboard-msi-storage" ? narrow : []) + [("wide",1120,870)]
      try PanelPreviews.capture(name,AnyView(Dashboard(store:store)),destination:destination,padding:0,sizes:sizes)
    }
    guard fixture.requests.contains(where:{ $0.starts(with:["manage","inspect","msi","storage"]) }),
          fixture.requests.contains(where:{ $0.starts(with:["manage","inspect","msi","disk","live"]) }) else {
      throw PanelPreviews.Failure.records
    }
  }
}
