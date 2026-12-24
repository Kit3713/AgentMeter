import SwiftUI
import WidgetKit

struct Entry: TimelineEntry { let date: Date, feed: Feed?, set: Bool }

struct Provider: TimelineProvider {
  func placeholder(in context: Context) -> Entry { Entry(date: .now, feed: nil, set: true) }
  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
    completion(Entry(date: .now, feed: Store.last(), set: !Store.address.isEmpty))
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    Task {
      let url = Format.address(Store.address)
      var feed: Feed?
      if let url { feed = await FeedClient.load(url) ?? Store.last() }
      else { Store.erase() }  // the address was erased in the app: forget the readings here too
      completion(Timeline(entries: [Entry(date: .now, feed: feed, set: url != nil)], policy: .after(.now + 15 * 60)))
    }
  }
}

struct PocketWidgetView: View {
  let entry: Entry
  @Environment(\.widgetFamily) private var family
  var body: some View {
    Group {
      if let f = entry.feed { if family == .systemSmall { small(f) } else { medium(f) } }
      else {
        VStack(spacing: 6) {
          Image(systemName: "gauge.with.dots.needle.67percent").font(.title).foregroundStyle(Color.mint)
          Text(entry.set ? "No reading yet" : "Open the app to connect").font(.caption).multilineTextAlignment(.center).foregroundStyle(Color.soft)
        }
      }
    }.foregroundStyle(.white).containerBackground(Color.page, for: .widget)
  }
  /// When the readings were taken: the Mac's own time, in orange, when its part is old.
  private func time(_ f: Feed) -> some View {
    let old = f.macIsOld(f.now), at = Date(timeIntervalSince1970: old ? f.mac?.seen ?? f.now : f.now)
    return Text("\(old ? "Mac " : "")\(at, style: .time)").font(.caption2).lineLimit(1)
      .foregroundStyle(old || entry.date.timeIntervalSince1970 - f.now > 1800 ? Color.amber : .soft)
      .accessibilityLabel(Text("Reading from \(at, style: .time)"))
  }
  private func small(_ f: Feed) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack { Text("Models").font(.caption).foregroundStyle(Color.soft); Spacer(); time(f) }
      Text(f.models == nil ? "—" : "\(f.busy.count) of \(f.models?.count ?? 0)").font(.system(.title, design: .rounded).bold()).foregroundStyle(Color.mint)
      Spacer(minLength: 0)
      if let l = f.lowest(entry.date.timeIntervalSince1970), let left = l.window.left {
        Text("\(l.name) \(l.window.label ?? "")").font(.caption).foregroundStyle(Color.soft).lineLimit(1)
        LeftBar(left: left)
        Text(Format.percent(left) + " left").font(.callout.bold()).foregroundStyle(Color.left(left))
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
  private func medium(_ f: Feed) -> some View {
    let now = entry.date.timeIntervalSince1970
    let models = (f.models ?? []).sorted { ($0.busy == true ? 1 : 0, $0.speed ?? 0) > ($1.busy == true ? 1 : 0, $1.speed ?? 0) }.prefix(4)
    let limits = (f.limits ?? []).compactMap { l -> (String, Double)? in
      (l.windows ?? []).filter { ($0.reset ?? .infinity) > now }.compactMap(\.left).min().map { (l.name ?? "", $0) }
    }.prefix(3)
    return HStack(alignment: .top, spacing: 14) {
      VStack(alignment: .leading, spacing: 6) {
        Text("Tokens per second").font(.caption2).foregroundStyle(Color.soft)
        ForEach(Array(models.enumerated()), id: \.offset) { _, m in
          HStack(spacing: 6) {
            Dot(busy: m.busy == true)
            Text(m.name ?? "—").font(.caption).lineLimit(1)
            Spacer(minLength: 2)
            Text(Format.speed(m.speed)).font(.caption.bold()).foregroundStyle(m.busy == true ? .white : Color.soft)
          }
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
      VStack(alignment: .leading, spacing: 6) {
        HStack { Text("Left").font(.caption2).foregroundStyle(Color.soft); Spacer(); time(f) }
        ForEach(Array(limits.enumerated()), id: \.offset) { _, l in
          VStack(alignment: .leading, spacing: 3) {
            HStack { Text(l.0).font(.caption).lineLimit(1); Spacer(minLength: 2); Text(Format.percent(l.1)).font(.caption.bold()).foregroundStyle(Color.left(l.1)) }
            LeftBar(left: l.1)
          }
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
    }.frame(maxHeight: .infinity, alignment: .top).monospacedDigit()
  }
}

@main struct PocketWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "PocketWidget", provider: Provider()) { PocketWidgetView(entry: $0) }
      .configurationDisplayName("AI Monitor").description("Models at work and what is left of your limits.")
      .supportedFamilies([.systemSmall, .systemMedium])
  }
}
