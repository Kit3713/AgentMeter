import SwiftUI

let palette: [Color] = (0..<32).map { i in
  [
    Color(red: 0.27, green: 0.66, blue: 1), Color(red: 1, green: 0.57, blue: 0.37),
    Color(red: 0.18, green: 0.82, blue: 0.69), Color(red: 0.74, green: 0.57, blue: 1), .cyan,
    .yellow, .pink, .mint,
  ][i % 8]
}
func left(_ m: Meter, _ p: Int) -> Int? {
  m.tightest(p)?.remaining
}
final class Store: ObservableObject {
  weak var retentionCollector: Collector?
  let inventory = MachineState()
  lazy var prices = PriceEditor()
  @Published var inspector: Store?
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
    setupClaude = settings.bool(forKey:"checkClaude")
    setupCodex = settings.bool(forKey:"checkCodex")
    setupPoll = settings.bool(forKey:"poll")
    draft = ProfileSettings.configured
    note = ""
    setup = true
  }
  func openSource(_ i:Int) {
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
  @Published var data: ViewData? {
    didSet {
      if let impact = data?.impact {
        if retainsProcesses && pinnedSource == nil && processHistory.last?.load.t != impact.load.t {
          processHistory.append(impact)
          if processHistory.count > 60 { processHistory.removeFirst() }
        }
      } else {
        processHistory.removeAll()
        if selectedLoad != nil { selectResource(nil) }
        if frozen != nil { frozen = nil }
      }
      inspector?.data = data
      if tab == 3 { comparison?.data = data }
    }
  }
  @Published var workspaceTool = WorkspaceTool.analytics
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
    guard [0, 1, 5].contains(tab) else { return }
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
      var next = Period(), subset = Period()
      next.step = step
      do {
        let db = try Archive()
        if tokens {
          next.window = first..<max(first,last)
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
  func explore(_ tool:WorkspaceTool) {
    workspaceTool = tool
    show(9)
  }
  func show(_ n: Int) {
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
    content.padding(UserDefaults.standard.bool(forKey:"denseCards") ? 9 : 15).background(
      Color.white.opacity(0.049), in: RoundedRectangle(cornerRadius: 15)
    ).overlay(RoundedRectangle(cornerRadius: 15).stroke(Color.white.opacity(0.08)))
  }
}
struct RingCard: View {
  let i: Int, m: Meter
  var body: some View {
    let n = left(m, i)
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        ZStack {
          Circle().stroke(.white.opacity(0.15), lineWidth: 4)
          Circle().trim(from: 0, to: CGFloat(n ?? 0) / 100).stroke(
            palette[i], style: StrokeStyle(lineWidth: 4, lineCap: .round)
          ).rotationEffect(.degrees(-90))
          Text(n.map { "\($0)%" } ?? "—").font(.system(size: 12, weight: .bold, design: .rounded))
        }.frame(width: 44, height: 44)
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 4) {
            Brand(index: i)
            Text(i == 2 ? "Gemini" : i == 3 ? "Claude/GPT" : providers[i]).font(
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
      if let tight = m.tightest(i) {
        Text("Ring · " + tight.window + " left").font(.caption.bold()).foregroundStyle(palette[i])
      } else {
        Text(!available.contains(i) && m.week[i].total == 0 ? "Check source folder" :
             m.week[i].total == 0 ? "Waiting for usage" : "No current quota")
          .font(.caption).foregroundStyle(.secondary)
      }
      ForEach([300, 10080], id: \.self) { w in
        let l = m.limit(i, w)
        HStack {
          Text(w == 300 ? "5h" : "7d").foregroundStyle(.secondary)
          if w == 300, let plan = m.noFiveHourCap(i,at:m.updated) {
            Spacer()
            Text(plan + " · Unlimited").fontWeight(.medium).foregroundStyle(palette[i])
              .help("No five-hour cap. The weekly limit still applies.")
          } else if let l = l, l.valid(m.updated) {
            Text(l.summary).minimumScaleFactor(0.7).lineLimit(1)
            Spacer()
            Text(duration(l.reset - m.updated)).foregroundStyle(.secondary)
          } else {
            Spacer()
            Text(l?.state(m.updated).capitalized ?? "Not reported").foregroundStyle(.secondary)
          }
        }.font(.caption.monospacedDigit())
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
  var body: some View {
    HStack {
      TextField("Search title, provider, model, PID, job or subagent", text: $store.filter).textFieldStyle(
        .roundedBorder)
      Picker("Sessions",selection:$store.agentView) {
        Text("Busy or recent").tag("recent")
        Text("Running").tag("running")
        Text("Needs attention").tag("attention")
        Text("All sessions").tag("all")
      }.labelsHidden().frame(width:145)
      Toggle("Busy first",isOn:$store.busyFirst)
        .help("Turn off to rank busy and quiet sessions together.")
      Picker("Rank by", selection: $store.order) {
        Text("15m excluding cache").tag(0)
        Text("Largest increase").tag(1)
        Text("Last activity").tag(2)
        Text("Today’s total").tag(3)
        Text("15m output").tag(4)
        Text("15m records").tag(5)
        Text("Busy duration").tag(6)
      }.frame(width: 228)
    }.padding(.vertical, 6)
    if store.agentView=="attention" {
      Text("Recent failures, blocked or limited responses, sharp cache drops and sessions busy for ≥15 min. A long run can be healthy.")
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
  func row(
    _ state: String, _ model: String, _ fresh: String, _ change: String, _ hits: String,
    _ total: String
  ) -> some View {
    HStack(spacing: 10) {
      Text(state).frame(width: 109, alignment: .leading)
      Text(model).frame(maxWidth: .infinity, alignment: .leading).truncationMode(.middle)
      Text(fresh).frame(width: 115, alignment: .trailing)
      Text(change).frame(width: 108, alignment: .trailing)
      Text(hits).frame(width: 78, alignment: .trailing)
      Text(total).frame(width: 112, alignment: .trailing)
    }.lineLimit(1).monospacedDigit().padding(.horizontal, 6)
  }
  var body: some View {
    let now = d.meter.updated
    let agents = visibleAgents
    row(
      "Last activity", "Session · model · ID", "15m uncached", "Δ vs prior 15m",
      "Cache hit", "Total today"
    ).font(.caption).foregroundStyle(.secondary).padding(.vertical, 5)
    if agents.isEmpty {
      Text(store.agentView=="attention" ? "No matching review signals in the available records." : "No matching sessions. Check Settings for source availability.").foregroundStyle(
        .secondary
      )
      .padding()
    }
    ForEach(agents) { a in
      let live = d.activity[a.id] ?? Activity()
      let selected = store.focus == a.id
      let status = a.running ? "Busy" : (a.last >= now - 120 ? "Recent" : "Quiet")
      let counts = live.current.counts
      Button {
        store.focus = selected ? nil : a.id
      } label: {
        row(
          status + " · " + duration(now - a.last),
          sessionTitle(a), counts.uncached.formatted(),
          (live.delta > 0 ? "+" : "") + live.delta.formatted(),
          live.current.cacheLabel,
          a.counts.total.formatted()
        )
        .padding(.vertical, 8).foregroundStyle(Color.primary)
        .background(
          selected ? Color.white.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 5)
        ).contentShape(Rectangle())
      }.buttonStyle(.plain).help((d.names[a.id].map { $0 + " · " } ?? "") + a.model + " · " + a.id)
      if let review=a.review, review.flagged {
        HStack {
          Image(systemName:"exclamationmark.circle")
          Text(review.summary)
          Spacer()
          Text("\(review.reported) reported stops · 15 min")
        }.foregroundStyle(.orange).font(.caption.monospacedDigit()).padding(.horizontal,6)
      }
      if selected {
        VStack(alignment: .leading, spacing: 5) {
          Text(a.id + "  •  " + a.model + "  •  last 15 minutes").bold()
          AgentDetail(a:a, live:live, now:now)
          if let jobs = a.jobs, !jobs.isEmpty {
            TerminalJobsView(jobs:jobs,now:now,partial:a.jobsPartial == true)
          }
          if sources[a.provider].kind==1 { HelperBreakdown(agent:a,now:now) }
          if let children = a.children {
            Text("Recent subagents · included in parent totals").bold()
            ForEach(children,id:\.id) { c in
              Text(c.id + " · " + c.model + " · " + duration(now-c.time) + " ago")
            }
          }
          Text(
            "\(live.current.requests) usage records    •    \(counts.fresh.formatted()) input    •    \(CacheReading(live.current).label) cache reads    •    \(counts.output.formatted()) output"
          ).help(CacheReading(live.current).coverageLabel)
          Text(
            "Excluding reads, \(counts.uncached.formatted()) vs \(live.previous.counts.uncached.formatted()) in the previous 15 min."
          ).foregroundStyle(.secondary)
          UsageRow(label: "Today", c: nil, color: .secondary)
          UsageRow(label: "All models", c: a.counts, color: .white)
        }.font(.callout).padding(.vertical, 6)
      }
    }
    Text(
      "Cache hit is the recorded share of input read from cache in 15 min. * Partial reporting. — Unknown. Quiet means no recent event."
    ).font(.caption).foregroundStyle(.secondary).padding(.top, 8)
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
let ink = Color(red: 0.055, green: 0.067, blue: 0.09)
var accent: Color { Glance.tint(UserDefaults.standard.integer(forKey:"accentIndex")) }
let soft = Color.white.opacity(0.55)
let pages = ["History", "Performance", "Agents", "Quotas", "Diagnostics", "Disk I/O", "Settings", "Local AI", "Fleet", "Workspace"]
let symbols = [
  "chart.bar.xaxis", "cpu", "square.stack.3d.up", "gauge.with.dots.needle.50percent",
  "waveform.path.ecg", "internaldrive", "gearshape", "server.rack", "network", "rectangle.3.group",
]
private struct ReadingStatus: View {
  @ObservedObject var store: Store
  func status(_ now: Int, _ data: ViewData) -> (String, Color) {
    if store.frozen != nil { return ("Frozen", palette[3]) }
    let age = now - data.meter.updated
    if age < -10 || age > 90 { return ("Stale", .orange) }
    if store.isResourcePage && data.impact == nil { return ("Monitoring off", soft) }
    if data.indexing > 0 { return ("Indexing", .orange) }
    if store.isResourcePage && store.span == "Live" && data.impact?.load.seconds == 0 {
      return ("Sampling", soft)
    }
    return ("Updated", accent)
  }
  var body: some View {
    if let d = store.frozen ?? store.data {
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
        HStack(spacing: 5) {
          Circle().fill(state.1).frame(width: 7, height: 7)
          Text(state.0).foregroundStyle(state.1)
          Text(dateAt(d.meter.updated), format: .dateTime.hour().minute().second())
            .monospacedDigit().foregroundStyle(soft)
        }.font(.callout).lineLimit(1)
      }
    }
  }
}
struct Dashboard: View {
  @ObservedObject var store: Store
  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 9) {
          Image(nsImage:NSApplication.shared.applicationIconImage).resizable().frame(width:44,height:44).accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 3) {
            Text("AgentMeter").font(.system(size: 17, weight: .bold, design: .rounded))
            Text("Task Manager for AI").font(.caption).foregroundStyle(soft)
          }
        }.padding(.bottom, 22).padding(.leading, 7)
        Text("MONITOR").font(.caption2.bold()).tracking(1.4).foregroundStyle(soft).padding(
          .leading, 10)
        ForEach([2, 1, 5, 7, 8, 4, 0, 3, 9], id: \.self) { nav($0) }
        Divider().padding(.vertical, 12)
        HStack {
          Text("TOKENS TODAY  ·  QUOTA LEFT").font(.caption2.bold()).tracking(1).foregroundStyle(soft)
          Spacer()
          Button(action:store.manageSources) { Image(systemName:"plus.circle") }
            .buttonStyle(.plain).help("Add a provider or account").accessibilityLabel("Add a provider or account")
        }.padding(.horizontal,6)
        if let m = store.data?.meter {
          ScrollView {
            VStack(spacing: 3) {
              ForEach(m.visible, id: \.self) { i in
                let selected = store.inspector?.pinnedSource == i
                Button { store.openSource(i) } label: {
                  HStack(spacing:4) {
                    HStack(spacing: 6) {
                      Brand(index: i)
                      VStack(alignment:.leading,spacing:1) {
                        Text(i == 3 ? "C / GPT" : i == 2 ? "Gemini" : providers[i]).lineLimit(1).minimumScaleFactor(0.78)
                        Text(compact(m.today[i].total)).font(.caption.monospacedDigit())
                          .foregroundStyle(palette[i]).lineLimit(1)
                      }
                      Spacer()
                    }.font(.callout)
                    let v = left(m, i)
                    HStack(spacing:6) {
                      VStack(alignment:.trailing,spacing:1) {
                        ForEach([300,10080],id: \.self) { minutes in
                          let l = m.limit(i,minutes)
                          let fresh = l?.valid(m.updated) == true
                          HStack(spacing:4) {
                            Text(minutes == 300 ? "5h" : "7d").font(.system(size:9))
                            let plan = minutes == 300 ? m.noFiveHourCap(i,at:m.updated) : nil
                            Text(plan.map { $0 + " ∞" } ?? (fresh ? String(l?.remaining ?? 0) + "%" : "—"))
                              .font(.system(size:11,weight:.medium).monospacedDigit())
                          }.foregroundStyle(fresh ? Color.primary : (minutes == 300 && m.noFiveHourCap(i,at:m.updated) != nil ? palette[i] : soft))
                        }
                      }
                      if let v {
                        ZStack {
                          Circle().stroke(.white.opacity(0.12), lineWidth: 3)
                          Circle().trim(from:0,to:CGFloat(v)/100).stroke(palette[i],style:StrokeStyle(lineWidth:3,lineCap:.round))
                            .rotationEffect(.degrees(-90))
                        }.frame(width:15,height:15)
                      } else { Image(systemName:"questionmark.circle").foregroundStyle(soft).frame(width:15) }
                    }.contentShape(Rectangle())
                  }.padding(.vertical,6).padding(.horizontal,5).contentShape(Rectangle())
                    .background(selected ? palette[i].opacity(0.14) : Color.clear,in:RoundedRectangle(cornerRadius:8))
                }.buttonStyle(.plain).help(m.providerPreview(i))
                  .accessibilityLabel("Inspect " + providers[i] + " usage")
                  .accessibilityValue(m.providerPreview(i))
              }
            }.padding(.vertical,6)
          }
        }
        Spacer()
        if let d = store.data, d.indexing > 0 {
          ProgressView(value: Double(d.scanned), total: Double(max(1, d.indexing + d.scanned)))
            .tint(accent)
          Text("Indexing · \(d.indexing) files left").font(.caption).foregroundStyle(soft)
        }
        Divider().padding(.vertical, 5)
        HStack {
          nav(6)
          Button {
            NSApp.terminate(nil)
          } label: {
            Image(systemName: "power")
          }.buttonStyle(.plain).help("Quit AgentMeter")
        }
      }.padding(.horizontal, 13).padding(.vertical, 18).frame(width: 245).background(
        .white.opacity(0.038))
      Divider()
      VStack(alignment: .leading, spacing: 16) {
        if let page = store.inspector, let i = page.pinnedSource, let d = store.data {
          ProviderView(page:page,i:i,d:d) { store.inspector = nil }.id(i)
        } else {
          HStack(spacing: 10) {
            Text(pages[store.tab]).font(.system(size: 24, weight: .semibold, design: .rounded))
            Spacer()
            if [0, 1, 5].contains(store.tab) {
              if store.loading { ProgressView().controlSize(.small) }
              PeriodPicker(store:store)
            }
            if store.tab != 9 {
              Menu {
                ForEach(WorkspaceTool.allCases,id:\.self) { tool in
                  Button { store.explore(tool) } label: { Label(tool.title,systemImage:tool.symbol) }
                }
              } label: { Label("Explore",systemImage:"rectangle.3.group") }
              .fixedSize().help("Explore indexed history and diagnostics")
            }
            ReadingStatus(store: store)
          }
          if [0, 1, 5].contains(store.tab) { PeriodDates(store:store) }
          if let d = store.data {
            if store.tab == 2 {
              SessionView(store: store, d: d)
            } else if store.tab == 1 || store.tab == 5 {
              SystemView(store: store, d: store.frozen ?? d, disk: store.tab == 5)
            } else if store.tab == 0 {
              HistoryView(store: store)
            } else if store.tab == 9 {
              OperationsView(selection:$store.workspaceTool, collector:store.retentionCollector, lab:store.labSession)
            } else if store.tab == 8 {
              MachineList(now:d.meter.updated,state:store.inventory,local:d)
            } else if store.tab == 7 {
              LocalView(store:store,d:d)
            } else if store.tab == 6 {
              SettingsView(store: store)
            } else if store.tab == 3 {
              QuotaWorkspace(store:store,d:d)
            } else {
              DiagnosticsView(store: store, d: d)
            }
          } else {
            Spacer()
            ProgressView("Opening local index…").frame(maxWidth: .infinity)
            Spacer()
          }
        }
      }.padding(.horizontal, 24).padding(.vertical, 18).frame(
        maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }.frame(minWidth: 1020, minHeight: 650).background(ink).preferredColorScheme(.dark).tint(accent)
      .onChange(of: store.data?.meter.updated) { _, now in
        let store = store.inspector ?? store.comparison ?? store
        if store.group == "Live agents" { return }
        let finished = store.span == "Custom" && midnight(stamp(store.to),1) <= store.loadedAt && store.data?.indexing == 0
        if let now, now - store.loadedAt >= 60 && !store.loading && !finished { store.reload() }
      }
  }
  func nav(_ index: Int) -> some View {
    Button {
      store.show(index)
    } label: {
      HStack(spacing: 9) {
        Image(systemName: symbols[index]).frame(width: 19)
        Text(pages[index]).fontWeight(.medium)
        Spacer()
        if index == 2, let n = store.data?.meter.estimatedAgents {
          Text("≈"+String(n)).font(.caption.monospacedDigit())
        }
        if index == 4, let d = store.data,
          d.resourceFindings.contains(where: { $0.severity == "warning" })
        {
          Circle().fill(.orange).frame(width: 6, height: 6)
        }
      }.padding(.horizontal, 10).frame(height: 34).contentShape(Rectangle())
        .foregroundStyle(store.inspector == nil && index == store.tab ? accent : Color.white.opacity(0.82))
        .background(
          store.inspector == nil && index == store.tab ? accent.opacity(0.13) : Color.clear,
          in: RoundedRectangle(cornerRadius: 8))
    }.buttonStyle(.plain)
  }
}
