import AppKit
import SwiftUI

// An optional glance panel on the desktop. It only draws what the collector already publishes.
// Extra reads happen only while it is visible: machine report files every 30 seconds, saved local usage every
// minute and, when the user has entered an address, a speed monitor every 4 seconds.
final class PanelState: ObservableObject {
  @Published var pinned:MacGlance?
  @Published var data: ViewData?
  @Published var machines = [MachineReport]()
  @Published var savings: Savings?
  @Published var speeds: SpeedReport?
  @Published var speedFailed = false
}

enum Glance {
  static let labels = ["Tokens today", "Tokens / min", "Busy agents", "AI CPU", "AI memory", "AI writes / s",
                       "AI reads / s", "Cache hit", "Output today", "Excl. reads", "Linked GPU ms/s", "Previous hour", "Worker GPU ms/s",
                       "Est. active agents","API estimate","Terminal jobs","Subagents","Recent agents","AI processes",
                       "Codex left","Claude left","AG Gemini left","AG Claude/GPT left","System GPU","Cache writes","Thinking",
                       "Fresh input","Cache reads","5h tokens"]
  static let short = ["Tokens today", "T/m", "Busy", "CPU", "RAM", "W/s", "R/s", "Hit", "Out", "Net", "GPU", "1h", "Worker",
    "Active","API","Jobs","Subs","Recent","Procs","Codex","Claude","Gemini","AG","GPU %","Writes","Think","Input","Cache","5h"]
  // Keys use stable, one-based IDs. Zero hides a slot. Never renumber an existing metric.
  static let dashboardDefaults = [14,1,4,5]
  static let colors: [Color] = [.init(red:0.37,green:0.88,blue:0.79),.init(red:0.45,green:0.73,blue:1),
    .init(red:0.77,green:0.63,blue:1),.init(red:1,green:0.71,blue:0.44),.init(red:1,green:0.57,blue:0.71)]
  static let names = ["Mint","Sky","Iris","Amber","Rose"]
  static func tint(_ n: Int) -> Color { colors[colors.indices.contains(n) ? n : 0] }
  static func reset(_ prefs: UserDefaults) {
    prefs.removeObject(forKey:GlanceLayout.selectedKey)
    for k in ["accentIndex","denseCards","panelLayout","panelOpacity","panelFloat","menuIcon","rings","ringCount","hideTraffic","hideCPU"] +
      MacPin.resetKeys + keys.map({ "hideRing." + $0 }) { prefs.removeObject(forKey:k) }
    for area in ["dashboard","bar","widget"] {
      for i in 0..<(area == "bar" ? 2 : 4) { prefs.removeObject(forKey:area+"Slot"+String(i)) }
    }
  }
  static func selection(_ area: String) -> [Int] {
    var result = [Int]()
    for i in 0..<(area == "bar" ? 2 : 4) {
      let id = UserDefaults.standard.integer(forKey: area + "Slot" + String(i)) - 1
      if labels.indices.contains(id), !result.contains(id) { result.append(id) }
    }
    return result
  }
  static func reading(_ i: Int, _ d: ViewData) -> String {
    let m = d.meter, c = sum(m.today), l = d.impact?.load
    switch i {
    case 0: return compact(c.total)
    case 1: return compact(m.perMinute)
    case 2: return String(m.busyCount)
    case 3: return pct(l?.machineShare)
    case 4: return bytes(l?.memory)
    case 5: return ChartGeometry.rateLabel(l?.storageRate(\.written))
    case 6: return ChartGeometry.rateLabel(l?.storageRate(\.read))
    case 7: return m.cacheHitLabel()
    case 8: return compact(c.output)
    case 9: return compact(c.uncached)
    case 12: return gpuText(l?.runtimeGPUMsPerSecond)
    case 10: return gpuText(l?.aiGPUMsPerSecond)
    case 13: return "≈" + String(m.estimatedAgents)
    case 14: return m.apiCost.label
    case 15: return String(m.jobCount)
    case 16: return String(m.childCount)
    case 17: return String(max(0,m.recent.count-m.busyCount))
    case 18: return d.impact.map { String($0.linkedProcessCount) } ?? "—"
    case 19...22:
      guard m.today.indices.contains(i-19), let sample = m.tightest(i-19) else { return "—" }
      return ChartGeometry.allowanceLabel(sample.leftPct) + " " + sample.window
    case 23: return pct(l?.systemGPUPercent)
    case 24: return c.write.map { compact($0) } ?? "—"
    case 25: return c.reasoning.map { compact($0) } ?? "—"
    case 26: return compact(c.fresh)
    case 27: return m.cacheReads().compactLabel
    case 28: return m.fiveHourTokens.map { compact(sum($0).total) } ?? "—"
    default: return compact(m.projectedHour)
    }
  }
}

