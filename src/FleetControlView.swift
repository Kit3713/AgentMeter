#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI

private final class FleetPanelModel: ObservableObject {
  @Published var summary = ""
  @Published var note = ""
  @Published var sections = [ObjectMap]()
  @Published var message = ""
  @Published var busy = false
  private let queue = DispatchQueue(label:"AgentMeter.FleetControl", qos:.userInitiated)

  func request(_ args: [String], reply: @escaping (ObjectMap) -> Void) {
    guard !busy else { return }
    busy = true
    let current = EngineContext.active
    queue.async { [weak self] in
      let result = Result {
        let context = try current ?? EngineContext.fixture()
        return try EngineContext.$active.withValue(context) {
          try EngineRouter.query(["manage"] + args,payload:["display":true])
        }
      }
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.busy = false
        switch result {
        case .success(let value): reply(value)
        case .failure(let error):
          self.message = (error as? EngineFailure)?.message ?? "Fleet request failed. Check the local audit."
        }
      }
    }
  }

  func reload(then: (() -> Void)? = nil) {
    request(["panel"]) { [weak self] panel in
      self?.summary = panel["summary"] as? String ?? ""
      self?.note = panel["note"] as? String ?? ""
      self?.sections = panel["sections"] as? [ObjectMap] ?? []
      then?()
    }
  }
}

private struct FleetMinuteChart: View {
  let series: ObjectMap
  var body: some View {
    let values = (series["values"] as? [Any] ?? []).map { QuotaPolicy.number($0)?.doubleValue }
    let ceiling = max(100,values.compactMap { $0 }.max() ?? 0)
    let label = series["label"] as? String ?? ""
    let start = series["from"] as? Int ?? 0
    VStack(alignment:.leading,spacing:6) {
      Text(label).font(.callout.monospacedDigit())
        .help(series["tooltip"] as? String ?? "")
      HStack(alignment:.bottom,spacing:2) {
        ForEach(values.indices,id:\.self) { i in
          let value = values[i]
          let height = ChartGeometry.height(value,peak:ceiling,extent:57)
          let text = value.map { String(format:"%.1f%%",$0) } ?? "No reading"
          let time = dateAt(start+i*60).formatted(date:.omitted,time:.shortened)
          Rectangle()
            .fill(height == nil ? Color.secondary : accent)
            .frame(height:1+(height ?? 0))
            .frame(maxHeight:.infinity,alignment:.bottom)
            .contentShape(Rectangle())
            .help(time + "  ·  " + text)
        }
      }.frame(height:58)
    }
    .accessibilityElement(children:.ignore)
    .accessibilityLabel(label)
  }
}

/// An explicitly selected machine stays selected across refreshes. If
/// that installation disappears, no other row may supply its controls.
struct FleetPanelChoice {
  let host:String
  let machineID:String?

  func match(in rows:[ObjectMap]) -> ObjectMap? {
    guard !host.isEmpty else { return nil }
    let matches = rows.filter { $0["id"] as? String == host }
    guard matches.count == 1, let row = matches.first,
          row["machineID"] as? String == machineID else { return nil }
    return row
  }
}

/// Opening this page only reads cached data. Local enrollment and actions
/// against a selected target each require a separate deliberate confirmation.
struct FleetControlView: View {
  var initialHost = ""
  var initialMachineID:String?
  var takeSelection: () -> FleetToolAction? = { nil }
  var onInspect: ((String) -> Void)?
  @StateObject private var model = FleetPanelModel()
  @State private var tab = 0
  @State private var selection = ""
  @State private var machine:FleetPanelChoice?
  @State private var action = 0
  @State private var draft: FleetReview?

  private var section: ObjectMap { model.sections.indices.contains(tab) ? model.sections[tab] : [:] }
  private var rows: [ObjectMap] { section["rows"] as? [ObjectMap] ?? [] }
  private var selected: ObjectMap {
    if tab == 0, let machine { return machine.match(in:rows) ?? [:] }
    if selection.isEmpty {
      if tab == 0 { return rows.first { $0["id"] as? String == "@local" } ?? [:] }
      return rows.first ?? [:]
    }
    return rows.first { $0["id"] as? String == selection } ?? [:]
  }
  private var forms:[ObjectMap] {
    // Existing timer mutations must originate on the inspected timer row.
    (selected["actions"] as? [ObjectMap] ?? []).filter { form in
      guard let args = form["arguments"] as? [String],args.first == "preview",args.count >= 3 else { return true }
      return !FleetToolAction.selectedTimerOperations.contains(args[2])
    }
  }
  private var form: ObjectMap { forms.indices.contains(action) ? forms[action] : [:] }

