import AppKit
import SwiftUI

struct RootView: View {
  @ObservedObject var store: Store
  var body: some View {
    if store.setup { Setup(store: store) } else { Dashboard(store: store) }
  }
}
@main final class App: NSObject, NSApplicationDelegate {
  let store = Store(), collector = Collector()
  var window: NSWindow!
  var status: NSStatusItem!
  var ringState = ""
  static func main() {
    let app = NSApplication.shared
    let delegate = App()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    status.button?.title = "AgentMeter"
    status.button?.target = self
    status.button?.action = #selector(toggle)
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 940, height: 748),
      styleMask: [.titled, .resizable, .closable, .miniaturizable], backing: .buffered, defer: false
    )
    window.title = "AgentMeter"
    window.titlebarAppearsTransparent = true
    window.appearance = NSAppearance(named: .darkAqua)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: RootView(store: store))
    window.center()
    show()
    collector.publish = { [weak self] d in
      self?.store.data = d
      self?.menu(d.meter)
    }
    collector.start()
    let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/agentmeter")
    let dir = home.appendingPathComponent(".local/bin")
    if fm.isExecutableFile(atPath: tool.path) {
      try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
      // Never replace an existing executable.
      try? fm.createSymbolicLink(
        at: dir.appendingPathComponent("agentmeter"), withDestinationURL: tool)
    }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show()
    return true
  }
  func show() {
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }
  @objc func toggle() {
    if window.isVisible && window.isKeyWindow { window.orderOut(nil) } else { show() }
  }
  func menu(_ m: Meter) {
    let values = providers.indices.map { left(m, $0) }
    let title = m.visible.map { providers[$0] + " " + (values[$0].map { "\($0)%" } ?? "—") }
      .joined(separator: "   ")
    status.button?.toolTip = title + " left • \(m.recent.count) busy or recent"
    if title.isEmpty {
      status.button?.image = nil
      status.button?.title = "AgentMeter"
      ringState = ""
      return
    }
    guard ringState != title else { return }
    ringState = title
    status.button?.title = ""
    let indices = Array(m.visible.prefix(5))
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
