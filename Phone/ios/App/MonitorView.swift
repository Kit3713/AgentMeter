import SwiftUI

struct MonitorView: View {
  @ObservedObject var monitor: Monitor
  @Binding var settings: Bool
  @AppStorage("titles", store: Store.defaults) private var titles = true
  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { clock in
      let now = monitor.demo ? (monitor.feed?.now ?? 0) : clock.date.timeIntervalSince1970
      ScrollView {
        VStack(spacing: 12) {
          header(now)
          if monitor.failed { offline }
          if let f = monitor.feed { cards(f, now).opacity(monitor.failed ? 0.55 : 1) }
          else if !monitor.failed { ProgressView("Reading the monitor…").padding(40) }
        }.padding(.horizontal, 14).padding(.bottom, 24).frame(maxWidth: 640).frame(maxWidth: .infinity)
      }.refreshable { await monitor.refresh() }
    }
  }
  private func header(_ now: Double) -> some View {
    HStack {
      VStack(alignment: .leading, spacing: 2) {
        Text("AI Pocket Monitor").font(.title2.bold())
        if monitor.demo {
          Text("Sample data · Offline").font(.footnote).foregroundStyle(Color.mint)
        } else if let f = monitor.feed {
          Text("Updated " + Format.ago(f.now, now)).font(.footnote).monospacedDigit()
            .foregroundStyle(now - f.now > Feed.old ? Color.amber : .soft)
        }
      }
      Spacer()
      if monitor.demo {
        Button("Exit demo") { monitor.closePreview() }.buttonStyle(.bordered)
      } else {
        Button { settings = true } label: { Image(systemName: "gearshape").font(.title3).frame(width: 44, height: 44) }.accessibilityLabel("Settings")
      }
    }.padding(.top, 8)
  }
  private var offline: some View {
    HStack {
      Label("Can't reach the monitor. Check your private network and address.", systemImage: "wifi.slash").foregroundStyle(Color.amber)
      Spacer()
      Button("Retry") { Task { await monitor.refresh() } }.buttonStyle(.bordered)
    }.font(.callout).padding(14).background(Color.card, in: RoundedRectangle(cornerRadius: 14))
  }
  @ViewBuilder private func cards(_ f: Feed, _ now: Double) -> some View {
    let old = f.macIsOld(now)
    let last = f.mac?.seen == nil ? "No live readings yet" : "Last seen " + Format.ago(f.mac?.seen, now)
    if let fleet=f.fleet {
      Label("Fleet · \(fleet.fresh ?? 0) live · \(fleet.stale ?? 0) stale · \(fleet.partial ?? 0) partial",systemImage:"server.rack")
        .font(.callout).foregroundStyle((fleet.stale ?? 0)+(fleet.partial ?? 0)>0 ? Color.amber : Color.soft)
        .frame(maxWidth:.infinity,alignment:.leading)
    }
    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
      tile("Tokens today", Format.tokens(f.mac?.tokensToday), old ? last : nil)
      tile("Active agents", f.mac?.activeAgents.map { "≈" + Format.speed($0) } ?? "—", old ? last : nil)
      tile("Models working", f.models == nil ? "—" : "\(f.busy.count) of \(f.models?.count ?? 0)", nil)
      tile("Fastest now", f.fastest.map { Format.speed($0) + " tok/s" } ?? "—", nil)
    }
    if let limits = f.limits, !limits.isEmpty {
      Card("Limits", old ? last : nil) { ForEach(limits.indices, id: \.self) { limit(limits[$0], now) } }
    }
    if let models = f.models, !models.isEmpty {
      Card("Local models · tokens per second") { ForEach(models.indices, id: \.self) { model(models[$0]) } }
    }
    if let machines = f.machines, !machines.isEmpty {
      Card("Machines · AI resource use") { ForEach(machines.indices, id: \.self) { machine(machines[$0], now) } }
    }
    if let s = f.savings { Card("Local usage at Claude API prices", old ? last : "Estimate, not a bill") { savings(s) } }
    if let agents = f.mac?.agents, !agents.isEmpty {
      Card("Agents", old ? last : nil) {
        ForEach(agents.indices, id: \.self) { i in
          HStack(spacing: 10) {
            Dot(busy: agents[i].busy == true)
            Text(titles ? agents[i].title ?? "Session" : "Agent \(i + 1)").lineLimit(2)
            Spacer()
            Text(agents[i].busy == true ? "busy" : "idle").foregroundStyle(Color.soft)
          }.accessibilityElement(children: .combine)
        }
      }
    }
  }
  private func tile(_ name: String, _ value: String, _ note: String?) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(name).font(.footnote).foregroundStyle(Color.soft)
      Text(value).font(.system(.title2, design: .rounded).bold()).foregroundStyle(note == nil ? Color.mint : .soft).lineLimit(1).minimumScaleFactor(0.6)
      if let note { Text(note).font(.caption2).foregroundStyle(Color.amber) }
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(14)
      .background(Color.card, in: RoundedRectangle(cornerRadius: 14)).accessibilityElement(children: .combine)
  }
  private func limit(_ l: Feed.Limit, _ now: Double) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(alignment: .firstTextBaseline) {
        Text(l.name ?? "—").font(.body.weight(.semibold))
        if let plan = l.plan { Text(plan).font(.footnote).foregroundStyle(Color.soft) }
        Spacer()
        Text(Format.tokens(l.tokensToday)).foregroundStyle(Color.soft)
      }
      ForEach((l.windows ?? []).indices, id: \.self) { i in
        let w = l.windows![i], started = (w.reset ?? .infinity) <= now
        HStack(spacing: 10) {
          Text(w.label ?? "").foregroundStyle(Color.soft).frame(minWidth: 24, alignment: .leading)
          if let left = w.left, !started {
            LeftBar(left: left)
            Text(Format.percent(left) + " left").foregroundStyle(left <= 20 ? Color.left(left) : .primary)
            Text(w.reset.map { Format.span($0 - now) } ?? "").foregroundStyle(Color.soft)
              .accessibilityLabel(w.reset.map { "starts again in " + Format.span($0 - now) } ?? "")
          } else { Text(started ? "started again, waiting for a reading" : "no reading").foregroundStyle(Color.soft); Spacer() }
        }.font(.callout).monospacedDigit().accessibilityElement(children: .combine)
      }
    }
  }
  private func model(_ m: Feed.Model) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Dot(busy: m.busy == true).padding(.top, 6)
      VStack(alignment: .leading, spacing: 1) {
        Text(m.name ?? "—")
        if let d = m.detail, !d.isEmpty { Text(d).font(.caption).foregroundStyle(Color.soft).lineLimit(2) }
      }
      Spacer()
      if let t = m.tempC { Text(Format.speed(t) + " °C").font(.callout).foregroundStyle(m.hot == true ? Color.amber : .soft).padding(.top, 2) }
      Text(Format.speed(m.speed)).font(.system(.title3, design: .rounded).bold()).foregroundStyle(m.busy == true ? .primary : Color.soft)
        .frame(minWidth: 38, alignment: .trailing).accessibilityLabel(Format.speed(m.speed) + " tokens per second")
    }.monospacedDigit().accessibilityElement(children: .combine)
  }
  private func machine(_ m: Feed.Machine, _ now: Double) -> some View {
    let old = m.seen.map { now - $0 > Feed.old } ?? true
    return HStack {
      VStack(alignment:.leading,spacing:3) {
        Text(m.name ?? "—")
        if !old, let tokens=m.tokensToday {
          Text(Format.tokens(tokens)+" tokens"+(m.partial==true ? " · partial" : "")).font(.caption).foregroundStyle(Color.soft)
        }
        if !old, let count=m.activeAgents {
          Text("≈"+Format.speed(count)+" agents"+(m.writeBps.map{" · "+Format.bytes($0)+"/s writes"} ?? "")).font(.caption).foregroundStyle(Color.soft)
        }
      }
      Spacer()
      if old { Text("last seen " + Format.ago(m.seen, now)).foregroundStyle(Color.soft) }
      else {
        Text(Format.bytes(m.mem)).foregroundStyle(Color.soft)
        Text(Format.percent(m.cpu)).bold().frame(minWidth: 52, alignment: .trailing)
      }
    }.monospacedDigit().accessibilityElement(children: .combine)
  }
  private func savings(_ s: Feed.Savings) -> some View {
    let periods = s.periods ?? []
    return Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 8) {
      GridRow {
        Text("USD").gridColumnAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        ForEach(periods.indices, id: \.self) { Text(periods[$0]) }
      }.foregroundStyle(Color.soft)
      ForEach((s.rows ?? []).indices, id: \.self) { r in
        let row = s.rows![r]
        GridRow {
          Text(row.name ?? "—")
          ForEach(periods.indices, id: \.self) { i in Text(Format.money((row.usd ?? []).indices.contains(i) ? row.usd![i] : nil)) }
        }
      }
      GridRow {
        Text("Tokens")
        ForEach(periods.indices, id: \.self) { i in Text(Format.tokens((s.tokens ?? []).indices.contains(i) ? s.tokens![i] : nil)) }
      }.foregroundStyle(Color.soft)
    }.font(.callout).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity)
  }
}

struct Card<Content: View>: View {
  let title: String, note: String?, content: Content
  init(_ title: String, _ note: String? = nil, @ViewBuilder content: () -> Content) { self.title = title; self.note = note; self.content = content() }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.soft).accessibilityAddTraits(.isHeader)
        if let note { Text(note).font(.caption).foregroundStyle(note.hasPrefix("Estimate") ? Color.soft : .amber) }
      }
      content
    }.frame(maxWidth: .infinity, alignment: .leading).padding(14).background(Color.card, in: RoundedRectangle(cornerRadius: 14))
  }
}
