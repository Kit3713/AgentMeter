import SwiftUI

/// Read-only projection of the same document as agentmeter tree --details.
struct ExecutionPage: Decodable, Sendable {
  struct Totals: Decodable, Sendable, Equatable {
    let records: Int, processes: Int
    let total: Int?, pricedRecords: Int?, estimatedUSD: Double?
    let inputUSD: Double?, cachedUSD: Double?, writeUSD: Double?, outputUSD: Double?, assumedRecords: Int?
    let cpuPercent: Double?, cpuCores: Double?, memoryBytes: Int?, writtenBytes: Int?, readBytes: Int?
    let failed: Int?, blocked: Int?, toolCalls: Int?, stopKnown: Int?, toolCallsKnown: Int?
    let cpuKnown: Int?, writtenKnown: Int?
    var tokens: String { total?.formatted() ?? "—" }
    var price: String {
      guard let value = estimatedUSD else { return "—" }
      return APICost.usd(value) + ((pricedRecords ?? 0) < records ? "*" : "")
    }
    var cores: String { cpuCores.map { String(format: "%.2f cores", $0) } ?? "—" }
  }
  struct Row: Decodable, Identifiable, Sendable {
    let id: String, label: String, kind: String, state: String, confidence: String, depth: Int
    let parent: String?
    let provider: String?, explanation: String?, outcome: String?, model: String?
    let started: Int?, elapsedSeconds: Int?, idleSeconds: Int?, sinceActivitySeconds: Int?
    let direct: Totals, inclusive: Totals
    func values(direct only:Bool) -> Totals { only ? direct : inclusive }
    var icon: String {
      switch kind {
      case "turn": return "arrow.turn.down.right"
      case "helper": return "person.2"
      case "job": return "terminal"
      case "process": return "cpu"
      case "unassigned": return "questionmark.circle"
      default: return "rectangle.stack"
      }
    }
  }
  struct Coverage: Decodable, Sendable {
    let archive: String, sessions: String, resources: String, partial: Bool
    let sampleAt: Int?, sampleSeconds: Double?, unboundProcesses: Int
  }
  struct Parent: Decodable, Sendable {
    let label: String
    let depth: Int
  }
  let matches: Int, offset: Int, until: Int, nextOffset: Int?
  let rows: [Row], overall: Totals, coverage: Coverage, accounts: [String]
  let continuationParents: [String:Parent]?

  // The selected branch may have begun several pages earlier. Follow its
  // visible ancestors first so a nested row retains the same heading.
  func continuation(for selection: String?) -> Parent? {
    guard let continuationParents, !rows.isEmpty else { return nil }
    var i = rows.firstIndex { $0.id == selection } ?? 0
    while let id = rows[i].parent {
      if let parent = continuationParents[id] { return parent }
      guard let earlier = rows[..<i].lastIndex(where: { $0.id == id }) else { return nil }
      i = earlier
    }
    return nil
  }

  static func read(_ args: [String]) throws -> Self {
    let document = try EngineRouter.query(args)
    return try JSONDecoder().decode(Self.self, from: JSONSerialization.data(withJSONObject: document))
  }
}

struct ExecutionView: View {
  private static let pageSize = 100
  private let context: EngineContext?
  private let presented: ((ExecutionPage, Bool) -> Void)?
  @State private var interval = "1h"
  @State private var state = ""
  @State private var account = ""
  @State private var focus = ""
  @State private var selection: String?
  @State private var direct = false
  @State private var offset = 0
  @State private var refresh = 0
  @State private var page: ExecutionPage?
  @State private var problem: String?
  @State private var loading = false

  init(direct: Bool = false, presented: ((ExecutionPage, Bool) -> Void)? = nil) {
    context = EngineContext.active
    self.presented = presented
    _direct = State(initialValue:direct)
  }

  private var command: [String] {
    var args = ["tree", "--details", "--since", interval, "--limit", String(Self.pageSize),
                "--offset", String(offset)]
    if focus.isEmpty && !state.isEmpty { args += ["--state", state] }
    if !account.isEmpty { args += ["--account", account] }
    if !focus.isEmpty { args += ["--root", focus] }
    return args
  }

  private func picker(_ value: Binding<String>) -> Binding<String> {
    Binding(get: { value.wrappedValue }, set: {
      value.wrappedValue = $0
      offset = 0
      focus = ""
    })
  }

