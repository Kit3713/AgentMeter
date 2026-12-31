import SwiftUI

typealias LabRow = [String: Any]

private enum LabScreen: String, CaseIterable {
  case requests = "Requests"
  case comparison = "Compare builds"
  case devices = "Devices"
}

enum LabFormat {
  static func number(_ raw: Any?, suffix: String = "", digits: Int = 2) -> String {
    guard let value = (raw as? NSNumber)?.doubleValue else { return "—" }
    let unit = pow(10.0, -Double(digits))
    if value > 0 && value < unit {
      return "<" + unit.formatted(.number.precision(.fractionLength(digits))) + suffix
    }
    return value.formatted(.number.precision(.fractionLength(0...digits)).rounded(rule: .toNearestOrAwayFromZero)) + suffix
  }
  static func time(_ raw: Any?) -> String {
    guard let stamp = raw as? Int else { return "—" }
    return dateAt(stamp).formatted(date: .abbreviated, time: .standard)
  }
  static func metric(_ definition: [String:String]) -> String {
    let unit = definition["unit"] ?? ""
    return (definition["label"] ?? "") + (unit.isEmpty ? "" : " · " + unit)
  }
  static func quantity(_ value: Any?, _ unit: String) -> String {
    let displayed = number(value)
    return displayed + " " + unit + (displayed == number(1) ? "" : "s")
  }
}

// The dashboard unmounts hidden tools. Keep choices scoped to this window,
// without writing machine aliases, version edits or measurements to defaults.
final class LabSession: ObservableObject {
  fileprivate struct Comparison {
    var before = ""
    var after = ""
    var selected = ""
  }
  @Published fileprivate var screen = LabScreen.requests
  @Published fileprivate var since = "7d"
  @Published fileprivate var runtime = ""
  @Published fileprivate var state = ""
  @Published fileprivate var varying = "runtime"
  @Published fileprivate var runtimePair = Comparison()
  @Published fileprivate var modelPair = Comparison()
  @Published fileprivate var versions = [String:[String]]()
  @Published fileprivate var build = ""
  fileprivate var comparison: (arguments: [String], report: LabRow)?
}

struct LabView: View {
  @ObservedObject private var session: LabSession
  @State private var reply = LabRow()
  @State private var ticket = UUID()
  @State private var busy = false
  @State private var problem = ""

  init(session: LabSession = LabSession()) { self.session = session }

  private var screen: LabScreen { session.screen }
  private var pair: Binding<LabSession.Comparison> {
    session.varying == "runtime" ? $session.runtimePair : $session.modelPair
  }
  private var selection: Binding<String> { screen == .comparison ? pair.selected : $session.build }
  private var rows: [LabRow] { reply["rows"] as? [LabRow] ?? [] }
  private var selected: Int? { rows.firstIndex { $0["selectionKey"] as? String == selection.wrappedValue } }
  private var filtered: [String] {
    var args = ["--since", session.since, "--details", "--limit", "100"]
    if !session.runtime.isEmpty { args += ["--runtime", session.runtime] }
    if !session.state.isEmpty { args += ["--state", session.state] }
    return args
  }
  private var canCompare: Bool {
    let edit = pair.wrappedValue
    return !edit.before.isEmpty && !edit.after.isEmpty && edit.before != edit.after
  }
  private var arguments: [String] {
    switch screen {
    case .requests: return ["lab"] + filtered
    case .devices: return ["lab", "devices"]
    case .comparison:
      guard canCompare else { return [] }
      let edit = pair.wrappedValue
      return ["lab", "compare", "--vary", session.varying, "--before", edit.before, "--after", edit.after] + filtered
    }
  }

