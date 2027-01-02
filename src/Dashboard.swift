import SwiftUI

let palette: [Color] = (0..<32).map { i in
  [
    Color(red: 0.27, green: 0.66, blue: 1), Color(red: 1, green: 0.57, blue: 0.37),
    Color(red: 0.18, green: 0.82, blue: 0.69), Color(red: 0.74, green: 0.57, blue: 1), .cyan,
    .yellow, .pink, .mint,
  ][i % 8]
}
final class Store: ObservableObject {
  weak var retentionCollector: Collector?
  weak var exterior:MacGlanceFeed?
  @Published var securityReminders = Set<SecurityDestination>()
  @Published var glanceTimers:DashboardReportScope?
  let inventory = MachineState()
  @Published var machines = DashboardMachines()
  @Published var dashboardVisible = false
  @Published var accessibilityPresented = false
  @Published var diagnosticsDestination = DiagnosticsDestination.overview
  var machineQuery: FleetToolModel.Query?
  let machineQueue = DispatchQueue(label:"AgentMeter.DashboardMachines",qos:.utility)
  var lastMachinePage = DashboardPage.agents
  lazy var prices = PriceEditor()
  @Published var inspector: Store?
  @Published var fleetTools: FleetToolLaunch?
  weak var inlineReport:FleetToolModel?
  weak var reportFind:MachineReportFind?
  var managementTarget = ""
  var managementSelection: FleetToolAction?
  @Published var comparison: Store?
  @Published var compareBase = -1
  @Published var compareMetric = "Total"
  @Published var compareWindow = "Today"
  private var retainsProcesses = true
  func compare(_ section:String, fiveHours:Bool = false) {
    if section == "Overview" { comparison = nil; return }
    let page = comparison ?? Store()
    page.retainsProcesses = false
    page.tab = 0
    page.group = section
    page.data = data
    if fiveHours { page.span = "Last 5 hours"; page.interval = "15m" }
    let needsData = comparison == nil || fiveHours
    comparison = page
    if needsData { page.reload() }
  }
  var pinnedSource: Int?
  func manageSources() {
    guard machines.local else { return }
    setupClaude = settings.bool(forKey:"checkClaude")
    setupCodex = settings.bool(forKey:"checkCodex")
    setupPoll = settings.bool(forKey:"poll")
    draft = ProfileSettings.configured
    note = ""
    setup = true
  }
  func openSource(_ i:Int) {
    guard machines.local else { return }
    guard inspector?.pinnedSource != i else { return }
    let page = Store()
    page.tab = 0
    page.pinnedSource = i
    page.usageScope = "a/" + keys[i]
    page.group = "Models"
    page.data = data
    inspector = page
    page.reload()
  }
  var refreshPlans: (() -> Void)?
  var begin: (() -> Void)?
  @Published var savings: Savings?
  @Published var savingsFailed = false
  @Published var loginMessage = ""
  @Published var loginEnabled = false
  @Published var speedAddress = UserDefaults.standard.string(forKey:SpeedReport.preference) ?? ""
  @Published var setupClaude = UserDefaults.standard.object(forKey:"checkClaude") as? Bool ?? true
  @Published var setupCodex = UserDefaults.standard.object(forKey:"checkCodex") as? Bool ?? true
  @Published var setupPoll = UserDefaults.standard.object(forKey:"poll") as? Bool ?? true
  @Published var treeMode = false
  @Published var detailBirth: UInt64?
  // Only the primary dashboard retains recent process snapshots. No extra disk writes.
  private var processHistory = [Impact]()
  @Published var selectedLoad: Load?
  @Published var selectedImpact: Impact?
  @Published var overlap: SampleUsage?
  @Published var overlapNotice = ""
  private var sampleTicket = 0
  func selectResource(_ sample: Load?) {
    sampleTicket += 1
    let ticket = sampleTicket
    selectedLoad = sample
    selectedImpact = nil
    details = nil
    overlap = nil
    overlapNotice = ""
    guard let sample else { return }
    if span == "Live" {
      selectedImpact = processHistory.last { $0.load.t == sample.t }
    }
    overlapNotice = "Checking indexed activity…"
    historyQueue.async { [weak self] in
      let traffic = try? SampleUsage(sample, db:Archive(resolveSessions:false))
      DispatchQueue.main.async {
        guard let self, ticket == self.sampleTicket else { return }
        self.overlap = traffic
        self.overlapNotice = traffic == nil ? "Usage index unavailable" : ""
      }
    }
  }
  @Published var processSearch = ""
  @Published var processScope = "All"
  var chartMinutes: Int { max(1, settings.integer(forKey:"chartMinutes")) }
  func liveTrend(_ d: ViewData) -> [Load] {
    let cutoff = d.meter.updated - chartMinutes * 60
    return d.trend.filter { $0.t >= cutoff }
  }
  // Hold the display only. The collector, CLI and sidebar keep updating.
  @Published var frozen: ViewData?
  var refreshVisibleReading:(() -> Void)?

  private func recordProcess(_ impact:Impact) {
    guard retainsProcesses, pinnedSource == nil, processHistory.last?.load.t != impact.load.t else { return }
    processHistory.append(impact)
    if processHistory.count > 60 { processHistory.removeFirst() }
  }

  // Retain every sample for inspection, even when the user prefers fewer
  // redraws. Profile changes, monitoring changes and alerts take precedence.
  func displayReading(_ next:ViewData) {
    if let old = data,
       !ViewerAccessibility.redraw(quiet:settings.bool(forKey:ViewerAccessibility.quiet),
                                   previous:old.meter.updated,next:next.meter.updated),
       old.meter.profileKeys == next.meter.profileKeys,
       old.timers?.expired == next.timers?.expired, old.timers?.active == next.timers?.active,
       old.timers?.nextDeadline == next.timers?.nextDeadline, old.timers?.earliestExpired == next.timers?.earliestExpired,
       (old.impact == nil) == (next.impact == nil),
       (old.indexing > 0) == (next.indexing > 0) {
      if let impact = next.impact { recordProcess(impact) }
      return
    }
    data = next
  }

