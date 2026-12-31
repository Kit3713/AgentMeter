import SwiftUI
import UniformTypeIdentifiers

private typealias AnalyticsOptions = [String: String]
private typealias AnalyticsRow = [String: Any]

private struct AnalyticsSnapshot {
  var result: AnalyticsRow
  var workspace: AnalyticsRow
  var selection: AnalyticsOptions
  var total: AnalyticsRow
  var rows: [AnalyticsRow]
  var cells = [Int: AnalyticsRow]()
  var peak = 0.0
  var cellPeak = 0.0
  var prior: Bool { workspace["baseline"] != nil }
  var detailExpiry: Int? { workspace["detailExpiresAt"] as? Int }
  var saved: [String] { workspace["saved"] as? [String] ?? [] }
  var warnings: [String] {
    let baseline = result["comparison"] as? AnalyticsRow
    let notes = (result["warnings"] as? [String] ?? []) + (baseline?["warnings"] as? [String] ?? [])
    var seen = Set<String>()
    return notes.filter { seen.insert($0).inserted }
  }
  init(_ result: AnalyticsRow = [:]) {
    self.result = result
    workspace = result["workspace"] as? AnalyticsRow ?? [:]
    selection = workspace["selection"] as? AnalyticsOptions ?? [:]
    total = result["overall"] as? AnalyticsRow ?? [:]
    rows = result["rows"] as? [AnalyticsRow] ?? []
    for row in rows { peak = max(peak, (row["value"] as? NSNumber)?.doubleValue ?? 0) }
    for row in result["heatmap"] as? [AnalyticsRow] ?? [] {
      guard let day = row["weekday"] as? Int, let hour = row["hour"] as? Int else { continue }
      cells[(day - 1) * 24 + hour] = row
      cellPeak = max(cellPeak, (row["value"] as? NSNumber)?.doubleValue ?? 0)
    }
  }
}

@MainActor private final class AnalyticsController: ObservableObject {
  @Published var current = AnalyticsSnapshot()
  @Published var loading = false
  @Published var issue = ""
  @Published var path = [AnalyticsOptions]()
  private(set) var recovery = AnalyticsOptions()
  private var token = UUID()
  private var pending: DispatchWorkItem?
  private let queue = DispatchQueue(label: "AgentMeter.analytics", qos: .userInitiated)

  private func arguments(_ options: AnalyticsOptions) -> [String] {
    options.keys.sorted().flatMap { key -> [String] in
      guard let value = options[key], !value.isEmpty else { return [key] }
      return [key, value]
    }
  }
  func stop() {
    token = UUID()
    pending?.cancel()
    pending = nil
    loading = false
  }
  func discardFleetDetails() {
    guard let fallback = current.workspace["detailFallback"] as? AnalyticsOptions else { return }
    recovery = fallback
    path.removeAll()
    current = AnalyticsSnapshot()
  }
  func navigate(_ options: AnalyticsOptions, back: Bool = false, save: String? = nil, open: String? = nil) {
    let work = ["analytics", "workspace"] + (open.map { ["open", $0] } ?? arguments(options)) + ["--labels"]
    let write = save.map { ["analytics", "save", $0] + arguments(options) }
    let profile = EngineContext.active
    let previous = current.selection
    stop()
    let request = token
    loading = true
    issue = ""
    let item = DispatchWorkItem { [weak self] in
      let outcome = Result {
        try EngineContext.$active.withValue(profile) {
          if let write { _ = try EngineRouter.query(write) }
          return AnalyticsSnapshot(try EngineRouter.query(work))
        }
      }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.token == request else { return }
        self.loading = false
        self.pending = nil
        switch outcome {
        case .success(let snapshot):
          if let expiry = snapshot.detailExpiry, expiry <= epoch() {
            self.discardFleetDetails()
            self.issue = "Fleet detail permission expired. Check the current grant."
            return
          }
          if back { _ = self.path.popLast() }
          else if !previous.isEmpty && previous != snapshot.selection {
            self.path = Array((self.path + [previous]).suffix(40))
          }
          self.current = snapshot
          self.recovery = [:]
        case .failure(let error):
          self.discardFleetDetails()
          self.issue = (error as? EngineFailure)?.message ?? "Unable to refresh analytics."
        }
      }
    }
    pending = write == nil ? item : nil
    queue.async(execute: item)
  }
  func change(_ key: String, _ value: String?) {
    var next = current.selection
    next["--offset"] = nil
    next[key] = value
    navigate(next)
  }
}

