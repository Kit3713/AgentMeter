import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct FinancePreview: Identifiable {
  let id = UUID()
  let arguments: [String]
  let message: String
}

private struct FinanceInputs:Identifiable {
  let id = UUID()
  let values:ObjectMap
}

/// Input labels and presentation are shared by the local editor and Fleet
/// review. The engine validates amounts and calculates the actual changes.
enum FinanceAmount:String,CaseIterable {
  case api = "api-budget", energy = "kwh-budget", electricity = "electricity-budget"
  case operating = "local-budget", rate = "power-rate"

  var option:String { self == .rate ? "--kwh-usd":"--" + rawValue }
  var key:String {
    switch self {
    case .api: return "apiBudget"
    case .energy: return "monthlyKWhBudget"
    case .electricity: return "electricityBudget"
    case .operating: return "localBudget"
    case .rate: return "usdPerKWh"
    }
  }
  var label:String {
    switch self {
    case .api: return "API budget (USD)"
    case .energy: return "Local AI energy (kWh)"
    case .electricity: return "Electricity budget (USD)"
    case .operating: return "Local operating budget (USD)"
    case .rate: return "Electricity rate (USD/kWh)"
    }
  }
  func current(_ inputs:ObjectMap) -> String? {
    guard let raw = inputs[key] else { return nil }
    if raw is NSNull { return "Off" }
    if self == .energy || self == .rate {
      guard let n = QuotaPolicy.number(raw)?.doubleValue, n >= 0 else { return nil }
      return n.formatted(.number.precision(.significantDigits(1...15)))
    }
    guard let budget = raw as? ObjectMap, let cents = budget["limitCents"] as? Int, cents > 0 else { return nil }
    return (Decimal(cents)/100).formatted(.number.precision(.fractionLength(2)))
  }
  static func decimal(_ raw:String) -> String {
    raw.trimmingCharacters(in:.whitespacesAndNewlines)
      .replacingOccurrences(of:Locale.current.decimalSeparator ?? ".",with:".")
  }
}

struct FinanceAmountDraft {
  var entries = [FinanceAmount:String]()
  var clear = Set<FinanceAmount>()
  var options:[String] {
    FinanceAmount.allCases.flatMap { amount -> [String] in
      let value = clear.contains(amount) ? "off" : FinanceAmount.decimal(entries[amount] ?? "")
      return value.isEmpty ? [] : [amount.option,value]
    }
  }
}

/// The two power readings describe one computer and must always travel
/// together. The remote action uses one removal token for the same pair.
struct FinanceCalibration {
  var idle = ""
  var load = ""
  var remove = false
  private var readings:[String] { [idle,load].map(FinanceAmount.decimal) }
  var changed:Bool { remove || readings.contains(where:{ !$0.isEmpty }) }
  var valid:Bool {
    if remove || !changed { return true }
    let pair = readings.compactMap(FinanceSettings.Local.limit)
    return pair.count == 2 && FinanceSettings.Local.validCalibration(pair[0],pair[1])
  }
  var localArguments:[String] {
    guard changed && valid else { return [] }
    return ["--idle-watts",remove ? "off":readings[0],"--load-watts",remove ? "off":readings[1]]
  }
  var fleetArguments:[String] { changed && valid ? (remove ? ["off"]:readings) : [] }
  static func current(_ input:ObjectMap) -> String? {
    guard let idle = (input["idleWatts"] as? NSNumber)?.doubleValue,
          let load = (input["loadWatts"] as? NSNumber)?.doubleValue,
          FinanceSettings.Local.validCalibration(idle,load) else { return nil }
    let precision = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...6))
    return idle.formatted(precision) + " W idle · " + load.formatted(precision) + " W full CPU"
  }
}

