#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI

/// Selecting a machine changes only the report surface. Keep the collector,
/// saved start page, provider profiles and desktop widget on this computer.
struct FleetToolLaunch {
  let host: String
  let area: String
  let page: String
  init(host: String = "", page: DashboardPage) {
    self.host = host
    self.area = page.area.title
    self.page = page.title
  }
}

/// Local, controller-created catalog entries. A remote response can supply
/// numbers and opaque IDs, never the command verb, source or destination.
struct FleetToolChoice: Identifiable {
  let id: String, title: String, permission: String, area: String, page: String
  let summary: String, display: String, access: String
  let expires: Int?
  let arguments: [String], groups: [String], metrics: [String]
  let ranged: Bool
  var available: Bool { !arguments.isEmpty }
  var label: String { (area.isEmpty ? "" : area + " · ") + title }
  init?(_ item: ObjectMap, local: Bool = false) {
    guard let name = item["name"] as? String, !name.isEmpty else { return nil }
    let args = item["arguments"] as? [String] ?? []
    guard local || (!args.isEmpty && args.joined(separator: " ") == name &&
                    args.allSatisfy { !$0.isEmpty && !$0.hasPrefix("-") }) else { return nil }
    id = local ? "local/" + name : name
    title = item["title"] as? String ?? name
    area = item["area"] as? String ?? ""
    page = item["page"] as? String ?? ""
    permission = item["permission"] as? String ?? ""
    summary = item[local ? "reason":"description"] as? String ?? ""
    display = item["displayType"] as? String ?? "table"
    access = item["access"] as? String ?? "unknown"
    expires = item["expiresAt"] as? Int
    arguments = local ? [] : args
    groups = item["groups"] as? [String] ?? []
    metrics = item["metrics"] as? [String] ?? []
    ranged = item["range"] as? Bool == true
  }
}

struct FleetToolSelection: Equatable {
  static let periods = ["1h","6h","24h","7d","30d","90d"]
  var tool: String
  var since = "7d"
  var until: String?
  var group = ""
  var metric = ""
  var month = ""
  var filter: String?
  var filterBy: String?
  var interval: String {
    if let until, let a = Int(since), let b = Int(until) {
      return dateAt(a).formatted(date:.abbreviated,time:.shortened) + " – " +
        dateAt(b - 1).formatted(date:.abbreviated,time:.shortened)
    }
    return since
  }

  func arguments(for choice: FleetToolChoice) -> [String]? {
    guard choice.id == tool, choice.available else { return nil }
    var args = choice.arguments
    if choice.ranged {
      args += ["--since",since]
      if let until { args += ["--until",until] }
      else if !Self.periods.contains(since) { return nil }
    } else if until != nil { return nil }
    if !group.isEmpty {
      guard choice.groups.contains(group) else { return nil }
      args += ["--by",group]
    }
    if !metric.isEmpty {
      guard choice.metrics.contains(metric) else { return nil }
      args += ["--metric",metric]
    }
    if !month.isEmpty {
      guard choice.id == "finance" && month.range(of:#"\A20[0-9]{2}-(0[1-9]|1[0-2])\z"#,options:.regularExpression) != nil
      else { return nil }
      args += ["--month",month]
    }
    if choice.id == "storage writers" {
      args += ["--limit","100"]
      if let filterBy, let filter {
        guard choice.groups.contains(filterBy), FleetToolQuery.validFilter(filter) else { return nil }
        args += ["--filter-by",filterBy,"--filter",filter]
      }
    }
    return args
  }

  /// Rebuild a bounded storage query from the chart's selection. In particular
  /// there is no pass-through of a command, labels, paths or a --source flag.
  static func drill(_ args: [String], snapshot: ObjectMap) -> FleetToolSelection? {
    guard args.first == "storage", let start = snapshot["from"] as? Int, let end = snapshot["until"] as? Int
    else { return nil }
    let writer = args.dropFirst().first == "writers"
    var options = [String:String]()
    var it = args.dropFirst(writer ? 2:1).makeIterator()
    while let option = it.next() {
      if option == "--json" { continue }
      guard ["--since","--until","--by","--filter","--filter-by","--limit"].contains(option),
            options[option] == nil, let value = it.next(), !value.isEmpty, value.utf8.count <= 128,
            !value.hasPrefix("-"), !value.utf8.contains(0) else { return nil }
      options[option] = value
    }
    guard let from = options["--since"].flatMap(Int.init), let until = options["--until"].flatMap(Int.init),
          from >= start, from < until, until <= end,
          (options["--filter"] == nil) == (options["--filter-by"] == nil),
          options["--filter"].map(FleetToolQuery.validFilter) ?? true,
          writer || options.count == 2,
          options["--limit"].map({ $0 == "100" }) ?? true else { return nil }
    return .init(tool:writer ? "storage writers" : "storage", since:String(from), until:String(until),
                 group:options["--by"] ?? "", filter:options["--filter"], filterBy:options["--filter-by"])
  }
}

struct FleetToolReview: Identifiable {
  let id = UUID()
  let host: String, machineID: String, title: String, permission: String
  let query: FleetToolSelection
  let arguments: [String]
  let expiry: Int
  let revision: Int
  let summary: String
}

final class FleetToolModel: ObservableObject {
  typealias Query = ([String]) throws -> ObjectMap
  @Published private(set) var hosts = [ObjectMap]()
  @Published private(set) var host = ""
  @Published private(set) var tools = [FleetToolChoice]()
  @Published private(set) var selection = FleetToolSelection(tool:"")
  @Published private(set) var snapshot: ObjectMap?
  @Published private(set) var message = ""
  @Published private(set) var accessNote = ""
  @Published private(set) var busy = ""
  @Published private(set) var generation = 0
  @Published private(set) var path = [FleetToolSelection]()
  @Published var review: FleetToolReview?
  private(set) var machineID = ""
  private var route = false
  private var nextValidation = 0
  private var validationInFlight = false
  private let work = DispatchQueue(label:"AgentMeter.FleetTools",qos:.userInitiated)
  private let query: Query
  private let launch: FleetToolLaunch

