import SwiftUI

let palette: [Color] = (0..<32).map { i in
  [
    Color(red: 0.27, green: 0.66, blue: 1), Color(red: 1, green: 0.57, blue: 0.37),
    Color(red: 0.18, green: 0.82, blue: 0.69), Color(red: 0.74, green: 0.57, blue: 1), .cyan,
    .yellow, .pink, .mint,
  ][i % 8]
}
func left(_ m: Meter, _ p: Int) -> Int? {
  m.limits.filter { $0.provider == p && $0.valid(m.updated) }.map(\.remaining).min()
}
final class Store: ObservableObject {
  @Published var data: ViewData?
  @Published var hover: Int?
  @Published var tab = 2
  @Published var order = 0
  @Published var focus: String?
  @Published var filter = ""
  @Published var recentOnly = false
  @Published var draft = sources
  @Published var label = ""
  @Published var sourceKind = 0
  @Published var note = ""
  @Published var setup = !fm.fileExists(atPath: Source.file.path)
  @Published var timeSource = -1
  @Published var interval = "5m"
  @Published var daily = false
  @Published var copied = false
}
struct Panel: ViewModifier {
  func body(content: Content) -> some View {
    content.padding(15).background(
      Color.white.opacity(0.049), in: RoundedRectangle(cornerRadius: 15)
    ).overlay(RoundedRectangle(cornerRadius: 15).stroke(Color.white.opacity(0.08)))
  }
}
struct RingCard: View {
  let i: Int, m: Meter
  var body: some View {
    let n = left(m, i)
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        ZStack {
          Circle().stroke(.white.opacity(0.15), lineWidth: 4)
          Circle().trim(from: 0, to: CGFloat(n ?? 0) / 100).stroke(
            palette[i], style: StrokeStyle(lineWidth: 4, lineCap: .round)
          ).rotationEffect(.degrees(-90))
          Text(n.map { "\($0)%" } ?? "—").font(.system(size: 12, weight: .bold, design: .rounded))
        }.frame(width: 44, height: 44)
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 4) {
            Brand(index: i)
            Text(i == 2 ? "Gemini" : i == 3 ? "Claude/GPT" : providers[i]).font(
              .system(size: 13, weight: .semibold)
            ).lineLimit(1).minimumScaleFactor(0.75)
          }
          Text(compact(m.today[i].total) + " today").font(.caption).foregroundStyle(palette[i])
        }
      }
      ForEach([300, 10080], id: \.self) { w in
        let l = m.limit(i, w)
        HStack {
          Text(w == 300 ? "5h" : "7d").foregroundStyle(.secondary)
          if let l = l, l.valid(m.updated) {
            Text("\(l.remaining)%")
            Spacer()
            Text(duration(l.reset - m.updated)).foregroundStyle(.secondary)
          } else {
            Spacer()
            Text(l == nil ? "Unavailable" : "Stale").foregroundStyle(.secondary)
          }
        }.font(.caption.monospacedDigit())
      }
    }.frame(maxWidth: .infinity, alignment: .leading).modifier(Panel())
      .help("Remaining quota and time until reset. Gray means no fresh reading. AG = Antigravity.")
  }
}
struct Trend: View {
  let bars: [Bar], daily: Bool
  @ObservedObject var store: Store
  var hover: Int? { store.hover }
  var body: some View {
    let peak = max(1, bars.map(\.value).max() ?? 1)
    VStack(spacing: 9) {
      HStack {
        Text(daily ? "Last seven days" : "Last 24 hours").font(.headline)
        Spacer()
        if let item = bars.first(where: { $0.id == hover }) {
          Text(dateAt(item.id), format: daily ? .dateTime.weekday().day() : .dateTime.hour())
          Text(item.value.formatted() + " tokens").bold()
        } else {
          Text("Peak " + compact(peak)).foregroundStyle(.secondary)
        }
      }
      HStack(alignment: .bottom, spacing: 5) {
        ForEach(bars) { b in
          VStack(spacing: 4) {
            ZStack(alignment: .bottom) {
              Rectangle().fill(.white.opacity(hover == b.id ? 0.1 : 0.035))
              VStack(spacing: 0) {
                ForEach(providers.indices, id: \.self) { p in
                  Rectangle().fill(palette[p]).frame(
                    height: 85 * CGFloat(b.rows[p].total) / CGFloat(peak))
                }
              }
            }.frame(height: 85).clipShape(RoundedRectangle(cornerRadius: 4))
            if daily {
              Text(dateAt(b.id), format: .dateTime.weekday(.abbreviated)).font(.caption)
            } else {
              Text(calendar.component(.hour, from: dateAt(b.id)).formatted()).font(
                .system(size: 10))
            }
          }.foregroundStyle(.secondary).contentShape(Rectangle()).onHover { inBar in
            store.hover = inBar ? b.id : nil
          }
          .help(
            providers.indices.map { providers[$0] + "  " + b.rows[$0].total.formatted() }.joined(
              separator: "\n"))
        }
      }
    }.modifier(Panel())
  }
}
struct UsageRow: View {
  var label: String, c: Counts?, color: Color
  var body: some View {
    HStack(spacing: 5) {
      Text(label).foregroundStyle(color).frame(maxWidth: .infinity, alignment: .leading).lineLimit(
        1
      ).truncationMode(.middle).help(label)
      cell(c?.fresh, "Input", 99)
      cell(c?.cached, "Cache reads", 110)
      cell(c?.output, "Output", 93)
      cell(c?.write, "Written¹", 88)
      cell(c?.reasoning, "Thinking¹", 86)
      cell(c?.total, "Total", 116)
    }.font(.system(size: 12, weight: c == nil ? .medium : .regular).monospacedDigit()).padding(
      .vertical, 4)
  }
  func cell(_ n: Int?, _ title: String, _ width: CGFloat) -> some View {
    Text(c == nil ? title : (n?.formatted() ?? "—")).frame(width: width, alignment: .trailing)
      .foregroundStyle(c == nil ? Color.secondary : Color.primary)
  }
}
struct Dashboard: View {
  @ObservedObject var store: Store
  var tab: Int { store.tab }
  var daily: Bool { store.daily }
  var copied: Bool { store.copied }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Image(systemName: "chart.bar.xaxis").foregroundStyle(palette[2]).font(.title2)
        Text("AgentMeter").font(.system(size: 20, weight: .semibold, design: .rounded))
        Spacer()
        if let m = store.data?.meter {
          Circle().fill(palette[2]).frame(width: 7, height: 7)
          Text("\(m.recent.count) busy or recent").help(
            "Busy signal or activity in the last two minutes, not an exact process count.")
          Text("·  " + dateAt(m.updated).formatted(date: .omitted, time: .standard))
            .foregroundStyle(.secondary)
        }
        Button("Setup") { store.setup = true }
        Button(copied ? "Copied" : "Copy CLI") {
          NSPasteboard.general.clearContents()
          let selected = store.focus.flatMap { id in
            store.data?.agents.contains(where: { $0.id == id }) == true
              && id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil ? id : nil
          }
          let command =
            tab == 2
            ? "agentmeter query --since 15m --metric uncached --compare "
              + (selected.map { "--session " + $0 } ?? "--by session --limit 5") : "agentmeter -q"
          NSPasteboard.general.setString(command, forType: .string)
          store.copied = true
          DispatchQueue.main.asyncAfter(deadline: .now() + 2) { store.copied = false }
        }
        Menu {
          Button("Connect Claude quotas…") {
            let alert = NSAlert()
            alert.messageText = "Connect Claude Code?"
            alert.informativeText =
              "Add agentmeter statusline to your personal Claude Code settings. A local backup is saved first. Existing status lines are preserved."
            alert.addButton(withTitle: "Connect")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
              let result = NSAlert()
              result.messageText = connectClaude()
              result.runModal()
            }
          }
          Divider()
          Button("Quit AgentMeter") { NSApp.terminate(nil) }
        } label: {
          Image(systemName: "ellipsis.circle")
        }.menuStyle(.borderlessButton).fixedSize()
      }
      if let d = store.data {
        let m = d.meter
        let rows = daily ? m.week : m.today
        let c = sum(rows)
        if m.visible.isEmpty {
          Text(
            "No recent usage found. Open Setup to check your log folders, then run a task in a connected tool."
          ).frame(maxWidth: .infinity, alignment: .leading).modifier(Panel())
        } else {
          ScrollView(.horizontal, showsIndicators: m.visible.count > 4) {
            HStack(spacing: 10) {
              ForEach(m.visible, id: \.self) { i in RingCard(i: i, m: m).frame(width: 201) }
            }
          }.fixedSize(horizontal: false, vertical: true)
        }
        HStack(alignment: .bottom, spacing: 25) {
          VStack(alignment: .leading, spacing: 4) {
            Text(daily ? "Tokens • seven days" : "Tokens • today").foregroundStyle(.secondary)
            Text(c.total.formatted()).font(.system(size: 30, weight: .semibold, design: .rounded))
              .textSelection(.enabled)
          }
          metric("Excl. cache reads", c.uncached)
          metric("Per min · 15m", m.perMinute)
          metric("Next hour est.", m.projectedHour)
          Spacer()
          Picker("", selection: $store.daily) {
            Text("Today").tag(false)
            Text("7 days").tag(true)
          }.labelsHidden().pickerStyle(.segmented).frame(width: 136)
        }.padding(.horizontal, 3)
        if tab != 2 { Trend(bars: daily ? d.daily : d.hourly, daily: daily, store: store) }
        VStack(alignment: .leading, spacing: 4) {
          Picker("", selection: $store.tab) {
            Text("Agents").tag(2)
            Text("Providers").tag(0)
            Text("Models today").tag(1)
            Text("Time").tag(4)
            Text("SSD").tag(5)
            Text("Forecast").tag(3)
          }.pickerStyle(.segmented).labelsHidden()
          if tab == 2 {
            LiveControls(store: store)
          } else if tab == 4 {
            HStack {
              Picker("", selection: $store.interval) {
                ForEach(Timeline.labels, id: \.self) { Text($0).tag($0) }
              }.labelsHidden().frame(width: 115)
              Spacer()
              Text("Interval start  •  select a source for exact counts")
              Picker("", selection: $store.timeSource) {
                Text("All providers").tag(-1)
                ForEach(m.visible, id: \.self) { i in Text(providers[i]).tag(i) }
              }.frame(width: 210)
            }.font(.caption)
          } else if tab != 3 && tab != 5 {
            UsageRow(
              label: tab == 0 ? "Provider" : (tab == 1 ? "Model" : "Session • last event"), c: nil,
              color: .secondary)
          }
          Divider()
          ScrollView {
            LazyVStack(spacing: 1) {
              if tab == 0 {
                ForEach(m.visible, id: \.self) { i in
                  UsageRow(label: providers[i], c: rows[i], color: palette[i])
                }
                Divider()
                UsageRow(label: "All providers", c: c, color: .white).bold()
              } else if tab == 5 {
                DiskView(samples: d.disk)
              } else if tab == 4 {
                TimeTable(
                  selected: store.timeSource, visible: m.visible, timeline: d.time,
                  label: store.interval)
              } else if tab == 1 {
                ForEach(m.models.keys.sorted(), id: \.self) { k in
                  UsageRow(
                    label: k, c: m.models[k],
                    color: palette[keys.firstIndex(where: { k.hasPrefix($0 + " ") }) ?? 0])
                }
              } else if tab == 2 {
                LiveTable(store: store, d: d)
              } else {
                Text(
                  "Next hour uses the last 60 full minutes. Quota estimates use up to 3 hours of change within the same reset window."
                ).foregroundStyle(.secondary).padding(.vertical, 6)
                ForEach(m.limits.indices, id: \.self) { i in
                  let l = m.limits[i]
                  HStack {
                    Text(providers[l.provider]).foregroundStyle(palette[l.provider])
                    Text(l.minutes == 300 ? "5h" : "7d")
                    Spacer()
                    if !l.valid(m.updated) {
                      Text("Reading expired")
                    } else if let t = m.risk(l.provider, l.minutes) {
                      Text(
                        t < l.reset
                          ? "May run out in " + duration(t - m.updated) : "On pace to reach reset")
                    } else {
                      Text("Waiting for 15 min and ≥1% change")
                    }
                  }.padding(.vertical, 3)
                }
              }
            }.textSelection(.enabled)
          }.frame(minHeight: 115)
        }.modifier(Panel())
        let notices = m.alarms(m.updated) + m.problems
        if let first = notices.first {
          Text(first).foregroundStyle(.orange).help(notices.joined(separator: "\n"))
        }
        Text(
          "¹ Written and thinking are subsets when reported. Totals include cache reads once. Rings show the lowest remaining quota and reset times."
        ).font(.caption).foregroundStyle(.secondary)
      } else {
        Spacer()
        ProgressView("Reading seven days of local activity…").frame(maxWidth: .infinity)
        Spacer()
      }
    }.padding(21).frame(minWidth: 886, minHeight: 700).background(
      Color(red: 0.063, green: 0.076, blue: 0.105)
    ).preferredColorScheme(.dark)
  }
  func metric(_ label: String, _ n: Int) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(label).font(.caption).foregroundStyle(.secondary)
      Text(compact(n)).font(.system(size: 19, weight: .semibold, design: .rounded)).help(
        n.formatted())
    }.padding(.bottom, 3)
  }
}

