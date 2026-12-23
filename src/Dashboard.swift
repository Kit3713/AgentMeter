import SwiftUI

let palette: [Color] = [
  Color(red: 0.27, green: 0.66, blue: 1), Color(red: 1, green: 0.57, blue: 0.37),
  Color(red: 0.18, green: 0.82, blue: 0.69), Color(red: 0.74, green: 0.57, blue: 1),
]
func left(_ m: Meter, _ p: Int) -> Int? {
  m.limits.filter { $0.provider == p && $0.valid(m.updated) }.map(\.remaining).min()
}
final class Store: ObservableObject {
  @Published var data: ViewData?
  @Published var hover: Int?
  @Published var tab = 0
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
            Text(["Codex", "Claude Code", "Gemini", "Claude/GPT"][i]).font(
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
                ForEach(0..<4, id: \.self) { p in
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
        Button(copied ? "Copied" : "Copy CLI") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString("agentmeter -q", forType: .string)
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
        HStack(spacing: 10) { ForEach(0..<4, id: \.self) { i in RingCard(i: i, m: m) } }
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
        Trend(bars: daily ? d.daily : d.hourly, daily: daily, store: store)
        VStack(alignment: .leading, spacing: 4) {
          Picker("", selection: $store.tab) {
            Text("Providers").tag(0)
            Text("Models today").tag(1)
            Text("Sessions today").tag(2)
            Text("Time").tag(4)
            Text("Forecast").tag(3)
          }.pickerStyle(.segmented).labelsHidden()
          if tab == 4 {
            HStack {
              Picker("", selection: $store.interval) {
                ForEach(Timeline.labels, id: \.self) { Text($0).tag($0) }
              }.labelsHidden().frame(width: 115)
              Spacer()
              ForEach(0..<4, id: \.self) { i in
                Text(providers[i]).foregroundStyle(palette[i]).frame(
                  width: 122, alignment: .trailing)
              }
              Text("Total").frame(width: 125, alignment: .trailing)
            }.font(.caption)
          } else if tab != 3 {
            UsageRow(
              label: tab == 0 ? "Provider" : (tab == 1 ? "Model" : "Session • last event"), c: nil,
              color: .secondary)
          }
          Divider()
          ScrollView {
            LazyVStack(spacing: 1) {
              if tab == 0 {
                ForEach(0..<4, id: \.self) { i in
                  UsageRow(
                    label: [
                      "Codex", "Claude Code", "Antigravity Gemini", "Antigravity Claude/GPT",
                    ][i], c: rows[i], color: palette[i])
                }
                Divider()
                UsageRow(label: "All providers", c: c, color: .white).bold()
              } else if tab == 4 {
                TimeTable(timeline: d.time, label: store.interval)
              } else if tab == 1 {
                ForEach(m.models.keys.sorted(), id: \.self) { k in
                  UsageRow(
                    label: k, c: m.models[k],
                    color: palette[keys.firstIndex(where: { k.hasPrefix($0 + " ") }) ?? 0])
                }
              } else if tab == 2 {
                ForEach(d.agents) { a in
                  UsageRow(
                    label: a.id + " · " + duration(m.updated - a.last), c: a.counts,
                    color: palette[a.provider]
                  ).help(a.model)
                }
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
  let timeline: Timeline, label: String
  var body: some View {
    ForEach(timeline.rows(label)) { row in
      HStack {
        Text(
          dateAt(row.id),
          format: label == "1d" ? .dateTime.month().day() : .dateTime.month().day().hour().minute()
        ).frame(maxWidth: .infinity, alignment: .leading)
        ForEach(0..<4, id: \.self) { i in
          Text(row.counts[i].formatted()).foregroundStyle(palette[i]).frame(
            width: 122, alignment: .trailing)
        }
        Text(row.total.formatted()).bold().frame(width: 125, alignment: .trailing)
      }.font(.system(size: 12).monospacedDigit()).padding(.vertical, 4)
    }
  }
}
