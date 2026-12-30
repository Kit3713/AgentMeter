import SwiftUI

// The engine owns ranking, matching and attribution. Retain the precise
// half-open range (including a clicked chart bucket) rather than resolving
// the original relative dates again while the sheet is open.
struct StorageWriterRoute: Identifiable, Equatable {
  typealias Group = StorageGroup
  struct Filter: Equatable {
    let group: Group
    let key: String
    let title: String

    init?(_ row: [String: Any], group: Group?) {
      guard let group, let key = row["key"] as? String, StorageWork.Identity.token(key) else { return nil }
      self.group = group
      self.key = key
      self.title = row["title"] as? String ?? group.title
    }
  }
  let from: Int
  let until: Int
  let wholeSamples: Bool
  var by: Group = .chain
  var filter: Filter?
  var id: [String] { arguments }

  // Older reports omitted this field. A JSON number or string is not a
  // confirmation that the requested sample rule was applied.
  static func sampleMode(_ report: [String: Any]) -> Bool? {
    guard let raw = report["wholeSamples"] else { return false }
    guard let value = raw as? NSNumber, isBoolean(value) else { return nil }
    return value.boolValue
  }

  init?(_ overview: [String: Any], finding: [String: Any]? = nil) {
    guard let start = overview["from"] as? Int, let end = overview["until"] as? Int,
          start >= 0, end > start, let mode = Self.sampleMode(overview) else { return nil }
    from = start
    until = end
    wholeSamples = mode
    if let finding {
      let scope = Group(rawValue: finding["by"] as? String ?? "")
      filter = Filter(finding, group: scope)
      if filter?.group == .chain { by = .run }
    }
  }
  init(snapshot: [String: Any]) {
    from = snapshot["from"] as? Int ?? 0
    until = snapshot["until"] as? Int ?? 0
    wholeSamples = Self.sampleMode(snapshot) ?? false
    by = Group(rawValue: snapshot["by"] as? String ?? "") ?? .chain
    let token: [String: Any] = ["key": snapshot["filter"] as? String ?? "",
                                "title": snapshot["filterTitle"] as? String ?? "Selected group"]
    filter = Filter(token, group: Group(rawValue: snapshot["filterBy"] as? String ?? ""))
  }

  func focusing(_ row: [String: Any], finding: Bool = false) -> Self? {
    let group = finding ? Group(rawValue: row["by"] as? String ?? "") : by
    guard let token = Filter(row, group: group) else { return nil }
    var copy = self
    copy.by = token.group == .chain ? .run : .chain
    copy.filter = token
    return copy.arguments == arguments ? nil : copy
  }

  var arguments: [String] {
    var args = ["storage", "writers", "--since", String(from), "--until", String(until),
                "--by", by.rawValue, "--labels", "--limit", "100", "--json"]
    if wholeSamples { args.append("--whole-samples") }
    if let filter { args += ["--filter-by", filter.group.rawValue, "--filter", filter.key] }
    return args
  }
  var remoteArguments: [String] { arguments.filter { $0 != "--labels" } }
}

private extension StorageGroup {
  var title: String {
    switch self {
    case .chain: return "Process chain"
    case .run: return "Run"
    case .category: return "Category"
    case .tool: return "Tool"
    case .provider: return "Provider"
    case .folder: return "Folder"
    case .session: return "Session"
    case .job: return "Job"
    }
  }
}

struct StorageWriterDocument {
  let rows: [[String: Any]]
  let series: [[String: Any]]
  let findings: [[String: Any]]
  let summary: [String: Any]
  let notes: [String]
  let transfers: Bool
  let hourly: Bool
  let limited: Bool
  let matches: Int