  init(_ launch: FleetToolLaunch, query: @escaping Query = { try EngineRouter.query($0) }) {
    self.launch = launch
    self.query = query
  }

  var chosen: FleetToolChoice? { tools.first { $0.id == selection.tool } }
  var canRead: Bool { !machineID.isEmpty && chosen?.available == true && busy.isEmpty }
  var canContact: Bool { route && canRead && chosen?.access != "blocked" }
  var evidence: ObjectMap? { snapshot?["fleet"] as? ObjectMap }
  var hostTitle: String {
    guard let row = hosts.first(where: { $0["host"] as? String == host }) else { return "Choose a machine" }
    return [host, row["platform"] as? String, row["state"] as? String].compactMap { $0 }.joined(separator:" · ")
  }
  private func clear() {
    generation += 1
    review = nil
    snapshot = nil
    message = ""
    busy = ""
    validationInFlight = false
  }

  private func ask(_ args:[String], status: String, then: @escaping (ObjectMap) -> Void) {
    busy = status
    let ticket = generation, context = EngineContext.active
    work.async { [weak self, query] in
      let result = Result {
        let context = try context ?? EngineContext.fixture()
        return try EngineContext.$active.withValue(context) { try query(args) }
      }
      DispatchQueue.main.async { [weak self] in
        guard let self, ticket == self.generation else { return }
        self.busy = ""
        switch result {
        case .success(let value): then(value)
        case .failure(let error):
          self.message = (error as? EngineFailure)?.message ?? "Report unavailable. Check the selected machine’s access."
        }
      }
    }
  }

  func start() {
    clear()
    let wanted = host.isEmpty ? launch.host : host
    route = false
    machineID = ""
    tools = []
    hosts = []
    path = []
    accessNote = ""
    ask(["manage","list","--json"],status:"Reading cached inventory…") { [weak self] result in
      guard let self else { return }
      self.hosts = (result["rows"] as? [ObjectMap] ?? []).filter { MachineReport.validName($0["host"] as? String ?? "") }
      if !wanted.isEmpty && self.hosts.contains(where: { $0["host"] as? String == wanted }) {
        self.selectHost(wanted)
      } else {
        self.host = ""
        self.message = self.hosts.isEmpty ? "No machines in the local inventory. Open Fleet to connect a reporter." :
          "Choose a machine to read cached reports. Only a confirmed live request contacts a machine."
      }
    }
  }

