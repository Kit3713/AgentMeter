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
@main final class App: NSObject, NSApplicationDelegate, NSMenuItemValidation {
  let store = Store(), collector = Collector()
  var window: NSWindow!
  var status: NSStatusItem!
  var ringState = ""
  var latest: ViewData?
  var panel: DesktopPanel?
  static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let delegate = App()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    WatchdogNotices.install()
    store.retentionCollector = collector
    UserDefaults.standard.register(defaults: [
      "dashboardSlot0":14,"dashboardSlot1":1,"dashboardSlot2":4,"dashboardSlot3":5,
      "widgetSlot0":1,"widgetSlot1":14,"widgetSlot2":4,"widgetSlot3":5,"panelOpacity":94,
      "planSeconds": 180, "checkClaude": true, "checkCodex": true, "interval": 6, "monitor": true, "children": true, "poll": true, "cpu": 60, "ram": 25,
      "eco": true, "writes": 25, "rings": true, "ringCount": 5, "startPage": 2, "chartMinutes": 60, "showCores": true, "cpuChart": true,
      "desktopPanel": false, "panelUsage": true, "panelAgents": true, "panelSavings": true, "panelSpeeds": true, "panelMachines": true,
    ])
    // Only the collector owner may poll the fleet, including during an upgrade.
    collector.onAcquired = { [weak self] in self?.store.inventory.direct.start(); self?.store.inventory.phone.start() }
    DistributedNotificationCenter.default().addObserver(self,selector:#selector(revealDashboard(_:)),
      name:Self.revealRequest,object:nil,suspensionBehavior:.deliverImmediately)
    status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    status.button?.title = "AgentMeter"
    status.button?.target = self
    status.button?.action = #selector(toggle)
    status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    NotificationCenter.default.addObserver(self, selector: #selector(updateMenu),
      name: UserDefaults.didChangeNotification, object: nil)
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
    panel = DesktopPanel { [weak self] in self?.show() }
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
      let privacy = store.diagnosticsController?.privacyVisible == true && store.diagnosticsController?.current == true
      item.title = privacy ? "Back to Diagnostics" : store.previousReport == nil ? "Back to Dashboard" : "Previous Report"
      return !store.setup && (privacy || store.inspector != nil || store.fleetTools != nil || store.previousReport != nil)
    }
    return item.action != #selector(savePanel) || store.settings.bool(forKey: "desktopPanel")
  }
  @objc private func openSettings() {
    if !store.setup { store.show(6) }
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
  @objc private func updateMenu() {
    if let latest { menu(latest) }
  }
  @objc func toggle() {
    if NSApp.currentEvent?.type == .rightMouseUp, let button = status.button {
      let popup = NSMenu()
      if let latest {
        for line in Glance.labels.indices {
          let text = Glance.reading(line, latest)
          popup.addItem(withTitle: Glance.labels[line] + "    " + text, action: nil, keyEquivalent: "")
        }
        popup.addItem(.separator())
      }
      popup.addItem(withTitle: "Show Dashboard", action: #selector(show), keyEquivalent: "").target = self
      popup.addItem(withTitle: "Show or Hide Desktop Panel", action: #selector(togglePanel), keyEquivalent: "").target = self
      popup.addItem(withTitle: "Customize…", action: #selector(openSettings), keyEquivalent: "").target = self
      popup.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
      return
    }
    if window.isVisible && window.isKeyWindow { window.orderOut(nil) } else { show() }
  }
  func menu(_ data: ViewData) {
    let m = data.meter, prefs = store.settings
    let indices = Array(m.visible.filter { !prefs.bool(forKey: "hideRing." + keys[$0]) }
      .prefix(max(1,min(5,prefs.integer(forKey: "ringCount") == 0 ? 5 : prefs.integer(forKey: "ringCount")))))
    let metrics = Glance.selection("bar")
    let caption = metrics.map { Glance.short[$0] + " " + Glance.reading($0, data) }.joined(separator: "  ")
    let values = providers.indices.map { left(m, $0) }
    let title = indices.map { providers[$0] + " " + (m.tightest($0).map { $0.window + " " + $0.summary } ?? "—") }
      .joined(separator: "   ")
    status.button?.toolTip = title + " • \(m.busyCount) busy · \(m.recent.count - m.busyCount) recent"
    if let timers = data.timers, timers.active > 0 || timers.expired > 0 {
      status.button?.toolTip?.append(" • \(timers.active) active timers · \(timers.expired) watchdog alerts")
    }
    let mode = prefs.integer(forKey:"menuIcon")
    if mode > 0 {
      let key = "mode" + String(mode)
      let label = mode == 3 && caption.isEmpty ? "AgentMeter" : caption
      if status.button?.title != label { status.button?.title = label }
      if ringState != key {
        ringState = key
        status.button?.imagePosition = .imageLeading
        if mode == 1 {
          let logo = NSApp.applicationIconImage.copy() as? NSImage
          logo?.size = NSSize(width:19,height:19)
          status.button?.image = logo
        } else if mode == 2 {
          status.button?.image = NSImage(systemSymbolName:"waveform.path.ecg",accessibilityDescription:"AgentMeter")
        } else { status.button?.image = nil }
      }
      return
    }
    let showRings = !indices.isEmpty && prefs.bool(forKey: "rings")
    let label = !showRings && caption.isEmpty ? "AgentMeter" : caption
    if status.button?.title != label { status.button?.title = label }
    if !showRings {
      status.button?.image = nil
      ringState = ""
      return
    }
    guard ringState != title else { return }
    ringState = title
    status.button?.imagePosition = .imageLeading
    let width = indices.map { badges[$0].count > 1 ? 53 : 41 }.reduce(0, +)
    let image = NSImage(size: NSSize(width: CGFloat(width), height: 20), flipped: false) { _ in
      var x: CGFloat = 8
      for i in indices {
        let center = NSPoint(x: x, y: 10)
        let track = NSBezierPath(ovalIn: NSRect(x: center.x - 6, y: 4, width: 12, height: 12))
        NSColor.labelColor.withAlphaComponent(0.28).setStroke()
        track.lineWidth = 2.5
        track.stroke()
        if let v = values[i], v > 0 {
          let arc = NSBezierPath()
          arc.appendArc(
            withCenter: center, radius: 6, startAngle: 90, endAngle: 90 - CGFloat(v) * 3.6,
            clockwise: true)
          NSColor(palette[i]).setStroke()
          arc.lineWidth = 2.5
          arc.lineCapStyle = .round
          arc.stroke()
        }
        drawBadges(i, center.x + 10)
        x += badges[i].count > 1 ? 53 : 41
      }
      return true
    }
    image.accessibilityDescription = title
    status.button?.image = image
  }
}