  private func review() {
    guard let args = form["arguments"] as? [String], let verb = args.first else { return }
    model.message = ""
    if verb == "history" {
      model.request(args) { result in model.message = result["description"] as? String ?? "" }
    } else {
      draft = FleetReview(form:form)
    }
  }

  private func cells(_ items: [String]) -> some View {
    HStack(spacing:10) {
      ForEach(items.indices, id:\.self) { index in
        Text(items[index])
          .lineLimit(1)
          .truncationMode(.middle)
          .frame(maxWidth:.infinity, alignment:.leading)
          .help(items[index])
      }
    }.padding(.horizontal,12).padding(.vertical,8)
  }

  var body: some View {
    VStack(alignment:.leading, spacing:12) {
      HStack {
        Text(model.summary).font(.title3.bold()).foregroundStyle(accent)
        Spacer()
        if model.busy { ProgressView().controlSize(.small) }
        if tab == 0, let onInspect {
          let host = selected["id"] as? String ?? ""
          Button("Tools…",systemImage:"desktopcomputer") { onInspect(host == "@local" ? "" : host) }
            .disabled(model.busy || host.isEmpty)
            .help("Inspect reports for this machine. Opening tools reads only the controller’s cache.")
        }
        Button("Refresh", systemImage:"arrow.clockwise") { model.message = ""; model.reload() }
          .disabled(model.busy)
      }
      Text(model.note).foregroundStyle(.secondary)
      if model.sections.count > 1 {
        Picker("View", selection:$tab) {
          ForEach(model.sections.indices,id:\.self) { i in
            Text(model.sections[i]["title"] as? String ?? "").tag(i)
          }
        }.pickerStyle(.segmented).labelsHidden()
      }
      cells(section["headers"] as? [String] ?? []).font(.caption.bold()).foregroundStyle(.secondary)
      ScrollView {
        LazyVStack(alignment:.leading,spacing:3) {
          ForEach(rows.indices,id:\.self) { index in
            let row = rows[index]
            let id = row["id"] as? String ?? ""
            let active = id == selected["id"] as? String
            Button {
              if tab == 0 { machine = FleetPanelChoice(host:id,machineID:row["machineID"] as? String) }
              else { selection = id }
              action = 0
              model.message = ""
            } label: {
              cells(row["cells"] as? [String] ?? [])
                .background(active ? accent.opacity(0.2) : Color.primary.opacity(index.isMultiple(of:2) ? 0.035 : 0),
                            in:RoundedRectangle(cornerRadius:6))
            }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
          }
        }
      }
      if let timeline = selected["timeline"] as? ObjectMap {
        FleetMinuteChart(series:timeline)
      }
      if tab == 0, let machine, selected.isEmpty, !model.busy {
        Text("\(machine.host) is missing or its installation changed. Choose a machine to review its actions.")
          .foregroundStyle(.orange)
      }
      Text(selected["detail"] as? String ?? (machine != nil && tab == 0 ? "" : section["empty"] as? String ?? "No entries here yet."))
        .font(.callout.monospacedDigit()).textSelection(.enabled)
        .padding(12).frame(maxWidth:.infinity,alignment:.leading)
        .background(Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:9))
      if !forms.isEmpty {
        HStack {
          Picker("Action", selection:$action) {
            ForEach(forms.indices,id:\.self) { i in Text(forms[i]["title"] as? String ?? "").tag(i) }
          }
          Button("Review…") { review() }
        }.disabled(model.busy)
      }
      if !model.message.isEmpty { Text(model.message).font(.callout).textSelection(.enabled) }
    }
    .padding(14)
    .onAppear {
      let request = takeSelection()
      if let request {
        machine = FleetPanelChoice(host:request.host,machineID:request.machineID)
      } else if machine == nil && !initialHost.isEmpty {
        machine = FleetPanelChoice(host:initialHost,machineID:initialMachineID)
      }
      model.reload {
        guard let request else { return }
        guard let form = request.prefill(selected) else {
          model.message = "This selection expired or no longer matches the machine and permissions. Inspect the report again."
          return
        }
        draft = FleetReview(form:form)
      }
    }
    .onChange(of:tab) { _,_ in selection = ""; action = 0; model.message = "" }
    .sheet(item:$draft) { item in
      FleetReviewSheet(model:model,review:item)
    }
  }
}