  private var controls: some View {
    HStack {
      Picker("Range", selection: picker($interval)) {
        Text("15 minutes").tag("15m")
        Text("Last hour").tag("1h")
        Text("Today").tag("today")
        Text("7 days").tag("7d")
        Text("Yesterday").tag("yesterday")
      }.labelsHidden().frame(width: 120)
      Picker("Session state", selection: focus.isEmpty ? picker($state) : .constant("")) {
        Text("All states").tag("")
        ForEach(["busy", "recent", "waiting", "finished", "unknown"], id: \.self) { s in
          Text(s.capitalized).tag(s)
        }
      }.labelsHidden().frame(width: 117).disabled(!focus.isEmpty)
        .help(focus.isEmpty ? "Keep matching rows and their descendants" :
              "Focused branches show all states. All branches restores the previous filter.")
      Picker("Account", selection: picker($account)) {
        Text("All accounts").tag("")
        ForEach(page?.accounts ?? [], id: \.self) { key in Text(key).tag(key) }
      }.labelsHidden().frame(width: 136)
      Spacer()
      Picker("Counters", selection:$direct) {
        Text("Branch").tag(false)
        Text("Direct").tag(true)
      }.labelsHidden().pickerStyle(.segmented).frame(width: 146)
        .help("Branch includes descendants. Direct counts only this row.")
      if loading { ProgressView().controlSize(.small) }
      Button { refresh += 1 } label: { Image(systemName:"arrow.clockwise") }
        .accessibilityLabel("Refresh execution tree").help("Read the latest indexed usage and local activity")
        .disabled(loading)
    }
  }

  private func summary(_ report: ExecutionPage) -> some View {
    let totals = report.overall
    return HStack(spacing: 10) {
      Stat("Matched tokens", totals.total.map(compact) ?? "—", "\(totals.records) records")
      Stat("API estimate", totals.price, "\(totals.pricedRecords ?? 0) / \(totals.records) priced", palette[1])
      Stat("Sampled CPU", pct(totals.cpuPercent), totals.cores, palette[0])
      Stat("Memory", bytes(totals.memoryBytes), "\(totals.processes) processes", palette[3])
    }
  }

  private func values(_ row: ExecutionPage.Row) -> ExecutionPage.Totals {
    row.values(direct:direct)
  }

  // Optional table columns require macOS 14.4. Choose the same column
  // sets at the view level so the dashboard still runs on macOS 14.0.
  @TableColumnBuilder<ExecutionPage.Row, Never>
  private var baseColumns: some TableColumnContent<ExecutionPage.Row,Never> {
      TableColumn("Execution") { row in
        HStack(spacing: 5) {
          Image(systemName: row.icon).foregroundStyle(accent).accessibilityHidden(true)
          Text(row.label).lineLimit(1).truncationMode(.middle)
        }
        .padding(.leading, CGFloat(min(6,row.depth) * 12))
        .accessibilityLabel("\(row.kind) \(row.label), level \(row.depth + 1)")
        .help(row.id)
      }.width(min: 145, ideal: 215)
      TableColumn("State") { row in
        Text((row.outcome ?? row.state).capitalized)
          .foregroundStyle(row.state == "busy" ? accent : .primary)
      }.width(70)
      TableColumn("Tokens") { row in Text(values(row).tokens) }.width(min: 74, ideal: 91)
      TableColumn("API est.") { row in Text(values(row).price) }.width(min: 60, ideal: 78)
      TableColumn("CPU") { row in Text(pct(values(row).cpuPercent)) }.width(60)
  }

  @TableColumnBuilder<ExecutionPage.Row, Never>
  private var memoryColumns: some TableColumnContent<ExecutionPage.Row,Never> {
    baseColumns
    TableColumn("Memory") { row in Text(bytes(values(row).memoryBytes)) }.width(min: 68, ideal: 85)
  }

  private func rows(_ data: [ExecutionPage.Row], width: CGFloat) -> some View {
    Group {
      if width >= 845 {
        Table(data, selection: $selection) {
          memoryColumns
          TableColumn("Written") { row in Text(bytes(values(row).writtenBytes)) }.width(min: 68, ideal: 85)
        }
      } else if width >= 735 {
        Table(data, selection: $selection) { memoryColumns }
      } else {
        Table(data, selection: $selection) { baseColumns }
      }
    }.monospacedDigit().accessibilityLabel("Execution tree, parent first")
  }