  @Published var data: ViewData? {
    didSet {
      if let impact = data?.impact {
        recordProcess(impact)
      } else {
        processHistory.removeAll()
        if selectedLoad != nil { selectResource(nil) }
        if frozen != nil { frozen = nil }
      }
      inspector?.data = data
      if tab == 3 { comparison?.data = data }
    }
  }
  @Published var compactSidebar = false
  @Published var findRequested = false
  let labSession = LabSession()
  @Published var tab = 2 {
    didSet {
      if !isResourcePage {
        if frozen != nil { frozen = nil }
        if selectedLoad != nil { selectResource(nil) }
      }
    }
  }
  var isResourcePage: Bool { tab == 1 || tab == 5 }
  @Published var order = 0
  @Published var focus: String?
  @Published var filter = ""
  @Published var agentView = UserDefaults.standard.string(forKey:"agentView") ?? "recent" {
    didSet { UserDefaults.standard.set(agentView,forKey:"agentView") }
  }
  @Published var busyFirst = UserDefaults.standard.object(forKey:"busyFirst") as? Bool ?? true {
    didSet { UserDefaults.standard.set(busyFirst,forKey:"busyFirst") }
  }
  @Published var draft = ProfileSettings.configured
  @Published var label = ""
  @Published var sourceKind = 0
  @Published var note = ""
  @Published var setup = !fm.fileExists(atPath: Source.file.path)
  @Published var interval = "Auto"
  @Published var span = "Today" {
    didSet { if span != oldValue { frozen = nil; selectResource(nil) } }
  }
  @Published var from = dateAt(midnight(epoch(), -30))
  @Published var to = Date()
  @Published var usageScope = "*"
  @Published var modelFilter = "*"
  @Published var timeFilter: Range<Int>?
  @Published var narrowed = Period()
  @Published var expandedUsage: String?
  @Published var comparisonModel = ""
  @Published var historyDetail = "Tokens"
  @Published var group = "Providers"
  @Published var value = "Total"
  @Published var sorting = "CPU"
  @Published var grouped = true { didSet { if grouped { provider = "All clients" } } }
  @Published var provider = "All clients"
  @Published var details: Int?
  @Published var period = Period()
  @Published var loading = false
  @Published var settings = UserDefaults.standard
  @Published var message = ""
  var ticket = 0, loadedAt = 0
  var historyQueue = DispatchQueue(label: "history", qos: .utility)
  func reload() {
    guard machines.local, [0, 1, 5].contains(tab) else { return }
    let now = epoch()
    let key = span
    let begin = midnight(stamp(from))
    let end = midnight(stamp(to), 1)
    if tab != 0 && span == "Live" {
      ticket += 1
      loading = false
      period = Period()
      return
    }
    let first =
      key == "Last 5 hours" ? now - now % 60 - 18000 : key == "Custom"
      ? begin
      : (Report.moment(
        key == "7 days"
          ? "7d" : key == "30 days" ? "30d" : key == "All time" ? "all" : key.lowercased(), now)
        ?? midnight(now))
    let last = key == "Last 5 hours" ? now - now % 60 : key == "Custom" ? min(end, now + 1) : now + 1
    let tokens = tab == 0
    let scope = usageScope, model = modelFilter, slice = timeFilter
    let selected = Set(sources.indices.filter { i in
      if let pinnedSource { return pinnedSource == i }
      return scope == "*" || scope == "p/" + Report.family(i) || scope == "a/" + keys[i]
    })
    let step =
      last - first <= 86400 * 2
      ? (["1m": 60, "5m": 300, "15m": 900, "1h": 3600][interval] ?? 3600) : 3600
    ticket += 1
    let id = ticket
    loading = true
    loadedAt = now
    historyQueue.async { [weak self] in
      // Resource history and usage both require the requested bounds.
      // First and last observations cannot stand in for missing edge time.
      var next = Period(window:first..<max(first,last),step:step), subset = Period()
      do {
        let db = try Archive()
        if tokens {
          if let slice { subset.window = slice.clamped(to:first..<max(first,last)) }
          next.scope = scope
          next.model = model
          next.dailyChart = last - first > 172800
          subset.scope = scope
          subset.model = model
          try db.visit(first, last, only:selected) { _, f in
            guard selected.contains(f.source) else { return }
            next.modelNames.insert(f.model)
            guard model == "*" || f.model == model else { return }
            next.add(f)
            if slice?.contains(f.time) == true { subset.add(f) }
          }
        } else {
          next.loads = try db.loads(first, last)
        }
      } catch { next.notice = "Index unavailable. Open Diagnostics to check collection." }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.ticket == id else { return }
        self.period = next
        if slice != nil { self.timeFilter = subset.window }
        self.narrowed = subset
        self.loading = false
      }
    }
  }
  func inspect(_ requested: Range<Int>?) {
    let window = requested.map { raw in period.window.map { raw.clamped(to:$0) } ?? raw }
    timeFilter = window
    narrowed = Period()
    ticket += 1
    guard let window, !window.isEmpty else { loading = false; timeFilter = nil; return }
    let id = ticket, scope = usageScope, model = modelFilter
    let only = pinnedSource.map { Set([$0]) }
    loading = true
    historyQueue.async { [weak self] in
      var subset = Period()
      subset.window = window.clamped(to:0..<(epoch()+1))
      do {
        try Archive().visit(window.lowerBound,window.upperBound,only:only) { _, f in
          if (model == "*" || model == f.model) &&
            (scope == "*" || scope == "p/" + Report.family(f.source) || scope == "a/" + keys[f.source]) {
            subset.add(f)
          }
        }
      } catch { subset.notice = "Could not read the selected interval." }
      DispatchQueue.main.async {
        guard let self, self.ticket == id else { return }
        self.narrowed = subset
        self.loading = false
      }
    }
  }
  var previousReport:FleetToolModel? {
    guard let inlineReport, inlineReport.activeMachine != nil, !inlineReport.path.isEmpty else { return nil }
    return inlineReport
  }
  @MainActor func goBack() {
    if fleetTools != nil { fleetTools = nil }
    else if let previousReport { previousReport.goBack() }
    else { inspector = nil }
  }
  var canFindSession:Bool {
    guard fleetTools == nil else { return false }
    if machines.local { return true }
    guard dashboardVisible, let host = machines.active else { return false }
    return reportFind?.host == host.id && reportFind?.page == page
  }
  func requestSessionSearch() {
    guard canFindSession else { return }
    guard machines.local else { reportFind?.requested = true; return }
    if let inspector, inspector.group == "Live agents" {
      inspector.findRequested = true
      return
    }
    if page != .agents || inspector != nil { navigate(.agents) }
    // The collector's first snapshot may arrive after the menu action.
    // Leave focus pending until the search field is on screen.
    findRequested = true
  }
  func show(_ n: Int) {
    guard let target = DashboardPage(rawValue:n) else { return }
    if target.area == .diagnostics { diagnosticsDestination = target == .incidents ? .incidents : .overview }
    if target.area != .fleet { lastMachinePage = target }
    else { machines.consent = nil }
    fleetTools = nil
    if page != target { reportFind = nil; inlineReport = nil }
    if target != .agents { machines.waitingTarget = nil; machines.timerTarget = nil }
    if findRequested { findRequested = false }
    if tab != n && loading { ticket += 1; loading = false }
    inspector = nil
    comparison = nil
    let wasSystem = tab == 1 || tab == 5
    tab = n
    if n == 1 || n == 5 {
      if !wasSystem { grouped = true; processSearch = ""; processScope = "All"; details = nil }
    }
    if n == 5 { sorting = "Writes" }
    if n == 1 { sorting = "CPU" }
    if (n == 1 || n == 5) && !wasSystem { span = "Live" }
    if n != 0 { timeFilter = nil }
    if n == 0 && span == "Live" { span = "Today" }
    reload()
  }
}
struct Panel: ViewModifier {
  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius:11,style:.continuous)
    content.padding(UserDefaults.standard.bool(forKey:"denseCards") ? 9 : 14)
      .background(panelSurface,in:shape)
      .overlay(shape.strokeBorder(cardOutline).allowsHitTesting(false))
  }
}
struct RingCard: View {
  let i: Int, m: Meter
  let now:Int
  @AppStorage("menuIcon") private var mode = 4
  private var useMark:Bool { mode != 0 && (0...4).contains(sources[i].kind) }
  var body: some View {
    let tight = m.tightest(i,at:now)
    let n = tight?.leftPct
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        if useMark {
          let stale = m.limits.contains { $0.provider == i && m.matchesQuotaBinding($0) }
          QuotaLogo(kind:sources[i].kind,left:n ?? (stale ? -2:-1),size:44)
        } else {
          ZStack {
            Circle().stroke(.white.opacity(0.15), lineWidth: 4)
            Circle().trim(from: 0, to: CGFloat(n ?? 0) / 100).stroke(
              palette[i], style: StrokeStyle(lineWidth: 4, lineCap: .round)
            ).rotationEffect(.degrees(-90))
            Text(ChartGeometry.allowanceLabel(n)).font(.system(size: 12, weight: .bold, design: .rounded))
          }.frame(width: 44, height: 44)
        }
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 4) {
            if !useMark { Brand(index:i) }
            Text(verbatim:providers[i]).font(
              .system(size: 13, weight: .semibold)
            ).lineLimit(1).minimumScaleFactor(0.75)
          }
          Text(m.today[i].total.formatted() + " tokens today").lineLimit(1).minimumScaleFactor(0.7).font(.caption).foregroundStyle(palette[i])
          Text(compact(m.today[i].uncached) + " excl. reads").font(.caption2).foregroundStyle(.secondary)
        }
      }
      if let costs = m.costs, costs.indices.contains(i), costs[i].records > 0 {
        let price = costs[i]
        Text("API est. " + price.label + " · " + price.coverage)
          .font(.caption2.monospacedDigit()).foregroundStyle(soft).lineLimit(1).minimumScaleFactor(0.7)
      }
      if let tight {
        Text(ChartGeometry.allowanceLabel(tight.leftPct) + " left · " + tight.window + " window")
          .font(.caption.bold()).foregroundStyle(tight.lowAllowance ? .orange:palette[i])
      } else {
        Text(!available.contains(i) && m.week[i].total == 0 ? "Check source folder" :
             m.week[i].total == 0 ? "Waiting for usage" : "No current quota")
          .font(.caption).foregroundStyle(.secondary)
      }
      ForEach(QuotaPolicy.windows,id:\.self) { minutes in
        let row = ProviderAllowance(m,provider:i,minutes:minutes,at:now)
        VStack(alignment:.leading,spacing:2) {
          HStack(spacing:5) {
            Text(row.label).foregroundStyle(soft)
            Text(verbatim:row.balance)
            Spacer(minLength:0)
            if let reset = row.reset {
              Text(verbatim:reset).foregroundStyle(soft)
            } else if let plan = row.uncappedPlan {
              Text(verbatim:plan).foregroundStyle(palette[i])
            }
          }.lineLimit(1).minimumScaleFactor(0.74)
          if let left = row.remaining { QuotaBar(kind:sources[i].kind,left:left) }
          if let pace = row.pace {
            if let usual = pace.pattern {
              Text(verbatim:usual.title).foregroundStyle(usual.tint).fixedSize(horizontal:false,vertical:true)
            }
            Text(verbatim:pace.pattern == nil ? "At current pace · " + pace.title : pace.recentTitle).foregroundStyle(pace.tint)
              .fontWeight(.medium).fixedSize(horizontal:false,vertical:true)
          }
        }.font(.caption.monospacedDigit()).help(row.hint)
      }
      if let counts = m.fiveHourTokens, counts.indices.contains(i) {
        Divider()
        HStack {
          Text("Last 5h · tokens").foregroundStyle(.secondary)
          Spacer()
          Text(compact(counts[i].total)).monospacedDigit()
        }.font(.caption).help(counts[i].total.formatted() + " tokens in the last 300 completed minutes, including cache reads.")
      }
    }.frame(maxWidth: .infinity, alignment: .leading).modifier(Panel())
      .help("Remaining quota and time until reset. Gray means no fresh reading. AG = Antigravity.")
  }
}
extension CacheReading {
  init(_ value: Report.Values) {
    self.init(value.counts.cached, known:value.cacheKnown, records:value.requests)
  }
}

