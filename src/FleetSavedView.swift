#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI

/// A saved report is a pointer to one local record. Its arguments are for
/// display only. Every read uses open-view with the saved revision and target.
struct FleetSavedRoute: Identifiable, Equatable {
  let id: String, revision: String, host: String, target: String, tool: String, detail: String
  let filterBy: String?, filter: String?
  let liveOnly:Bool
  let wholeSamples:Bool
  let explainsQuota:Bool
  let timerDetails:Bool
  let timerID:String?

  static func valid(_ name:String) -> Bool {
    name.utf8.count <= 48 && name.range(of:#"\A[a-z][a-z0-9_-]{0,47}\z"#,options:.regularExpression) != nil
  }

  static func label(_ key:String,_ raw:String) -> String {
    if key == "--explain" { return "Explain change" }
    let name = key.dropFirst(2).replacingOccurrences(of:"-",with:" ").capitalized
    if raw.isEmpty { return name }
    if ["--at","--since","--until","--compare-since","--compare-until"].contains(key),
       let value = Int(raw) {
      return name + " " + dateAt(value).formatted(date:.abbreviated,time:.shortened)
    }
    let value = FleetID.valid(raw) || FleetToolQuery.validFilter(raw) ? String(raw.prefix(8)) + "…" : raw
    return name + " " + value
  }

  static func describe(_ arguments:[String]) -> String {
    var parts = [String]()
    for (index,key) in arguments.enumerated() where key.hasPrefix("--") {
      let next = index+1 < arguments.count ? arguments[index+1] : ""
      parts.append(label(key,next.hasPrefix("--") ? "" : next))
    }
    return parts.joined(separator:" · ")
  }

  init?(_ row:ObjectMap, host:String, target:String) {
    guard row["state"] as? String == "ready", row["host"] as? String == host,
          row["machineID"] as? String == target, FleetID.valid(target), MachineReport.validName(host),
          let id = row["name"] as? String, Self.valid(id),
          let revision = row["revision"] as? String, FleetID.valid(revision),
          let tool = row["tool"] as? String, let args = row["arguments"] as? [String],
          args.prefix(while:{ !$0.hasPrefix("--") }).joined(separator:" ") == tool else { return nil }
    self.id = id
    self.revision = revision
    self.host = host
    self.target = target
    self.tool = tool
    liveOnly = row["liveOnly"] as? Bool == true || args.contains("--sample") || args.contains("--plan-windows")
    wholeSamples = tool == "storage writers" && args.contains("--whole-samples")
    explainsQuota = tool == "quotas" && args.contains("--explain")
    timerDetails = tool == "timers" && args.contains("--details")
    if tool == "timers", let index = args.firstIndex(of:"--timer") {
      guard args.indices.contains(index+1), FleetID.valid(args[index+1]) else { return nil }
      timerID = args[index+1]
    } else { timerID = nil }
    detail = Self.describe(args)
    let query = row["query"] as? ObjectMap
    filterBy = query?["filterBy"] as? String
    filter = query?["filter"] as? String
  }

  var read: [String] { ["open-view",id,"--revision",revision] }
  var remove: [String] { ["manage","remove-view",id,"--expected-id",target,"--revision",revision] }
  func matches(_ result:ObjectMap) -> Bool {
    result["view"] as? String == id && result["revision"] as? String == revision
  }
}

final class FleetSavedModel: ObservableObject {
  struct Review {
    let name:String, title:String, detail:String, apply:[String]
  }
  let host:String, target:String, tool:String, arguments:[String]
  @Published private(set) var rows = [FleetSavedRoute]()
  @Published private(set) var busy = false
  @Published private(set) var message = ""
  @Published private(set) var review:Review?
  private let query:FleetToolModel.Query
  private let work = DispatchQueue(label:"AgentMeter.SavedViews",qos:.userInitiated)

  init(_ model:FleetToolModel) {
    host = model.host
    target = model.machineID
    tool = model.selection.tool
    query = model.query
    if model.saved == nil, let item = model.chosen {
      arguments = model.selection.arguments(for:item) ?? []
    } else { arguments = [] }
  }