  func stop() { clear(); machineID = ""; route = false }

  func selectHost(_ name:String) {
    guard let item = hosts.first(where: { $0["host"] as? String == name }) else { return }
    let previous = host == name ? selection : nil
    clear()
    host = name
    route = false
    machineID = ""
    tools = []
    path = []
    accessNote = ""
    ask(["manage","tools",name,"--json"],status:"Checking local permissions…") { [weak self] catalog in
      guard let self else { return }
      self.tools = (catalog["tools"] as? [ObjectMap] ?? []).compactMap { FleetToolChoice($0) } +
        (catalog["unsupported"] as? [ObjectMap] ?? []).compactMap { FleetToolChoice($0,local:true) }
      guard let preferred = self.tools.first(where: { $0.id == previous?.tool }) ??
          self.tools.first(where: { $0.available && $0.area == self.launch.area && $0.page == self.launch.page }) ??
          self.tools.first(where: { $0.available && $0.area == self.launch.area }) ??
          self.tools.first(where: { $0.id == "storage" }) ?? self.tools.first
      else { self.message = "No report catalog is available."; return }
      if let previous, previous.tool == preferred.id { self.selection = previous }
      else { self.selection = Self.initial(preferred.id) }
      guard catalog["host"] as? String == name, catalog["enrolled"] as? Bool == true,
            let identity = catalog["machineID"] as? String, FleetID.valid(identity),
            item["machineID"] as? String == identity else {
        self.accessNote = catalog["reason"] as? String ?? "A verified direct enrollment is required."
        if self.accessNote.isEmpty { self.accessNote = "Check the machine identity and enrollment in Fleet management." }
        return
      }
      self.machineID = identity
      self.route = catalog["controlRoute"] as? Bool == true
      self.accessNote = self.route ? "" : (catalog["reason"] as? String ?? "No fresh direct connection. Cached reads only.")
      self.read()
    }
  }

  static func initial(_ tool:String) -> FleetToolSelection {
    .init(tool:tool,since:tool == "tree" ? "1h" : "7d")
  }

  func select(_ next:FleetToolSelection, drill:Bool = false) {
    guard let choice = tools.first(where: { $0.id == next.tool }),
          !choice.available || next.arguments(for:choice) != nil else { return }
    if drill { path = Array((path + [selection]).suffix(12)) }
    else { path = [] }
    selection = next
    read()
  }
  func goBack() {
    guard let old = path.popLast() else { return }
    selection = old
    read()
  }
  func inspect(_ args:[String]) {
    guard let snapshot, let next = FleetToolSelection.drill(args,snapshot:snapshot), next != selection else { return }
    select(next,drill:true)
  }
  func range(_ value:String) {
    var next = selection
    next.since = value
    next.until = nil
    next.filter = nil
    next.filterBy = nil
    select(next)
  }
  func group(_ value:String) {
    var next = selection
    next.group = value
    select(next,drill:next.until != nil)
  }

  func preview(now:Int = epoch()) {
    guard canContact, let choice = chosen, let args = selection.arguments(for:choice) else { return }
    var scope = [choice.summary]
    if choice.ranged { scope.append("Period · " + selection.interval) }
    if !selection.group.isEmpty { scope.append("Group · " + selection.group) }
    if !selection.metric.isEmpty { scope.append("Metric · " + selection.metric) }
    if !selection.month.isEmpty { scope.append("Month · " + selection.month) }
    if selection.filter != nil { scope.append("Includes the selected private group ID.") }
    review = .init(host:host,machineID:machineID,title:choice.title,permission:choice.permission,
                   query:selection,arguments:args,expiry:now+120,revision:generation,summary:scope.joined(separator:"\n"))
  }

  func confirm(_ item:FleetToolReview, now:Int = epoch()) {
    guard review?.id == item.id, item.revision == generation, item.host == host, item.machineID == machineID,
          selection == item.query, canContact, item.expiry > now else { review = nil; return }
    review = nil
    read(approved:item.arguments)
  }