struct MetricTiles: View {
  let d: ViewData
  @AppStorage("panelLayout") var layout = 0
  var body: some View {
    let fields = Glance.selection("widget")
    if !fields.isEmpty {
      LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:layout == 0 ? 2 : 1),spacing:6) {
        ForEach(fields,id:\.self) { i in
          HStack {
            let value = Text(Glance.reading(i,d)).font(.system(size:layout == 2 ? 13 : 16,weight:.semibold,design:.rounded)).foregroundStyle(Color.primary)
            let name = Text(Glance.labels[i]).font(.caption).foregroundStyle(.secondary)
            if layout == 0 { VStack(alignment:.leading, spacing:3) { name; value }; Spacer(minLength:0) }
            else { name; Spacer(); value }
          }.lineLimit(1).minimumScaleFactor(0.72).padding(layout == 2 ? 4 : 8)
            .background(accent.opacity(0.08),in:RoundedRectangle(cornerRadius:8))
            .help(i == 18 ? "Linked AI processes, including tracked children." :
                  i == 7 || i == 27 ? d.meter.cacheReads().coverageLabel : "")
        }
      }
    }
  }
}

struct DesktopPanelView: View {
  @Environment(\.colorScheme) private var scheme
  @AppStorage("panelTheme") private var theme = 0
  @AppStorage("panelReport") private var report = false
  @AppStorage("glanceTarget") private var target = "@local"
  @AppStorage("glancePreset") private var preset = "attention"
  @AppStorage("panelNames") private var names = false
  @AppStorage("hidePanelForecast") private var hideForecast = false
  @AppStorage("hidePanelQuotaValues") private var hideBalances = false
  @AppStorage("panelOpacity") var opacity = 94
  @AppStorage("panelLayout") var layout = 0
  @ObservedObject var state: PanelState
  @AppStorage("desktopPanel") var shown = false
  @AppStorage("panelFloat") var float = false
  @AppStorage("panelUsage") var usage = true
  @AppStorage("panelAgents") var agents = true
  @AppStorage("panelSpeeds") var speeds = true
  @AppStorage(SpeedReport.preference) var monitor = ""
  @AppStorage("panelSavings") var savings = true
  @AppStorage("panelMachines") var machines = true
  var open: () -> Void = {}
  var snapshot: () -> Void = {}
  private var pinned:Bool { report || target != "@local" }
  private var dark:Bool { theme == 2 || (theme == 0 && scheme == .dark) }
  private var soft:Color { .secondary }

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      if pinned {
        HStack {
          Label("AgentMeter",systemImage:"waveform.path.ecg").fontWeight(.semibold)
          Spacer()
          Text(verbatim:MacPin.presets.first { $0.0 == preset }?.1 ?? "Attention").foregroundStyle(soft)
        }
        TimelineView(.periodic(from:.now,by:5)) { clock in
          MacGlanceReadout(report:state.pinned,pin:MacPin(target,preset:preset),now:stamp(clock.date),compact:true)
        }
      } else if let d = state.data {
        header(d)
        MetricTiles(d:d)
        if usage { usageRows(d.meter) }
        if agents { agentRows(d) }
        if speeds, SpeedReport.address(monitor) != nil { speedRows() }
        if savings, !Savings.indices.isEmpty, let s = state.savings, s.first != nil { savingsRows(s) }
        if savings && machines {
          let (combined,covered,live)=MachineReport.comparison(state.machines,epoch())
          if covered>0 { savingsRows(combined,title:"Remote API equivalent · \(covered)/\(live) live") }
        }
        if machines { machineRows(d) }
        if d.meter.updated < epoch() - 150 {
          Text("Last reading \(duration(epoch() - d.meter.updated)) ago").foregroundStyle(.orange)
        }
      } else {
        Text("AgentMeter").fontWeight(.semibold)
        Text("Waiting for the first reading…").foregroundStyle(soft)
      }
    }
    .font(.system(size: 11)).monospacedDigit().lineLimit(1)
    .padding(layout == 2 ? 9 : 13).frame(width: layout == 2 ? 280 : 320, alignment: .leading)
    .background(
      (dark ? Color(red:0.07,green:0.085,blue:0.115):Color(red:0.98,green:0.985,blue:1))
        .opacity(Double(max(60,min(100,opacity)))/100),
      in: RoundedRectangle(cornerRadius: 16, style: .continuous)
    )
    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.12)))
    .foregroundStyle(Color.primary).environment(\.colorScheme,dark ? .dark:.light)
    .contextMenu {
      Button("Open AgentMeter", action: open)
      Divider()
      if target == "@local" { Toggle("Use pinned preset",isOn:$report) }
      if !pinned {
        Toggle("Limits and tokens", isOn: $usage)
        Toggle("Active agents", isOn: $agents)
        if agents { Toggle("Include session titles",isOn:$names) }
        if SpeedReport.address(monitor) != nil { Toggle("Local model speeds", isOn: $speeds) }
        Toggle("Local and fleet API estimates", isOn: $savings)
        Toggle("Machines", isOn: $machines)
      }
      Menu("Preset") {
        ForEach(MacPin.presets,id:\.0) { key,title in
          Button(title) { preset = key; report = true }
        }
      }
      Divider()
      Toggle("Float above windows", isOn: $float)
      Button("Save PNG snapshot", action: snapshot)
      Button("Hide desktop panel") { shown = false }
    }
  }
  private func header(_ d: ViewData) -> some View {
    HStack {
      Text("AgentMeter").fontWeight(.semibold)
      Spacer()
      Text(compact(d.meter.totalToday) + " tokens today").foregroundStyle(soft)
    }
  }
  private func section(_ title: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Divider()
      Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(soft)
    }
  }
  @ViewBuilder private func usageRows(_ m: Meter) -> some View {
    let now = epoch()
    let list = m.visible.filter { i in
      m.today[i].total > 0 || m.tightest(i,at:now) != nil
    }
    if !list.isEmpty {
      section("Limits and tokens")
      ForEach(list, id: \.self) { i in
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 6) {
            let n = m.tightest(i,at:now)?.leftPct
            if (0...4).contains(sources[i].kind) {
              QuotaLogo(kind:sources[i].kind,left:n ?? -1,size:17)
            } else {
              Brand(index:i,compact:true)
            }
            Text(providers[i]).fontWeight(.medium)
            if !hideForecast, let outlook = GlanceForecast(m.planGuidance(i,at:now),at:now) {
              Text(verbatim:outlook.label).font(.caption.weight(.medium))
                .foregroundStyle(outlook.warning ? .orange : soft)
                .lineLimit(1).minimumScaleFactor(0.85).help(outlook.evidence)
            }
            Spacer()
            Text(compact(m.today[i].total)).foregroundStyle(soft)
          }
          if let plan = m.noFiveHourCap(i,at:now) {
            Text(plan + " · Unlimited 5h").font(.caption).foregroundStyle(soft)
          }
          ForEach([300, 10080], id: \.self) { w in
            if let l = m.limit(i,w),l.valid(now),m.matchesQuotaBinding(l) { limitRow(l,m,now) }
          }
        }
      }
    }
  }
  private func limitRow(_ l: Sample, _ m: Meter,_ now:Int) -> some View {
    let early = m.risk(l.provider, l.minutes).map { now < $0 && $0 < l.reset } ?? false
    let warn = early || l.lowAllowance
    return HStack(spacing: 6) {
      Text(l.minutes == 300 ? "5h" : "7d").foregroundStyle(soft).frame(width: 18, alignment: .leading)
        .accessibilityValue(hideBalances ? QuotaPaint.precise(l.leftPct) : "")
      QuotaBar(kind:sources[l.provider].kind,left:l.leftPct)
      if warn { Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange)
        .accessibilityLabel(early ? "May run out before reset":"Low allowance") }
      if !hideBalances {
        Text(ChartGeometry.allowanceLabel(l.leftPct) + " left").foregroundStyle(warn ? .orange : .primary)
          .lineLimit(1).minimumScaleFactor(0.85).frame(width: 62, alignment: .trailing)
      }
      Text(duration(l.reset-now)).foregroundStyle(soft).frame(width: 48, alignment: .trailing)
    }
    .padding(.leading, 13).accessibilityElement(children:.combine)
    .help(early ? "May run out before it resets, at the current pace." : "Time until this limit resets.")
  }
  @ViewBuilder private func agentRows(_ d: ViewData) -> some View {
    let list = d.activeAgents
    section(list.isEmpty ? "No active agents" : "Active agents · \(list.count)")
    ForEach(list.prefix(5)) { a in
      HStack(spacing: 6) {
        Circle().fill(a.running ? Color.green : Color.primary.opacity(0.3)).frame(width: 7, height: 7)
        Text(verbatim:names ? d.names[a.id] ?? a.model : providers[a.provider]).truncationMode(.tail)
        Spacer(minLength: 8)
        Text(a.running ? "busy" : duration(d.meter.updated - a.last) + " ago").foregroundStyle(soft)
          .fixedSize()
      }.help(names ? providers[a.provider] + " · " + a.model : providers[a.provider])
    }
    if list.count > 5 { Text("\(list.count - 5) more").foregroundStyle(soft).padding(.leading, 13) }
  }
  @ViewBuilder private func speedRows() -> some View {
    section("Speed monitor · tokens per second")
    if state.speedFailed || state.speeds == nil {
      Text(state.speedFailed ? "No answer from the speed monitor" : "Waiting for the speed monitor…")
        .foregroundStyle(state.speedFailed ? .orange : soft)
    } else if let report = state.speeds {
      TimelineView(.periodic(from:.now,by:1)) { clock in
        let hosts = report.visible(at:clock.date)
        VStack(alignment:.leading,spacing:7) {
          if hosts.isEmpty { Text("No activity reported").foregroundStyle(soft) }
          ForEach(hosts) { speedRow($0) }
        }
      }
    }
  }
  private func speedRow(_ h:SpeedReport.Host) -> some View {
    let status = h.fresh ? "Monitor update within the past minute." :
      h.age == nil ? "Unknown monitor age." : "Monitor update at least one minute old."
    let basis = h.liveSpeed != nil ? "Live output rate." :
      h.speed != nil ? "Last reply rate. Reply time unknown." : "No confirmed output rate."
    return HStack(alignment:.firstTextBaseline,spacing:6) {
      Circle().fill(h.busy ? Color.green : Color.primary.opacity(0.3)).frame(width:7,height:7)
        .accessibilityHidden(true)
      VStack(alignment:.leading,spacing:1) {
        Text(verbatim:h.name)
        if let model = h.model {
          Text(verbatim:model).font(.system(size:10)).foregroundStyle(soft).truncationMode(.tail).help(model)
        }
      }
      Spacer(minLength:4)
      if let t = h.temperatureC {
        Text(String(format:"%.1f °C",t)).foregroundStyle(h.hotNow ? .orange : soft).fixedSize()
      }
      Text(verbatim:h.rateLabel).font(.system(size:12,weight:.semibold,design:.rounded))
        .foregroundStyle(h.liveSpeed != nil ? .primary : soft).minimumScaleFactor(0.8).layoutPriority(1)
    }
    .accessibilityElement(children:.combine)
    .accessibilityHint(Text(status + " " + basis))
    .help(status + " " + basis)
  }
  @ViewBuilder private func savingsRows(_ s: Savings,title:String="Local usage at Claude API prices") -> some View {
    section(title)
    VStack(alignment: .leading, spacing: 4) {
      columns("Estimated USD", s.periods.map(\.id)).foregroundStyle(soft)
      ForEach(ClaudePrice.list, id: \.name) { price in
        columns(price.name.replacingOccurrences(of: "Claude ", with: ""), s.periods.map { ClaudePrice.widgetDollars(price.estimate($0)) })
      }
      columns("Tokens", s.periods.map { compact($0.counts.total) }).foregroundStyle(soft)
    }.help("Estimate at list prices checked \(ClaudePrice.checked). Excludes electricity and hardware.")
  }
  private func columns(_ label: String, _ values: [String]) -> some View {
    HStack(spacing: 0) {
      Text(label).minimumScaleFactor(0.85)
      Spacer(minLength: 4)
      ForEach(Array(values.enumerated()), id: \.offset) {
        Text($0.element).minimumScaleFactor(0.8).frame(width: 50, alignment: .trailing)
      }
    }
  }
  @ViewBuilder private func machineRows(_ d: ViewData) -> some View {
    if d.impact != nil || !state.machines.isEmpty {
      section("AI share of CPU")
      if let l = d.impact?.load { machine("This Mac", l.machineShare, bytes(l.memory), true) }
      ForEach(state.machines.prefix(8)) { r in
        let fresh = r.fresh(epoch())
        machine(
          r.id, r.aiCPUPercent,
          fresh ? bytes(r.aiMemoryBytes) : "silent " + duration(epoch() - r.timestamp), fresh)
      }
    }
  }
  private func machine(_ name: String, _ share: Double?, _ note: String, _ fresh: Bool) -> some View {
    HStack(spacing: 6) {
      Circle().fill(fresh ? accent : .orange).frame(width: 7, height: 7)
      Text(name)
      Spacer()
      Text(note).foregroundStyle(fresh ? soft : .orange)
      if fresh { Text(pct(share)).frame(width: 48, alignment: .trailing) }
    }
  }
}