  private func ask(_ args:[String], then:@escaping (ObjectMap) -> Void) {
    guard !busy, FleetID.valid(target), MachineReport.validName(host) else { return }
    busy = true
    message = ""
    let context = EngineContext.active
    work.async { [weak self, query] in
      let result = Result {
        try EngineContext.$active.withValue(context ?? EngineContext.fixture()) { try query(args + ["--json"]) }
      }
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.busy = false
        switch result {
        case .success(let value): then(value)
        case .failure(let error):
          self.message = (error as? EngineFailure)?.message ?? "Could not check local views. Verify this machine's enrollment."
        }
      }
    }
  }

  func load() {
    guard !busy else { return }
    rows = []
    review = nil
    ask(["manage","views","--host",host,"--expected-id",target]) { [weak self] result in
      guard let self else { return }
      self.rows = (result["rows"] as? [ObjectMap] ?? []).compactMap {
        FleetSavedRoute($0,host:self.host,target:self.target)
      }
    }
  }

  func previewSave(_ name:String) {
    guard !busy, review == nil, FleetSavedRoute.valid(name), !arguments.isEmpty else { return }
    let request = ["manage","save-view",name,host] + arguments + ["--expected-id",target]
    ask(request) { [weak self] result in
      guard let self else { return }
      guard result["applied"] as? Bool == false, result["name"] as? String == name,
            result["host"] as? String == self.host, result["machineID"] as? String == self.target,
            result["tool"] as? String == self.tool, let args = result["arguments"] as? [String],
            let pin = result["enrollmentRevision"] as? String, FleetID.valid(pin) else {
        self.message = "The machine or selection changed. Reopen saved views."
        return
      }
      let hint = result["liveOnly"] as? Bool == true ? "Live only. A separate confirmation is required on every read." : ""
      let details = [self.tool.capitalized,FleetSavedRoute.describe(args),hint].filter { !$0.isEmpty }
      self.review = Review(name:name,title:"Save view",detail:details.joined(separator:" · "),
                           apply:request + ["--enrollment-revision",pin,"--apply"])
    }
  }

  func previewRemove(_ row:FleetSavedRoute) {
    guard !busy, review == nil, rows.contains(row) else { return }
    ask(row.remove) { [weak self] result in
      guard let self else { return }
      guard row.revision == result["revision"] as? String, result["name"] as? String == row.id,
            result["applied"] as? Bool == false else {
        self.message = "This saved view changed. Reopen saved views."
        return
      }
      self.review = Review(name:row.id,title:"Remove view",
                           detail:"Removes this shortcut from this computer. Its report history and Fleet permissions stay unchanged.",
                           apply:row.remove + ["--apply"])
    }
  }

  func cancel() { if !busy { review = nil } }
  func apply() {
    guard !busy, let item = review else { return }
    review = nil
    ask(item.apply) { [weak self] result in
      guard let self else { return }
      guard result["name"] as? String == item.name, result["applied"] as? Bool == true else {
        self.message = "Could not verify the change. Check the local views list before retrying."
        return
      }
      self.load()
    }
  }
}

struct FleetSavedView: View {
  @Environment(\.dismiss) private var dismiss
  @StateObject private var model:FleetSavedModel
  @State private var name = ""
  let open:(FleetSavedRoute) -> Void

  init(model:FleetToolModel, open:@escaping (FleetSavedRoute) -> Void) {
    _model = StateObject(wrappedValue:FleetSavedModel(model))
    self.open = open
  }

  private var list: some View {
    ScrollView {
      VStack(alignment:.leading,spacing:10) {
        if model.rows.isEmpty && !model.busy {
          Text("No saved views for this installation.").foregroundStyle(soft)
        }
        ForEach(model.rows) { row in
          HStack(spacing:10) {
            VStack(alignment:.leading,spacing:3) {
              Text(row.id).fontWeight(.semibold)
              Text(row.tool.capitalized + (row.liveOnly ? " · Live only" : "")).font(.callout)
              if !row.detail.isEmpty { Text(row.detail).font(.caption).foregroundStyle(soft) }
            }.frame(maxWidth:.infinity,alignment:.leading)
            Button(row.liveOnly ? "Select view" : "Open cached") { dismiss(); open(row) }
            Button("Remove…") { model.previewRemove(row) }
          }
          Divider()
        }
      }.frame(maxWidth:.infinity,alignment:.leading)
    }.frame(height:212)
  }