  private func read(approved:[String]? = nil) {
    clear()
    guard canRead, let choice = chosen, let args = selection.arguments(for:choice) else { return }
    let live = approved != nil
    guard !live || (canContact && args == approved) else { return }
    let source = live ? "live" : "cached"
    let request = ["manage","inspect",host] + args + ["--expected-id",machineID,"--source",source,"--json"]
    ask(request,status:live ? "Reading \(host) over restricted SSH…" : "Reading local cache…") { [weak self] value in
      guard let self else { return }
      let now = epoch()
      guard let meta = value["fleet"] as? ObjectMap, meta["host"] as? String == self.host,
            meta["machineID"] as? String == self.machineID, meta["source"] as? String == source,
            let expiry = meta["expiresAt"] as? Int, expiry > now,
            let stamp = meta["sampledAt"] as? Int, stamp > 0, stamp <= now+10,
            value["tool"] as? String == choice.id else {
        self.message = "Report expired or did not match this machine and tool. Check access and try again."
        return
      }
      var report = value
      if let key = self.selection.filter, let group = self.selection.filterBy {
        report["filterBy"] = group
        report["filter"] = key
      }
      self.snapshot = report
      self.nextValidation = now + 15
    }
  }

  func cached() { guard busy.isEmpty else { return }; read() }
  func tick(now:Int) {
    if let review, review.expiry <= now { self.review = nil }
    guard let expiry = evidence?["expiresAt"] as? Int else { return }
    if now >= expiry { clear(); message = "Report access expired. Check the grant before reading again."; return }
    guard now >= nextValidation, !validationInFlight else { return }
    nextValidation = now + 15
    validationInFlight = true
    let ticket = generation, name = host, context = EngineContext.active
    work.async { [weak self, query] in
      let latest = try? EngineContext.$active.withValue(context ?? EngineContext.fixture()) {
        try query(["manage","tools",name,"--json"])
      }
      DispatchQueue.main.async { [weak self] in
        guard let self, ticket == self.generation else { return }
        self.validationInFlight = false
        let tools = latest?["tools"] as? [ObjectMap] ?? []
        let item = tools.first { $0["name"] as? String == self.selection.tool }
        guard latest?["host"] as? String == name, latest?["enrolled"] as? Bool == true,
              latest?["machineID"] as? String == self.machineID, item?["access"] as? String == "authorized",
              (item?["expiresAt"] as? Int ?? 0) >= expiry else {
          self.clear()
          self.route = false
          self.message = "Report access changed. Refresh the machine list to check permissions."
          return
        }
        self.route = latest?["controlRoute"] as? Bool == true
        self.accessNote = self.route ? "" : latest?["reason"] as? String ?? "Cached reads only."
      }
    }
  }
}

private struct FleetToolTable: View {
  let display: ObjectMap
  var body: some View {
    let rows = display["rows"] as? [ObjectMap] ?? []
    ScrollView {
      VStack(alignment:.leading,spacing:12) {
        Text(display["title"] as? String ?? "Report").font(.title2.weight(.semibold))
        if let subtitle = display["subtitle"] as? String, !subtitle.isEmpty {
          Text(subtitle).foregroundStyle(soft)
        }
        ForEach(display["notes"] as? [String] ?? [], id:\.self) { note in
          Text(note).font(.callout).foregroundStyle(soft)
        }
        if rows.isEmpty {
          ContentUnavailableView("No measurements",systemImage:"chart.bar",
                                 description:Text("This report contains no eligible observations."))
        } else {
          Grid(alignment:.leading,horizontalSpacing:18,verticalSpacing:11) {
            GridRow {
              Text("Measurement")
              Text("Value").gridColumnAlignment(.trailing)
              Text("Evidence").frame(maxWidth:.infinity,alignment:.leading)
            }.foregroundStyle(soft).font(.callout.weight(.semibold))
            ForEach(rows.indices,id:\.self) { index in
              Divider()
              GridRow(alignment:.top) {
                Text(rows[index]["title"] as? String ?? "—").fontWeight(.medium)
                Text(rows[index]["value"] as? String ?? "—").fontWeight(.semibold).monospacedDigit()
                  .foregroundStyle(accent).multilineTextAlignment(.trailing)
                Text(rows[index]["note"] as? String ?? "").foregroundStyle(soft)
                  .frame(maxWidth:.infinity,alignment:.leading)
              }
            }
          }.font(.body)
        }
      }.textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(16)
    }.background(panelSurface,in:RoundedRectangle(cornerRadius:12))
  }
}

struct FleetToolsView: View {
  @StateObject private var model: FleetToolModel
  let leave: (Bool) -> Void
  init(launch:FleetToolLaunch, leave:@escaping (Bool) -> Void) {
    _model = StateObject(wrappedValue:FleetToolModel(launch))
    self.leave = leave
  }