struct UsageRow: View {
  var label: String, c: Counts?, color: Color
  var coverage: Report.Values? = nil
  var cache: CacheReading { coverage.map(CacheReading.init) ?? c?.cacheReading ?? CacheReading(0) }
  var body: some View {
    HStack(spacing: 5) {
      Text(label).foregroundStyle(color).frame(maxWidth: .infinity, alignment: .leading).lineLimit(
        1
      ).truncationMode(.middle).help(label)
      cell(c?.fresh, "Input", 99)
      Text(c == nil ? "Cache reads" : cache.label)
        .lineLimit(1).minimumScaleFactor(0.70).frame(width:110,alignment:.trailing)
        .help(c == nil ? "Recorded cache reads" : cache.coverageLabel)
        .foregroundStyle(c == nil ? Color.secondary : Color.primary)
      cell(c?.output, "Output", 93)
      cell(c?.write, "Written¹", 88, coverage?.writesKnown)
      cell(c?.reasoning, "Thinking¹", 86, coverage?.thinkingKnown)
      cell(c?.total, "Total", 116)
    }.font(.system(size: 12, weight: c == nil ? .medium : .regular).monospacedDigit()).padding(
      .vertical, 4)
  }
  func cell(_ n: Int?, _ title: String, _ width: CGFloat, _ known: Int? = nil) -> some View {
    let partial = (known ?? 0) > 0 && (known ?? 0) < (coverage?.requests ?? 0)
    let label = c == nil ? title : (n?.formatted() ?? "—") + (partial ? "*" : "")
    return Text(label).lineLimit(1).minimumScaleFactor(0.70).frame(width: width, alignment: .trailing)
      .help(known.map { "\(label) · \($0) of \(coverage?.requests ?? 0) records reported" } ?? label)
      .foregroundStyle(c == nil ? Color.secondary : Color.primary)
  }
}
struct LiveControls: View {
  @ObservedObject var store: Store
  @FocusState private var searching: Bool
  private let sorts = ["15m excl. reads", "Largest increase", "Last activity", "Today’s total", "15m output", "15m records", "Busy duration"]

  private var search: some View {
    HStack(spacing:7) {
      Image(systemName:"magnifyingglass").font(.system(size:12,weight:.medium)).foregroundStyle(soft)
      TextField("Search sessions",text:$store.filter).textFieldStyle(.plain)
        .focused($searching)
        .accessibilityLabel("Search sessions by title, provider, model, PID, job or subagent")
        .onExitCommand {
          if !store.filter.isEmpty { store.filter = "" } else { searching = false }
        }
        .onChange(of:store.findRequested, initial:true) { _,requested in
          if requested { searching = true; store.findRequested = false }
        }
      if !store.filter.isEmpty {
        Button { store.filter = ""; searching = true } label: { Image(systemName:"xmark.circle.fill") }
          .buttonStyle(.plain).foregroundStyle(soft).accessibilityLabel("Clear search")
      } else if !searching {
        Text("⌘F").font(.caption).foregroundStyle(soft).accessibilityHidden(true)
      }
    }.padding(.horizontal,10).frame(minWidth:160,maxWidth:.infinity,minHeight:29)
      .background(Color.black.opacity(0.16),in:RoundedRectangle(cornerRadius:7))
      .overlay(RoundedRectangle(cornerRadius:7).stroke(searching ? accent : Color.white.opacity(0.13)))
      .help("Search by title, provider, model, PID, job or subagent")
  }

