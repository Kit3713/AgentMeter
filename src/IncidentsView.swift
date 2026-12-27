import SwiftUI

/// Read-only on appearance. Only a deliberate action on the selected live
/// incident can change the local notification ledger.
struct IncidentsView: View {
  private static let worker = DispatchQueue(label: "AgentMeter.incidents", qos: .userInitiated)

  @State private var fleet = false
  @State private var host = ""
  @State private var machines = [String]()
  @State private var severity = ""
  @State private var replay = false
  @State private var when = Date().addingTimeInterval(-3600)
  @State private var selected: String?
  @State private var report: IncidentDisplay?
  @State private var ticket: UUID?
  @State private var error = ""

  private func load(_ change: IncidentDisplay.Row? = nil, reset: Bool = false) {
    let token = UUID()
    ticket = token
    error = ""
    if reset { report = nil; selected = nil }
    let scope = fleet ? (host.isEmpty ? ["--fleet"] : ["--host", host]) : []
    let filter = severity.isEmpty ? [] : ["--severity", severity]
    let anchor = replay ? ["--at", String(stamp(when))] : []
    let args = ["incidents", "--details", "--limit", "200"] + scope + filter + anchor
    let context = EngineContext.active
    Self.worker.async {
      let result = Result { () -> IncidentDisplay in
        let profile = try context ?? EngineContext.fixture()
        return try EngineContext.$active.withValue(profile) {
          if let change, !change.operation.isEmpty, anchor.isEmpty {
            _ = try EngineRouter.query(["incidents", change.operation, change.id] + scope)
          }
          return try IncidentDisplay(EngineRouter.query(args))
        }
      }
      DispatchQueue.main.async {
        guard ticket == token else { return }
        ticket = nil
        switch result {
        case .success(let page):
          report = page
          if scope == ["--fleet"] { machines = page.machines }
          if !page.rows.contains(where: { $0.id == selected }) { selected = page.rows.first?.id }
        case .failure(let fault):
          error = fault.localizedDescription
        }
      }
    }
  }

  private var controls: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        Picker("Scope", selection: $fleet) {
          Text("This Mac").tag(false)
          Text("Fleet").tag(true)
        }.labelsHidden().pickerStyle(.segmented).frame(width: 172)
          .onChange(of: fleet) { _, _ in
            if !host.isEmpty { host = "" } else { load(reset: true) }
          }
        if fleet && !machines.isEmpty {
          Picker("Machine", selection: $host) {
            Text("All machines").tag("")
            ForEach(machines, id: \.self) { Text($0).tag($0) }
          }.labelsHidden().frame(maxWidth: 150)
            .help("Select a host to include synchronized provider history.")
        }
        Picker("Severity", selection: $severity) {
          Text("All severities").tag("")
          Text("Warnings").tag("warning")
          Text("For review").tag("review")
        }.labelsHidden().frame(width: 134)
          .onChange(of: severity) { _, _ in load(reset: true) }
        Toggle("Replay", isOn: $replay)
          .onChange(of: replay) { _, _ in load(reset: true) }
        Spacer()
        if ticket != nil {
          ProgressView().controlSize(.small).accessibilityLabel("Reading incident evidence")
        }
        Button { load() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
          .help("Read cached measurements. Fleet queries never contact peers.")
          .keyboardShortcut("r", modifiers: .command)
      }
      if replay {
        HStack(spacing: 12) {
          DatePicker("Window ending", selection: $when, in: dateAt(1)...Date())
            .onChange(of: when) { _, _ in report = nil; selected = nil; error = "" }
          Button("Replay window") { load() }
          Text("Archived samples only").font(.caption).foregroundStyle(soft)
        }
      }
    }.disabled(ticket != nil)
  }

  private func table(_ page: IncidentDisplay) -> some View {
    Table(page.rows, selection: $selected) {
      TableColumn("State") { item in
        Text(item.badge).foregroundStyle(badge(item)).fontWeight(.medium)
      }.width(88)
      TableColumn("Finding") { item in
        VStack(alignment: .leading, spacing: 2) {
          Text(item.title).fontWeight(.medium)
          Text(item.scope).font(.caption).foregroundStyle(.secondary)
        }.lineLimit(1).padding(.vertical, 4).help(item.title + " · " + item.scope)
      }.width(min: 185, ideal: 300)
      TableColumn("Observed") { item in
        Text(item.observed).monospacedDigit().lineLimit(1).help(item.observed)
      }.width(min: 104, ideal: 135)
      TableColumn("Baseline") { item in
        Text(item.baseline).monospacedDigit().lineLimit(1).help(item.baseline)
      }.width(min: 104, ideal: 135)
    }.accessibilityLabel("Incident findings")
  }

  private func badge(_ item: IncidentDisplay.Row) -> Color {
    if item.state == "recovered" { return accent }
    if item.state == "acknowledged" { return .secondary }
    return item.severity == "warning" ? .orange : .primary
  }

  private func bar(_ name: String, _ value: String, _ fraction: Double, _ color: Color) -> some View {
    HStack {
      Text(name).foregroundStyle(soft).frame(width: 76, alignment: .leading)
      ProgressView(value: fraction).tint(color).accessibilityHidden(true)
      Text(value).monospacedDigit().frame(minWidth: 115, alignment: .trailing)
    }.accessibilityElement(children: .combine)
  }

  private func detail(_ item: IncidentDisplay.Row) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 3) {
          Text(item.title).font(.headline)
          Text(item.scope).foregroundStyle(soft).textSelection(.enabled)
        }
        Spacer()
        if !item.operation.isEmpty {
          Button(item.button) { load(item) }
            .disabled(ticket != nil || !error.isEmpty)
            .help("Change this incident’s local notifications. Monitoring and jobs continue.")
        }
      }
      if let recent = item.currentFraction, let previous = item.previousFraction {
        bar("Observed", item.observed, recent, accent)
        bar("Baseline", item.baseline, previous, palette[3])
      } else {
        Text("Observed · " + item.observed).font(.body.monospacedDigit().weight(.medium))
      }
      Text(item.samples + " · " + item.basis).foregroundStyle(soft).font(.callout)
      Text(item.cause)
      Label(item.action, systemImage: "arrow.right.circle").fontWeight(.medium)
    }.frame(maxWidth: .infinity, alignment: .leading).modifier(Panel())
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      controls
      if !error.isEmpty {
        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
      }
      if let page = report {
        HStack {
          Text(page.heading).font(.headline)
          Spacer()
          Text(page.period).font(.caption.monospacedDigit()).foregroundStyle(soft)
        }
        if page.rows.isEmpty {
          Text(page.empty).frame(maxWidth: .infinity, alignment: .leading).modifier(Panel())
        } else {
          table(page).frame(minHeight: 118, maxHeight: 300)
        }
        ScrollView {
          VStack(alignment: .leading, spacing: 10) {
            if let item = page.rows.first(where: { $0.id == selected }) { detail(item) }
            ForEach(page.gaps, id: \.self) { gap in
              Label(gap, systemImage: "info.circle").foregroundStyle(soft)
            }
            if !page.overhead.isEmpty {
              Text(page.overhead).font(.callout.monospacedDigit()).foregroundStyle(soft)
                .help("Median over available minutes. CPU is a share of this Mac. Dashes indicate stale or absent counters.")
            }
          }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 4)
        }.frame(minHeight: 150)
      } else if replay && ticket == nil && error.isEmpty {
        Text("Choose an end time and replay the previous 15 minutes.").foregroundStyle(soft)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .onAppear { load() }
    .onChange(of: host) { _, _ in load(reset: true) }
    .onDisappear { ticket = nil }
  }
}
