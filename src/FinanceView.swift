import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct FinancePreview: Identifiable {
  let id = UUID()
  let arguments: [String]
  let message: String
}

private final class FinanceModel: ObservableObject {
  @Published var panel = ObjectMap()
  @Published var loading = false
  @Published var message = ""
  @Published var preview: FinancePreview?
  @Published var backups: [String]?
  private let queue = DispatchQueue(label: "AgentMeter.Finance", qos: .userInitiated)
  private var work: DispatchWorkItem?
  private var revision = 0
  private var visible = false
  private var filters = [String]()

  func show(_ filters: [String]) {
    visible = true
    self.filters = filters
    refresh()
  }

  func hide() {
    visible = false
    revision += 1
    work?.cancel()
    work = nil
    preview = nil
    backups = nil
  }

  /// A report can scan a full month. Only the latest visible request may update
  /// the controls. An explicitly applied edit always gets to finish.
  private func request(_ arguments: [String], apply: Bool = false,
                       completion: @escaping (ObjectMap) -> Void) {
    guard visible else { return }
    work?.cancel()
    revision += 1
    let ticket = revision
    loading = true
    message = ""
    let context = EngineContext.active
    let pending = DispatchWorkItem { [weak self] in
      let result = Result {
        let profile = try context ?? EngineContext.fixture()
        return try EngineContext.$active.withValue(profile) { try EngineRouter.query(["finance"] + arguments) }
      }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.visible, self.revision == ticket else { return }
        self.work = nil
        self.loading = false
        switch result {
        case .success(let response): completion(response)
        case .failure(let failure):
          if arguments.contains("--panel") { self.panel = [:] }
          self.message = (failure as? EngineFailure)?.message ?? "Finance data unavailable."
        }
      }
    }
    work = apply ? nil : pending
    queue.async(execute: pending)
  }

  func refresh(_ note: String = "") {
    request(filters + ["--panel"]) { [weak self] panel in
      self?.panel = panel
      self?.message = note
    }
  }

  func restore() {
    request(["backups"]) { [weak self] result in
      let names = result["backups"] as? [String] ?? []
      if names.isEmpty { self?.message = "There are no saved finance backups." }
      else { self?.backups = names }
    }
  }

  func review(_ arguments: [String]) {
    request(arguments) { [weak self] result in
      guard result["changed"] as? Bool == true,
            let revision = result["revision"] as? String, let target = result["target"] as? String,
            let before = (result["previous"] as? ObjectMap)?["summary"] as? String,
            let after = (result["proposed"] as? ObjectMap)?["summary"] as? String else {
        self?.message = "No changes to apply."
        return
      }
      let text = "Current\n" + before + "\n\nProposed\n" + after +
        "\n\nAgentMeter will back up and replace " + target + " on this machine."
      self?.preview = FinancePreview(arguments: arguments + ["--apply", "--revision", revision], message: text)
    }
  }

  func apply(_ change: FinancePreview) {
    request(change.arguments, apply: true) { [weak self] result in
      let suffix = result["restart"] as? Bool == true ? " Reopen AgentMeter to use the dated prices." : ""
      self?.refresh("Settings saved. Restore earlier settings from the Finance menu." + suffix)
    }
  }
}

private struct FinanceAdjustment: View {
  @Environment(\.dismiss) var dismiss
  @State private var budget = ""
  @State private var power = ""
  @State private var hardware = ""
  @State private var months = "36"
  @State private var share = "100"
  @State private var remove = false
  @State var start: String
  let preview: ([String]) -> Void