struct FinanceCalibrationFields:View {
  @Binding var draft:FinanceCalibration
  var inputs:ObjectMap? = nil
  var body:some View {
    VStack(alignment:.leading,spacing:7) {
      HStack {
        Text("Power calibration").font(.headline)
        if let inputs {
          Text(verbatim:FinanceCalibration.current(inputs) ?? "Off").font(.caption).foregroundStyle(soft)
        }
        Spacer()
        Toggle("Remove",isOn:$draft.remove)
          .disabled(inputs.map { FinanceCalibration.current($0) == nil } == true)
          .accessibilityLabel("Remove both calibration readings")
      }
      HStack {
        TextField("Idle watts",text:$draft.idle,prompt:Text("Idle"))
        TextField("Full CPU watts",text:$draft.load,prompt:Text("Full CPU"))
      }.textFieldStyle(.roundedBorder).disabled(draft.remove)
      Text(draft.valid
        ? "Use measured computer power at idle and full CPU load, excluding discrete GPU load. Estimates stay separate from recorded request energy."
        : "Enter both readings in watts, with full CPU load higher than idle. Use 0.1 to 100,000 W with up to six decimals.")
        .font(.caption).foregroundStyle(draft.valid ? soft : .orange).fixedSize(horizontal:false,vertical:true)
    }
  }
}

/// Keep displayed plan percentages and their explanations on one observation.
/// An older asynchronous completion cannot revalidate a replaced window.
struct FinancePlanClock {
  private(set) var revision = 0
  private(set) var pending = false
  private(set) var deadline:Int?

  mutating func invalidate() {
    revision += 1
    pending = true
    deadline = nil
  }
  mutating func received(_ panel:ObjectMap,ticket:Int,at now:Int) {
    guard ticket == revision else { return }
    let sections = panel["sections"] as? [ObjectMap] ?? []
    let rows = sections.flatMap { $0["rows"] as? [ObjectMap] ?? [] }
    let windows = rows.flatMap { $0["windows"] as? [ObjectMap] ?? [] }
    deadline = windows.flatMap { [$0["validUntil"] as? Int,$0["reset"] as? Int] }
      .compactMap { $0 }.filter { $0 > now }.min()
    pending = false
  }
}