  private var machine: some View {
    HStack(spacing:12) {
      Button("This computer",systemImage:"chevron.left") { leave(false) }
        .keyboardShortcut(.cancelAction)
      Text("Fleet tools").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
      Picker("Machine",selection:Binding(get:{model.host},set:model.selectHost)) {
        if model.host.isEmpty { Text("Choose a machine…").tag("") }
        ForEach(model.hosts.indices,id:\.self) { index in
          let row = model.hosts[index]
          let name = row["host"] as? String ?? ""
          Text([name,row["platform"] as? String,row["state"] as? String].compactMap{$0}.joined(separator:" · "))
            .tag(name)
        }
      }.labelsHidden().frame(maxWidth:310).disabled(model.hosts.isEmpty).help(model.hostTitle)
      Button { model.start() } label: { Image(systemName:"arrow.clockwise") }
        .accessibilityLabel("Refresh cached machine list").help("Refresh the local inventory without contacting a machine.")
      Spacer(minLength:4)
      Button("Fleet access") { leave(true) }.help("Return to Fleet management on this computer.")
    }
  }

  private func selector(_ label:String, values:[String], current:String, change:@escaping (String) -> Void) -> some View {
    Picker(label,selection:Binding(get:{current},set:change)) {
      ForEach(values,id:\.self) { value in Text(value).tag(value) }
    }.frame(maxWidth:190)
  }

  private var reportPicker: some View {
    HStack(spacing:10) {
      if !model.path.isEmpty {
        Button { model.goBack() } label: { Image(systemName:"chevron.backward") }
          .accessibilityLabel("Previous report").help("Return to the previous saved selection.")
      }
      Picker("Report",selection:Binding(get:{model.selection.tool},set:{ model.select(FleetToolModel.initial($0)) })) {
        ForEach(model.tools.filter(\.available)) { choice in Text(choice.label).tag(choice.id) }
        Divider()
        ForEach(model.tools.filter { !$0.available }) { choice in
          Text("Restricted · " + choice.title).tag(choice.id)
        }
      }.labelsHidden().frame(minWidth:160,maxWidth:290)
      if let choice = model.chosen, choice.ranged {
        if model.selection.until != nil {
          Menu(model.selection.interval) {
            ForEach(FleetToolSelection.periods,id:\.self) { value in Button(value) { model.range(value) } }
          }.help("Selected interval. Choose another period to clear the filter.")
        } else {
          selector("Period",values:FleetToolSelection.periods,current:model.selection.since,change:model.range)
        }
      }
      Spacer(minLength:4)
      if model.chosen?.available == true {
        Button("Read cache") { model.cached() }.disabled(!model.canRead)
        Button("Review live read…") { model.preview() }.disabled(!model.canContact)
          .help("Review one read from the selected machine. Requires an expiring grant.")
      }
    }
  }

  private func filters(_ choice:FleetToolChoice) -> some View {
    HStack(spacing:14) {
      if !choice.groups.isEmpty && !(choice.id == "storage writers" && model.snapshot != nil) {
        selector("Group",values:choice.groups,
                 current:model.selection.group.isEmpty ? choice.groups[0] : model.selection.group,
                 change:model.group)
      }
      if !choice.metrics.isEmpty {
        selector("Metric",values:choice.metrics,
                 current:model.selection.metric.isEmpty ? choice.metrics[0] : model.selection.metric) { value in
          var next = model.selection; next.metric = value; model.select(next)
        }
      }
      if choice.id == "finance" {
        Picker("Month",selection:Binding(get:{model.selection.month}, set:{ value in
          var next = model.selection; next.month = value; model.select(next)
        })) {
          Text("Current month").tag("")
          ForEach(0..<24,id:\.self) { index in
            let prior = Calendar(identifier:.gregorian).date(byAdding:.month,value:-index,to:Date()) ?? Date()
            let parts = Calendar(identifier:.gregorian).dateComponents([.year,.month],from:prior)
            Text(prior.formatted(.dateTime.month(.wide).year()))
              .tag(String(format:"%04d-%02d",parts.year ?? 0,parts.month ?? 0))
          }
        }.frame(maxWidth:220)
      }
      Spacer(minLength:4)
      Text(choice.available ? "Requires \(choice.permission) · \(choice.access)" : "Restricted")
        .font(.callout).foregroundStyle(soft)
    }
  }

