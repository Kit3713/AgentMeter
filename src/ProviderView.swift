import SwiftUI

// Each page owns view preferences only. The one collector publishes data to the dashboard.
struct ProviderView: View {
  @ObservedObject var page: Store
  let i: Int
  let d: ViewData
  let back: () -> Void

  private var scoped: ViewData {
    var subset = d
    subset.agents = d.agents.filter { $0.provider == i }
    return subset
  }
  private var live: Bool { page.group == "Live agents" }
  private func quota(_ minutes: Int) -> some View {
    let m = d.meter, now = m.updated
    let reading = m.limit(i,minutes)
    let plan = minutes == 300 ? m.noFiveHourCap(i,at:now) : nil
    return HStack(spacing:5) {
      Text(minutes == 300 ? "5h" : "7d").foregroundStyle(soft)
      if let plan {
        Text(plan + " ∞").foregroundStyle(palette[i])
      } else if let q = reading, q.valid(now) {
        Text("\(q.remaining)% left").bold()
        Text("· " + duration(q.reset-now)).foregroundStyle(soft)
      } else {
        Text(reading?.state(now) ?? "—").foregroundStyle(soft)
      }
    }.font(.callout.monospacedDigit()).help(m.windowDetail(i,minutes))
  }

  var body: some View {
    let busy = d.meter.recent.filter { $0.provider == i && $0.running }.count
    HStack(spacing:10) {
      Button(action:back) { Image(systemName:"chevron.left") }.help("Back to previous page")
      Brand(index:i)
      Text(providers[i]).font(.title2.bold()).lineLimit(1)
      Spacer()
      if page.loading { ProgressView().controlSize(.small) }
      if !live { PeriodPicker(store:page) }
      Text(dateAt(d.meter.updated).formatted(date:.omitted,time:.standard))
        .font(.caption.monospacedDigit()).foregroundStyle(soft).help("Latest collector update")
    }
    HStack(spacing:12) {
      Picker("View", selection:$page.group) {
        Text("Models").tag("Models")
        Text("Sessions").tag("Sessions")
        Text("Daily").tag("Days")
        Text("Live agents · \(busy)").tag("Live agents")
      }.pickerStyle(.segmented).labelsHidden().frame(width:365)
      Spacer()
      quota(300)
      quota(10080)
    }.lineLimit(1).minimumScaleFactor(0.8)
    if live {
      VStack(alignment:.leading,spacing:6) {
        LiveControls(store:page)
        Divider()
        ScrollView {
          LazyVStack(spacing:1) { LiveTable(store:page,d:scoped) }.textSelection(.enabled)
        }
      }.modifier(Panel())
    } else {
      PeriodDates(store:page)
      if d.indexing > 0 {
        Text("Indexing · totals may change as records arrive.").font(.caption).foregroundStyle(soft)
      }
      HistoryView(store:page, pinned:true)
    }
  }
}

struct PeriodPicker: View {
  @ObservedObject var store: Store
  var body: some View {
    Picker("Period", selection: $store.span) {
      if store.tab != 0 { Text("Live · \(store.chartMinutes) min").tag("Live") }
      ForEach(["Today", "Last 5 hours", "7 days", "Month", "30 days", "All time", "Custom"],id:\.self) {
        Text($0)
      }
    }.labelsHidden().frame(width:138).onChange(of:store.span) { _,_ in
      store.timeFilter = nil
      store.reload()
    }
  }
}

struct PeriodDates: View {
  @ObservedObject var store: Store
  var body: some View {
    if store.span == "Custom" {
      HStack {
        DatePicker("From", selection:$store.from, in: ...Date(), displayedComponents:.date)
        DatePicker("Through", selection:$store.to, in: ...Date(), displayedComponents:.date)
        if midnight(stamp(store.to)) < midnight(stamp(store.from)) {
          Text("End precedes start").foregroundStyle(.orange)
        }
        Spacer()
      }.onChange(of:store.from) { _,_ in store.timeFilter = nil; store.reload() }
        .onChange(of:store.to) { _,_ in store.timeFilter = nil; store.reload() }
    }
    if !store.period.notice.isEmpty && store.span != "Live" {
      Text(store.period.notice).foregroundStyle(.orange)
    }
  }
}

