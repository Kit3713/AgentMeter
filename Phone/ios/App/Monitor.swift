import SwiftUI
import WidgetKit

@MainActor final class Monitor: ObservableObject {
  @Published var feed = Store.last()
  @Published var failed = false
  @Published var address = Store.address
  @Published var demo = false
  func preview() {
    guard address.isEmpty, let url = Bundle.main.url(forResource: "sample", withExtension: "json"),
          let bytes = try? Data(contentsOf: url), let example = Feed.parse(bytes) else { return }
    feed = example
    failed = false
    demo = true
  }
  func closePreview() {
    demo = false
    feed = nil
  }
  private var widgetAt = Date.distantPast

  func refresh() async {
    guard !demo, let url = Format.address(address) else { return }
    let f = await FeedClient.load(url)
    if Task.isCancelled { return }
    failed = f == nil
    guard let f else { return }
    feed = f
    if Date().timeIntervalSince(widgetAt) > 300 { widgetAt = Date(); WidgetCenter.shared.reloadAllTimelines() }
  }
  /// Saves the address only when it answers with a document this app understands.
  func connect(_ typed: String) async -> String? {
    guard let url = Format.address(typed) else { return "That doesn't look like an address. Example: monitor.example.ts.net" }
    guard let f = await FeedClient.load(url) else { return "No answer from that address. Check your private network and address." }
    Store.address = url.absoluteString
    feed = f; failed = false; address = url.absoluteString
    WidgetCenter.shared.reloadAllTimelines()
    return nil
  }
  func erase() {
    Store.erase(); feed = nil; failed = false; address = ""
    WidgetCenter.shared.reloadAllTimelines()
  }
}