  private var editor: some View {
    VStack(alignment:.leading,spacing:8) {
      if !model.arguments.isEmpty {
        HStack {
          TextField("Name for this report",text:$name)
          Button("Review save…") { model.previewSave(name) }.disabled(!FleetSavedRoute.valid(name))
        }
        Text("Start with a lowercase letter. Use up to 48 lowercase letters, digits, hyphens or underscores.")
          .font(.callout).foregroundStyle(soft)
      }
      list
      HStack {
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
    }
  }

  var body: some View {
    VStack(alignment:.leading,spacing:14) {
      HStack {
        Text("Saved views · " + model.host).font(.title2.bold())
        if model.busy { ProgressView().controlSize(.small) }
      }
      Text("Views remember the report and filters on this computer. Opening a view checks the local cache when available. Live reads always require confirmation.")
        .foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      if !model.message.isEmpty { Text(model.message).foregroundStyle(.orange) }
      if let review = model.review {
        Text(review.title + " “" + review.name + "”?").font(.headline)
        Text(review.detail).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
        Text("Installation · " + model.target).font(.callout.monospaced())
        HStack {
          Spacer()
          Button("Cancel") { model.cancel() }.keyboardShortcut(.cancelAction)
          Button(review.title) { model.apply(); name = "" }.buttonStyle(.borderedProminent)
        }
      } else { editor }
    }.disabled(model.busy).padding(22).frame(width:540).background(ink)
      .interactiveDismissDisabled(model.busy).onAppear { model.load() }
  }
}
/// Restrict input to the controller catalog. Opaque IDs can also be picked
/// from the currently displayed report, scoped to the selected installation.
struct FleetFiltersView: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject private var model:FleetToolModel
  @State private var draft:FleetToolSelection
  private let item:FleetToolChoice
  private let generation:Int

  init(model:FleetToolModel, item:FleetToolChoice) {
    self.model = model
    _draft = State(initialValue:model.selection)
    self.item = item
    generation = model.generation
  }

  private func binding(_ key:String) -> Binding<String> {
    Binding(get:{ draft.filters[key] ?? "" }, set:{ value in
      let old = draft.modelComparison
      draft.filters[key] = value.isEmpty ? nil:value
      if old != draft.modelComparison { draft.before = ""; draft.after = "" }
    })
  }

  private func identifiers(_ key:String) -> [String] {
    let display = model.snapshot?["display"] as? ObjectMap
    let rows = display?["rows"] as? [ObjectMap] ?? []
    let ids = rows.compactMap { ($0["filters"] as? [String:String])?[key] }.filter(FleetID.valid)
    return Array(Set(ids)).sorted()
  }

  private func toggle(_ key:String,_ value:String = "") -> Binding<Bool> {
    Binding(get:{draft.filters[key] != nil},set:{draft.filters[key] = $0 ? value:nil})
  }

  private func datePicker(_ key:String, title:String) -> some View {
    let defaultTime = epoch() - (key == "--compare-since" ? 7*86400:0)
    let date = Binding<Date>(get:{ dateAt(draft.filters[key].flatMap(Int.init) ?? defaultTime) },
                             set:{draft.filters[key] = String(stamp($0))})
    return HStack {
      Toggle(title,isOn:toggle(key,String(defaultTime)))
      Spacer()
      DatePicker(title,selection:date,in:...Date(),displayedComponents:[.date,.hourAndMinute])
        .labelsHidden().disabled(draft.filters[key] == nil)
    }
  }

  private var rangeControls:some View {
    let custom = Binding(get:{draft.until != nil},set:{ enabled in
      if enabled {
        let end = epoch()
        draft.since = String(end - 7*86400)
        draft.until = String(end)
        draft.filters.removeValue(forKey:"--at")
      } else {
        draft.since = FleetToolModel.initial(item.id).since
        draft.until = nil
      }
    })
    return VStack(alignment:.leading,spacing:8) {
      Toggle("Custom period",isOn:custom)
      if let until = draft.until {
        let start = Binding(get:{dateAt(Int(draft.since) ?? epoch())},set:{draft.since = String(stamp($0))})
        let end = Binding(get:{dateAt(Int(until) ?? epoch())},set:{draft.until = String(stamp($0))})
        DatePicker("Start",selection:start,in:...Date(),displayedComponents:[.date,.hourAndMinute])
        DatePicker("End",selection:end,in:...Date(),displayedComponents:[.date,.hourAndMinute])
      }
      Divider()
    }.frame(maxWidth:.infinity,alignment:.leading)
  }