private struct FleetReview: Identifiable {
  let id = UUID()
  let form: ObjectMap
  var arguments: [String] { form["arguments"] as? [String] ?? [] }
  var fields: [ObjectMap] { form["fields"] as? [ObjectMap] ?? [] }
}

private struct FleetReviewSheet: View {
  @ObservedObject var model: FleetPanelModel
  let review: FleetReview
  @Environment(\.dismiss) private var dismiss
  @State private var input: [String]
  @State private var removeAmount = false
  @State private var calibration = FinanceCalibration()
  @State private var watchdog = WatchdogDraft()
  private var settingTimer:Bool {
    review.arguments.count == 3 && review.arguments.first == "preview" &&
      review.arguments.last == "timer-set" && review.form["metrics"] is [ObjectMap]
  }
  private var calibrating:Bool {
    review.arguments.count == 3 && review.arguments.first == "preview" &&
      review.arguments.last == "power-calibration" && review.fields.count == 2 &&
      review.fields[1]["optional"] as? Bool == true
  }
  private var amount:FinanceAmount? {
    guard review.arguments.count == 3, review.arguments.first == "preview", review.fields.count == 1,
          review.fields[0]["locked"] as? Bool != true else { return nil }
    return FinanceAmount(rawValue:review.arguments[2])
  }
  @State private var prepared: [String]?
  @State private var expires: Int?
  @State private var description: String

  init(model: FleetPanelModel, review: FleetReview) {
    self.model = model
    self.review = review
    _input = State(initialValue:review.fields.map { $0["value"] as? String ?? "" })
    _description = State(initialValue:review.form["effect"] as? String ?? "")
    _prepared = State(initialValue:review.arguments == ["identity"] ? ["identity","--apply"] : nil)
  }

  private func finish(_ result: ObjectMap) {
    model.message = result["description"] as? String ?? "Operation complete."
    dismiss()
    model.reload()
  }

  private func submit() {
    model.message = ""
    if let prepared {
      if let expires, expires <= epoch() {
        self.prepared = nil
        self.expires = nil
        model.message = "The preview expired. Request a new review."
        return
      }
      model.request(prepared,reply:finish)
      return
    }
    var args = review.arguments
    guard let verb = args.first else { return }
    if let target = review.form["expectedTarget"] as? String {
      guard verb=="preview", FleetID.valid(target),
            review.form["selectedUntil"] == nil || (review.form["selectedUntil"] as? Int ?? 0) > epoch() else {
        model.message = "This selection expired. Open a new report before reviewing."
        return
      }
      args += ["--expected-id",target]
    }
    let timer = settingTimer ? watchdog.review(local:false):nil
    if settingTimer {
      guard let timer else { return }
      args += timer.values
    }
    let values = calibrating ? calibration.fleetArguments : input
    for (i,field) in review.fields.enumerated() where !settingTimer {
      let entered = values.indices.contains(i) ? values[i] : ""
      let value = amount == nil ? entered.trimmingCharacters(in:.whitespacesAndNewlines)
        : removeAmount ? "off" : FinanceAmount.decimal(input[i])
      if value.isEmpty && field["optional"] as? Bool == true { continue }
      guard !value.isEmpty, !value.hasPrefix("--"), !value.utf8.contains(0) else {
        model.message = "Check the value for " + (field["label"] as? String ?? "this field")
        return
      }
      if let option = field["flag"] as? String, !option.isEmpty { args.append(option) }
      args.append(value)
    }
    model.request(args) { response in
      if ["sync","status"].contains(verb) { finish(response); return }
      guard let summary = response["description"] as? String, !summary.isEmpty else {
        model.message = "Review unavailable."
        return
      }
      if verb == "preview" || verb == "recover" {
        if let pinned = review.form["expectedTarget"] as? String,
           response["target"] as? String != pinned {
          model.message = "The selected installation changed. Choose a machine and review the action again."
          return
        }
        guard FleetToolAction.matchesPreview(response,form:review.form,input:values) else {
          model.message = "The preview did not match the selected machine and operation. Refresh the report and review again."
          return
        }
        if let timer {
          guard let proposed = timer.proposal, let raw = response["timer"] as? ObjectMap,
                let data = try? JSONSerialization.data(withJSONObject:raw),
                let checked = try? JSONDecoder().decode(FleetTimerEvidence.self,from:data),
                response["operation"] as? String == timer.operation,
                response["required"] as? String == "timer-control",checked.valid(for:proposed) else {
            model.message = "The timer preview changed. Review the rule again."
            return
          }
        }
        guard args.count > 1, let request = response["request"] as? String, !request.isEmpty,
              response["phase"] as? String == "prepared",
              let expiry = response["expires"] as? Int, expiry > epoch() else {
          model.message = "The preview is missing or expired. Request a new review."
          return
        }
        expires = expiry
        prepared = ["apply",args[1],request,"--apply"]
      } else {
        guard let revision = response["revision"] as? String else { return }
        var next = args + ["--expected",revision,"--apply"]
        if verb == "approve-update", let digest = response["manifest"] as? String {
          next += ["--manifest",digest]
        }
        prepared = next
      }
      if verb=="preview", let operation = review.arguments.dropFirst(2).first,
         ["restore-index","restore-finance"].contains(operation),
         let key = input.first, FleetID.valid(key), !summary.contains(key) {
        description = "Selected backup ID · " + key + "\n" + summary
      } else { description = summary }
    }
  }