/// Where the user put the panel: the display and the panel's top left corner on it.
/// AppKit's own frame restore moves this borderless panel to the main display.
struct PanelSpot: Codable, Equatable {
  struct Display { var id: String, frame: NSRect, visible: NSRect }
  static let key = "desktopPanelSpot"
  var display: String, right: Double, down: Double

  init?(_ frame: NSRect, on displays: [Display]) {
    func area(_ d: Display) -> Double {
      let part = d.frame.intersection(frame)
      return part.isNull ? 0 : part.width * part.height
    }
    guard let home = displays.max(by: { area($0) < area($1) }), area(home) > 0 else { return nil }
    display = home.id
    right = frame.minX - home.frame.minX
    down = home.frame.maxY - frame.maxY
  }
  /// Nil while that display is disconnected. Kept in reach if its resolution changed.
  func topLeft(_ size: NSSize, on displays: [Display]) -> NSPoint? {
    guard let home = displays.first(where: { $0.id == display }) else { return nil }
    let x = min(max(home.frame.minX + right, home.frame.minX - size.width + 40), home.frame.maxX - 40)
    let y = min(max(home.frame.maxY - down, home.frame.minY + 40), home.frame.maxY)
    return NSPoint(x: x, y: y)
  }
  /// Position saved by versions that used AppKit's frame autosave.
  static func earlier(_ text: String?, on displays: [Display]) -> PanelSpot? {
    let n = (text ?? "").split(separator: " ").compactMap { Double($0) }
    guard n.count >= 4 else { return nil }
    return PanelSpot(NSRect(x: n[0], y: n[1], width: n[2], height: n[3]), on: displays)
  }
  static func corner(_ displays: [Display]) -> NSPoint? {
    displays.first.map { NSPoint(x: $0.visible.maxX - 324, y: $0.visible.maxY - 24) }
  }
  static var displays: [Display] {
    NSScreen.screens.map { screen in
      let number = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
      let id = CGDisplayCreateUUIDFromDisplayID(number).map {
        CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
      return Display(id: id ?? "\(number)", frame: screen.frame, visible: screen.visibleFrame)
    }
  }
}

// SwiftUI takes the click before the window can see a drag, so start the move here.
private final class DragHost: NSHostingView<DesktopPanelView> {
  var dragging: () -> Void = {}
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with event: NSEvent) {
    if event.clickCount == 2 { rootView.open() } else {
      dragging()
      window?.performDrag(with: event)
    }
  }
}