  private func clear() {
    ticket = UUID()
    busy = false
    problem = ""
    reply = [:]
  }
  private func refresh() {
    let args = arguments
    clear()
    guard !args.isEmpty else { return }
    if screen == .comparison, let cached = session.comparison, cached.arguments == args {
      reply = cached.report
    }
    let token = ticket
    let current = EngineContext.active
    busy = true
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Result {
        let context = try current ?? EngineContext.fixture()
        return try EngineContext.$active.withValue(context) { try EngineRouter.query(args) }
      }
      DispatchQueue.main.async {
        guard token == ticket else { return }
        busy = false
        switch result {
        case .failure(let error):
          if screen == .comparison { session.comparison = nil }
          problem = error.localizedDescription
        case .success(let value):
          reply = value
          if screen == .comparison { session.comparison = (args, value) }
          let builds = value["rows"] as? [LabRow] ?? []
          if screen != .devices, selection.wrappedValue.isEmpty, let first = builds.first?["selectionKey"] as? String {
            selection.wrappedValue = first
          }
          if screen == .requests {
            for (key, field) in [("runtime","runtimeVersion"), ("model","modelRevision")] {
              session.versions[key] = Set(builds.compactMap { $0[field] as? String }).sorted()
            }
          }
        }
      }
    }
  }

  private func version(_ label: String, _ text: Binding<String>) -> some View {
    HStack(spacing: 4) {
      TextField(label, text: text).textFieldStyle(.roundedBorder)
        .accessibilityLabel(label + " version")
        .onSubmit { if canCompare { refresh() } }
      if let choices = session.versions[session.varying], !choices.isEmpty {
        Menu {
          ForEach(choices, id: \.self) { choice in
            Button(choice) { text.wrappedValue = choice }
          }
        } label: { Image(systemName: "clock.arrow.circlepath") }
          .menuStyle(.borderlessButton).fixedSize()
          .accessibilityLabel("Choose " + label.lowercased() + " from recently observed versions")
      }
    }
  }

  private var controls: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Picker("View", selection: $session.screen) {
          ForEach(LabScreen.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 380)
        Spacer()
        if busy { ProgressView().controlSize(.small).accessibilityLabel("Reading measurements") }
        Button { refresh() } label: {
          Label(screen == .comparison ? "Compare" : "Refresh", systemImage: screen == .comparison ? "arrow.left.arrow.right" : "arrow.clockwise")
        }.disabled(busy || (screen == .comparison && !canCompare))
      }
      if screen != .devices {
        HStack {
          Picker("Period", selection: $session.since) {
            Text("15 minutes").tag("15m")
            Text("1 hour").tag("1h")
            Text("24 hours").tag("24h")
            Text("7 days").tag("7d")
            Text("30 days").tag("30d")
          }
          Picker("Runtime", selection: $session.runtime) {
            Text("All runtimes").tag("")
            ForEach(LabEvidence.runtimes, id: \.self) { name in Text(name).tag(name) }
          }
          Picker("Start", selection: $session.state) {
            Text("All starts").tag("")
            Text("Cold").tag("cold")
            Text("Warm").tag("warm")
          }
        }
      }
      if screen == .comparison {
        HStack {
          Picker("Change", selection: $session.varying) {
            Text("Runtime version").tag("runtime")
            Text("Model revision").tag("model")
          }.frame(maxWidth: 220)
          version("Before", pair.before)
          Image(systemName: "arrow.right").foregroundStyle(soft)
          version("After", pair.after)
        }
        Text("Match the same host, model, precision, context, load, start state and token size bands. Change one build at a time.")
          .font(.callout).foregroundStyle(.secondary)
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      controls
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          if !problem.isEmpty {
            Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
          } else if !busy || !reply.isEmpty {
            if screen == .devices {
              LabHardware(reply: reply)
            } else if !rows.isEmpty {
              build
            } else if screen == .comparison && reply.isEmpty {
              Label("Choose two versions, then select Compare.", systemImage: "arrow.left.arrow.right")
                .foregroundStyle(.secondary)
            } else {
              let hint = screen == .comparison || reply["state"] as? String == "no-source"
                ? reply["note"] as? String : nil
              Label(hint ?? "No local usage in this selection. Check the period, filters and source indexing.", systemImage: "clock.badge.questionmark")
                .foregroundStyle(.secondary)
            }
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 12)
      }
    }
    .onAppear { refresh() }
    .onDisappear { clear() }
    .onChange(of: screen) { _, _ in refresh() }
    .onChange(of: filtered) { _, _ in refresh() }
    .onChange(of: session.varying) { _, _ in refresh() }
    .onChange(of: [session.runtimePair.before, session.runtimePair.after]) { _, _ in
      session.runtimePair.selected = ""
      clear()
    }
    .onChange(of: [session.modelPair.before, session.modelPair.after]) { _, _ in
      session.modelPair.selected = ""
      clear()
    }
  }

  @ViewBuilder private var build: some View {
    let comparison = screen == .comparison
    HStack {
      Picker(comparison ? "Matched workload" : "Build", selection: selection) {
        if selected == nil { Text("Choose a result").tag(selection.wrappedValue).disabled(true) }
        ForEach(rows.indices, id: \.self) { i in
          let title = rows[i]["selectionTitle"] as? String ?? ""
          Text("\(i+1)   " + title).tag(rows[i]["selectionKey"] as? String ?? "").help(title)
        }
      }.lineLimit(1)
      if let selected { Text("\(selected+1) / \(rows.count)").monospacedDigit().foregroundStyle(soft) }
    }
    if reply["partial"] as? Bool == true {
      Label("History is incomplete. Performance findings are suppressed.", systemImage: "exclamationmark.triangle")
        .foregroundStyle(.orange)
    }
    if (reply["matches"] as? Int ?? 0) > rows.count {
      Text("Showing the first \(rows.count) groups. Narrow the period or runtime to inspect more.").foregroundStyle(.secondary)
    }
    if let selected {
      let row = rows[selected]
      report(row, comparison: comparison)
    } else {
      Label("The previous selection is outside these results. Choose a result or adjust the filters.",
            systemImage: "line.3.horizontal.decrease.circle").foregroundStyle(.secondary)
    }
  }

  @ViewBuilder private func report(_ row: LabRow, comparison: Bool) -> some View {
    let guide = reply["guide"] as? [[String: String]] ?? []
    if row["hostID"] != nil || row["contextTokens"] != nil {
      HStack {
        if let host = row["hostID"] as? String {
          Text((row["platform"] as? String ?? "Unknown OS") + "  ·  " + host)
            .font(.caption.monospaced()).textSelection(.enabled)
        }
        if let context = row["contextTokens"] as? Int { Text("·  Context \(context.formatted()) tok") }
        Spacer()
        if let at = row["lastAt"] as? Int { Text("Last observed  " + LabFormat.time(at)) }
      }.foregroundStyle(.secondary).font(.caption.monospacedDigit())
    }
    if comparison {
      LabComparison(row: row, guide: guide, before: reply["before"] as? String ?? "", after: reply["after"] as? String ?? "")
    } else {
      LabRequests(row: row, reply: reply, guide: guide).id(selection.wrappedValue)
    }
    if let note = reply["note"] as? String { Text(note).font(.callout).foregroundStyle(.secondary) }
  }
}