  private func decimal(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Monthly assumptions").font(.title2)
      Text("Enter only the values to change. Blank amounts keep your existing settings.")
        .foregroundStyle(.secondary)
      Form {
        TextField("API budget in USD", text: $budget, prompt: Text("Unchanged")).disabled(remove)
        Toggle("Remove the overall API budget", isOn: $remove)
        TextField("Electricity in USD per kWh", text: $power, prompt: Text("Unchanged"))
        TextField("Hardware purchase in USD", text: $hardware, prompt: Text("Unchanged"))
        if !hardware.isEmpty {
          TextField("Lifetime in months", text: $months)
          TextField("First month", text: $start, prompt: Text("YYYY-MM"))
          TextField("Share for AI (%)", text: $share)
        }
      }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Preview") {
          var args = ["set"]
          if remove || !budget.isEmpty { args += ["--api-budget", remove ? "off" : decimal(budget)] }
          if !power.isEmpty { args += ["--kwh-usd", decimal(power)] }
          if !hardware.isEmpty {
            args += ["--hardware-usd", decimal(hardware), "--months", months, "--from", start, "--share", decimal(share)]
          }
          dismiss()
          preview(args)
        }.disabled(!remove && budget.isEmpty && power.isEmpty && hardware.isEmpty).keyboardShortcut(.defaultAction)
      }
    }.padding(24).frame(width: 460)
  }
}