private struct AnalyticsDocument: FileDocument {
  static var readableContentTypes: [UTType] { [.json, .commaSeparatedText] }
  let data: Data
  init(_ value: String) { data = Data(value.utf8) }
  init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct AnalyticsView: View {
  private let collector: Collector?
  init(collector: Collector? = nil) { self.collector = collector }

  @StateObject private var model = AnalyticsController()
  @State private var editor = false
  @State private var filtering = false
  @State private var saving = false
  @State private var showingQuery = false
  @State private var retention = false
  @State private var newName = ""
  @State private var exporting = false
  @State private var format = UTType.json
  @State private var document = AnalyticsDocument("")
  private var snapshot: AnalyticsSnapshot { model.current }
  private var report: AnalyticsRow { snapshot.result }
  private var controls: AnalyticsRow { snapshot.workspace }
  private var options: AnalyticsOptions { snapshot.selection }
  private var policy: AnalyticsOptions? { controls["retention"] as? AnalyticsOptions }

  private func select(_ key: String, name: String, choices: String) -> some View {
    let choices = controls[choices] as? [AnalyticsOptions] ?? []
    return Picker(name, selection: Binding(get: { options[key] ?? "" }, set: { model.change(key, $0) })) {
      ForEach(choices.indices, id: \.self) { i in
        Text(choices[i]["title"] ?? "").tag(choices[i]["id"] ?? "")
      }
    }.labelsHidden().help(name)
  }

  private var toolbar: some View {
    HStack(spacing: 8) {
      Button {
        if let prior = model.path.last { model.navigate(prior, back: true) }
      } label: { Image(systemName: "chevron.backward") }
        .disabled(model.path.isEmpty).help("Back to previous selection").accessibilityLabel("Back")
      let modes = controls["modes"] as? [AnalyticsRow] ?? []
      let mode = controls["mode"] as? String ?? "local"
      Picker("Source", selection: Binding(get: { mode }, set: { choice in
        if let target = modes.first(where: { $0["id"] as? String == choice })?["options"] as? AnalyticsOptions {
          model.navigate(target)
        }
      })) {
        ForEach(modes.indices, id: \.self) { i in
          Text(modes[i]["title"] as? String ?? "").tag(modes[i]["id"] as? String ?? "")
        }
      }.labelsHidden().frame(maxWidth: 145).help("Local archive, synchronized Fleet minutes or sampled Fleet resources")
      select("--by", name: "Breakdown", choices: "groups").frame(maxWidth: 145)
      select("--metric", name: "Measurement", choices: "metrics").frame(maxWidth: 182)
      Spacer(minLength: 0)
      Menu("Views") {
        Button("Save as…") { newName = ""; saving = true }
        if controls["replay"] != nil {
          Button("Show CLI query…") { showingQuery = true }
        }
        if !snapshot.saved.isEmpty {
          Divider()
          ForEach(snapshot.saved, id: \.self) { name in Button(name) { model.navigate([:], open: name) } }
        }
        if policy != nil {
          Divider()
          Button("History retention…") { retention = true }
        }
      }.fixedSize().help("Save the selection and filters on this computer")
      Menu("Export") {
        Button("CSV without names…") { export("csv") }
        Button("JSON without names…") { export("json") }
      }.fixedSize().help("Export this page with names and IDs masked")
      Button { model.navigate(options) } label: { Image(systemName: "arrow.clockwise") }
        .accessibilityLabel("Refresh analytics").help("Read the latest indexed data")
    }
  }
  private func export(_ key: String) {
    guard let text = controls[key] as? String else { return }
    format = key == "json" ? .json : .commaSeparatedText
    document = AnalyticsDocument(text)
    exporting = true
  }

  private var interval: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 10) {
        Menu("Period") {
          ForEach(["Today", "Yesterday", "Last 24 hours", "Last 7 days", "This month", "All recorded"], id: \.self) { name in
            Button(name) {
              let presets = ["Today": "today", "Yesterday": "yesterday", "Last 24 hours": "24h",
                             "Last 7 days": "7d", "This month": "month", "All recorded": "all"]
              var target = options
              for key in ["--until", "--compare-since", "--compare-until", "--offset"] { target[key] = nil }
              if name == "All recorded" { target["--compare"] = nil }
              target["--since"] = presets[name]
              model.navigate(target)
            }
          }
          Divider()
          Button("Custom dates and comparison…") { editor = true }
        }.fixedSize()
        Button { filtering = true } label: {
          Label("Filter", systemImage: "line.3.horizontal.decrease.circle")
        }.help("Filter this selection by account, model, time or another recorded field")
        Button { editor = true } label: {
          Text(controls["range"] as? String ?? "").monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        }.buttonStyle(.plain).foregroundStyle(accent).help("Edit the interval. End time is exclusive.")
        Text(report["timezone"] as? String ?? "").foregroundStyle(soft).lineLimit(1)
        Spacer(minLength: 0)
        Toggle("Compare", isOn: Binding(get: { snapshot.prior }, set: { enabled in
          var target = options
          target["--compare-since"] = nil
          target["--compare-until"] = nil
          target["--compare"] = enabled ? "" : nil
          target["--offset"] = nil
          model.navigate(target)
        })).disabled(controls["canCompare"] as? Bool != true)
          .help("Compare with the preceding interval of equal duration")
      }
      if let prior = controls["baseline"] as? String {
        Text("Earlier  " + prior).foregroundStyle(soft).monospacedDigit()
      }
      let filters = controls["filters"] as? [AnalyticsRow] ?? []
      if !filters.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack {
            ForEach(filters.indices, id: \.self) { i in
              let filter = filters[i]
              Button {
                if let target = filter["options"] as? AnalyticsOptions { model.navigate(target) }
              } label: {
                Label(filter["title"] as? String ?? "", systemImage: "xmark.circle")
              }.help("Remove this filter")
            }
          }
        }
      }
    }.font(.callout)
  }

  private var cards: some View {
    let entries = controls["cards"] as? [AnalyticsOptions] ?? []
    let colors = [accent, palette[1], palette[0], palette[3]]
    return HStack(spacing: 10) {
      ForEach(entries.indices, id: \.self) { i in
        let card = entries[i]
        Stat(card["title"] ?? "", card["value"] ?? "—", card["detail"] ?? "",
             i == entries.count - 1 ? palette[3] : colors[i % colors.count])
      }
    }.help(snapshot.total["hint"] as? String ?? "")
  }

  private var ranking: some View {
    let matches = report["matches"] as? Int ?? 0
    let offset = report["offset"] as? Int ?? 0
    return VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(AnalyticsWorkspace.title(report["by"] as? String ?? "")).font(.headline)
        if matches > 0 {
          Text("\(min(offset + 1, matches))–\(min(offset + snapshot.rows.count, matches)) of \(matches)")
            .foregroundStyle(soft)
        }
        Spacer()
        if let action = controls["lifetimes"] as? AnalyticsRow,
           let target = action["options"] as? AnalyticsOptions, let label = action["title"] as? String {
          Button(label) { model.navigate(target) }.help(action["hint"] as? String ?? "")
        }
        if let prior = controls["previousPage"] as? AnalyticsOptions { Button("Previous") { model.navigate(prior) } }
        if let next = controls["nextPage"] as? AnalyticsOptions { Button("Next") { model.navigate(next) } }
      }
      HStack {
        Text("Selection")
        Spacer()
        Text("Current").frame(width: 96, alignment: .trailing)
        if snapshot.prior {
          Text("Earlier").frame(width: 96, alignment: .trailing)
          Text("Change").frame(width: 86, alignment: .trailing)
        }
        Text("Reporting").frame(width: 96, alignment: .trailing)
        Color.clear.frame(width: 12, height: 1)
      }.foregroundStyle(soft).font(.caption)
      if snapshot.rows.isEmpty {
        Text("No matching observations. Try another period or remove a filter.").foregroundStyle(soft).padding(.vertical, 8)
      }
      ForEach(snapshot.rows.indices, id: \.self) { i in metricRow(snapshot.rows[i]) }
    }.font(.callout).modifier(Panel())
  }
  private func metricRow(_ row: AnalyticsRow) -> some View {
    let target = row["destination"] as? AnalyticsOptions
    let ratio = ChartGeometry.height(QuotaPolicy.number(row["value"])?.doubleValue,
                                     peak:snapshot.peak,extent:1) ?? 0
    let title = row["key"] as? String ?? ""
    return Button { if let target { model.navigate(target) } } label: {
      HStack {
        VStack(alignment: .leading, spacing: 3) {
          Text(verbatim: row["displayKey"] as? String ?? title).lineLimit(1).truncationMode(.middle)
          if let detail = row["detail"] as? String, !detail.isEmpty {
            Text(verbatim: detail).font(.caption).foregroundStyle(soft).lineLimit(1)
          }
        }
        Spacer()
        Text(row["reading"] as? String ?? "—").foregroundStyle(accent).frame(width: 96, alignment: .trailing)
        if snapshot.prior {
          Text(row["earlier"] as? String ?? "—").frame(width: 96, alignment: .trailing)
          Text(row["change"] as? String ?? "—").frame(width: 86, alignment: .trailing)
        }
        Text(row["reporting"] as? String ?? "—").foregroundStyle(soft).frame(width: 96, alignment: .trailing)
        Image(systemName: "chevron.forward").opacity(target == nil ? 0 : 1).frame(width: 12)
      }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.75).padding(.vertical, 5)
        .background(alignment: .leading) {
          GeometryReader { frame in
            RoundedRectangle(cornerRadius: 4).fill(accent.opacity(0.13)).frame(width: frame.size.width * ratio)
          }
        }.contentShape(Rectangle())
    }.buttonStyle(.plain).disabled(target == nil).help(title + "\n" + (row["hint"] as? String ?? ""))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if !model.issue.isEmpty {
        HStack {
          Text(verbatim: model.issue).foregroundStyle(.orange)
          Spacer()
          Button(model.recovery.isEmpty ? "Reset" : "Back to Fleet totals") { model.navigate(model.recovery) }
        }
      }
      if !report.isEmpty {
        Group {
          toolbar
          interval
          ScrollView {
            VStack(alignment: .leading, spacing: 12) {
              cards
              if let note = controls["scopeNote"] as? String {
                Text(verbatim: note).font(.callout).foregroundStyle(soft).textSelection(.enabled)
              }
              AnalyticsHeatmap(snapshot: snapshot, choose: { model.navigate($0) })
              if !snapshot.warnings.isEmpty {
                Text(snapshot.warnings.joined(separator: " ")).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
              }
              ranking
              if let policy {
                HStack {
                  Text("Local history · " + (policy["summary"] ?? "")).foregroundStyle(soft)
                  Spacer()
                  Button("Review retention…") { retention = true }
                }.font(.callout)
              }
              if let timings = controls["timings"] as? [AnalyticsOptions], !timings.isEmpty {
                AnalyticsTimingTable(rows: timings)
              }
              Text("End time is exclusive. * Partial coverage. A dash means unavailable. Gaps between records cannot establish idle time.")
                .font(.caption).foregroundStyle(soft)
            }
          }
        }.disabled(model.loading)
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .overlay { if model.loading { ProgressView("Reading history…").padding().modifier(Panel()) } }
      .onAppear { model.navigate(options.isEmpty ? model.recovery : options) }
      .onDisappear {
        model.stop()
        model.discardFleetDetails()
      }
      .task(id: snapshot.detailExpiry) {
        guard let expiry = snapshot.detailExpiry else { return }
        do {
          try await Task.sleep(for: .seconds(max(0, Double(expiry) - Date().timeIntervalSince1970)))
        } catch { return }
        guard !Task.isCancelled, snapshot.detailExpiry == expiry else { return }
        showingQuery = false
        filtering = false
        editor = false
        saving = false
        model.stop()
        model.discardFleetDetails()
        model.issue = "Fleet detail permission expired. Check the current grant."
      }
      .sheet(isPresented: $showingQuery) {
        if let replay = controls["replay"] as? AnalyticsRow {
          VStack(alignment: .leading, spacing: 14) {
            Text(replay["shell"] as? Bool == true ? "CLI query · Bash, Zsh or PowerShell" : "CLI arguments · JSON")
              .font(.headline)
            Text(verbatim: replay["note"] as? String ?? "").font(.callout)
            ScrollView {
              Text(verbatim: replay["text"] as? String ?? "").font(.callout.monospaced())
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 142).padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            HStack {
              Spacer()
              Button("Done") { showingQuery = false }.keyboardShortcut(.defaultAction)
            }
          }.frame(width: 510).padding(24)
        }
      }
      .sheet(isPresented: $filtering) {
        AnalyticsFilterEditor(choices: controls["refinements"] as? [AnalyticsRow] ?? []) { model.navigate($0) }
      }
      .sheet(isPresented: $retention) {
        if let policy {
          AnalyticsRetentionEditor(collector: collector, policy: policy) { model.navigate(options) }
        }
      }
      .sheet(isPresented: $editor) { AnalyticsDateEditor(snapshot: snapshot) { model.navigate($0) } }
      .alert("Save dashboard", isPresented: $saving) {
        TextField("weekly-report", text: $newName)
        Button("Save") { model.navigate(options, save: newName) }
        Button("Cancel", role: .cancel) {}
      } message: { Text("Use 1–48 lowercase letters, digits, underscores or hyphens. Filters stay on this computer.") }
      .fileExporter(isPresented: $exporting, document: document, contentType: format, defaultFilename: "AgentMeter-analytics") { outcome in
        if case .failure = outcome { model.issue = "The export could not be saved." }
      }
  }
}