private struct LabEfficiencyLabel: View {
  let row:LabRow
  var body:some View {
    if let reading = row["efficiency"] as? LabRow {
      VStack(alignment:.leading,spacing:3) {
        Text("Output tokens/J  " + (reading["value"] as? String ?? "Unavailable"))
          .font(.headline.monospacedDigit())
        Text(verbatim:reading["detail"] as? String ?? "")
          .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
          .fixedSize(horizontal:false,vertical:true)
      }
      .accessibilityElement(children:.combine)
      .help("Output divided by energy attributed to those same completed requests. No machine or GPU power estimates.")
    }
  }
}

struct LabRequests: View {
  let row: LabRow, reply: LabRow, guide: [[String:String]]
  @State private var metric = "completed"
  @State private var binIndex = 0
  private var measures: [String:LabRow] { row["metrics"] as? [String:LabRow] ?? [:] }
  private var reported: [[String:String]] { guide.filter { measures[$0["key"] ?? ""] != nil } }
  private func n(_ key: String) -> String { LabFormat.number(row[key]) }
  private var header: some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: 4), spacing: 9) {
      Stat("Requests", n("requests"), n("cold") + " cold · " + n("warm") + " warm")
      Stat("Decode · tok/s", n("weightedDecodeTPS"), "Weighted · timed output")
      Stat("Prefill · tok/s", n("weightedPrefillTPS"), "Weighted · processed input")
      Stat("Failures", n("failures"), n("outOfMemory") + " OOM · " + LabFormat.quantity(row["restarts"], "restart"),
           (row["failures"] as? Int ?? 0) > 0 ? .orange : .primary)
    }
  }

  private var timeline: some View {
    let series = row["timeline"] as? [LabRow] ?? []
    let start = reply["from"] as? Int ?? 0
    let end = reply["until"] as? Int ?? 0
    let seconds = max(1, reply["binSeconds"] as? Int ?? 1)
    let indexed = Dictionary(grouping: series) { $0["from"] as? Int ?? 0 }
    let points: [(Int,Double)] = (0..<48).compactMap { i in
      let t = start + i * seconds
      guard t < end else { return nil }
      return (t, (indexed[t]?.first?[metric] as? NSNumber)?.doubleValue ?? -1)
    }
    let supported = ["decode-tps","prefill-tps","reported-tps","ttft-ms","queue-ms","load-ms"]
    let chartable = reported.filter { supported.contains($0["key"] ?? "") }
    let title = chartable.first { $0["key"] == metric }.map(LabFormat.metric) ?? "Completions"
    return VStack(alignment: .leading, spacing: 7) {
      HStack {
        Picker("Timeline", selection: $metric) {
          Text("Completions").tag("completed")
          ForEach(chartable.indices, id: \.self) { i in
            Text(LabFormat.metric(chartable[i])).tag(chartable[i]["key"] ?? "")
          }
        }.frame(maxWidth: 280)
        Spacer()
        Text("Orange dashes indicate gaps").font(.caption).foregroundStyle(.secondary)
      }
      if points.indices.contains(binIndex) {
        Plot(title, accent, points, "number", bars: true, selected: points[binIndex].0) { time in
          binIndex = (time - start) / seconds
        }.frame(height: 155)
        let (time, value) = points[binIndex]
        let evidence = indexed[time]?.first ?? [:]
        let text = value < 0 ? "No sample" : LabFormat.number(value)
        HStack {
          Stepper("Interval", value: $binIndex, in: 0...(points.count-1)).labelsHidden()
            .accessibilityLabel("Inspect adjacent time intervals")
          Text(LabFormat.time(time) + "  ·  " + text + (metric == "completed" && value >= 0 ? " completed" : "")).foregroundStyle(accent)
          if let measured = evidence[metric + "Known"] as? Int { Text("\(measured) reporting") }
          if let failed = evidence["failures"] as? Int, failed > 0 { Text("\(failed) failed").foregroundStyle(.orange) }
          if let restarts = evidence["restarts"] as? Int, restarts > 0 {
            Text(LabFormat.quantity(restarts, "restart")).foregroundStyle(.orange)
          }
        }.font(.callout.monospacedDigit())
      }
    }
    .onAppear { binIndex = max(0, points.lastIndex(where: { $0.1 >= 0 }) ?? 0) }
    .onChange(of: metric) { _, _ in binIndex = points.lastIndex(where: { $0.1 >= 0 }) ?? 0 }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 11) {
      header
      LabEfficiencyLabel(row:row)
      if row["energyWh"] is NSNumber {
        let energy = LabFormat.number(row["energyWh"], suffix: " Wh", digits: 5)
        let cost = LabFormat.number(row["electricityUSD"], digits: 7)
        Text("Attributed energy  " + energy + "    ·    Estimated electricity  USD " + cost)
          .monospacedDigit().help("Includes only requests with measured energy. Set a kWh price in Finance for estimates.")
      }
      timeline
      if !reported.isEmpty {
        VStack(alignment: .leading, spacing: 9) {
          Text("Request percentiles").font(.headline)
          Grid(alignment: .trailing, horizontalSpacing: 22, verticalSpacing: 9) {
            GridRow {
              Text("Measurement").frame(maxWidth: .infinity, alignment: .leading).gridColumnAlignment(.leading)
              ForEach(["Samples","P50","P90","P95","P99"], id: \.self) { Text($0) }
            }.foregroundStyle(.secondary)
            ForEach(reported.indices, id: \.self) { i in
              let info = reported[i]
              let values = measures[info["key"] ?? ""] ?? [:]
              GridRow {
                Text(LabFormat.metric(info)).help(info["reason"] ?? "")
                ForEach(["samples","p50","p90","p95","p99"], id: \.self) { key in
                  Text(LabFormat.number(values[key])).foregroundStyle(key == "p95" ? accent : .primary)
                }
              }
            }
          }.font(.callout.monospacedDigit()).textSelection(.enabled)
          Text("Nearest ranks among reporting requests. Individual rates can differ from the weighted rates above.")
            .foregroundStyle(.secondary).font(.caption)
        }.modifier(Panel())
      } else {
        Text("No request timings or energy were reported for this selection.").foregroundStyle(.secondary)
      }
    }
  }
}