  var body: some View {
    HStack(spacing:12) {
      Picker("Filter sessions",selection:$store.agentView) {
        Text("Active").tag("recent")
        Text("Running").tag("running")
        Text("Waiting").tag("waiting")
        Text("Review").tag("attention")
        Text("All").tag("all")
      }.pickerStyle(.segmented).labelsHidden().fixedSize()
        .help("Active includes busy and recent sessions. Review shows signals that may need attention.")
      Spacer(minLength:0)
      search.frame(maxWidth:310)
      Menu {
        Picker("Sort by",selection:$store.order) {
          ForEach(sorts.indices,id:\.self) { i in Text(sorts[i]).tag(i) }
        }
        Divider()
        Toggle("Busy first",isOn:$store.busyFirst)
      } label: {
        Label("Sort",systemImage:"arrow.up.arrow.down")
      }.fixedSize().help("Sort by \(sorts[store.order])" + (store.busyFirst ? " · Busy first" : ""))
    }.controlSize(.regular)
    if store.agentView == "attention" {
      Text("Recent failures, blocked or limited responses, sharp cache drops and sessions busy for 15 minutes or more. Long runs can be healthy.")
        .font(.caption).foregroundStyle(soft)
    }
  }
}
private struct TerminalJobsView: View {
  let jobs:[TerminalJob], now:Int, partial:Bool
  var body: some View {
    let linked = jobs.filter { !$0.tools.isEmpty }.count
    Text(verbatim:"\(jobs.count) terminal jobs · \(linked) with AI clients" + (partial ? " · partial" : "")).bold()
    Text("Live output targets under Claude. A client can be waiting. Its token records stay with the original provider.")
      .font(.caption).foregroundStyle(soft)
    ForEach(jobs) { job in
      HStack {
        Text(job.label).foregroundStyle(job.tools.isEmpty ? soft : accent)
        Spacer()
        Text(job.id).monospaced()
        Text("PID \(job.pid)").frame(width:100,alignment:.trailing)
        Text(duration(max(0,now-job.start))).frame(width:94,alignment:.trailing)
      }.font(.caption.monospacedDigit())
    }
  }
}

private struct HelperBreakdown: View {
  let agent:Agent, now:Int
  struct Row:Identifiable {
    let id:String
    var tokens=Counts(), cost=APICost(), models=Set<String>()
  }
  final class Table: ObservableObject {
    @Published var rows=[Row]()
    @Published var failed=false
  }
  @StateObject private var table=Table()
  nonisolated private static func read(_ session:String,_ provider:Int,_ now:Int) -> [Row]? {
    var summary=[String:Row]()
    do {
      try Archive().visit(midnight(now),now+1,only:[provider],helpers:true) { _,f in
        guard f.session == session else { return }
        let name=f.helper ?? "Parent / unattributed"
        summary[name,default:Row(id:name)].tokens += f.counts.withCacheObservation()
        summary[name,default:Row(id:name)].cost += f.cost
        summary[name]?.models.insert(f.model)
      }
      return summary.values.sorted { $0.tokens.total == $1.tokens.total ? $0.id<$1.id : $0.tokens.total>$1.tokens.total }
    } catch { return nil }
  }
  var body: some View {
    VStack(alignment:.leading,spacing:5) {
      if table.failed { Text("Helper history unavailable").foregroundStyle(.secondary) }
      if !table.rows.isEmpty {
        Text("Today · included in session totals").bold()
        Grid(alignment:.trailing,horizontalSpacing:14,verticalSpacing:5) {
          GridRow {
            Text("Helper · model").gridColumnAlignment(.leading)
            Text("Total"); Text("Excl. reads"); Text("Cache reads"); Text("Output"); Text("API est.")
          }.foregroundStyle(.secondary)
          ForEach(table.rows) { row in
            GridRow {
              Text(row.id+" · "+row.models.sorted().joined(separator:", ")).lineLimit(2)
              Text(row.tokens.total.formatted()); Text(row.tokens.uncached.formatted())
              Text(row.tokens.cacheReading.label).help(row.tokens.cacheReading.coverageLabel)
              Text(row.tokens.output.formatted())
              Text(row.cost.label).help(row.cost.coverage)
            }
          }
        }.font(.caption.monospacedDigit()).textSelection(.enabled)
        Text("API estimates exclude subscription fees. * Partial reporting or pricing. — Unknown.").font(.caption).foregroundStyle(.secondary)
      }
    }.task(id:"\(agent.id):\(now/30)") {
      let id=agent.id, index=agent.provider, t=now
      let result=await Task.detached(priority:.utility) { Self.read(id,index,t) }.value
      guard !Task.isCancelled else { return }
      table.failed=result==nil
      table.rows=result ?? []
    }
  }
}

struct LiveTable: View {
  @ObservedObject var store: Store
  let d: ViewData
  func sessionTitle(_ a:Agent) -> String {
    let jobs = a.jobs?.count ?? 0
    let prefix = (jobs > 0 ? "\(jobs) jobs · " : "") + (a.children.map { "\($0.count) sub · " } ?? "")
    return prefix + (d.names[a.id] ?? providers[a.provider]) + " · " + a.model + " · " + a.id
  }
  var visibleAgents: [Agent] {
    d.agents.filter { a in
      a.visible(store.agentView,now:d.meter.updated) && a.matches(store.filter,title:d.names[a.id] ?? "")
    }.sorted { a,b in
      if store.busyFirst && a.running != b.running { return a.running }
      let lhs=rank(a), rhs=rank(b)
      if lhs != rhs { return lhs>rhs }
      return a.last == b.last ? a.id<b.id : a.last>b.last
    }
  }
  func rank(_ a: Agent) -> Int {
    let v = d.activity[a.id] ?? Activity()
    switch store.order {
    case 1: return v.delta
    case 2: return a.last
    case 3: return a.counts.total
    case 4: return v.current.counts.output
    case 5: return v.current.requests
    case 6: return a.busySince.map { max(0,d.meter.updated - $0) } ?? -1
    default: return v.current.counts.uncached
    }
  }
  private func header(_ count: Int, trend: Bool, model: Bool) -> some View {
    HStack(spacing:10) {
      Text("Sessions  ·  \(count)").frame(maxWidth:.infinity,alignment:.leading)
      if model { Text("Model").frame(width:166,alignment:.leading) }
      Text("Status").frame(width:84,alignment:.leading)
      if trend {
        Text("Activity").frame(width:85).help("Uncached volume over the last 15 clock minutes, scaled per session")
      }
      heading("15m excl.",width:86,order:0,hint:"Input excluding cache reads, plus output")
      heading("Change",width:78,order:1,hint:"Difference from the previous 15 minutes, excluding cache reads")
      Text("Cache hit").frame(width:71,alignment:.trailing).help("Recorded share of input read from cache in 15 minutes")
      heading("Today",width:90,order:3,hint:"All tokens since local midnight")
    }.font(.system(size:11,weight:.medium)).foregroundStyle(soft)
      .padding(.horizontal,14).frame(height:32)
      .background(panelSurface)
      .overlay(alignment:.bottom) { Divider() }
      .accessibilityAddTraits(.isHeader)
  }

  private func heading(_ title:String,width:CGFloat,order:Int,hint:String) -> some View {
    Button { store.order = order } label: {
      HStack(spacing:4) {
        if store.order == order { Image(systemName:"arrow.down").font(.system(size:9,weight:.bold)) }
        Text(title)
      }.foregroundStyle(store.order == order ? primaryText:soft)
        .frame(width:width,alignment:.trailing).contentShape(Rectangle())
    }.buttonStyle(.plain).help(hint + ". Click to rank highest first.")
      .accessibilityLabel("Rank by " + title).accessibilityAddTraits(store.order == order ? .isSelected:[])
  }