struct FinanceView: View {
  private let presented: ((ObjectMap) -> Void)?
  @StateObject private var model = FinanceModel()
  @State private var selection: Int
  @State private var group = "provider"
  @State private var month: Int
  @State private var editing = false
  init(group:String = "provider", initialMonth:Int? = nil, initialSection:Int = 0,
       presented: ((ObjectMap) -> Void)? = nil) {
    _group = State(initialValue:group)
    _month = State(initialValue:initialMonth ?? Self.currentMonth)
    _selection = State(initialValue:initialSection)
    self.presented = presented
  }
  private static var currentMonth: Int {
    let date = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: Date())
    return (date.year ?? 1970) * 12 + (date.month ?? 1) - 1
  }
  private static var months: [String] {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = .autoupdatingCurrent
    return calendar.standaloneMonthSymbols
  }
  private var key: String { String(format: "%04d-%02d", month / 12, month % 12 + 1) }
  private var filters: [String] { ["--month", key, "--by", group, "--limit", "100"] }
  private var sections: [ObjectMap] { model.panel["sections"] as? [ObjectMap] ?? [] }
  private var settings: some View {
    Menu("Finance") {
      Button("Set budget and local costs…") { editing = true }
      Divider()
      Button("Import finance settings…") { choose(history: false) }
      Button("Import dated prices…") { choose(history: true) }
      Button("Restore a backup…") { model.restore() }
    }.fixedSize().disabled(model.loading)
  }
  private func choose(history: Bool) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.json]
    panel.prompt = "Preview"
    panel.title = history ? "Select dated price revisions" : "Select finance settings"
    panel.begin { result in
      guard result == .OK, let url = panel.url else { return }
      model.review(["configure", "--file", url.path] + (history ? ["--history"] : []))
    }
  }

  private var controls: some View {
    HStack(spacing: 8) {
      Picker("Month", selection: $month) {
        ForEach(0..<12, id: \.self) { m in
          let index = month / 12 * 12 + m
          Text(Self.months[m]).tag(index).disabled(index > Self.currentMonth)
        }
      }.labelsHidden().frame(width: 118)
      Picker("Year", selection: Binding(get: { month / 12 }, set: { month = min(Self.currentMonth, $0 * 12 + month % 12) })) {
        ForEach((1970...Self.currentMonth / 12).reversed(), id: \.self) { Text(String($0)).tag($0) }
      }.labelsHidden().frame(width: 78)
      Picker("Group by", selection: $group) {
        ForEach(["provider","account","model","project","task","agent","session"], id: \.self) {
          Text($0.capitalized).tag($0)
        }
      }.labelsHidden().frame(width: 112).disabled(selection != 0)
      Spacer(minLength: 0)
      if model.loading { ProgressView().controlSize(.small).accessibilityLabel("Reading finance data") }
      Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
        .disabled(model.loading).help("Refresh finance report").accessibilityLabel("Refresh finance report")
      settings
    }
  }

  @ViewBuilder private func cards(_ summary: [ObjectMap]) -> some View {
    ForEach(summary.indices, id: \.self) { i in
      let card = summary[i]
      Stat(card["title"] as? String ?? "", card["value"] as? String ?? "—",
           card["note"] as? String ?? "", i == 0 ? accent : palette[i % palette.count])
        .frame(minWidth: 150)
    }
  }
  private func reportSection(_ section: ObjectMap) -> some View {
    let rows = section["rows"] as? [ObjectMap] ?? []
    return VStack(alignment: .leading, spacing: 12) {
      Text(section["note"] as? String ?? "").font(.callout).foregroundStyle(.secondary)
      if rows.isEmpty, selection == 0 {
        Text("No records for this month. Choose a different period or check the connected sources.")
      }
      ForEach(rows.indices, id: \.self) { index in
        let row = rows[index]
        DisclosureGroup {
          Text(row["detail"] as? String ?? "").font(.callout).textSelection(.enabled)
            .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
        } label: {
          VStack(alignment: .leading, spacing: 5) {
            HStack {
              Text(row["title"] as? String ?? "").font(.headline).lineLimit(2)
              Spacer()
              Text(row["value"] as? String ?? "—").foregroundStyle(accent).monospacedDigit()
            }
            Text(row["note"] as? String ?? "").font(.caption).foregroundStyle(.secondary)
            if let fraction = row["fraction"] as? Double {
              ProgressView(value: fraction).tint(accent).accessibilityLabel(selection == 0 ? "Share of API estimate" : "Budget use")
            }
          }.padding(.leading, 4)
        }
        if index + 1 < rows.count { Divider() }
      }
    }.frame(maxWidth: .infinity, alignment: .leading).modifier(Panel())
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      controls
      if !model.message.isEmpty { Text(model.message).foregroundStyle(palette[1]) }
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          let tiles = model.panel["cards"] as? [ObjectMap] ?? []
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { cards(tiles) }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 10) { cards(tiles) }
          }
          Text(model.panel["coverage"] as? String ?? "").monospacedDigit()
          if let notice = model.panel["notice"] as? String, !notice.isEmpty {
            Text(notice).foregroundStyle(palette[1]).font(.callout)
          }
          if sections.indices.contains(selection) {
            Picker("Finance detail", selection: $selection) {
              ForEach(sections.indices, id: \.self) { i in Text(sections[i]["title"] as? String ?? "").tag(i) }
            }.pickerStyle(.segmented).labelsHidden()
            reportSection(sections[selection]).id("\(key)-\(group)-\(selection)")
          }
          Text("USD · Estimates, ledger entries, plan fees and local costs can overlap. Review them separately.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
    }
    .onAppear { model.show(filters) }.onDisappear { model.hide() }
    .onReceive(model.$panel) { panel in
      if !panel.isEmpty { presented?(panel) }
    }
    .onChange(of: filters) { _, options in model.show(options) }
    .sheet(isPresented: $editing) { FinanceAdjustment(start: key) { model.review($0) } }
    .sheet(isPresented: Binding(get: { model.backups != nil }, set: { if !$0 { model.backups = nil } })) {
      VStack(alignment: .leading) {
        Text("Preview a backup").font(.headline)
        List(model.backups ?? [], id: \.self) { name in
          Button(name) { model.backups = nil; model.review(["restore", name]) }.buttonStyle(.borderless)
        }
        Button("Cancel") { model.backups = nil }.keyboardShortcut(.cancelAction)
      }.padding().frame(width: 600, height: 300)
    }
    .alert(item: $model.preview) { preview in
      Alert(title: Text("Apply local finance settings?"), message: Text(preview.message),
            primaryButton: .default(Text("Apply")) { model.apply(preview) }, secondaryButton: .cancel())
    }
  }
}