struct LabComparison: View {
  let row: LabRow, guide: [[String:String]], before: String, after: String
  private var metrics: [String:LabRow] { row["metrics"] as? [String:LabRow] ?? [:] }
  private func group(_ key: String) -> String {
    guard let min = row[key] as? Int else { return "—" }
    return min == 0 ? "0" : min.formatted() + "–" + (min*2-1).formatted()
  }
  private func bar(_ values: LabRow, _ version: String, _ maximum: Double, _ color: Color) -> some View {
    HStack(spacing: 12) {
      Text(version).frame(width: 95, alignment: .leading).lineLimit(1).truncationMode(.middle).help(version)
      if let fraction = ChartGeometry.height(QuotaPolicy.number(values["p50"])?.doubleValue,peak:maximum,extent:1) {
        ProgressView(value:fraction).tint(color).accessibilityHidden(true)
      } else { Spacer() }
      Text("P50 " + LabFormat.number(values["p50"]) + "   P95 " + LabFormat.number(values["p95"]) +
           "   n " + LabFormat.number(values["samples"])).monospacedDigit()
    }.font(.callout)
  }
  var body: some View {
    let verdict = row["assessment"] as? String ?? "insufficient"
    let rows = guide.filter { metrics[$0["key"] ?? ""] != nil }
    VStack(alignment: .leading, spacing: 10) {
      Label(verdict == "slower" ? "Slowdown detected in matched observations" : verdict.replacingOccurrences(of: "-", with: " ").capitalized,
            systemImage: verdict == "slower" ? "exclamationmark.triangle" : "info.circle")
        .font(.headline).foregroundStyle(verdict == "slower" ? .orange : accent)
      if let action = row["action"] as? String { Text(action).font(.callout) }
      if let confidence = row["confidence"] as? String {
        Text("Confidence  " + confidence + "   ·   Metrics assessed  " + LabFormat.number(row["assessed"]))
          .foregroundStyle(.secondary)
      }
      Text("Input " + group("inputBand") + "   ·   Cached " + group("cachedBand") + "   ·   Output " + group("outputBand"))
      Text((row["state"] as? String ?? "").capitalized + "   ·   Concurrent " + LabFormat.number(row["concurrency"]) +
           "   ·   Waiting " + LabFormat.number(row["queueDepth"])).foregroundStyle(.secondary)
      LabEfficiencyLabel(row:row)
      ForEach(rows.indices, id: \.self) { i in
        let definition = rows[i]
        let values = metrics[definition["key"] ?? ""] ?? [:]
        let old = values["before"] as? LabRow ?? [:]
        let new = values["after"] as? LabRow ?? [:]
        let maximum = max(QuotaPolicy.number(old["p50"])?.doubleValue ?? 0,
                          QuotaPolicy.number(new["p50"])?.doubleValue ?? 0)
        VStack(spacing: 8) {
          HStack {
            Text(LabFormat.metric(definition)).bold().help(definition["reason"] ?? "")
            Spacer()
            Text((values["state"] as? String ?? "").replacingOccurrences(of:"-",with:" "))
              .foregroundStyle(values["state"] as? String == "slower" ? Color.orange : .secondary)
            Text(LabFormat.number(values["medianChangePct"], suffix:"%")).monospacedDigit()
          }
          bar(old, before, maximum, .secondary)
          bar(new, after, maximum, accent)
        }.modifier(Panel())
      }
    }
  }
}