  private var caution:(label:String,warning:String)? {
    guard review.arguments.first == "preview" else { return nil }
    switch review.arguments.dropFirst(2).first {
    case "health-clear":
      return ("Remove imported readings","Removes imported drive health readings. Requires administrator access and storage-purge permission.")
    case "index-retention":
      return ("Apply retention","A shorter retention period can remove older measurements. Check the affected history and recovery copy. Requires administrator access and archive-control permission.")
    case "restore-index":
      return ("Restore backup","Restoring replaces the selected machine’s archive. Verify the backup and check for newer measurements before applying. Requires administrator access and archive-control permission.")
    case "restore-finance":
      return ("Restore cost data","Restoring replaces cost settings or price history on the selected machine. Verify the backup type, changes and restart instructions. Requires administrator access and finance-restore permission.")
    default: return nil
    }
  }

  private var submitTitle:String {
    if prepared != nil { return caution?.label ?? "Apply" }
    return review.arguments.first == "sync" ? "Synchronize" : "Review"
  }

  var body: some View {
    VStack(alignment:.leading,spacing:16) {
      Text(review.form["title"] as? String ?? "Fleet").font(.title2.bold())
      if let caution {
        Label(caution.warning,systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)
          .fixedSize(horizontal:false,vertical:true)
      }
      if prepared != nil && caution != nil {
        ScrollView {
          Text(description).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            .frame(maxWidth:.infinity,alignment:.leading)
        }.frame(maxHeight:248)
      } else {
        Text(description).lineLimit(nil).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
      }
      if prepared == nil && settingTimer {
        WatchdogFields(draft:$watchdog,local:false,metrics:review.form["metrics"] as? [ObjectMap])
          .disabled(model.busy)
      } else if prepared == nil && calibrating {
        FinanceCalibrationFields(draft:$calibration).disabled(model.busy)
      } else if prepared == nil {
        Grid(alignment:.leading,horizontalSpacing:12,verticalSpacing:10) {
          ForEach(review.fields.indices,id:\.self) { index in
            let field = review.fields[index]
            let label = field["label"] as? String ?? ""
            let choices = field["choices"] as? [String] ?? []
            let labels = field["labels"] as? [String:String] ?? [:]
            GridRow {
              Text(amount?.label ?? label)
              if field["locked"] as? Bool == true { Text(input[index]).monospaced().textSelection(.enabled) }
              else if let amount {
                HStack {
                  TextField(amount.label,text:$input[index],prompt:Text("Amount"))
                    .textFieldStyle(.roundedBorder).disabled(removeAmount)
                  Toggle("Remove",isOn:$removeAmount).accessibilityLabel("Remove " + amount.label)
                }
              }
              else if choices.isEmpty { TextField(label,text:$input[index]).textFieldStyle(.roundedBorder) }
              else {
                Picker(label,selection:$input[index]) {
                  ForEach(choices,id:\.self) { value in Text(labels[value] ?? value).tag(value) }
                }.labelsHidden()
              }
            }
          }
        }
        .disabled(model.busy)
      }
      if !model.message.isEmpty {
        Text(model.message).foregroundStyle(.orange).textSelection(.enabled)
      }
      HStack {
        if model.busy { ProgressView().controlSize(.small) }
        Spacer()
        Button("Cancel",role:.cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(submitTitle) {
          submit()
        }.buttonStyle(.borderedProminent).tint(caution == nil ? accent:Color.red)
          .disabled(prepared == nil && calibrating && calibration.fleetArguments.isEmpty)
          .disabled(prepared == nil && settingTimer && watchdog.review(local:false) == nil)
      }.disabled(model.busy)
    }
    .padding(24)
    .frame(width:500)
    .interactiveDismissDisabled(model.busy)
  }
}
#endif
