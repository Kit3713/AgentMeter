#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI

/// Only the heading owns the hit area. Detail buttons stay separate even
/// when the pointer is at the bottom of an expanded heading.
struct DiagnosticDisclosureHeader<Content:View>:View {
  let expanded:Bool
  let toggle:() -> Void
  @ViewBuilder let content:() -> Content

  var body:some View {
    Button(action:toggle) {
      HStack(spacing:10) {
        content().frame(maxWidth:.infinity,alignment:.leading)
        Image(systemName:expanded ? "chevron.down":"chevron.right")
          .font(.system(size:13,weight:.semibold))
          .foregroundStyle(expanded ? accent:primaryText)
          .frame(width:28,height:28)
          .background(Color.primary.opacity(0.07),in:Circle())
          .accessibilityHidden(true)
      }
      .padding(.horizontal,8).padding(.vertical,6)
      .frame(maxWidth:.infinity,minHeight:44,alignment:.leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(DiagnosticHeadingStyle(selected:expanded))
    .accessibilityValue(expanded ? "Expanded":"Collapsed")
    .onKeyPress(keys:[.leftArrow,.rightArrow,.return]) { key in
      guard key.modifiers.isDisjoint(with:[.command,.option,.control,.shift]) else { return .ignored }
      if key.key == .return || (key.key == .rightArrow) != expanded { toggle() }
      return .handled
    }
  }
}

struct DiagnosticHeadingStyle:ButtonStyle {
  var selected = false
  func makeBody(configuration:Configuration) -> some View {
    configuration.label.modifier(DashboardControlSurface(selected:selected,pressed:configuration.isPressed))
  }
}

struct DiagnosticDisclosureStyle:DisclosureGroupStyle {
  func makeBody(configuration:Configuration) -> some View {
    VStack(alignment:.leading,spacing:4) {
      DiagnosticDisclosureHeader(expanded:configuration.isExpanded,toggle:{ configuration.isExpanded.toggle() }) {
        configuration.label.fontWeight(.medium)
      }
      if configuration.isExpanded { configuration.content }
    }
  }
}

/// Overview, Update Center and System all belong to Diagnostics on the wire.
/// Incidents retains its own route, replay window and permissions.
enum DiagnosticsDestination:String,CaseIterable,Identifiable {
  case overview = "Overview", updates = "Update Center", system = "System & drivers", incidents = "Incidents"
  var id:Self { self }
  var page:DashboardPage { self == .incidents ? .incidents : .diagnostics }

  func adjacent(_ direction:Int) -> Self {
    let order = Self.allCases
    let offset = order.firstIndex(of:self) ?? 0
    return order[(offset + order.count + direction % order.count) % order.count]
  }
}

extension Store {
  var diagnosticsSection:DiagnosticsDestination {
    if page == .incidents { return .incidents }
    return diagnosticsDestination == .incidents ? .overview : diagnosticsDestination
  }
  func openDiagnostics(_ destination:DiagnosticsDestination) {
    if page != destination.page { navigate(destination.page) }
    diagnosticsDestination = destination
  }
}

struct DiagnosticsDestinationPicker:View {
  @ObservedObject var store:Store
  var body:some View {
    Picker("Diagnostics section",selection:Binding(get:{ store.diagnosticsSection },set:store.openDiagnostics)) {
      ForEach(DiagnosticsDestination.allCases) { section in Text(section.rawValue).tag(section) }
    }.pickerStyle(.segmented).labelsHidden().fixedSize()
  }
}

struct DiagnosticsWorkspace:View {
  @ObservedObject var store:Store
  @StateObject private var checks:DiagnosticsModel

  init(store:Store,target:DeveloperCheckTarget) {
    self.store = store
    _checks = StateObject(wrappedValue:DiagnosticsModel(store:store,target:target))
  }

  @ViewBuilder private var content:some View {
    if checks.privacyVisible {
      SecurityWorkspace(checks:checks)
    } else {
      switch store.diagnosticsSection {
      case .updates: UpdateCenterView(store:store,checks:checks)
      case .system: DiagnosticSystemView(store:store,checks:checks)
      case .overview:
        if !store.machines.local { DashboardRemotePage(store:store) }
        else if let data = store.data { DiagnosticsView(store:store,d:data) }
        else { ProgressView("Opening local readings…").frame(maxWidth:.infinity,maxHeight:.infinity) }
      case .incidents: EmptyView()
      }
    }
  }

  var body:some View {
    VStack(alignment:.leading,spacing:10) {
      if !checks.error.isEmpty {
        HStack(alignment:.firstTextBaseline) {
          Label(checks.error,systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
            .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
          Spacer()
          Button("Read again") { checks.read() }.disabled(checks.busy)
        }
      }
      content.environmentObject(checks).disclosureGroupStyle(DiagnosticDisclosureStyle())
    }
    .onAppear { checks.start() }
    .onDisappear { checks.stop() }
    .onChange(of:store.dashboardVisible) { _,visible in
      if visible { checks.start() } else { checks.stop() }
    }
    .onChange(of:store.diagnosticsSection) { _,_ in
      checks.review = nil
    }
    .onReceive(Timer.publish(every:5,on:.main,in:.common).autoconnect()) { date in checks.tick(at:stamp(date)) }
    .task(id:checks.report?.expiresAt) {
      guard let expiry = checks.report?.expiresAt else { return }
      do { try await Task.sleep(for:.seconds(max(0,expiry-epoch()))) } catch { return }
      if !Task.isCancelled { checks.tick(at:epoch()) }
    }
    .sheet(item:$checks.review) { request in
      DiagnosticReviewView(checks:checks,review:request)
    }
  }
}

private struct SecurityWorkspace:View {
  @ObservedObject var checks:DiagnosticsModel
  private var watching:Bool { checks.monitor != nil }
  private var help:String {
    checks.target.machine == nil ?
      "Compare local snapshots in memory every 30 seconds while this page is open." :
      "Compare saved reports in memory every 30 seconds. Use Recheck to request a fresh report."
  }
  private var watch:some View {
    Toggle("Watch changes",isOn:Binding(get:{ watching },set:checks.watch))
      .toggleStyle(.switch).tint(accent)
      .disabled(checks.busy || checks.review != nil)
      .help(help)
      .accessibilityHint(Text(verbatim:help))
      .accessibilityIdentifier("security.watch")
  }
  var body:some View {
    VStack(alignment:.leading,spacing:10) {
      ViewThatFits(in:.horizontal) {
        HStack(spacing:12) {
          watch.fixedSize()
          Spacer(minLength:8)
          DiagnosticActions(checks:checks)
        }
        VStack(alignment:.leading,spacing:8) { watch; DiagnosticActions(checks:checks) }
      }
      if let report = checks.report,let privacy = report.privacy {
        let old = checks.historical || privacy["historical"] as? Bool == true
        TimelineView(.periodic(from:.now,by:5)) { clock in
          let age = duration(max(0,stamp(clock.date)-report.captured)) + " ago"
          let origin = privacy["source"] as? String ?? report.source
          let scope = report.requiresPrivacy ? "AI privacy access":""
          let historical = old && origin != "Historical report" ? "Historical":""
          let parts = [report.host,origin == report.host ? "":origin,scope,historical,age]
          Label(parts.filter { !$0.isEmpty }.joined(separator:" · "),systemImage:old ? "clock":"camera.viewfinder")
            .foregroundStyle(old ? Color.orange:soft).font(.callout).fixedSize(horizontal:false,vertical:true)
        }
        AIPrivacyView(report:privacy,managed:checks.target.machine != nil,historical:old,watching:watching)
      } else if checks.busy {
        ProgressView("Reading AI app settings and activity…").frame(maxWidth:.infinity,maxHeight:.infinity)
      } else {
        ContentUnavailableView("No permissions report",systemImage:"hand.raised",
          description:Text("Check the selected machine and its reporting permissions."))
      }
    }
  }
}

/// All destinations are local UI routes. A remote observation can never
/// prefill session text, a shell command, a URL or a settings change.
struct DiagnosticNotice:Identifiable {
  let check:String,reading:String,hint:String
  let target:String
  let warning:Bool
  private let session:String?
  var id:String { [check,target,session ?? ""].joined(separator:"|") }

  init(_ item:ResourceFinding) {
    check = item.check
    reading = item.reading
    hint = item.hint
    warning = item.severity == "warning"
    target = item.target
    session = item.session
  }
  init?(_ item:ObjectMap) {
    guard let check = item["check"] as? String,!check.isEmpty else { return nil }
    self.check = check
    reading = item["reading"] as? String ?? ""
    hint = item["hint"] as? String ?? ""
    warning = item["severity"] as? String == "warning"
    target = item["target"] as? String ?? ""
    session = nil
  }
  init(_ row:DeveloperCheckReport.Row) {
    check = row.title
    reading = row.value
    hint = row.next ?? row.note
    warning = row.state == "warning"
    target = row.target ?? "system"
    session = nil
  }

  var destination:DashboardPage? {
    switch target {
    case "cpu","ram","performance": return .performance
    case "disk","io": return .liveIO
    case "storage": return .storage
    case "agents","activity": return .agents
    case "quotas": return .quotas
    case "history","usage": return .history
    case "settings": return .settings
    case "system","updates": return .diagnostics
    case "incidents": return .incidents
    case "local": return .local
    default: return nil
    }
  }
  var actionTitle:String? {
    guard let page = destination else { return nil }
    switch page {
    case .diagnostics: return target == "updates" ? "Update Center" : "System & drivers"
    case .performance: return "View Performance"
    case .agents: return "Inspect agents"
    case .history: return "View History"
    default: return "Open " + (page.title == "Overview" ? page.area.title:page.title)
    }
  }
  func inspect(on store:Store) {
    guard let page = destination,store.page.area == .diagnostics,
          store.machines.local || store.machines.active != nil else { return }
    if page == .diagnostics {
      store.openDiagnostics(target == "updates" ? .updates:.system)
      return
    }
    if page == .agents,store.machines.local {
      store.filter = session ?? ""
      store.focus = session
      store.agentView = session == nil ? "attention":"all"
    }
    store.navigate(page)
    if store.machines.local,page == .performance,target == "ram" { store.sorting = "Memory" }
  }
}

struct DiagnosticNoticeView:View {
  let item:DiagnosticNotice
  @ObservedObject var store:Store
  var body:some View {
    HStack(alignment:.firstTextBaseline,spacing:12) {
      Image(systemName:item.warning ? "exclamationmark.triangle.fill":"info.circle")
        .foregroundStyle(item.warning ? Color.orange:soft)
        .accessibilityLabel(item.warning ? "Warning":"Information")
      VStack(alignment:.leading,spacing:4) {
        Text(verbatim:item.check).fontWeight(.semibold)
        if !item.reading.isEmpty { Text(verbatim:item.reading).monospacedDigit() }
        if !item.hint.isEmpty { Text(verbatim:item.hint).font(.callout).foregroundStyle(soft) }
      }.fixedSize(horizontal:false,vertical:true)
        .textSelection(.enabled).accessibilityElement(children:.combine)
      Spacer(minLength:4)
      if let label = item.actionTitle {
        Button(label) { item.inspect(on:store) }
          .accessibilityLabel(Text(verbatim:label + " for " + item.check))
      }
    }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,4)
  }
}

struct DiagnosticOverview<Details:View,Tools:View>:View {
  @ObservedObject var store:Store
  let observations:[DiagnosticNotice]
  let source:String
  let historical:Bool
  @ViewBuilder let tools:() -> Tools
  @ViewBuilder let details:() -> Details
  @EnvironmentObject private var checks:DiagnosticsModel
  @State private var more = false
  @State private var expanded = false

  private var warnings:[DiagnosticNotice] {
    let current = observations.filter(\.warning)
    let system = checks.report?.systemRows.filter { $0.state == "warning" }.map(DiagnosticNotice.init) ?? []
    return current + system
  }
  private var notes:[DiagnosticNotice] { observations.filter { !$0.warning } }

  private func status(_ issues:[DiagnosticNotice]) -> some View {
    let health = checks.report?.health
    let old = historical || checks.historical
    let limited = health == nil || health?.state == "unknown" || health?.state == "info"
    let warning = !issues.isEmpty || health?.state == "warning"
    let icon = old ? "clock" : warning ? "exclamationmark.triangle.fill" : limited ? "questionmark.circle":"checkmark.circle.fill"
    let color:Color = old || warning ? .orange : limited ? soft:accent
    let count = issues.count == 1 ? "1 item to review":"\(issues.count) items to review"
    let title = old ? "Historical readings" : !issues.isEmpty ? count : health?.title ?? (checks.busy ? "Checking…" : "Partial readings")
    return HStack(alignment:.center,spacing:14) {
      Image(systemName:icon).font(.system(size:25,weight:.medium))
        .foregroundStyle(color).frame(width:46,height:46)
        .background(color.opacity(0.11),in:Circle()).accessibilityHidden(true)
      VStack(alignment:.leading,spacing:4) {
        Text(verbatim:title).font(.system(size:21,weight:.semibold)).accessibilityAddTraits(.isHeader)
        if let detail = health?.detail,!detail.isEmpty,!old,!warning {
          Text(verbatim:detail).font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
        }
        if !source.isEmpty { Text(verbatim:source).font(.caption).foregroundStyle(soft) }
      }
      Spacer(minLength:6)
      DiagnosticActions(checks:checks)
      tools()
    }
  }

  private var updates:some View {
    let center = checks.report?.center
    let text = checks.historical ? "Last known versions" :
      center?.summary ?? (checks.busy ? "Reading saved versions…" : "Check AgentMeter and detected tools")
    return Button { store.openDiagnostics(.updates) } label: {
      HStack(spacing:12) {
        Image(nsImage:NSApplication.shared.applicationIconImage).resizable().scaledToFit()
          .frame(width:36,height:36).accessibilityHidden(true)
        VStack(alignment:.leading,spacing:4) {
          Text("Update Center").font(.headline)
          Text(verbatim:text).font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
        }
        Spacer()
        Image(systemName:"chevron.right").foregroundStyle(accent)
      }.frame(maxWidth:.infinity,minHeight:60,maxHeight:.infinity,alignment:.leading).contentShape(Rectangle()).modifier(Panel())
    }.buttonStyle(.plain).accessibilityHint("Review AgentMeter and installed tools.")
  }

  private var privacy:some View {
    let summary = checks.report?.privacy?["summary"] as? String ?? "Review AI app access and activity"
    let scope = store.machines.local ? "Review AI settings, connections and recorded requests." :
      "Opens the selected computer’s saved report."
    return Button { store.navigate(.security) } label: {
      HStack(spacing:12) {
        Image(systemName:"lock.shield").font(.system(size:19)).foregroundStyle(accent)
          .frame(width:36,height:36).background(accent.opacity(0.12),in:RoundedRectangle(cornerRadius:10))
          .accessibilityHidden(true)
        VStack(alignment:.leading,spacing:4) {
          Text("Security & Privacy").font(.headline)
          Text(verbatim:summary).font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
          Text(verbatim:scope).font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
        }
        Spacer()
        Image(systemName:"chevron.right").foregroundStyle(accent)
      }.frame(maxWidth:.infinity,minHeight:60,maxHeight:.infinity,alignment:.leading).contentShape(Rectangle()).modifier(Panel())
    }.buttonStyle(.plain).help(scope + " Connection contents and addresses are excluded.")
  }

  @ViewBuilder private var priorities:some View {
    let issues = warnings
    let additional = Array(issues.dropFirst(2)) + notes
    if !issues.isEmpty || !additional.isEmpty {
      VStack(alignment:.leading,spacing:8) {
        ForEach(Array(issues.prefix(2).enumerated()),id:\.offset) { index,item in
          if index > 0 { Divider() }
          DiagnosticNoticeView(item:item,store:store)
        }
        if !additional.isEmpty {
          if !issues.isEmpty { Divider() }
          DisclosureGroup(isExpanded:$more) {
            ForEach(Array(additional.enumerated()),id:\.offset) { _,item in
              Divider()
              DiagnosticNoticeView(item:item,store:store)
            }
          } label: {
            Text(issues.count > 2 ? "More warnings and observations · \(additional.count)" : "Other observations · \(additional.count)")
              .fontWeight(.medium)
          }
        }
      }.modifier(Panel())
    }
  }

  var body:some View {
    ScrollView {
      VStack(alignment:.leading,spacing:14) {
        status(warnings).padding(.vertical,6)
        HStack(spacing:12) { updates; privacy }.fixedSize(horizontal:false,vertical:true)
        priorities
        DisclosureGroup("Collection & impact",isExpanded:$expanded) {
          if expanded { details().padding(.top,10) }
        }.modifier(Panel())
      }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,4)
    }
  }
}

/// The selected host already owns its measurements. Keep the raw shared
/// baseline and protected process evidence available behind one disclosure.
struct MachineDiagnosticsOverview<Tools:View>:View {
  @ObservedObject var store:Store
  let host:DashboardMachine
  let snapshot:ObjectMap?
  @ViewBuilder let tools:() -> Tools