private struct LabHardware: View {
  let reply: LabRow
  var body: some View {
    let devices = reply["devices"] as? [LabRow] ?? []
    let process = reply["processes"] as? LabRow ?? [:]
    VStack(alignment: .leading, spacing: 12) {
      Text("Device sensors  ·  " + LabFormat.time(reply["sampledAt"])).font(.headline)
      if devices.isEmpty {
        Label("No supported device counters are available.",systemImage:"questionmark.circle").foregroundStyle(.secondary)
      }
      ForEach(devices.indices, id: \.self) { i in
        LabDeviceRow(d: devices[i])
      }
      if reply["truncated"] as? Bool == true {
        Label("The device or process sample limit was reached.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
      }
      Divider()
      Text("Runtime processes  ·  " + (process["state"] as? String ?? "missing")).font(.headline)
      if process["state"] as? String == "fresh" {
        HStack {
          Stat("CPU", LabFormat.number(process["runtimeCPUPct"],suffix:"%"), LabFormat.quantity(process["runtimeCPUCores"], "core"))
          Stat("Memory", bytes(process["runtimeMemoryBytes"] as? Int), "Runtime processes")
          Stat("Worker GPU", LabFormat.number(process["workerGPUMsPerSecond"],suffix:" ms/s"),
               LabFormat.number(process["workersWithGPUCounters"]) + " / " + LabFormat.number(process["workers"]) + " measured")
        }
        Text("Process sample  " + LabFormat.time(process["sampledAt"])).foregroundStyle(.secondary)
      }
      Text(reply["note"] as? String ?? "").font(.callout).foregroundStyle(.secondary)
    }
  }
}

struct LabDeviceRow: View {
  let d: LabRow