  private func freshness(_ value:ObjectMap, display:ObjectMap) -> some View {
    TimelineView(.periodic(from:.now,by:5)) { tick in
      let t = value["sampledAt"] as? Int ?? 0
      let expired = (value["expiresAt"] as? Int ?? 0) <= stamp(tick.date)
      let stale = value["stale"] as? Bool == true || stamp(tick.date) - t > 150
      let source = value["source"] as? String == "live" ? "Live read" : "Cache"
      HStack(spacing:10) {
        Label("\(source) · \(model.host)",systemImage:"desktopcomputer")
          .fontWeight(.semibold).foregroundStyle(accent)
        Text(expired ? "Expired" : (stale ? "Stale · " : "") + duration(max(0,stamp(tick.date)-t)) + " ago")
          .foregroundStyle((expired || stale) ? Color.orange : soft)
        if display["partial"] as? Bool == true { Text("Partial coverage").foregroundStyle(.orange) }
        Spacer(minLength:0)
        Text("Access until " + dateAt(value["expiresAt"] as? Int ?? 0).formatted(date:.abbreviated,time:.shortened))
          .foregroundStyle(soft)
      }.font(.callout.monospacedDigit())
        .help("Captured " + dateAt(t).formatted() + " · " + (value["platform"] as? String ?? "") +
              " · AgentMeter " + (value["version"] as? String ?? "—"))
    }
  }

  @ViewBuilder private var content: some View {
    if let report = model.snapshot, let meta = model.evidence {
      let display = report["display"] as? ObjectMap ?? [:]
      freshness(meta,display:display)
      Group {
        switch model.chosen?.display {
        case "storage": StorageView(snapshot:report,onInspect:model.inspect)
        case "writers": StorageWriterView(snapshot:report,onInspect:model.inspect)
        default: FleetToolTable(display:display)
        }
      }.id(model.generation)
    } else if !model.busy.isEmpty {
      ProgressView(model.busy).frame(maxWidth:.infinity,maxHeight:.infinity)
    } else {
      let issue = model.chosen?.available == false ? model.chosen?.summary ?? "" : model.message
      let detail = [issue,model.accessNote.isEmpty ? "" : model.accessNote].filter { !$0.isEmpty }.joined(separator:"\n")
      ContentUnavailableView(model.chosen?.title ?? "Machine reports",
                             systemImage:model.chosen?.available == false ? "lock":"desktopcomputer",
                             description:Text(detail))
    }
  }

  private func confirm(_ item:FleetToolReview) -> some View {
    VStack(alignment:.leading,spacing:14) {
      Text("Read \(item.title) from \(item.host)?").font(.title2.weight(.semibold))
      Text("Installation · " + item.machineID).monospaced().textSelection(.enabled)
      Text(item.summary).fixedSize(horizontal:false,vertical:true)
      Text("This contacts the selected machine over restricted SSH and caches its reply here. The target must grant \(item.permission) access. This request cannot change settings or start a scan.")
        .foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      HStack {
        Spacer()
        Button("Cancel") { model.review = nil }.keyboardShortcut(.cancelAction)
        Button("Read from \(item.host)") { model.confirm(item) }.buttonStyle(.borderedProminent)
      }
    }.padding(22).frame(width:480).background(ink)
  }

  var body: some View {
    VStack(alignment:.leading,spacing:12) {
      machine
      Divider()
      if let choice = model.chosen {
        reportPicker
        filters(choice)
        if choice.available {
          Text(choice.summary).font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
        }
        if !model.accessNote.isEmpty && model.snapshot != nil {
          Text(model.accessNote).font(.callout).foregroundStyle(.orange)
        }
      }
      content.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }.padding(18)
      .onAppear { model.start() }
      .onDisappear { model.stop() }
      .onReceive(Timer.publish(every:1,on:.main,in:.common).autoconnect()) { model.tick(now:stamp($0)) }
      .sheet(item:$model.review,content:confirm)
  }
}
#endif
