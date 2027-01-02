import AppKit
import SwiftUI

struct RootView: View {
  @ObservedObject var store: Store
  var body: some View {
    if store.setup {
      Setup(store:store)
        .modifier(ViewerAccessibilityModifier(minimum:CGSize(width:886,height:700)))
        .sheet(isPresented:$store.accessibilityPresented) { ViewerAccessibilitySheet() }
    } else {
      Dashboard(store:store)
    }
  }
}
@main final class App: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSPopoverDelegate {
  let store = Store(), collector = Collector()
  var window: NSWindow!
  var status: NSStatusItem!
  var ringState = ""
  var latest: ViewData?
  var panel: DesktopPanel?
  @MainActor private lazy var exterior = MacGlanceFeed(store.settings)
  private let flyout = NSPopover()
  private var menuObserver:NSObjectProtocol?
  private var openTicket = 0
  static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let delegate = App()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    WatchdogNotices.install { [weak self] kind in
      guard let self else { return }
      self.open(kind == .waiting ? .waiting : kind == .quiet ? .dashboard:.timers,
        pin:kind == .local ? MacPin("@local",preset:"attention"):self.exterior.pin)
    }
    store.retentionCollector = collector
    UserDefaults.standard.register(defaults: [
      "dashboardSlot0":14,"dashboardSlot1":1,"dashboardSlot2":4,"dashboardSlot3":5,
      "widgetSlot0":1,"widgetSlot1":14,"widgetSlot2":4,"widgetSlot3":5,"panelOpacity":94,
      "planSeconds": 180, "checkClaude": true, "checkCodex": true, "interval": 6, "monitor": true, "children": true, "poll": true, "cpu": 60, "ram": 25,
      "eco": true, "writes": 25, "rings": true, "ringCount": 5, "startPage": 2, "chartMinutes": 60, "showCores": true, "cpuChart": true,
      "desktopPanel": false, "panelUsage": true, "panelAgents": true, "panelSavings": true, "panelSpeeds": true, "panelMachines": true,
      "menuIcon":4, "glanceTarget":"@local", "glancePreset":"attention",
    ])
    // Only the collector owner may poll the fleet, including during an upgrade.
    collector.onAcquired = { [weak self] in
      self?.store.inventory.direct.start()
      self?.store.inventory.phone.start()
      // A duplicate process must never publish or clear the owner's widgets.
      self?.exterior.start()
      if let self {
        SecurityAlerts.shared.badgesChanged = { [weak self] targets in
          self?.store.securityReminders = targets
          if let self,let latest = self.latest { self.menu(latest) }
        }
        SecurityAlerts.shared.start(self.store.settings) { [weak self] target in
          self?.reviewSecurity(target)
        }
      }
    }
    DistributedNotificationCenter.default().addObserver(self,selector:#selector(revealDashboard(_:)),
      name:Self.revealRequest,object:nil,suspensionBehavior:.deliverImmediately)
    status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    status.button?.title = "AgentMeter"
    status.button?.target = self
    status.button?.action = #selector(toggle)
    status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    store.exterior = exterior
    exterior.changed = { [weak self] in
      guard let self else { return }
      self.panel?.display(self.exterior.reading)
      if let latest = self.latest { self.menu(latest) }
    }
    flyout.behavior = .transient
    flyout.delegate = self
    flyout.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    menuObserver = NotificationCenter.default.addObserver(
      forName:UserDefaults.didChangeNotification,object:nil,queue:.main
    ) { [weak self] _ in Task { @MainActor in self?.updateMenu() } }
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1210, height: 790),
      styleMask: [.titled, .resizable, .closable, .miniaturizable], backing: .buffered, defer: false
    )
    window.title = "AgentMeter"
    window.titleVisibility = .visible
    window.backgroundColor = NSColor(ink)
    window.contentMinSize = NSSize(width:890,height:610)
    window.titlebarAppearsTransparent = true
    window.appearance = NSAppearance(named: .darkAqua)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: RootView(store: store))
    window.collectionBehavior = [.primary, .fullScreenPrimary]
    if !window.setFrameUsingName("AgentMeterDashboard") { window.center() }
    window.setFrameAutosaveName("AgentMeterDashboard")
    installMenus()
    if store.setup || !UserDefaults.standard.bool(forKey:"quietLaunch") { show() }
    updateVisibility()
    panel = DesktopPanel { [weak self] in
      guard let self else { return }
      self.open(.dashboard,pin:self.exterior.pin)
    }
    for note in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification] {
      NotificationCenter.default.addObserver(self, selector:#selector(updateVisibility), name:note, object:window)
    }
    collector.onDuplicate = {
      guard let id=Bundle.main.bundleIdentifier,
            let owner=NSRunningApplication.runningApplications(withBundleIdentifier:id).first(where:{
              $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated
            }) else { return false }
      DistributedNotificationCenter.default().postNotificationName(Self.revealRequest,object:nil,userInfo:nil,deliverImmediately:true)
      owner.unhide()
      owner.activate(options:[.activateAllWindows])
      NSApp.terminate(nil)
      return true
    }
    collector.onBlocked = { message in
      let alert = NSAlert()
      alert.messageText = "Monitoring could not start"
      alert.informativeText = message
      alert.addButton(withTitle:"Close this copy")
      alert.runModal()
      NSApp.terminate(nil)
    }
    store.refreshVisibleReading = { [weak self] in
      guard let self else { return }
      self.store.data = self.latest
    }
    collector.publish = { [weak self] d in
      self?.latest = d
      if self?.window.occlusionState.contains(.visible) == true {
        self?.store.displayReading(d)
      }
      self?.panel?.update(d)
      self?.menu(d)
    }
    store.refreshPlans = { [weak self] in
      guard let c = self?.collector else { return }
      c.queue.async { c.checkPlans(force:true) }
    }
    store.begin = { [weak self] in
      guard let self else { return }
      self.collector.start()
      let page = self.store.settings.integer(forKey:"startPage")
      self.store.navigate(.launch(page))
    }
    if !store.setup { store.begin?() }
    let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/agentmeter")
    let dir = home.appendingPathComponent(".local/bin")
    if fm.isExecutableFile(atPath: tool.path) {
      try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
      // Never replace an existing executable.
      try? fm.createSymbolicLink(
        at: dir.appendingPathComponent("agentmeter"), withDestinationURL: tool)
    }
  }
  static let revealRequest=Notification.Name("io.github.kit3713.AgentMeter.showDashboard")
  @objc private func revealDashboard(_ note:Notification) { show() }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show()
    return false
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
  func applicationWillTerminate(_ notification:Notification) {
    if let menuObserver { NotificationCenter.default.removeObserver(menuObserver) }
    exterior.stop()
    SecurityAlerts.shared.stop()
  }

  /// Only the notification's explicit action opens a window. A late click
  /// never falls back to a different installation or reveals details silently.
  @MainActor private func reviewSecurity(_ target:SecurityDestination?) {
    openTicket &+= 1
    let ticket = openTicket
    show()
    guard !store.setup else { return }
    store.navigate(.machines)
    guard let target else { return }
    if target.local {
      SecurityAlerts.shared.jump(target)
      store.showSecurity(on:nil)
      return
    }
    let context = EngineContext.active
    let finish: @MainActor @Sendable (ObjectMap?) -> Void = { [weak self] value in
      guard let self,self.openTicket == ticket,self.store.page == .machines,
            self.window.isKeyWindow,NSApp.isActive,!self.store.setup else { return }
      self.store.machines.replace(value,now:epoch())
      let matches = self.store.machines.rows.filter { target.matches($0.id) }
      guard matches.count == 1,let host = matches.first,host.managed,host.route,
            host.role == "administrator",host.fresh(at:epoch()) else { return }
      SecurityAlerts.shared.jump(target)
      self.store.showSecurity(on:host.id)
    }
    store.machineQueue.async {
      let value = try? EngineContext.$active.withValue(context ?? EngineContext.fixture()) {
        try EngineRouter.query(["manage","list","--dashboard","--json"])
      }
      DispatchQueue.main.async { finish(value) }
    }
  }

  private func installMenus() {
    let bar = NSMenu()
    func submenu(_ name: String) -> NSMenu {
      let menu = NSMenu(title: name)
      bar.addItem(withTitle: name, action: nil, keyEquivalent: "").submenu = menu
      return menu
    }
    let app = submenu("AgentMeter")
    app.addItem(withTitle: "About AgentMeter", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    app.addItem(.separator())
    app.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
    let accessibility = app.addItem(withTitle:"Accessibility…",action:#selector(openAccessibility),keyEquivalent:"a")
    accessibility.keyEquivalentModifierMask = [.command,.option]
    accessibility.target = self
    app.addItem(.separator())
    app.addItem(withTitle: "Hide AgentMeter", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h").keyEquivalentModifierMask = [.command, .option]
    app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
    app.addItem(.separator())
    app.addItem(withTitle: "Quit AgentMeter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

    let edit = submenu("Edit")
    edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
    edit.addItem(.separator())
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

    let view = submenu("View")
    let presentation = view.addItem(withTitle:"Presentation Mode",action:#selector(togglePresentation),keyEquivalent:"p")
    presentation.keyEquivalentModifierMask = [.command,.option]
    presentation.target = self
    view.addItem(.separator())
    for (offset,area) in DashboardArea.primary.enumerated() {
      let item = view.addItem(withTitle:area.title,action:#selector(openArea(_:)),keyEquivalent:String(offset+1))
      item.tag = area.pages[0].rawValue
      item.target = self
    }
    view.addItem(.separator())
    for (label,key,step) in [("Previous Section","[",-1),("Next Section","]",1)] {
      let item = view.addItem(withTitle:label,action:#selector(nextSection(_:)),keyEquivalent:key)
      item.keyEquivalentModifierMask = [.command,.shift]
      item.target = self
      item.tag = step
    }
    view.addItem(withTitle:"Find Session…",action:#selector(findSession),keyEquivalent:"f").target = self
    view.addItem(withTitle:"Back to Dashboard",action:#selector(closeInspector),keyEquivalent:"[").target = self
    view.addItem(.separator())
    view.addItem(withTitle:"Pin this computer to menu bar and panel",action:#selector(pinSelection),keyEquivalent:"").target = self

    let windows = submenu("Window")
    windows.addItem(withTitle: "Show Dashboard", action: #selector(show), keyEquivalent: "").target = self
    windows.addItem(withTitle: "Show or Hide Desktop Panel", action: #selector(togglePanel), keyEquivalent: "").target = self
    windows.addItem(withTitle: "Save Desktop Panel Snapshot", action: #selector(savePanel), keyEquivalent: "").target = self
    windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    windows.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    windows.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    NSApp.mainMenu = bar
    NSApp.windowsMenu = windows
  }
  @objc private func togglePanel() {
    store.objectWillChange.send()
    store.settings.set(!store.settings.bool(forKey: "desktopPanel"), forKey: "desktopPanel")
  }
  @objc private func savePanel() { panel?.snapshot() }
  @MainActor @objc private func pinSelection() {
    guard let selection = MacPin.selection(store) else { return }
    store.settings.set(selection,forKey:"glanceTarget")
    exterior.preferences()
  }
  @objc private func openArea(_ item:NSMenuItem) {
    if !store.setup { store.show(item.tag) }
    show()
  }
  @objc private func nextSection(_ item:NSMenuItem) { store.cycleSection(item.tag) }
  @MainActor @objc private func closeInspector() { store.goBack() }
  @objc private func findSession() {
    guard !store.setup else { return }
    store.requestSessionSearch()
    show()
  }
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if item.action == #selector(pinSelection) {
      let selection = MacPin.selection(store)
      let title = store.page.area == .fleet ? "All computers":store.machines.title
      item.title = "Pin " + title + " to menu bar and panel"
      item.state = selection == exterior.pin.target ? .on:.off
      return !store.setup && selection != nil
    }
    if item.action == #selector(openArea(_:)) {
      item.state = !store.setup && store.inspector == nil && store.page.area.pages[0].rawValue == item.tag ? .on:.off
      return !store.setup || item.tag == DashboardPage.agents.rawValue
    }
    if item.action == #selector(nextSection(_:)) {
      return !store.setup && store.inspector == nil && store.page.area.pages.count > 1
    }
    if item.action == #selector(findSession) {
      item.title = store.machines.local ? "Find Session…" : "Find in Report…"
      return !store.setup && store.canFindSession
    }
    if item.action == #selector(closeInspector) {
      item.title = store.previousReport == nil ? "Back to Dashboard" : "Previous Report"
      return !store.setup && (store.inspector != nil || store.fleetTools != nil || store.previousReport != nil)
    }
    if item.action == #selector(togglePresentation) {
      item.state = GlanceLayout.concealed(store.settings) ? .on:.off
    }
    return item.action != #selector(savePanel) || store.settings.bool(forKey: "desktopPanel")
  }
  @objc private func openSettings() {
    if !store.setup { store.chooseMachine(nil); store.navigate(.settings) }
    show()
  }
  @objc private func openAccessibility() {
    show()
    store.accessibilityPresented = true
  }
  @objc func updateVisibility() {
    let visible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
    store.dashboardVisible = visible
    if !window.isVisible || window.isMiniaturized { store.fleetTools = nil }
    if visible { store.data = latest }
    collector.queue.async { self.collector.hidden = !visible }
  }
  @objc func show() {
    store.data = latest
    if NSApp.isHidden { NSApp.unhide(nil) }
    if window.isMiniaturized { window.deminiaturize(nil) }
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
  }
  @MainActor @objc private func updateMenu() {
    exterior.preferences()
    if let latest { menu(latest) }
  }
  func popoverDidClose(_ notification:Notification) { exterior.dismiss() }

  @MainActor @objc private func reviewFirst() { SecurityAlerts.shared.reviewFirst() }
  @MainActor @objc private func togglePresentation() {
    let prefs = store.settings
    prefs.set(!GlanceLayout.concealed(prefs),forKey:"glancePresentation")
    updateMenu()
  }
  @MainActor @objc private func chooseLayout(_ item:NSMenuItem) {
    guard let id = item.representedObject as? String,
          GlanceLayout.apply(id,in:store.settings) else { return }
    updateMenu()
  }
  @MainActor @objc func toggle() {
    guard let button = status.button else { return }
    if flyout.isShown { flyout.performClose(nil); return }
    if store.setup { show(); return }
    if NSApp.currentEvent?.type == .rightMouseUp {
      let popup = NSMenu()
      let concealed = GlanceLayout.concealed(store.settings)
      if !concealed && SecurityAlerts.shared.pending {
        popup.addItem(withTitle:"Review security warnings…",action:#selector(reviewFirst),keyEquivalent:"").target = self
        popup.addItem(.separator())
      }
      if !concealed,let report = exterior.reading,report.current(at:epoch()) {
        popup.addItem(withTitle:report.host + " · " + report.status(at:epoch()),action:nil,keyEquivalent:"")
        for row in report.metrics {
          popup.addItem(withTitle:row.label + "    " + row.text,action:nil,keyEquivalent:"")
        }
        popup.addItem(.separator())
      }
      popup.addItem(withTitle:"Quick view",action:#selector(quickView),keyEquivalent:"").target = self
      let layouts = GlanceLayout.all(store.settings)
      if !layouts.isEmpty {
        let item = popup.addItem(withTitle:"Layouts",action:nil,keyEquivalent:"")
        let submenu = NSMenu()
        for layout in layouts {
          let choice = submenu.addItem(withTitle:layout.name,action:#selector(chooseLayout(_:)),keyEquivalent:"")
          choice.representedObject = layout.id
          choice.target = self
          choice.state = GlanceLayout.activeID(store.settings) == layout.id ? .on:.off
        }
        item.submenu = submenu
      }
      popup.addItem(withTitle:concealed ? "End Presentation Mode":"Presentation Mode",
                    action:#selector(togglePresentation),keyEquivalent:"").target = self
      popup.addItem(.separator())
      popup.addItem(withTitle:"Show Dashboard",action:#selector(show),keyEquivalent:"").target = self
      popup.addItem(withTitle:"Show or Hide Desktop Panel",action:#selector(togglePanel),keyEquivalent:"").target = self
      popup.addItem(withTitle:"Customize…",action:#selector(openSettings),keyEquivalent:"").target = self
      popup.popUp(positioning:nil,at:NSPoint(x:0,y:button.bounds.maxY),in:button)
    } else if store.settings.integer(forKey:"menuClick") == 1 || NSApp.currentEvent?.modifierFlags.contains(.command) == true {
      if window.isVisible && window.isKeyWindow { window.orderOut(nil) } else { show() }
    } else { quickView() }
  }
  @MainActor @objc private func quickView() {
    guard let button = status.button else { return }
    exterior.present()
    if flyout.contentViewController == nil {
      flyout.contentViewController = NSHostingController(rootView:MacGlancePopover(feed:exterior) { [weak self] action in
        guard let self else { return }
        if action != .panel { self.flyout.performClose(nil) }
        self.open(action,pin:self.exterior.pin)
      })
    }
    flyout.show(relativeTo:button.bounds,of:button,preferredEdge:.minY)
  }

  /// Only a user's navigation action brings the dashboard forward. Never
  /// resolve an unavailable pin to the local computer or by a reused name.
  @MainActor private func open(_ action:MacGlanceAction,pin:MacPin) {
    openTicket &+= 1
    let ticket = openTicket
    if action == .panel { togglePanel(); return }
    if action == .settings { openSettings(); return }
    show()
    guard !store.setup else { return }
    store.glanceTimers = nil
    if pin.local {
      store.chooseMachine(nil)
      store.navigate(action == .limits ? .quotas:.agents)
      if action == .waiting { store.filter = ""; store.agentView = "waiting" }
      if action == .timers { store.glanceTimers = .local }
      return
    }
    store.navigate(.machines)
    let context = EngineContext.active
    let choose: @MainActor @Sendable (ObjectMap?) -> Void = { [weak self] value in
      guard let self,ticket == self.openTicket,self.store.page == .machines,self.window.isVisible,
            self.exterior.pin == pin,!self.store.setup else { return }
      let store = self.store
      store.machines.replace(value,now:epoch())
      if pin.fleet {
        if action == .timers { store.glanceTimers = DashboardReportScope(store) }
        return
      }
      let matches = store.machines.rows.filter(pin.matches)
      guard matches.count == 1,let target = matches.first else { return }
      if action == .waiting { store.showWaiting(on:target.id); return }
      store.lastMachinePage = action == .limits ? .quotas:.agents
      store.chooseMachine(target.id)
      if action == .timers { store.glanceTimers = DashboardReportScope(store) }
    }
    store.machineQueue.async {
      let value = try? EngineContext.$active.withValue(context ?? EngineContext.fixture()) {
        try EngineRouter.query(["manage","list","--dashboard","--json"])
      }
      DispatchQueue.main.async { choose(value) }
    }
  }

  @MainActor func menu(_ data:ViewData) {
    guard let button = status.button else { return }
    let now = epoch(), prefs = store.settings, pin = exterior.pin
    if GlanceLayout.concealed(prefs) {
      button.title = ""
      button.image = NSImage(systemSymbolName:"eye.slash",accessibilityDescription:"AgentMeter presentation mode")
      button.toolTip = "AgentMeter · Presentation mode"
      button.setAccessibilityValue("Presentation mode")
      ringState = ""
      return
    }
    let report = exterior.reading.flatMap { $0.pin == pin ? $0:nil }
    let active = report?.current(at:now) == true
    let mode = prefs.integer(forKey:"menuIcon")
    let style = QuotaPaint.style(prefs.integer(forKey:"quotaPalette"))
    let percent = prefs.bool(forKey:"menuPercent")
    let logos = mode == 4 || (mode == 0 && prefs.bool(forKey:"rings"))
    let marks = logos ? MenuQuota.selected(report,meter:data.meter,pin:pin,prefs:prefs,now:now):[]
    var lines = [report?.host ?? pin.label]
    if let report {
      lines.append(report.status(at:now) + " · " + report.age(at:now))
      if active { lines += [report.title,report.detail] }
    }
    lines += marks.map(\.explanation)
    let attention = SecurityAlerts.shared.pending
    if attention { lines.insert("Security activity to review",at:0) }
    let title = lines.filter { !$0.isEmpty }.joined(separator:"\n")
    button.toolTip = title
    button.setAccessibilityLabel("AgentMeter")
    button.setAccessibilityValue(title)
    var fields = [String]()
    if !pin.local {
      let scope = pin.fleet ? "Fleet" : report?.host ?? pin.label
      fields.append(scope.count > 15 ? String(scope.prefix(14))+"…" : scope)
    }
    if active,let report,prefs.bool(forKey:"menuCaption") || (!pin.local && marks.isEmpty) {
      fields.append(report.compact)
    } else if pin.local,ExecutionSnapshot.state(data.meter.updated,now:now) == "fresh" {
      fields += Glance.selection("bar").map { Glance.short[$0] + " " + Glance.reading($0,data) }
    } else if !pin.local && !active {
      fields.append(report?.status(at:now) ?? "—")
    }
    if fields.isEmpty && marks.isEmpty && ![1,2].contains(mode) {
      fields.append(active ? report?.compact ?? "AgentMeter":"AgentMeter")
    }
    if attention { fields.insert("⚠︎",at:0) }
    let caption = fields.filter { !$0.isEmpty }.joined(separator:"  ")
    if button.title != caption { button.title = caption }
    let signature = [String(mode),String(style),String(percent)] + marks.map { "\($0.kind)-\($0.left.bitPattern)-\($0.window)" }
    let key = signature.joined(separator:"/")
    guard key != ringState else { return }
    ringState = key
    button.imagePosition = .imageLeading
    if mode == 1 {
      let logo = NSApp.applicationIconImage.copy() as? NSImage
      logo?.size = NSSize(width:19,height:19)
      button.image = logo
    } else if mode == 2 {
      button.image = NSImage(systemSymbolName:"waveform.path.ecg",accessibilityDescription:"AgentMeter")
    } else {
      button.image = MenuQuota.strip(marks,style:style,percent:percent,rings:mode == 0)
    }
  }
}