  init?(_ data: [String: Any], route: StorageWriterRoute) {
    guard route.from >= 0, route.until > route.from, data["by"] as? String == route.by.rawValue,
          data["from"] as? Int == route.from, data["until"] as? Int == route.until,
          StorageWriterRoute.sampleMode(data) == route.wholeSamples,
          let groups = data["rows"] as? [[String: Any]], groups.count <= 100,
          let totals = data["summary"] as? [String: Any] else { return nil }
    rows = groups
    series = data["series"] as? [[String: Any]] ?? []
    findings = data["findings"] as? [[String: Any]] ?? []
    summary = totals
    notes = data["notes"] as? [String] ?? []
    transfers = data["ioKind"] as? String == "transfer"
    hourly = data["bucket"] as? String == "hour"
    limited = data["limited"] as? Bool == true
    matches = data["matches"] as? Int ?? groups.count
  }
  var caveat: String {
    if transfers { return "Transfers can include network traffic. These counters cannot identify disk writes or SSD wear." }
    if summary["comparison"] as? String == "inclusive-children" {
      return "Older Linux counters can count child writes twice. Narrow the period to newer readings for write ratios."
    }
    return "Process counters can include deferred writes across drives. A process link cannot prove file ownership or SSD wear."
  }
  var emptyNote: String {
    if (summary["legacySamples"] as? Int ?? 0) > 0 {
      return "Earlier readings contain totals only. Writer details appear as new samples arrive."
    }
    return "No writer records for this selection. Try a different grouping or time window."
  }
}

// Selection only changes the local inspector. New groupings and explicit
// drill-downs use the engine. Cache a few responses for fast backtracking,
// discarding all labels and filter tokens when the sheet closes.
@MainActor final class StorageWriterModel: ObservableObject {
  @Published private(set) var route: StorageWriterRoute
  @Published private(set) var report: StorageWriterDocument?
  @Published private(set) var busy = false
  @Published private(set) var error = ""
  @Published var selected: Int?
  private let query: StorageView.Query
  private let onInspect: (([String]) -> Void)?
  var readOnly: Bool { onInspect != nil }
  private var cache: [([String], StorageWriterDocument)] = []
  private var history: [(StorageWriterRoute, Int?)] = []
  private var pending: Task<Void, Never>?
  private var sequence = 0

  init(route: StorageWriterRoute, cached: [String: Any]? = nil, query: @escaping StorageView.Query) {
    self.route = route
    self.query = query
    self.onInspect = nil
    if route.filter == nil, let cached, let result = StorageWriterDocument(cached, route: route) {
      cache.append((route.arguments, result))
      display(result, index: nil)
    }
  }
  init(snapshot: [String: Any], onInspect: @escaping ([String]) -> Void) {
    self.route = StorageWriterRoute(snapshot: snapshot)
    self.query = { _ in throw EngineFailure("This report is read-only.") }
    self.onInspect = onInspect
    guard let result = StorageWriterDocument(snapshot, route: route) else {
      error = "No valid writer report was supplied."
      return
    }
    display(result, index: nil)
  }

  var canGoBack: Bool { !history.isEmpty }
  func back() {
    guard !busy, let prior = history.popLast() else { return }
    load(prior.0, index: prior.1, remember: false)
  }
  func clear() {
    var target = route
    target.filter = nil
    target.by = .chain
    load(target)
  }
  func group(_ by: StorageWriterRoute.Group) {
    var target = route
    target.by = by
    load(target)
  }
  func stop() {
    sequence += 1
    pending?.cancel()
    pending = nil
    busy = false
  }
  func load(_ target: StorageWriterRoute, index: Int? = nil, remember: Bool = true, refresh: Bool = false) {
    guard !busy else { return }
    if let onInspect {
      if report != nil && target != route { onInspect(target.remoteArguments) }
      return
    }
    if remember && target != route && report != nil {
      history.append((route, selected))
      if history.count > 6 { history.removeFirst() }
    }
    route = target
    error = ""
    if refresh { cache.removeAll() }
    let args = target.arguments
    if let found = cache.first(where: { $0.0 == args }) {
      display(found.1, index: index)
      return
    }
    report = nil
    selected = nil
    busy = true
    let read = query
    let context = EngineContext.active
    sequence += 1
    let token = sequence
    pending = Task.detached(priority: .userInitiated) { [weak self] in
      do {
        try Task.checkCancellation()
        let profile = try context ?? EngineContext.fixture()
        let response = try EngineContext.$active.withValue(profile) { try read(args) }
        try Task.checkCancellation()
        guard let result = StorageWriterDocument(response, route: target) else {
          throw EngineFailure("The writer report did not match the period or sample selection.")
        }
        await self?.finish(token, result: result, index: index)
      } catch {
        let reason = (error as? EngineFailure)?.message ?? "Could not read writer history."
        await self?.finish(token, message: reason)
      }
    }
  }
  private func finish(_ token: Int, result: StorageWriterDocument? = nil, index: Int? = nil, message: String = "") {
    guard token == sequence else { return }
    pending = nil
    busy = false
    error = message
    guard let result else { return }
    if cache.count >= 6 { cache.removeFirst() }
    cache.append((route.arguments, result))
    display(result, index: index)
  }
  private func display(_ result: StorageWriterDocument, index: Int?) {
    report = result
    selected = index.flatMap { result.rows.indices.contains($0) ? $0 : nil } ?? result.rows.indices.first
  }
  deinit { pending?.cancel() }
}