  @ViewBuilder private func evidence(_ display:ObjectMap) -> some View {
    let cards = display["cards"] as? [ObjectMap] ?? []
    let sections = display["sections"] as? [ObjectMap] ?? []
    let notes = display["notes"] as? [String] ?? []
    VStack(alignment:.leading,spacing:10) {
      if !cards.isEmpty {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:162),alignment:.leading)],alignment:.leading,spacing:10) {
          ForEach(cards.indices,id:\.self) { i in
            let card = cards[i]
            VStack(alignment:.leading,spacing:3) {
              Text(verbatim:card["label"] as? String ?? "").font(.callout).foregroundStyle(soft)
              Text(verbatim:card["value"] as? String ?? "—").font(.headline.monospacedDigit())
              Text(verbatim:card["detail"] as? String ?? "").font(.caption).foregroundStyle(soft)
            }
          }
        }
      }
      ForEach(sections.indices,id:\.self) { i in
        let section = sections[i]
        let columns = section["columns"] as? [String] ?? []
        let rows = section["rows"] as? [[String]] ?? []
        if let title = section["title"] as? String,title != "Current observations" || display["observations"] == nil {
          Divider()
          Text(verbatim:title).font(.headline)
          ForEach(rows.indices,id:\.self) { j in
            let text = zip(columns,rows[j]).map { $0 + " " + $1 }.joined(separator:" · ")
            Text(verbatim:text).font(.callout.monospacedDigit()).textSelection(.enabled)
              .fixedSize(horizontal:false,vertical:true)
          }
        }
      }
      ForEach(notes.indices,id:\.self) { i in
        Text(verbatim:notes[i]).font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      }
      if cards.isEmpty && sections.isEmpty && notes.isEmpty {
        Text("This report has no collection measurements.").foregroundStyle(soft)
      }
    }.frame(maxWidth:.infinity,alignment:.leading)
  }

  var body:some View {
    let shared = host.display(.diagnostics) ?? [:]
    let basic = ["display":shared,"sharedReport":true] as ObjectMap
    let report = host.decorate(snapshot ?? basic,page:.diagnostics)
    let system = MachineSystemContent.display(report)?["system"] as? ObjectMap ?? [:]
    let findings = system["observations"] as? [ObjectMap] ?? snapshot?["diagnostics"] as? [ObjectMap] ?? []
    let age = (snapshot?["fleet"] as? ObjectMap).map(FleetObservationAge.init)
    TimelineView(.periodic(from:.now,by:10)) { clock in
      let now = stamp(clock.date)
      let old = age?.stale(at:now) ?? !host.fresh(at:now)
      let scope = (snapshot?["fleet"] as? ObjectMap)?["source"] as? String == "live" ? "Live read":"Saved report"
      let source = age.map { scope + " · " + duration(max(0,now-$0.observed)) + " ago" }
        ?? "Shared report · " + host.age(at:now)
      DiagnosticOverview(store:store,observations:findings.compactMap(DiagnosticNotice.init),
                         source:source,historical:old,tools:tools) {
        evidence(system)
      }
    }
  }
}
#endif