struct TimeTable: View {
  let selected: Int, visible: [Int]
  let timeline: Timeline, label: String
  var body: some View {
    ForEach(timeline.rows(label)) { row in
      HStack {
        Text(
          dateAt(row.id),
          format: label == "1d" ? .dateTime.month().day() : .dateTime.month().day().hour().minute()
        ).frame(maxWidth: .infinity, alignment: .leading)
        ForEach(selected < 0 ? Array(visible.prefix(4)) : [selected], id: \.self) { i in
          Text(keys[i] + " " + row.counts[i].formatted()).foregroundStyle(palette[i]).frame(
            width: 122, alignment: .trailing)
        }
        Text("Σ " + row.total.formatted()).bold().frame(width: 125, alignment: .trailing)
      }.font(.system(size: 12).monospacedDigit()).padding(.vertical, 4)
    }
  }
}

struct DiskView: View {
  var samples: [DiskSample]
  func gb(_ n: Int) -> String { String(format: "%.3f GB", Double(n) / 1e9) }
  var body: some View {
    let a = samples.filter { $0.active }
    let q = samples.filter { !$0.active }
    VStack(alignment: .leading, spacing: 6) {
      Text("Internal SSD • whole Mac during observed minutes").bold()
      Text(
        "Concurrent activity only. Other apps, builds and macOS also write data. This is not an SSD wear measurement."
      ).font(.caption).foregroundStyle(.secondary)
      if samples.isEmpty {
        Text("Waiting for two disk samples about a minute apart.").foregroundStyle(.secondary)
      } else {
        ForEach(["Observed", "Busy or recent", "Quiet"], id: \.self) { label in
          let rows = label == "Observed" ? samples : label == "Busy or recent" ? a : q
          let bytes = rows.reduce(0) { $0 + $1.bytes }
          HStack {
            Text(label)
            Spacer()
            Text("\(rows.count) samples")
            Text(gb(bytes)).frame(width: 130)
            Text(rows.isEmpty ? "—" : gb(bytes / rows.count) + " / min").frame(width: 158)
          }.monospacedDigit()
        }
        let hours = Dictionary(grouping: samples, by: { $0.t / 3600 * 3600 })
        ForEach(hours.keys.sorted(by: >), id: \.self) { t in
          HStack {
            Text(dateAt(t), format: .dateTime.month().day().hour())
            Spacer()
            Text(gb(hours[t]!.reduce(0) { $0 + $1.bytes }))
          }
        }
      }
    }.padding(6)
  }
}