private struct AnalyticsHeatmap: View {
  let snapshot: AnalyticsSnapshot
  let choose: (AnalyticsOptions) -> Void
  private static let days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
  private func cell(_ day: Int, _ hour: Int) -> some View {
    let point = snapshot.cells[day * 24 + hour]
    let value = (point?["value"] as? NSNumber)?.doubleValue
    let empty = point == nil || point?["state"] as? String == "empty"
    let label = Self.days[day] + String(format: " %02d:00", hour)
    let hint = point?["hint"] as? String ?? "No observations"
    let target = point?["destination"] as? AnalyticsOptions
    return Button { if let target { choose(target) } } label: {
      RoundedRectangle(cornerRadius: 3)
        .fill(ChartGeometry.heat(value,peak:snapshot.cellPeak).map { accent.opacity($0) } ??
          (empty ? Color.white.opacity(0.055) : Color.orange.opacity(0.42)))
        .overlay { if value == 0 { Circle().fill(accent).frame(width: 4, height: 4) } }
        .frame(maxWidth: .infinity, minHeight: 16)
    }.buttonStyle(.plain).disabled(target == nil).help(label + "\n" + hint)
      .accessibilityLabel(label).accessibilityValue(hint)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("Activity by hour").font(.headline)
        Spacer()
        Text("Gray · no records    Orange · unknown    Dot · zero").font(.caption).foregroundStyle(soft)
      }
      Grid(horizontalSpacing: 3, verticalSpacing: 3) {
        GridRow {
          Color.clear.frame(width: 30, height: 1)
          ForEach(0..<24, id: \.self) { hour in
            Text(hour.isMultiple(of: 3) ? String(hour) : "").font(.caption.monospacedDigit())
          }
        }
        ForEach(0..<7, id: \.self) { day in
          GridRow {
            Text(Self.days[day]).font(.caption)
            ForEach(0..<24, id: \.self) { hour in cell(day, hour) }
          }
        }
      }.foregroundStyle(soft)
    }.modifier(Panel())
  }
}