  private func identity(_ agent:Agent, expanded:Bool, model:Bool) -> some View {
    let title = d.names[agent.id]
    let provider = providers[agent.provider]
    let jobs = agent.jobs?.count ?? 0
    let children = agent.children?.count ?? 0
    return HStack(spacing:9) {
      Image(systemName:"chevron.right").font(.system(size:10,weight:.medium))
        .rotationEffect(.degrees(expanded ? 90:0)).foregroundStyle(soft).frame(width:8)
      Brand(index:agent.provider,compact:true)
        .frame(width:29,height:29)
        .background(palette[agent.provider].opacity(0.085),in:RoundedRectangle(cornerRadius:8))
      VStack(alignment:.leading,spacing:3) {
        HStack(spacing:5) {
          Text(title ?? agent.id).font(.system(size:13,weight:.medium)).truncationMode(.middle)
          if jobs > 0 { Label(String(jobs),systemImage:"terminal").help("Terminal jobs") }
          if children > 0 { Label(String(children),systemImage:"arrow.triangle.branch").help("Subagents") }
        }.font(.caption)
        Text(model ? (title == nil ? provider : provider + " · " + agent.id) : provider + " · " + agent.model)
          .font(.system(size:11)).foregroundStyle(soft).truncationMode(.middle)
      }.frame(maxWidth:.infinity,alignment:.leading)
    }
  }

  private func sessionStatus(_ status:String,color:Color,age:Int) -> some View {
    VStack(alignment:.leading,spacing:3) {
      HStack(spacing:6) {
        Circle().fill(color).frame(width:6,height:6)
        Text(status).font(.system(size:12,weight:.medium))
      }.foregroundStyle(color)
      Text(age <= 2 ? "Now" : duration(age) + " ago")
        .font(.system(size:10).monospacedDigit()).foregroundStyle(soft)
    }.frame(width:84,alignment:.leading)
  }

  private func session(_ a:Agent, trend:Bool, model:Bool) -> some View {
    let now = d.meter.updated
    let live = d.activity[a.id] ?? Activity()
    let expanded = store.focus == a.id
    let delta = (live.delta > 0 ? "+" : "") + live.delta.formatted()
    let status = a.activityState(now:now).capitalized
    let stateColor = a.running ? accent : status == "Waiting" ? Color.orange : status == "Recent" ? palette[0] : soft
    return VStack(alignment:.leading,spacing:0) {
      Button { store.focus = expanded ? nil:a.id } label: {
        HStack(spacing:10) {
          identity(a,expanded:expanded,model:model)
          if model {
            Text(a.model).frame(width:166,alignment:.leading).truncationMode(.middle).foregroundStyle(soft)
          }
          sessionStatus(status,color:stateColor,age:now-a.last)
          if trend { SessionTrend(activity:live,now:now,color:stateColor).frame(width:85,height:22) }
          Text(live.current.counts.uncached.formatted()).frame(width:86,alignment:.trailing)
          Text(delta).foregroundStyle(live.delta > 0 ? accent : soft).frame(width:78,alignment:.trailing)
          Text(live.current.cacheLabel).foregroundStyle(soft).frame(width:71,alignment:.trailing)
          Text(a.counts.total.formatted()).frame(width:90,alignment:.trailing)
        }.font(.system(size:12).monospacedDigit()).foregroundStyle(primaryText)
          .lineLimit(1).minimumScaleFactor(0.79)
          .padding(.horizontal,14).frame(height:store.settings.bool(forKey:"denseCards") ? 43:53)
          .contentShape(Rectangle())
      }.buttonStyle(SessionRowStyle(selected:expanded))
        .help(sessionTitle(a))
        .accessibilityLabel(sessionTitle(a))
        .accessibilityValue("\(status), \(live.current.counts.uncached) tokens excluding reads in 15 minutes, change \(delta), cache hit \(live.current.cacheLabel), \(a.counts.total) today")
        .accessibilityHint(expanded ? "Collapse session details" : "Expand session details")
        .accessibilityAddTraits(expanded ? .isSelected:[])
      if let review=a.review, review.flagged {
        HStack(spacing:6) {
          Image(systemName:"exclamationmark.circle")
          Text(review.summary)
          Spacer()
          Text("\(review.reported) reported stops · 15 min")
        }.foregroundStyle(.orange).font(.caption.monospacedDigit()).padding(.horizontal,14).padding(.bottom,7)
      }
      if expanded { details(a,live:live,now:now) }
      Divider().padding(.horizontal,14)
    }
  }

  private func details(_ a:Agent,live:Activity,now:Int) -> some View {
    let counts = live.current.counts
    return VStack(alignment:.leading,spacing:8) {
      Text(a.id + "  ·  " + a.model + "  ·  last 15 minutes").bold()
      AgentDetail(a:a,live:live,now:now)
      if let jobs = a.jobs, !jobs.isEmpty {
        TerminalJobsView(jobs:jobs,now:now,partial:a.jobsPartial == true)
      }
      if sources[a.provider].kind == 1 { HelperBreakdown(agent:a,now:now) }
      if let children = a.children {
        Text("Recent subagents · included in parent totals").bold()
        ForEach(children,id:\.id) { c in
          Text(c.id + " · " + c.model + " · " + duration(now-c.time) + " ago")
        }
      }
      Text("\(live.current.requests) usage records    •    \(counts.fresh.formatted()) input    •    \(CacheReading(live.current).label) cache reads    •    \(counts.output.formatted()) output")
        .help(CacheReading(live.current).coverageLabel)
      Text("Excluding reads, \(counts.uncached.formatted()) vs \(live.previous.counts.uncached.formatted()) in the previous 15 min.")
        .foregroundStyle(soft)
      UsageRow(label:"Today",c:nil,color:.secondary)
      UsageRow(label:"All models",c:a.counts,color:.white)
    }.font(.callout).textSelection(.enabled).padding(14)
      .frame(maxWidth:.infinity,alignment:.leading).background(ink.opacity(0.65))
  }

  private var empty: some View {
    let filtered = !store.filter.isEmpty
    let quiet = !d.agents.isEmpty
    let title = filtered ? "No matching sessions" : store.agentView == "attention" ? "No review signals" :
      store.agentView == "waiting" ? "No sessions waiting" :
      store.agentView == "running" ? "No running sessions" : quiet ? "No active sessions" : "Waiting for usage"
    return VStack(spacing:10) {
      Image(systemName:filtered ? "magnifyingglass" : "waveform.path.ecg").font(.title2).foregroundStyle(soft)
      Text(title).font(.headline)
      if filtered { Button("Clear search") { store.filter = "" } }
      else if quiet && store.agentView != "all" { Button("Show all sessions") { store.agentView = "all" } }
      else if store.pinnedSource == nil { Button("Manage sources…",action:store.manageSources) }
    }.padding(.vertical,28).frame(maxWidth:.infinity)
  }