  private func detail(_ row: ExecutionPage.Row) -> some View {
    let t = values(row)
    let timings = [
      row.elapsedSeconds.map { duration($0) + " elapsed" },
      row.idleSeconds.map { duration($0) + " waiting" },
      row.sinceActivitySeconds.map { "Last signal " + duration($0) + " before query" }
    ].compactMap { $0 }
    return VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(row.label).font(.headline).lineLimit(1).truncationMode(.middle)
        Text([row.provider, row.model].compactMap { $0 }.joined(separator: " · "))
          .lineLimit(1).truncationMode(.middle).foregroundStyle(soft)
        Spacer()
        Text("Confidence · " + row.confidence).foregroundStyle(accent)
        Button("Focus branch") { focus = row.id; offset = 0 }.disabled(loading || focus == row.id)
      }
      if let explanation = row.explanation { Text(explanation) }
      if !timings.isEmpty { Text(timings.joined(separator: "   ·   ")) }
      if t.records > 0 {
        Text("Tool calls \(t.toolCalls.map(String.init) ?? "—") (\(t.toolCallsKnown ?? 0)/\(t.records) reported)    ·    \(t.failed.map(String.init) ?? "—") failed    ·    \(t.blocked.map(String.init) ?? "—") blocked (\(t.stopKnown ?? 0)/\(t.records) stops)    ·    \(t.pricedRecords ?? 0)/\(t.records) priced")
      }
      if t.processes > 0 {
        Text("\(t.cores) (CPU measured for \(t.cpuKnown ?? 0)/\(t.processes))    ·    \(bytes(t.memoryBytes)) RAM    ·    \(bytes(t.readBytes)) read    ·    \(bytes(t.writtenBytes)) written (\(t.writtenKnown ?? 0)/\(t.processes) measured)")
      }
    }.font(.callout.monospacedDigit()).textSelection(.enabled).modifier(Panel())
  }

  private func footer(_ report: ExecutionPage) -> some View {
    let c = report.coverage
    let time = dateAt(report.until - 1).formatted(date: .abbreviated, time: .standard)
    let sample = c.sampleSeconds.map { String(format:"%.1f s I/O sample", $0) } ?? "Resources · " + c.resources
    return HStack {
      VStack(alignment:.leading, spacing: 2) {
        Text("\(time)  ·  \(sample)  ·  Unassigned processes \(c.unboundProcesses)")
        Text((c.partial ? "Partial coverage. " : "") + "Branches include descendants. * Some records lack API prices.")
          .foregroundStyle(c.partial ? Color.orange : soft)
      }.font(.caption)
      Spacer()
      Text("\(report.offset + report.rows.count) of \(report.matches)").monospacedDigit()
      Button { offset = max(0,offset - Self.pageSize) } label: { Image(systemName: "chevron.backward") }
        .accessibilityLabel("Previous page").disabled(offset == 0 || loading)
      Button { if let next = report.nextOffset { offset = next } } label: { Image(systemName: "chevron.forward") }
        .accessibilityLabel("Next page").disabled(report.nextOffset == nil || loading)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      controls
      if !focus.isEmpty {
        HStack {
          Button("All branches") { focus = ""; offset = 0 }
          Text(focus).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
        }
      }
      if let problem {
        ContentUnavailableView("Execution tree unavailable", systemImage: "exclamationmark.triangle",
                               description: Text(problem))
      } else if let page {
        summary(page)
        if page.rows.isEmpty {
          ContentUnavailableView("No matching activity", systemImage: "rectangle.stack",
                                 description: Text("Try another time range or clear the current filters."))
        } else {
          if let parent = page.continuation(for:selection) {
            Label("Continued from \(parent.label)  ·  Parent level \(parent.depth + 1)",
                  systemImage:"arrow.turn.down.right")
              .font(.callout).foregroundStyle(soft).lineLimit(1).truncationMode(.middle)
          }
          GeometryReader { size in rows(page.rows, width:size.size.width) }
          if let selected = page.rows.first(where: { $0.id == selection }) { detail(selected) }
        }
        footer(page)
      } else {
        ProgressView("Reading indexed activity").frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .task(id: command + [String(refresh)]) {
      let args = command, profile = context
      loading = true
      try? await Task.sleep(for: .milliseconds(90))
      guard !Task.isCancelled else { return }
      let result = await Task.detached(priority: .userInitiated) {
        Result { try EngineContext.$active.withValue(profile) { try ExecutionPage.read(args) } }
      }.value
      guard !Task.isCancelled else { return }
      loading = false
      switch result {
      case .success(let content):
        page = content
        problem = nil
        if !content.rows.contains(where: { $0.id == selection }) { selection = content.rows.first?.id }
        presented?(content,direct)
      case .failure(let error):
        page = nil
        problem = error.localizedDescription
      }
    }
  }
}