private struct AnalyticsTimingTable: View {
  let rows: [AnalyticsOptions]
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Timing distributions").font(.headline)
      Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 6) {
        GridRow {
          Text("Measurement").frame(maxWidth: .infinity, alignment: .leading)
          ForEach(["Samples", "P50", "P90", "P95", "P99"], id: \.self) { label in Text(label) }
        }.foregroundStyle(soft)
        ForEach(rows.indices, id: \.self) { i in
          GridRow {
            Text((rows[i]["name"] ?? "") + " · " + (rows[i]["unit"] ?? "")).frame(maxWidth: .infinity, alignment: .leading)
            ForEach(["samples", "p50", "p90", "p95", "p99"], id: \.self) { key in Text(rows[i][key] ?? "—") }
          }
        }
      }.font(.callout.monospacedDigit())
      Text("Ranges contain the ranked observation. Missing measurements are excluded.").font(.caption).foregroundStyle(soft)
    }.modifier(Panel())
  }
}

private struct AnalyticsFilterEditor: View {
  let choices: [AnalyticsRow]
  let apply: (AnalyticsOptions) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var field = 0
  @State private var value = ""
  private var selected: AnalyticsRow { choices.indices.contains(field) ? choices[field] : [:] }
  private var clean: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Filter recorded activity").font(.title2.bold())
      Picker("Field", selection: $field) {
        ForEach(choices.indices, id: \.self) { i in Text(choices[i]["title"] as? String ?? "").tag(i) }
      }
      TextField("Value", text: $value)
      Text(selected["hint"] as? String ?? "").font(.callout).foregroundStyle(.secondary)
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Apply") {
          if let key = selected["id"] as? String, var next = selected["options"] as? AnalyticsOptions {
            next[key] = clean
            apply(next)
          }
          dismiss()
        }.keyboardShortcut(.defaultAction)
          .disabled(clean.isEmpty || clean.hasPrefix("--") || clean == "-h" || choices.isEmpty)
      }
    }.frame(width: 370, alignment: .leading).padding(24)
      .onChange(of: field, initial: true) { _, _ in value = selected["value"] as? String ?? "" }
  }
}