// The same period controls, chart, row expansion and telemetry table serve both scopes.
struct QuotaWorkspace: View {
  @ObservedObject var store: Store
  let d: ViewData
  var body: some View {
    HStack {
      Picker("Breakdown",selection:Binding(get:{store.comparison?.group ?? "Overview"},
                                         set:{store.compare($0)})) {
        ForEach(["Overview","Providers","Accounts","Models","Sessions","Days"],id:\.self) { Text($0) }
      }.pickerStyle(.segmented).labelsHidden().frame(maxWidth:505)
      Spacer()
      if let page = store.comparison { PeriodPicker(store:page) }
    }
    if let page = store.comparison {
      PeriodDates(store:page)
      HistoryView(store:page,pinned:true)
    } else {
      QuotasView(store:store,d:d)
    }
  }
}

struct UsageComparison: View {
  @ObservedObject var store: Store
  let meter: Meter
  private var data: [Counts] {
    switch store.compareWindow {
    case "7 days": return meter.week
    case "5h": return meter.fiveHourTokens ?? []
    default: return meter.today
    }
  }
  private func amount(_ row:Counts) -> Int {
    switch store.compareMetric {
    case "Excl. reads": return row.uncached
    case "Input": return row.fresh
    case "Cache reads": return row.cached
    case "Output": return row.output
    default: return row.total
    }
  }
  var body: some View {
    let rows = data
    let ids = meter.visible.filter { rows.indices.contains($0) }.sorted {
      let a = amount(rows[$0]), b = amount(rows[$1])
      return a == b ? $0 < $1 : a > b
    }
    let total = ids.reduce(0) { $0 + amount(rows[$1]) }
    let base = ids.contains(store.compareBase) ? store.compareBase : (ids.first ?? -1)
    VStack(alignment:.leading,spacing:9) {
      HStack(spacing:10) {
        Text("Usage share").font(.headline)
        Text(total.formatted()).monospacedDigit().foregroundStyle(accent).textSelection(.enabled)
        Spacer()
        Picker("Metric",selection:$store.compareMetric) {
          ForEach(["Total","Excl. reads","Input","Cache reads","Output"],id:\.self) { Text($0) }
        }.labelsHidden().frame(width:130)
        Picker("Window",selection:$store.compareWindow) {
          ForEach(["5h","Today","7 days"],id:\.self) { Text($0) }
        }.labelsHidden().pickerStyle(.segmented).frame(width:182)
      }
      if base >= 0 {
        HStack {
          Text("Share of selected tokens").foregroundStyle(soft)
          Spacer()
          Picker("Difference vs",selection:Binding(get:{base},set:{store.compareBase = $0})) {
            ForEach(ids,id:\.self) { i in Text(providers[i]).tag(i) }
          }.frame(width:245)
        }.font(.caption).controlSize(.small)
        ForEach(ids,id:\.self) { i in
          let n = amount(rows[i])
          let delta = n - amount(rows[base])
          let share = total > 0 ? Double(n)/Double(total) : 0
          Button { store.openSource(i) } label: {
            HStack(spacing:10) {
              HStack(spacing:5) { Brand(index:i); Text(providers[i]).lineLimit(1) }
                .frame(width:150,alignment:.leading)
              GeometryReader { g in
                Capsule().fill(.white.opacity(0.07))
                Capsule().fill(palette[i]).frame(width:g.size.width*share)
              }.frame(height:8)
              Text(total > 0 ? pct(100*share) : "—").frame(width:64,alignment:.trailing)
              Text(n.formatted()).frame(width:130,alignment:.trailing)
              Text(i == base ? "Reference" : (delta > 0 ? "+" : "") + delta.formatted())
                .foregroundStyle(i == base ? soft : palette[i]).frame(width:136,alignment:.trailing)
            }.monospacedDigit().contentShape(Rectangle())
          }.buttonStyle(.plain).help(meter.providerPreview(i))
        }
      } else {
        Text("No readings for this window.").foregroundStyle(soft)
      }
      Text(store.compareWindow == "5h" ? "Last 300 complete minutes. Provider reset windows can differ." :
        "Usage is token volume across accounts. Each subscription has its own limits.")
        .font(.caption).foregroundStyle(soft)
    }.modifier(Panel())
  }
}