struct StorageWriterView: View {
  @Environment(\.dismiss) private var dismiss
  private let displayDates: StorageDates
  @StateObject private var model: StorageWriterModel
  @State private var bar: Int?
  @State private var showEvidence = false
  @State private var showFindings = false

  init(route: StorageWriterRoute, cached: [String: Any]? = nil, query: @escaping StorageView.Query) {
    self.displayDates = StorageDates()
    _model = StateObject(wrappedValue: StorageWriterModel(route: route, cached: cached, query: query))
  }
  init(snapshot: [String: Any], onInspect: @escaping ([String]) -> Void) {
    self.displayDates = StorageDates(snapshot)
    _model = StateObject(wrappedValue: StorageWriterModel(snapshot: snapshot, onInspect: onInspect))
  }

  private var dates: String {
    displayDates.period(model.route.from, model.route.until - 1)
  }
  private var toolbar: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        Text(model.report?.transfers == true ? "Transfer activity" : "Writer activity").font(.title2.bold())
        Text(dates).font(.callout).foregroundStyle(DiskFormat.faint).monospacedDigit()
        Spacer()
        if !model.readOnly {
          Button { model.load(model.route, refresh: true) } label: { Image(systemName: "arrow.clockwise") }
            .disabled(model.busy).help("Refresh the current writer report")
          Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
      }
      HStack(spacing: 10) {
        if !model.readOnly {
          Button { model.back() } label: { Image(systemName: "chevron.left") }
            .disabled(!model.canGoBack).help("Previous writer report")
        }
        Picker("Group by", selection: Binding(get: { model.route.by }, set: { model.group($0) })) {
          ForEach(StorageWriterRoute.Group.allCases, id: \.self) { item in
            Text(item.title).tag(item)
          }
        }.fixedSize()
        if let filter = model.route.filter {
          Text(filter.title).lineLimit(1).truncationMode(.middle).help(filter.title)
            .padding(.horizontal, 8).padding(.vertical, 4).background(accent.opacity(0.12), in: Capsule())
          Button("All writers") { model.clear() }.buttonStyle(.link)
        }
        Spacer(minLength: 2)
        if let report = model.report {
          if !report.findings.isEmpty {
            Button("Findings") { showFindings = true }.popover(isPresented: $showFindings) { findings(report) }
          }
          Button("Coverage") { showEvidence = true }.popover(isPresented: $showEvidence) { evidence(report) }
        }
      }.disabled(model.busy)
    }
  }

  private func findings(_ report: StorageWriterDocument) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        Text("What stands out").font(.headline)
        ForEach(report.findings.indices, id: \.self) { index in
          let item = report.findings[index]
          let title = item["title"] as? String ?? "Activity"
          if let target = model.route.focusing(item, finding: true) {
            Button(title) { showFindings = false; model.load(target) }.buttonStyle(.link)
          } else { Text(title).bold() }
          if let detail = item["detail"] as? String { Text(detail).fixedSize(horizontal: false, vertical: true) }
        }
      }.padding().frame(maxWidth: .infinity, alignment: .leading)
    }.frame(width: 380, height: 265)
  }

  private func reading(_ title: String, _ detail: String) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Text(title).foregroundStyle(DiskFormat.faint)
      Spacer(minLength: 5)
      Text(detail).monospacedDigit().multilineTextAlignment(.trailing)
    }.font(.callout)
  }
  private func evidence(_ report: StorageWriterDocument) -> some View {
    let summary = report.summary
    return ScrollView {
      VStack(alignment: .leading, spacing: 9) {
        Text("Whole period").font(.headline)
        if model.route.wholeSamples {
          Text("Only complete samples within the period count. Coverage includes the entire interval, including gaps.")
            .font(.caption).foregroundStyle(DiskFormat.faint).fixedSize(horizontal: false, vertical: true)
        }
        reading("Host writes", DiskFormat.bytes(summary["hostWriteBytes"]))
        reading("Host coverage", DiskFormat.percent(summary["coveragePct"]))
        reading(report.transfers ? "AI transfers" : "AI process writes", DiskFormat.bytes(summary["aiWriteBytes"]))
        reading("Process coverage", DiskFormat.percent(summary["observerCoveragePct"]))
        reading("Tracked", DiskFormat.bytes(summary["trackedWriteBytes"]))
        reading("Unlinked", DiskFormat.bytes(summary["unlinkedWriteBytes"]))
        reading("Linked share of AI activity", DiskFormat.percent(summary["breakdownPct"]))
        reading("Selected direct", DiskFormat.bytes(summary["selectedDirectWriteBytes"]))
        reading("Selected children", DiskFormat.bytes(summary["selectedChildWriteBytes"]))
        reading("Child runs", (summary["runs"] as? Int)?.formatted() ?? "—")
        Divider()
        ForEach(report.notes.indices, id: \.self) { i in
          Text(report.notes[i]).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
      }.padding()
    }.frame(width: 396, height: 322).textSelection(.enabled)
  }

  private func metric(_ label: String, _ value: String, color: Color = .primary) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(label).font(.callout).foregroundStyle(DiskFormat.faint)
      Text(value).font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(color)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  private func timeline(_ report: StorageWriterDocument) -> some View {
    let summary = report.summary
    let partial = summary["partial"] as? Bool == true
    let name = report.transfers ? "Selected transfers" : "Selected writes"
    return VStack(alignment: .leading, spacing: 7) {
      HStack {
        metric(name, DiskFormat.bytes(summary["selectedWriteBytes"]), color: DiskFormat.capacity)
        metric("Host writes", DiskFormat.bytes(summary["hostWriteBytes"]), color: accent)
        metric("Child share of all AI", DiskFormat.percent(summary["indirectPct"]), color: DiskFormat.capacity)
        metric(partial ? "Process coverage · partial" : "Process coverage",
               DiskFormat.percent(summary["observerCoveragePct"]), color: partial ? DiskFormat.caution : .primary)
      }
      DiskBars(rows: report.series, hourly: report.hourly, appSeries: name, picked: bar, onChoose: { bar = $0 },
               inspectionOnly: true, displayDates: displayDates).id(model.route.id)
      Text("Unlinked AI activity · " + DiskFormat.bytes(summary["unlinkedWriteBytes"]))
        .font(.caption).foregroundStyle(DiskFormat.faint)
    }.padding(12).background(DiskFormat.surface, in: RoundedRectangle(cornerRadius: 11))
  }

  private func ranking(_ report: StorageWriterDocument) -> some View {
    let bytes = report.rows.compactMap { DiskFormat.value($0["writeBytes"]) }
    let largest = max(1, bytes.max() ?? 0)
    return VStack(alignment: .leading, spacing: 7) {
      HStack {
        Text(model.route.by.title).font(.headline)
        Spacer()
        Text(report.limited ? "\(report.rows.count) of \(report.matches)" : "\(report.rows.count) results")
          .foregroundStyle(DiskFormat.faint).font(.caption)
      }
      List(selection: $model.selected) {
        ForEach(report.rows.indices, id: \.self) { index in
          let entry = report.rows[index]
          let name = entry["title"] as? String ?? "Unknown"
          let amount = DiskFormat.value(entry["writeBytes"])
          VStack(alignment: .leading, spacing: 5) {
            HStack {
              Text(name).lineLimit(1).truncationMode(.middle)
              Spacer(minLength: 5)
              Text(DiskFormat.bytes(amount)).monospacedDigit().fontWeight(.medium)
            }
            if let subtitle = entry["subtitle"] as? String, !subtitle.isEmpty {
              Text(subtitle).lineLimit(1).truncationMode(.middle).font(.caption)
            }
            GeometryReader { bounds in
              let fraction = min(1, max(0, (amount ?? 0) / largest))
              Capsule().fill(DiskFormat.capacity).frame(width: bounds.size.width * fraction)
            }.frame(height: 3).accessibilityHidden(true)
          }.padding(.vertical, 4).help(name).tag(index)
        }
      }.listStyle(.plain).scrollContentBackground(.hidden)
    }.padding(.trailing, 8)
  }

  @ViewBuilder private func inspector(_ report: StorageWriterDocument) -> some View {
    if let selected = model.selected, report.rows.indices.contains(selected) {
      let item = report.rows[selected]
      let chain = (item["chain"] as? [String] ?? []).joined(separator: " → ")
      let title = item["title"] as? String ?? "Unknown"
      ScrollView {
        VStack(alignment: .leading, spacing: 7) {
          Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
          if !chain.isEmpty && chain != title {
            Text(chain).foregroundStyle(DiskFormat.capacity).fixedSize(horizontal: false, vertical: true)
          }
          if let detail = item["evidence"] as? String, !detail.isEmpty {
            Text(detail).font(.callout).foregroundStyle(DiskFormat.faint).fixedSize(horizontal: false, vertical: true)
          }
          if let target = model.route.focusing(item) {
            let replace = model.route.filter != nil
            Button(target.by == .run ? "Show runs" : "Show chains") { model.load(target) }
              .help(replace ? "Replace the current filter with this group." : "Filter this period to the selected group.")
          }
          Divider()
          reading(report.transfers ? "Transfers" : "Process writes", DiskFormat.bytes(item["writeBytes"]))
          reading("Share of selection", DiskFormat.percent(item["sharePct"]))
          reading("Direct apps", DiskFormat.bytes(item["directWriteBytes"]))
          reading("Child processes", DiskFormat.bytes(item["childWriteBytes"]))
          reading(report.transfers ? "Inbound transfers" : "Reads", DiskFormat.bytes(item["readBytes"]))
          if let provider = item["provider"] as? String, !provider.isEmpty { reading("Provider", provider) }
          if let kind = item["category"] as? String, !kind.isEmpty { reading("Category", kind) }
          if let role = item["role"] as? String, !role.isEmpty { reading("Role", role.capitalized) }
          if let rate = DiskFormat.value(item["peakWriteBps"]) { reading("Peak", DiskFormat.bytes(rate) + "/s") }
          if let time = DiskFormat.value(item["peakAt"]) { reading("Peak at", displayDates.stamp(time)) }
          reading("First seen", displayDates.stamp(item["firstAt"]))
          reading("Last seen", displayDates.stamp(item["lastAt"]))
          reading("Samples", (item["samples"] as? Int)?.formatted() ?? "—")
          let prefix = item["runsLimited"] as? Bool == true ? "≥" : ""
          reading("Child runs", prefix + ((item["runs"] as? Int)?.formatted() ?? "—"))
        }.padding(.horizontal, 10).textSelection(.enabled)
      }.id(selected)
    } else {
      Text("Select a row to inspect the evidence.").foregroundStyle(DiskFormat.faint)
    }
  }

  private func content(compact: Bool) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      toolbar
      if let report = model.report {
        timeline(report)
        if report.rows.isEmpty {
          Text(report.emptyNote).foregroundStyle(DiskFormat.faint)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        } else if compact {
          ranking(report).frame(height: 205)
          inspector(report).frame(height: 210)
        } else {
          HSplitView {
            ranking(report).frame(minWidth: 345, idealWidth: 420)
            inspector(report).frame(minWidth: 280, idealWidth: 345)
          }
        }
        Text(report.caveat).font(.caption).foregroundStyle(DiskFormat.faint)
          .fixedSize(horizontal: false, vertical: true)
      } else if model.busy {
        ProgressView("Reading saved writer activity…").frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        Text(model.error).foregroundStyle(DiskFormat.caution)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }.padding(model.readOnly ? 4 : 18)
  }
  var body: some View {
    Group {
      if model.readOnly {
        GeometryReader { bounds in
          ScrollView {
            content(compact: bounds.size.width < 700).frame(minHeight: 530)
          }
        }
      } else {
        content(compact: false)
          .frame(minWidth: 706, idealWidth: 822, maxWidth: 1140, minHeight: 480, idealHeight: 590, maxHeight: 800)
      }
    }.onAppear { if !model.readOnly && model.report == nil { model.load(model.route) } }
    .onChange(of: model.route) { _, _ in bar = nil }
    .onDisappear { showFindings = false; showEvidence = false; model.stop() }
  }
}