private struct AnalyticsDateEditor: View {
  let snapshot: AnalyticsSnapshot
  let apply: (AnalyticsOptions) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var start = Date()
  @State private var end = Date()
  @State private var earlierStart = Date()
  @State private var earlierEnd = Date()
  @State private var zone = ""
  @State private var comparison = false
  // macOS DatePicker only exposes hours and minutes. Retain and edit the
  // second component separately so the exclusive upper bound stays exact.
  private func date(_ label: String, _ value: Binding<Date>) -> some View {
    let seconds = Binding<Int>(
      get: { stamp(value.wrappedValue) % 60 },
      set: { second in
        let time = stamp(value.wrappedValue)
        value.wrappedValue = dateAt(time - time % 60 + second)
      })
    return HStack {
      DatePicker(label, selection: Binding(
        get: { value.wrappedValue },
        set: { entered in
          let time = stamp(entered)
          value.wrappedValue = dateAt(time - time % 60 + seconds.wrappedValue)
        }), in: dateAt(0)...)
      Stepper(String(format: "%02d s", seconds.wrappedValue), value: seconds, in: 0...59)
        .monospacedDigit().fixedSize().accessibilityLabel(label + " seconds")
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Analysis period").font(.title2.bold())
      TextField("Time zone", text: $zone).help("Use an IANA name such as America/Chicago or UTC.")
      date("From", $start)
      date("Until, exclusive", $end)
      Toggle("Choose comparison period", isOn: $comparison)
      if comparison {
        date("Earlier from", $earlierStart)
        date("Earlier until, exclusive", $earlierEnd)
      }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Apply") {
          var options = snapshot.selection
          options["--offset"] = nil
          options["--since"] = String(stamp(start))
          options["--until"] = String(stamp(end))
          options["--timezone"] = zone
          options["--compare"] = nil
          options["--compare-since"] = comparison ? String(stamp(earlierStart)) : nil
          options["--compare-until"] = comparison ? String(stamp(earlierEnd)) : nil
          apply(options)
          dismiss()
        }.keyboardShortcut(.defaultAction)
          .disabled(start >= end || stamp(end) > epoch() + 1 || TimeZone(identifier: zone) == nil ||
                      (comparison && (earlierStart >= earlierEnd || stamp(earlierEnd) > epoch() + 1)))
      }
    }.frame(width: 462).padding(24)
      .environment(\.timeZone, TimeZone(identifier: zone) ?? .current)
      .onAppear {
        let prior = snapshot.result["comparison"] as? AnalyticsRow
        let first = snapshot.result["from"] as? Int ?? 0
        let last = snapshot.result["until"] as? Int ?? epoch()
        start = dateAt(first)
        end = dateAt(last)
        earlierStart = dateAt(prior?["from"] as? Int ?? max(0, 2 * stamp(start) - stamp(end)))
        earlierEnd = dateAt(prior?["until"] as? Int ?? stamp(start))
        comparison = snapshot.prior
        zone = snapshot.result["timezone"] as? String ?? TimeZone.current.identifier
      }
  }
}