struct LiveControls: View {
  @ObservedObject var store: Store
  var body: some View {
    HStack {
      TextField("Filter by provider, model or session", text: $store.filter).textFieldStyle(
        .roundedBorder)
      Toggle("Busy or recent", isOn: $store.recentOnly)
      Picker("Rank by", selection: $store.order) {
        Text("15m excluding cache").tag(0)
        Text("Largest increase").tag(1)
        Text("Last activity").tag(2)
        Text("Today’s total").tag(3)
      }.frame(width: 228)
    }.padding(.vertical, 6)
  }
}
struct LiveTable: View {
  @ObservedObject var store: Store
  let d: ViewData
  func rank(_ a: Agent) -> Int {
    let v = d.activity[a.id] ?? Activity()
    switch store.order {
    case 1: return v.delta
    case 2: return a.last
    case 3: return a.counts.total
    default: return v.current.counts.uncached
    }
  }
  func row(
    _ state: String, _ model: String, _ fresh: String, _ change: String, _ hits: String,
    _ total: String
  ) -> some View {
    HStack(spacing: 10) {
      Text(state).frame(width: 109, alignment: .leading)
      Text(model).frame(maxWidth: .infinity, alignment: .leading).truncationMode(.middle)
      Text(fresh).frame(width: 115, alignment: .trailing)
      Text(change).frame(width: 108, alignment: .trailing)
      Text(hits).frame(width: 78, alignment: .trailing)
      Text(total).frame(width: 112, alignment: .trailing)
    }.lineLimit(1).monospacedDigit().padding(.horizontal, 6)
  }
  var body: some View {
    let now = d.meter.updated
    let agents = d.agents.filter { a in
      (!store.recentOnly || a.running || a.last >= now - 120)
        && (store.filter.isEmpty
          || (providers[a.provider] + " " + a.id + " " + a.model).localizedCaseInsensitiveContains(
            store.filter))
    }.sorted { a, b in rank(a) == rank(b) ? a.last > b.last : rank(a) > rank(b) }
    row(
      "Last activity", "Provider · model · session", "15m excl. reads", "Δ vs prior 15m",
      "Cache hit", "Total today"
    ).font(.caption).foregroundStyle(.secondary).padding(.vertical, 5)
    if agents.isEmpty {
      Text("No matching sessions. Check Setup for source availability.").foregroundStyle(.secondary)
        .padding()
    }
    ForEach(agents) { a in
      let live = d.activity[a.id] ?? Activity()
      let selected = store.focus == a.id
      let status = a.running ? "Busy" : (a.last >= now - 120 ? "Recent" : "Quiet")
      let counts = live.current.counts
      Button {
        store.focus = selected ? nil : a.id
      } label: {
        row(
          status + " · " + duration(now - a.last),
          providers[a.provider] + " · " + a.model + " · " + a.id, counts.uncached.formatted(),
          (live.delta > 0 ? "+" : "") + live.delta.formatted(),
          live.current.value("cache-rate").map { String($0) + "%" } ?? "—",
          a.counts.total.formatted()
        )
        .padding(.vertical, 6).foregroundStyle(palette[a.provider])
        .background(
          selected ? Color.white.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 5)
        ).contentShape(Rectangle())
      }.buttonStyle(.plain)
      if selected {
        VStack(alignment: .leading, spacing: 5) {
          Text(a.id + "  •  " + a.model + "  •  last 15 minutes").bold()
          Text(
            "\(live.current.requests) usage records    •    \(counts.fresh.formatted()) input    •    \(counts.cached.formatted()) cache reads    •    \(counts.output.formatted()) output"
          )
          Text(
            "Excluding reads, \(counts.uncached.formatted()) vs \(live.previous.counts.uncached.formatted()) in the previous 15 min. Copy CLI targets this session."
          ).foregroundStyle(.secondary)
          UsageRow(label: "Today", c: nil, color: .secondary)
          UsageRow(label: "All models", c: a.counts, color: .white)
        }.font(.callout).padding(.vertical, 6)
      }
    }
    Text(
      "Select a session to inspect it. Cache hit is the share of input read from cache in 15 min. Quiet means no recent event."
    ).font(.caption).foregroundStyle(.secondary).padding(.top, 8)
  }
}