  var body: some View {
    let agents = visibleAgents
    GeometryReader { bounds in
      let trend = bounds.size.width >= 770
      let model = bounds.size.width >= 995
      ScrollView {
        LazyVStack(spacing:0,pinnedViews:[.sectionHeaders]) {
          Section {
            if agents.isEmpty { empty }
            ForEach(agents) { agent in session(agent,trend:trend,model:model) }
          } header: { header(agents.count,trend:trend,model:model) }
        }
      }
    }
    .background(panelSurface,in:RoundedRectangle(cornerRadius:10))
    .clipShape(RoundedRectangle(cornerRadius:10))
    .overlay(RoundedRectangle(cornerRadius:10).stroke(panelEdge))
  }
}

private struct SessionRowStyle: ButtonStyle {
  let selected: Bool
  func makeBody(configuration:Configuration) -> some View {
    configuration.label.background(configuration.isPressed ? accent.opacity(0.17) : selected ? accent.opacity(0.09) : Color.clear)
  }
}

private struct SessionTrend: View {
  let activity: Activity
  let now: Int
  let color: Color
  var body: some View {
    let bins = (0..<15).map { activity.minutes[now/60-14+$0]?.uncached ?? 0 }
    let peak = bins.max() ?? 0
    Canvas { context,size in
      let slot = size.width / CGFloat(bins.count)
      for (index,value) in bins.enumerated() {
        let height = 1 + (ChartGeometry.height(Double(value),peak:Double(peak),extent:size.height-1) ?? 0)
        let width = min(slot,max(1,slot-2))
        let box = CGRect(x:(CGFloat(index)+0.5)*slot-width/2,y:size.height-height,width:width,height:height)
        context.fill(Path(roundedRect:box,cornerRadius:1.4),with:.color(value > 0 ? color.opacity(0.80):soft.opacity(0.32)))
      }
    }.accessibilityHidden(true)
  }
}

struct Period {
  typealias Usage = Report.Values
  var days = [Int: Usage](), hours = [Int: Usage](), models = [String: Usage](),
      sessions = [String: Usage](), families = [String: Usage](), accounts = [String: Usage]()
  var overall = Usage(), loads = [Load](), notice = "", scope = "*"
  var model = "*", modelNames = Set<String>(), dailyChart = false
  var window: Range<Int>?
  var step = 3600
  var first = Int.max, last = 0
  private var cachedDay = -1, nextDay = -1
  init(window:Range<Int>? = nil,step:Int = 3600) {
    self.window = window
    self.step = step
  }
  mutating func add(_ f: Fact) {
    if f.time < cachedDay || f.time >= nextDay {
      cachedDay = midnight(f.time)
      nextDay = midnight(f.time, 1)
    }
    let bucket = cachedDay + (f.time - cachedDay) / step * step
    let price = f.cost
    hours[bucket, default: Usage()].add(f.counts, at:f.time, price:price)
    days[cachedDay, default: Usage()].add(f.counts, at:f.time, price:price)
    families[Report.family(f.source), default: Usage()].add(f.counts, at:f.time, price:price)
    accounts[providers[f.source], default: Usage()].add(f.counts, at:f.time, price:price)
    models[providers[f.source] + " · " + f.model, default: Usage()].add(f.counts, at:f.time, price:price, profile:true, window:window)
    sessions[f.session, default: Usage()].add(f.counts, at:f.time, price:price)
    overall.add(f.counts, at:f.time, price:price)
    first = min(first, f.time)
    last = max(last, f.time)
  }
}
let ink = Color(red:17/255,green:21/255,blue:28/255)
let panelSurface = Color(red:24/255,green:30/255,blue:38/255)
let panelEdge = Color.white.opacity(0.075)
let cardOutline = Color(red:43/255,green:53/255,blue:65/255)
private let sidebarSurface = Color(red:14/255,green:19/255,blue:26/255)
let primaryText = Color(red:237/255,green:242/255,blue:248/255)
let soft = Color(red:166/255,green:178/255,blue:194/255)
var accent: Color {
  let selected = UserDefaults.standard.integer(forKey:"accentIndex")
  return selected == 0 ? Color(red:85/255,green:215/255,blue:191/255) : Glance.tint(selected)
}

/// Applied to the native control's label. Preserve its normal keyboard
/// activation and accessibility role while giving focus a visible outline.
struct DashboardControlSurface:ViewModifier {
  var selected = false
  var pressed = false
  var raised = false
  var marker = false
  @Environment(\.isFocused) private var focused
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var hovering = false

  func body(content:Content) -> some View {
    let shape = RoundedRectangle(cornerRadius:8,style:.continuous)
    let tint = accent
    let background:Color = pressed ? tint.opacity(0.22) :
      selected ? tint.opacity(hovering ? 0.20:0.14) :
      hovering ? Color.white.opacity(raised ? 0.10:0.06) : raised ? panelSurface : .clear
    let stroke:Color = focused ? tint : selected ? tint.opacity(contrast == .increased ? 0.65:0.25) :
      hovering ? Color.white.opacity(0.18) : raised ? cardOutline : .clear
    content
      .background(background,in:shape)
      .overlay {
        if focused || selected || hovering || raised {
          shape.strokeBorder(stroke,lineWidth:focused ? 2 : 1).allowsHitTesting(false)
        }
      }
      .overlay(alignment:.leading) {
        if selected && marker {
          Capsule().fill(tint).frame(width:3,height:18).padding(.leading,1).allowsHitTesting(false)
        }
      }
      .contentShape(Rectangle())
      .onHover { hovering = $0 }
  }
}

private struct SidebarButtonStyle:ButtonStyle {
  var selected = false
  var marker = false
  func makeBody(configuration:Configuration) -> some View {
    configuration.label.modifier(DashboardControlSurface(selected:selected,pressed:configuration.isPressed,marker:marker))
  }
}

private struct ReadingStatus: View {
  @ObservedObject var store: Store
  @Environment(\.agentMeterQuietUpdates) private var quiet
  func status(_ now: Int, _ data: ViewData) -> (String, Color) {
    if store.frozen != nil { return ("Frozen", palette[3]) }
    let age = now - data.meter.updated
    if age < -10 || age > 90 { return ("Stale", .orange) }
    if store.isResourcePage && data.impact == nil { return ("Monitoring off", soft) }
    if data.indexing > 0 { return ("Indexing", .orange) }
    if store.isResourcePage && store.span == "Live" && data.impact?.load.seconds == 0 {
      return ("Sampling", soft)
    }
    return (quiet ? "Quiet" : "Live", accent)
  }
  var body: some View {
    if let d = store.frozen ?? store.data {
      if quiet, store.frozen == nil, let refresh = store.refreshVisibleReading {
        Button("Refresh display",systemImage:"arrow.clockwise",action:refresh)
          .labelStyle(.iconOnly).help("Show the latest local reading without starting a new collection.")
      }
      if store.isResourcePage && store.span == "Live" && d.impact != nil {
        Button {
          if store.frozen != nil { store.selectResource(nil) }
          store.frozen = store.frozen == nil ? store.data : nil
        } label: {
          Label(store.frozen == nil ? "Freeze" : "Resume",
                systemImage: store.frozen == nil ? "pause.circle" : "play.circle")
        }
        .help("Hold the charts and table for inspection. Background sampling continues.")
      }
      TimelineView(.periodic(from: .now, by: 10)) { clock in
        let state = status(stamp(clock.date), d)
        HStack(spacing:8) {
          HStack(spacing:5) {
            Circle().fill(state.1).frame(width:6,height:6).accessibilityHidden(true)
            Text(state.0).fontWeight(.semibold)
          }.foregroundStyle(state.1)
            .padding(.horizontal,8).padding(.vertical,4)
            .background(state.1.opacity(0.09),in:Capsule())
            .overlay(Capsule().strokeBorder(state.1.opacity(0.22)).allowsHitTesting(false))
          Text(dateAt(d.meter.updated), format: .dateTime.hour().minute().second())
            .monospacedDigit().foregroundStyle(soft)
        }.font(.callout).lineLimit(1).accessibilityElement(children:.combine)
      }
    }
  }
}
private struct Sidebar: View {
  @ObservedObject var store: Store
  let compactMode: Bool
  let canExpand: Bool
  @AppStorage("desktopPanel") private var desktopPanel = false
  @AppStorage("menuIcon") private var menuMode = 4