private struct AnalyticsRetentionEditor: View {
  let collector: Collector?
  let policy: AnalyticsOptions
  let refresh: () -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var period = ""
  @State private var pending = false
  @State private var confirm = false
  @State private var preview: AnalyticsRow?
  @State private var error = ""
  @State private var backup = ""

  private var valid: Bool {
    period == "all" || (Int(period).map { (1...36500).contains($0) && String($0) == period } == true)
  }

  private func request(revision: String? = nil) {
    guard valid && !pending else { return }
    pending = true
    error = ""
    let selected = period
    let context = EngineContext.active
    let worker = (revision != nil ? collector?.queue : nil) ?? DispatchQueue.global(qos: .userInitiated)
    worker.async {
      let outcome = Result {
        try EngineContext.$active.withValue(context) { () throws -> AnalyticsRow in
          var command = ["index", "retention", "--days", selected]
          if let revision {
            if let collector {
              return try collector.applyRetention(Int(selected), revision: revision)
            }
            command += ["--backup-first", "--revision", revision, "--apply"]
          }
          return try EngineRouter.query(command)
        }
      }
      DispatchQueue.main.async {
        pending = false
        preview = nil
        switch outcome {
        case .success(let result):
          if revision == nil { preview = result }
          else if result["applied"] as? Bool == true, let name = result["backup"] as? String {
            backup = name
            refresh()
          } else { error = "Could not verify the outcome. Check index status before retrying." }
        case .failure(let failure):
          error = (failure as? EngineFailure)?.message ??
            "Could not verify the backup or change retention. Check local storage and preview again."
        }
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Local history retention").font(.title2.bold())
      if !backup.isEmpty {
        Text("Policy saved. Live readings refresh at the next sample.")
        Text("Verified backup").font(.headline)
        Text(verbatim: backup).font(.callout.monospaced()).textSelection(.enabled)
        Text("Use agentmeter index restore with this backup to preview recovery.")
        HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
      } else {
        Text("Current policy · " + (policy["summary"] ?? ""))
        Text("This applies to every local profile, including disabled profiles. Source files, other backups and exports are unchanged.")
        HStack {
          TextField("Days to keep, or all", text: $period)
            .onChange(of: period) { _, _ in preview = nil; error = "" }
          Button("Preview") { request() }.disabled(!valid || period == policy["days"])
        }.disabled(pending)
        Text("Use 1–36,500 calendar days including today, or all. Dates follow this computer's local time. Extending retention cannot recover expired history.")
          .font(.callout).foregroundStyle(.secondary)
        if let preview, let events = preview["eventsToExpire"] as? Int, let samples = preview["samplesToExpire"] as? Int {
          if let cutoff = preview["cutoff"] as? Int {
            Text("Expire records before " + dateAt(cutoff).formatted(date: .abbreviated, time: .shortened))
          } else { Text("Keep all future records.") }
          VStack(alignment: .leading) {
            Text("Usage records to expire  " + events.formatted())
            Text("Machine samples to expire  " + samples.formatted())
          }.font(.headline).monospacedDigit()
          Text("A verified local backup will be created first. Expiration also removes associated timings, quota history and execution links.")
        }
        if !error.isEmpty { Text(verbatim: error).foregroundStyle(.orange).textSelection(.enabled) }
        HStack {
          if pending { ProgressView().controlSize(.small) }
          Spacer()
          Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
          Button("Back up and apply…") { confirm = true }.disabled(preview?["revision"] as? String == nil)
        }.disabled(pending)
      }
    }.frame(width: 445, alignment: .leading).padding(24)
      .onAppear { period = policy["days"] ?? "all" }
      .interactiveDismissDisabled(pending)
      .alert("Change retention for all local profiles?", isPresented: $confirm) {
        Button("Back up and apply", role: .destructive) {
          if let revision = preview?["revision"] as? String { request(revision: revision) }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("The displayed records will expire after the backup succeeds. Future collection follows this policy.")
      }
  }
}