private final class FinanceModel: ObservableObject {
  @Published var panel = ObjectMap()
  @Published var loading = false
  @Published var message = ""
  @Published var preview: FinancePreview?
  @Published var backups: [String]?
  @Published var adjustment:FinanceInputs?
  @Published private(set) var plans = FinancePlanClock()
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
    adjustment = nil
  }

  /// A report can scan a full month. Only the latest visible request may update
  /// the controls. An explicitly applied edit always gets to finish.
  private func request(_ arguments: [String], apply: Bool = false,refreshingPlans:ObjectMap? = nil,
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
        return try EngineContext.$active.withValue(profile) {
          if let refreshingPlans, let updated = try? FinanceCommand.refreshPlans(refreshingPlans,now:epoch()) {
            return updated
          }
          return try EngineRouter.query(["finance"] + arguments)
        }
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

  func refresh(_ note: String = "",plansOnly:Bool = false) {
    let ticket = plans.revision
    request(filters + ["--panel"],refreshingPlans:plansOnly ? panel:nil) { [weak self] panel in
      self?.panel = panel
      self?.plans.received(panel,ticket:ticket,at:epoch())
      self?.message = note
    }
  }

  func updatePlans(at now:Int,showing:Bool,changed:Bool = false) {
    if changed || plans.deadline.map({ $0 <= now }) == true { plans.invalidate() }
    guard showing, plans.pending, visible, !loading, adjustment == nil, backups == nil, preview == nil,
          !panel.isEmpty, panel["month"] as? String == filters.dropFirst().first else { return }
    refresh(plansOnly:true)
  }

  func restore() {
    request(["backups"]) { [weak self] result in
      let names = result["backups"] as? [String] ?? []
      if names.isEmpty { self?.message = "There are no saved finance backups." }
      else { self?.backups = names }
    }
  }

  func edit() {
    request(["settings"]) { [weak self] values in self?.adjustment = FinanceInputs(values:values) }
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

struct FinanceAdjustment: View {
  @Environment(\.dismiss) var dismiss
  @State private var draft = FinanceAmountDraft()
  @State private var calibration = FinanceCalibration()
  @State private var hardware = ""
  @State private var months = "36"
  @State private var share = "100"
  let inputs:ObjectMap
  @State var start: String
  let preview: ([String]) -> Void

  private func clearing(_ field:FinanceAmount) -> Binding<Bool> {
    Binding(get:{ draft.clear.contains(field) },set:{ value in
      if value { draft.clear.insert(field) } else { draft.clear.remove(field) }
    })
  }
  private func entry(_ field:FinanceAmount) -> Binding<String> {
    Binding(get:{ draft.entries[field] ?? "" },set:{ draft.entries[field] = $0 })
  }
  private var limits:some View {
    Grid(alignment:.leading,horizontalSpacing:16,verticalSpacing:9) {
      GridRow {
        Text("Monthly budgets and rate")
        Text("Current")
        Text("New amount")
        Text("Remove")
      }.font(.caption.weight(.medium)).foregroundStyle(soft)
      ForEach(FinanceAmount.allCases,id:\.self) { field in
        GridRow {
          Text(field.label)
          Text(verbatim:field.current(inputs) ?? "—").monospacedDigit().textSelection(.enabled)
          TextField(field.label,text:entry(field),prompt:Text("Unchanged"))
            .labelsHidden().textFieldStyle(.roundedBorder).frame(width:112).disabled(draft.clear.contains(field))
          Toggle("Remove " + field.label,isOn:clearing(field))
            .labelsHidden().disabled(inputs[field.key] == nil || inputs[field.key] is NSNull)
        }
      }
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Budgets and local costs").font(.title2.bold())
      Text("Leave amounts blank to keep current settings. Local operating costs include electricity and the allocated hardware cost.")
        .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
      limits
      Divider()
      FinanceCalibrationFields(draft:$calibration,inputs:inputs)
      Form {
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
          var args = ["set"] + draft.options + calibration.localArguments
          if !hardware.isEmpty {
            args += ["--hardware-usd", FinanceAmount.decimal(hardware), "--months", months,
                     "--from", start, "--share", FinanceAmount.decimal(share)]
          }
          dismiss()
          preview(args)
        }.disabled(!calibration.valid || (draft.options.isEmpty && !calibration.changed && hardware.isEmpty))
          .keyboardShortcut(.defaultAction)
      }
    }.padding(24).frame(width:560)
  }
}

struct FinanceView: View {
  private let presented: ((ObjectMap) -> Void)?
  private let meter:Meter?
  @StateObject private var model = FinanceModel()
  @State private var selection: Int
  @State private var group = "provider"
  @State private var month: Int
  init(group:String = "provider", initialMonth:Int? = nil, initialSection:Int = 0, meter:Meter? = nil,
       presented: ((ObjectMap) -> Void)? = nil) {
    _group = State(initialValue:group)
    _month = State(initialValue:initialMonth ?? Self.currentMonth)
    _selection = State(initialValue:initialSection)
    self.presented = presented
    self.meter = meter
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
      Button("Set budgets and local costs…") { model.edit() }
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
        if let windows = row["windows"] as? [ObjectMap],
           windows.contains(where:{ $0["pace"] != nil || $0["paceIssue"] != nil }) {
          ReportedPlanPaces(windows:windows,guidance:row["planGuidance"] as? ObjectMap).padding(.leading,18)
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
            HStack {
              Picker("Finance detail", selection: $selection) {
                ForEach(sections.indices, id: \.self) { i in Text(sections[i]["title"] as? String ?? "").tag(i) }
              }.pickerStyle(.segmented).labelsHidden()
              if selection == 1 || selection == 3 {
                Button("Edit budgets…") { model.edit() }.disabled(model.loading)
              }
            }
            if selection == 2 && model.plans.pending {
              ProgressView("Refreshing current allowances…").controlSize(.small)
            } else {
              reportSection(sections[selection]).id("\(key)-\(group)-\(selection)")
            }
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
    .onChange(of:QuotaObservationKey.observations(meter)) { _,_ in
      if month == Self.currentMonth { model.updatePlans(at:epoch(),showing:selection == 2,changed:true) }
    }
    .onChange(of:selection) { _,section in model.updatePlans(at:epoch(),showing:section == 2) }
    .onReceive(Timer.publish(every:1,on:.main,in:.common).autoconnect()) { date in
      if selection == 2 { model.updatePlans(at:stamp(date),showing:true) }
    }
    .sheet(item:$model.adjustment) { entry in
      FinanceAdjustment(inputs:entry.values,start:key) { model.review($0) }
    }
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