  private var brand: some View {
    HStack(spacing:10) {
      Image(nsImage:NSApplication.shared.applicationIconImage).resizable().interpolation(.high).scaledToFit()
        .frame(width:36,height:36).accessibilityHidden(true)
      if !compactMode {
        Text("AgentMeter").font(.system(size:17,weight:.semibold)).tracking(-0.35).foregroundStyle(primaryText)
        Spacer(minLength:0)
      }
    }
    .frame(maxWidth:.infinity,alignment:compactMode ? .center : .leading)
    .padding(.horizontal,compactMode ? 0:6)
    .frame(height:40)
  }

  private func nav(_ area: DashboardArea) -> some View {
    let selected = store.inspector == nil && store.page.area == area
    let shortcut = DashboardArea.primary.firstIndex(of:area).map { "   ⌘\($0 + 1)" } ?? "   ⌘,"
    let alerts = area == .activity ? store.timerAlerts(at:epoch(),fleet:false) : 0
    let security = area == .security && store.securityReminders.contains { $0.matches(store.machines.selected) }
    let fleet = area == .fleet && store.securityReminders.contains { !$0.local }
    let warning = alerts > 0 || security || fleet || (store.machines.local && area == .diagnostics &&
      store.data?.resourceFindings.contains { $0.severity == "warning" } == true)
    let detail = alerts == 1 ? ", 1 expired timer" : alerts > 1 ? ", \(alerts) expired timers" : warning ? ", warning":""
    return Button { store.navigate(area.pages[0]) } label: {
      HStack(spacing:11) {
        Image(systemName:area.symbol).font(.system(size:15,weight:selected ? .semibold:.medium)).frame(width:20)
          .overlay(alignment:.topTrailing) {
            if compactMode && warning {
              Image(systemName:"exclamationmark.circle.fill").font(.system(size:10,weight:.bold))
                .foregroundStyle(.orange).background(sidebarSurface,in:Circle()).offset(x:6,y:-5)
            }
          }
          .accessibilityHidden(true)
        if !compactMode {
          Text(area.title).font(.system(size:13,weight:selected ? .semibold:.medium))
          Spacer(minLength:4)
          if warning {
            Image(systemName:alerts > 0 ? "timer" : "exclamationmark.triangle.fill")
              .font(.system(size:12,weight:.semibold)).foregroundStyle(.orange)
            if alerts > 0 { Text(String(alerts)).font(.caption.monospacedDigit()).foregroundStyle(.orange) }
          }
        }
      }
      .padding(.horizontal,compactMode ? 0:12).frame(maxWidth:.infinity,minHeight:35)
      .foregroundStyle(selected ? accent : primaryText.opacity(0.90))
    }.buttonStyle(SidebarButtonStyle(selected:selected,marker:true))
      .accessibilityLabel(area.title + detail)
      .accessibilityAddTraits(selected ? .isSelected:[])
      .help(area.title + detail + shortcut)
  }

  @ViewBuilder private func providerDetail(_ i:Int, _ meter:Meter) -> some View {
    VStack(alignment:.leading,spacing:3) {
      Text(providers[i]).font(.system(size:12,weight:.medium)).lineLimit(1).truncationMode(.tail)
      Text(compact(meter.today[i].total) + " tokens")
        .font(.system(size:11).monospacedDigit()).foregroundStyle(soft).lineLimit(1)
    }
    Spacer(minLength:0)
    if let left = meter.tightest(i,at:epoch()) {
      VStack(alignment:.trailing,spacing:3) {
        Text(ChartGeometry.allowanceLabel(left.leftPct)).font(.system(size:12,weight:.medium).monospacedDigit())
          .foregroundStyle(left.leftPct <= 10 ? Color.orange : primaryText)
        Text(left.window + " window").font(.system(size:10)).foregroundStyle(soft)
      }
    }
  }

  private func provider(_ i: Int, _ meter: Meter) -> some View {
    let selected = store.inspector?.pinnedSource == i
    return Button { store.openSource(i) } label: {
      HStack(spacing:8) {
        if menuMode != 0,(0...4).contains(sources[i].kind) {
          let balance = meter.tightest(i,at:epoch())?.leftPct
          let stale = meter.limits.contains { $0.provider == i && meter.matchesQuotaBinding($0) }
          QuotaLogo(kind:sources[i].kind,left:balance ?? (stale ? -2:-1),size:20).frame(width:21)
        } else {
          Brand(index:i,compact:true).frame(width:21)
        }
        if !compactMode { providerDetail(i,meter) }
      }
      .padding(.horizontal,compactMode ? 0:10).frame(maxWidth:.infinity,minHeight:compactMode ? 28:43)
    }.buttonStyle(SidebarButtonStyle(selected:selected,marker:!compactMode)).help(meter.providerPreview(i))
      .accessibilityLabel("Inspect " + providers[i]).accessibilityValue(meter.providerPreview(i))
      .accessibilityAddTraits(selected ? .isSelected:[])
  }

  private var sourcesList: some View {
    VStack(spacing:5) {
      HStack {
        if !compactMode {
          Text("Providers today").font(.system(size:11,weight:.semibold)).foregroundStyle(soft)
            .accessibilityAddTraits(.isHeader)
          Spacer()
        }
        Button(action:store.manageSources) {
          Image(systemName:"plus").font(.system(size:12,weight:.semibold)).frame(width:26,height:24)
            .foregroundStyle(primaryText)
        }.buttonStyle(SidebarButtonStyle()).help("Manage providers and accounts").accessibilityLabel("Manage providers and accounts")
      }.padding(.horizontal,compactMode ? 0:10)
      if let meter = store.data?.meter {
        let ids = meter.visible
        if ids.isEmpty && !compactMode {
          Button("Connect a source…",action:store.manageSources)
            .buttonStyle(.plain).foregroundStyle(accent).frame(maxWidth:.infinity,alignment:.leading)
            .padding(.horizontal,10).padding(.top,6)
        }
        if compactMode {
          LazyVGrid(columns:[GridItem(.flexible(),spacing:1),GridItem(.flexible())],spacing:4) {
            ForEach(ids,id:\.self) { i in provider(i,meter) }
          }
        } else {
          ForEach(ids,id:\.self) { i in provider(i,meter) }
        }
      }
    }
  }