  @ViewBuilder private func option(_ key:String) -> some View {
    let title = key == "--explain" ? "Explain change" : key.dropFirst(2).replacingOccurrences(of:"-",with:" ").capitalized
    if item.switches.contains(key) {
      Toggle(item.liveOnly.contains(key) ? title + " · Live read only" : title,isOn:toggle(key))
        .frame(maxWidth:.infinity,alignment:.leading).disabled(item.unavailable[key] != nil)
      if key == "--plan-windows" {
        Text("Show each plan’s 5-hour and 7-day quota readings. Requires costs and insights access.")
          .foregroundStyle(soft).font(.caption)
      }
      if key == "--explain" {
        Text("Compare allowance changes with recorded usage on the reporter. Review a live read to refresh the explanation.")
          .foregroundStyle(soft).font(.caption)
      }
      if key == "--details",item.id == "timers" {
        Text("Include watch rules. This requires both timers and insights access.")
          .foregroundStyle(soft).font(.caption)
      }
      if let reason = item.unavailable[key] { Text(reason).foregroundStyle(soft).font(.caption) }
    } else if key == "--offset", let bounds = item.bounds[key] {
      HStack {
        TextField(title,text:binding(key),prompt:Text("0–" + String(bounds[1])))
          .frame(width:132)
        Spacer()
      }
    } else if item.bounds[key] != nil {
      datePicker(key,title:title)
    } else if key == "--timezone" {
      Picker("Time zone",selection:binding(key)) {
        Text("Machine time zone").tag("")
        Text("UTC").tag("UTC")
        ForEach(TimeZone.knownTimeZoneIdentifiers.filter { $0 != "UTC" },id:\.self) { zone in
          Text(zone).tag(zone)
        }
      }
    } else { field(key) }
  }

  private func field(_ key:String) -> some View {
    let label = key.dropFirst(2).capitalized
    let options = item.filters[key] ?? []
    return HStack {
      Text(label).frame(width:92,alignment:.trailing)
      if options.isEmpty {
        TextField("32-character ID",text:binding(key)).accessibilityLabel(label + " ID")
          .font(.callout.monospaced())
        let ids = identifiers(key)
        if !ids.isEmpty {
          Menu("Pick") {
            ForEach(ids,id:\.self) { id in Button(id) { binding(key).wrappedValue = id } }
          }.frame(width:72).help("Select an ID from the current report.")
        }
      } else {
        Picker(label,selection:binding(key)) {
          Text("Default").tag("")
          ForEach(options,id:\.self) { value in Text(value).tag(value) }
        }.labelsHidden()
      }
    }
  }

  private var controls:some View {
    HStack {
      Button("Clear filters") {
        if draft.modelComparison { draft.before = ""; draft.after = "" }
        draft.filters = [:]
        if draft.until != nil { draft.since = FleetToolModel.initial(item.id).since; draft.until = nil }
      }
      Spacer()
      Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
      Button("Use filters") {
        guard model.generation == generation, draft.filterIssue(item) == nil else { return }
        model.select(draft)
        dismiss()
      }.buttonStyle(.borderedProminent).disabled(draft.filterIssue(item) != nil || model.generation != generation)
    }
  }

  var body: some View {
    VStack(alignment:.leading,spacing:12) {
      Text(item.title + " · " + model.host).font(.title2.bold())
      Text("Leave fields blank to use the defaults. Use only IDs shown in reports for this machine. Changing filters checks the local cache.")
        .font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      if item.filters["--left"] != nil {
        Text("For a comparison, group by model, provider-model or account-model with the default metric. Choose a different group ID for each side.")
          .font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      }
      if item.ranged || !item.bounds.isEmpty {
        Text("Enter dates in this computer’s local time. End times are exclusive.")
          .font(.callout).foregroundStyle(soft)
      }
      ScrollView {
        VStack(spacing:10) {
          if item.ranged { rangeControls }
          ForEach(item.fields,id:\.self) { key in option(key) }
        }.padding(4)
      }.frame(height:min(318,CGFloat(item.fields.count)*36 + (item.ranged ? 134:10)))
      if let issue = draft.filterIssue(item) { Text(issue).font(.callout).foregroundStyle(.orange) }
      controls
    }.padding(20).frame(width:536).background(ink)
      .onChange(of:model.generation) { _,_ in dismiss() }
  }
}
#endif