  private func workerLabel(_ memory: LabRow) -> String {
    let measured = LabFormat.number(memory["measured"])
    let eligible = LabFormat.number(memory["eligible"])
    let amount = bytes((memory["bytes"] as? NSNumber)?.intValue)
    let state = memory["state"] as? String ?? "unavailable"
    return "Worker VRAM  \(amount)   ·   \(measured) / \(eligible) measured   ·   \(state)"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text([d["id"], d["source"], d["state"]].compactMap { $0 as? String }.joined(separator: "   ·   ")).bold()
      LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4)) {
        Stat("Device busy", LabFormat.number(d["busyPct"], suffix: "%"), "Whole device")
        Stat("VRAM used", bytes(d["vramUsedBytes"] as? Int), "Total " + bytes(d["vramTotalBytes"] as? Int))
        Stat("Temperature", LabFormat.number(d["temperatureC"], suffix: " °C"), "GPU sensor")
        Stat("Power", LabFormat.number(d["powerW"], suffix: " W"), "Sensor reading")
      }
      if let scope = d["powerScope"] as? String { Text(scope).foregroundStyle(.secondary) }
      if let memory = d["workerMemory"] as? LabRow {
        Text(verbatim: workerLabel(memory))
          .monospacedDigit()
          .help("Only verified local model workers with measured compute contexts. This does not identify a request.")
      }
      if let denied = d["denied"] as? [String], !denied.isEmpty {
        Text("Access denied for " + denied.joined(separator: ", ")).foregroundStyle(.orange)
      }
    }
  }
}