  private var panelLabel: some View {
    HStack(spacing:11) {
      Image(systemName:"rectangle.on.rectangle").frame(width:20)
      if !compactMode {
        Text("Desktop panel").font(.system(size:13,weight:.medium))
        Spacer()
        Image(systemName:desktopPanel ? "checkmark.circle.fill":"circle")
          .foregroundStyle(desktopPanel ? accent:soft.opacity(0.55))
      }
    }.frame(maxWidth:.infinity,minHeight:32).padding(.horizontal,compactMode ? 0:12)
      .contentShape(Rectangle()).foregroundStyle(desktopPanel ? accent : primaryText.opacity(0.86))
  }

  private var controls: some View {
    VStack(spacing:2) {
      if store.showingLocalPage {
        Button { desktopPanel.toggle() } label: { panelLabel }
          .buttonStyle(SidebarButtonStyle()).help(desktopPanel ? "Hide the desktop panel" : "Show the desktop panel")
          .accessibilityLabel("Desktop panel").accessibilityValue(desktopPanel ? "Shown" : "Hidden")
      }
      nav(.settings)
    }
  }

  var body: some View {
    VStack(spacing:10) {
      brand
      DashboardMachineMenu(store:store,compact:compactMode)
      ScrollViewReader { scroll in
        ScrollView {
          VStack(spacing:10) {
            VStack(spacing:3) {
              ForEach(DashboardArea.primary) { area in nav(area).id(area) }
            }
            Divider().padding(.horizontal,6)
            if store.showingLocalPage { sourcesList }
            else if !compactMode { DashboardMachineInfo(store:store) }
          }
        }.scrollIndicators(compactMode ? .hidden:.automatic)
        .onChange(of:store.page.area) { _,area in
          if area != .settings { scroll.scrollTo(area) }
        }
      }
      if store.showingLocalPage, let d = store.data, d.indexing > 0 {
        ProgressView(value:Double(d.scanned),total:Double(max(1,d.indexing+d.scanned)))
          .accessibilityLabel("Indexing usage files")
        if !compactMode {
          Text("Indexing · \(d.indexing) files left").font(.caption).foregroundStyle(soft)
        }
      }
      Divider().padding(.horizontal,6)
      controls
      if canExpand {
        Button { store.compactSidebar.toggle() } label: {
          HStack(spacing:11) {
            Image(systemName:"sidebar.left").frame(width:20)
            if !compactMode { Text("Collapse sidebar"); Spacer() }
          }.font(.callout).foregroundStyle(soft).frame(maxWidth:.infinity,minHeight:28)
            .padding(.horizontal,compactMode ? 0:12).contentShape(Rectangle())
        }.buttonStyle(SidebarButtonStyle()).help(compactMode ? "Expand sidebar" : "Collapse sidebar")
          .accessibilityLabel(compactMode ? "Expand sidebar" : "Collapse sidebar")
      }
    }.padding(.vertical,14).padding(.horizontal,compactMode ? 7:12)
      .frame(width:compactMode ? 66:218).background(sidebarSurface)
  }
}

struct DashboardSectionHeading:View {
  @ObservedObject var store: Store
  var body:some View {
    let area = store.page.area
    return HStack(spacing:14) {
      Text(area.title).font(.system(size:23,weight:.semibold)).tracking(-0.45).foregroundStyle(primaryText)
        .lineLimit(1).fixedSize(horizontal:true,vertical:false).accessibilityAddTraits(.isHeader)
      if area == .diagnostics {
        DiagnosticsDestinationPicker(store:store)
      } else if area.pages.count > 1 {
        Picker(area.title + " section",selection:Binding(get:{ store.page },set:store.navigate)) {
          ForEach(area.pages) { page in Text(page.title).tag(page) }
        }.pickerStyle(.segmented).labelsHidden().fixedSize()
      }
    }
  }
}

struct Dashboard: View {
  @ObservedObject var store: Store

  private var header: some View {
    HStack(spacing:14) {
      DashboardSectionHeading(store:store)
      Spacer(minLength:4)
      if store.page == .settings && (!store.showingLocalPage || store.data == nil) {
        Button("Accessibility…",systemImage:"accessibility") { store.accessibilityPresented = true }
          .help("Adjust this display for all computers you view.")
      }
      if store.page.area == .activity || store.page.area == .fleet {
        DayHistoryButton(store:store)
        WatchdogButton(store:store)
      }
      if store.showingLocalPage && (store.page == .history || store.isResourcePage) {
        if store.loading { ProgressView().controlSize(.small) }
        PeriodPicker(store:store)
      }
      if store.showingLocalPage {
        if ![.diagnostics,.security].contains(store.page.area) { ReadingStatus(store:store) }
      }
      else if store.page.area != .fleet { DashboardMachineHeading(store:store) }
    }.frame(minHeight:35)
  }

  @ViewBuilder private func content(compact:Bool) -> some View {
    if store.showingLocalPage, let page = store.inspector, let i = page.pinnedSource, let d = store.data {
      ProviderView(page:page,i:i,d:d,compactHeight:compact) { store.inspector = nil }.id(i)
    } else {
      if !store.managedStorageHeader { header }
      if store.showingLocalPage && (store.page == .history || store.isResourcePage) { PeriodDates(store:store) }
      if store.page.area == .fleet {
        DashboardFleetView(store:store)
      } else if let target = DeveloperCheckTarget(store) {
        DiagnosticsWorkspace(store:store,target:target).id(target)
      } else if !store.machines.local {
        DashboardRemotePage(store:store)
      } else if let data = store.data {
        OperationsView(store:store,data:data)
      } else {
        ProgressView("Opening local index…").frame(maxWidth:.infinity,maxHeight:.infinity)
      }
    }
  }

  var body: some View {
    GeometryReader { frame in
      let canExpand = frame.size.width >= 1048
      let rail = !canExpand || store.compactSidebar
      if let launch = store.fleetTools {
        FleetToolsView(launch:launch,query:store.machineQuery) { management, host, selection in
          store.managementSelection = selection
          if management || store.page == .management { store.managementTarget = host }
          store.fleetTools = nil
          if management { store.navigate(.management) }
        }
      } else {
        HStack(spacing:0) {
          Sidebar(store:store,compactMode:rail,canExpand:canExpand)
          Rectangle().fill(panelEdge).frame(width:1)
          VStack(alignment:.leading,spacing:frame.size.height < 710 ? 10:14) {
            content(compact:frame.size.height < 710)
          }.padding(.horizontal,rail ? 16:22).padding(.vertical,16)
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        }
      }
    }.frame(minWidth:890,minHeight:610).background(ink)
      .modifier(DashboardMachineRefresh(store:store))
      .sheet(item:$store.glanceTimers) { scope in WatchdogSheet(store:store,scope:scope) }
      .onChange(of:DashboardReportScope(store)) { _,scope in
        if store.glanceTimers != scope { store.glanceTimers = nil }
      }
      .preferredColorScheme(.dark).tint(accent)
      .modifier(ViewerAccessibilityModifier())
      .sheet(isPresented:$store.accessibilityPresented) { ViewerAccessibilitySheet() }
      .onChange(of: store.data?.meter.updated) { _, now in
        guard store.showingLocalPage else { return }
        let store = store.inspector ?? store.comparison ?? store
        if store.group == "Live agents" { return }
        let finished = store.span == "Custom" && midnight(stamp(store.to),1) <= store.loadedAt && store.data?.indexing == 0
        if let now, now - store.loadedAt >= 60 && !store.loading && !finished { store.reload() }
      }
  }
}