final class DesktopPanel {
  private let state = PanelState(), open: () -> Void
  private var window: NSPanel?
  private var observers = [NSObjectProtocol]()
  private var scanned = 0, scanning = false, added = 0, adding = false
  private var latest: ViewData?
  private var spot: PanelSpot?, dragStart: NSRect?
  private var timer: Timer?, asking = false, asked = ""
  private lazy var web: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 6
    c.httpShouldSetCookies = false
    c.urlCache = nil
    return URLSession(configuration: c)
  }()

  init(open: @escaping () -> Void) {
    self.open = open
    observers.append(NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.apply() })
    observers.append(NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in
      // macOS moves the panel when a display goes away. That is not the user's choice.
      self?.dragStart = nil
      self?.place()
    })
    apply()
  }
  func update(_ d: ViewData) {
    latest = d
    guard !showingPin,let window, window.occlusionState.contains(.visible) else { return }
    refresh()
  }
  private var showingPin:Bool {
    let settings = UserDefaults.standard
    return settings.bool(forKey:"panelReport") || !MacPin(settings).local
  }
  func display(_ value:MacGlance?) {
    state.pinned = value
    guard showingPin,window != nil else { return }
    DispatchQueue.main.async { [weak self] in self?.fit() }
  }
  private func refresh() {
    state.data = showingPin ? nil:latest
    if !showingPin { scan(); addUp() }
    DispatchQueue.main.async { [weak self] in self?.fit() }
  }
  private func apply() {
    let settings = UserDefaults.standard
    guard settings.bool(forKey: "desktopPanel"),!GlanceLayout.concealed(settings) else {
      timer?.invalidate()
      timer = nil
      window?.orderOut(nil)
      window = nil
      dragStart = nil
      state.data = nil
      return
    }
    let fresh = window == nil
    let panel = window ?? make()
    window = panel
    let savedSpot = settings.data(forKey:PanelSpot.key).flatMap { try? JSONDecoder().decode(PanelSpot.self,from:$0) }
    if fresh || savedSpot != spot {
      dragStart = nil
      spot = savedSpot
      if fresh && spot == nil && settings.object(forKey:GlanceLayout.selectedKey) == nil {
        remember(PanelSpot.earlier(settings.string(forKey: "NSWindow Frame AgentMeterDesktopPanel"), on: PanelSpot.displays))
      }
      place()
    }
    let level = settings.bool(forKey: "panelFloat")
      ? NSWindow.Level.floating
      : NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
    if fresh || panel.level != level {
      panel.level = level
      panel.orderFrontRegardless()
    }
    watchSpeeds()
    if fresh || (!showingPin && state.data == nil) { refresh() } else {
      if showingPin { state.data = nil }
      state.objectWillChange.send()
      DispatchQueue.main.async { [weak self] in self?.fit() }
    }
  }
  private func make() -> NSPanel {
    let host = DragHost(rootView: DesktopPanelView(
      state: state, open: open, snapshot: { [weak self] in self?.snapshot() }))
    let panel = NSPanel(
      contentRect: NSRect(origin: .zero, size: host.fittingSize),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.title = "AgentMeter desktop panel"
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.hidesOnDeactivate = false
    panel.canHide = false
    panel.isExcludedFromWindowsMenu = true
    panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    panel.contentView = host
    host.dragging = { [weak self, weak panel] in
      self?.dragStart = panel?.frame
      self?.settle()
    }
    observers.append(NotificationCenter.default.addObserver(
      forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main
    ) { [weak self, weak panel] _ in
      if panel?.occlusionState.contains(.visible) == true { self?.refresh() }
    })
    return panel
  }
  /// Save the panel as it looks now to Pictures/AgentMeter and show the file in Finder.
  func snapshot() {
    guard !GlanceLayout.concealed(UserDefaults.standard),let view = window?.contentView,
          let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)
    else { return }
    view.cacheDisplay(in: view.bounds, to: image)
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
    do {
      guard let png = image.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
      let dir = try fm.url(for: .picturesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        .appendingPathComponent("AgentMeter", isDirectory: true)
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
      let file = dir.appendingPathComponent("AgentMeter \(format.string(from: Date())).png")
      try png.write(to: file, options: .atomic)
      NSWorkspace.shared.activateFileViewerSelecting([file])
    } catch {
      let alert = NSAlert()
      alert.messageText = "Could not save the snapshot"
      alert.informativeText = error.localizedDescription
      alert.runModal()
    }
  }
  /// Match the content height and keep the top edge where the user put it.
  private func fit() {
    guard let window, let size = window.contentView?.fittingSize, size.height > 0 else { return }
    var frame = window.frame
    if abs(size.height - frame.height) > 0.5 || abs(size.width - frame.width) > 0.5 {
      frame.origin.y += frame.height - size.height
      frame.size = size
      window.setFrame(frame, display: true)
    }
  }
  /// Return to the chosen display, or wait on the main one while it is disconnected.
  private func place() {
    guard let window else { return }
    let displays = PanelSpot.displays
    if let point = spot?.topLeft(window.frame.size, on: displays) ?? PanelSpot.corner(displays) {
      window.setFrameTopLeftPoint(point)
    }
  }
  private func remember(_ next: PanelSpot?) {
    guard let next, let data = try? JSONEncoder().encode(next) else { return }
    spot = next
    UserDefaults.standard.set(data, forKey: PanelSpot.key)
  }
  /// Save only a move the user made, once the mouse button is up.
  private func settle() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
      guard let self, let start = self.dragStart, let frame = self.window?.frame else { return }
      if NSEvent.pressedMouseButtons & 1 != 0 { return self.settle() }
      self.dragStart = nil
      if frame.minX != start.minX || frame.maxY != start.maxY {
        self.remember(PanelSpot(frame, on: PanelSpot.displays))
      }
    }
  }
  private func scan() {
    guard UserDefaults.standard.bool(forKey: "panelMachines"), !scanning, epoch() - scanned >= 30 else { return }
    scanning = true
    scanned = epoch()
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let items = MachineReport.combined(MachineReport.folder).items
      DispatchQueue.main.async {
        guard let self else { return }
        self.scanning = false
        self.state.machines = items
        DispatchQueue.main.async { self.fit() }
      }
    }
  }
  /// Poll only with an address, the section switched on and the panel in view.
  private func watchSpeeds() {
    let settings = UserDefaults.standard, text = settings.string(forKey: SpeedReport.preference) ?? ""
    if text != asked {
      asked = text
      state.speeds = nil
      state.speedFailed = false
    }
    guard !showingPin,settings.bool(forKey: "panelSpeeds"), SpeedReport.address(text) != nil else {
      timer?.invalidate()
      timer = nil
      return
    }
    guard timer == nil else { return }
    let next = Timer(timeInterval: SpeedReport.pollSeconds, repeats: true) { [weak self] _ in self?.askSpeeds() }
    next.tolerance = 1
    RunLoop.main.add(next, forMode: .common)
    timer = next
    askSpeeds()
  }
  private func askSpeeds() {
    let text = asked
    guard !asking, window?.occlusionState.contains(.visible) == true, let url = SpeedReport.address(text) else { return }
    asking = true
    let requested = Date()
    web.dataTask(with: url) { [weak self] data, response, _ in
      let ok = (response as? HTTPURLResponse)?.statusCode == 200
      let report = ok ? data.flatMap { SpeedReport.parse($0,requestedAt:requested) } : nil
      DispatchQueue.main.async {
        guard let self else { return }
        self.asking = false
        guard text == self.asked, self.timer != nil else { return }
        self.state.speedFailed = report == nil
        if let report { self.state.speeds = report }
        DispatchQueue.main.async { self.fit() }
      }
    }.resume()
  }
  private func addUp() {
    guard UserDefaults.standard.bool(forKey: "panelSavings"), !Savings.indices.isEmpty, !adding,
      epoch() - added >= 60 else { return }
    adding = true
    added = epoch()
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let next = try? Savings.calendar(Archive(), epoch())
      DispatchQueue.main.async {
        guard let self else { return }
        self.adding = false
        self.state.savings = next
        DispatchQueue.main.async { self.fit() }
      }
    }
  }
}
