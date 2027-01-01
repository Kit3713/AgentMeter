#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI

/// A wait is shorter lived than the surrounding machine report. Retain
/// only the controller's summary, with no prompt or session identifiers.
struct DashboardWait {
  let count:Int
  let summary:String
  let observed:Int
  let validUntil:Int
  init?(_ raw:Any?) {
    guard let value = raw as? ObjectMap, value["state"] as? String == "current",
          let count = value["count"] as? Int, (1...65_536).contains(count),
          let observed = value["observed"] as? Int, (1...4_102_444_800).contains(observed),
          let until = value["validUntil"] as? Int, until > observed, until <= observed+91,
          let summary = value["summary"] as? String, !summary.isEmpty else { return nil }
    self.count = count
    self.summary = summary
    self.observed = observed
    validUntil = until
  }
  func current(at now:Int) -> Bool { observed <= now+5 && now < validUntil }
}

/// The alias alone cannot establish identity. Preserve the selection if a
/// report disappears, but remove every reading and capability for that alias.
struct DashboardMachine:Identifiable {
  struct ID:Hashable {
    let host:String
    let installation:String?
    let key:String
  }
  let id:ID
  let platform:String, version:String, state:String, connection:String
  let detail:String, overview:String, timestamp:Int?
  let managed:Bool, route:Bool, controlRoute:Bool, role:String
  let pages:[String:ObjectMap]
  let summary:ObjectMap?
  let quotaRevision:String?
  let timers:TimerSummary?
  let waiting:DashboardWait?
  let waitStatus:String?
  var host:String { id.host }
  var symbol:String {
    switch platform {
    case "Windows": return "pc"
    case "macOS": return "desktopcomputer"
    default: return "server.rack"
    }
  }
  init?(_ row:ObjectMap) {
    guard row["local"] as? Bool == false, let host = row["host"] as? String, MachineReport.validName(host),
          let key = row["selectionKey"] as? String, !key.isEmpty,
          let state = row["state"] as? String, ["fresh","partial","missing","stale","clock-skew"].contains(state)
    else { return nil }
    let identity = row["machineID"] as? String
    guard identity.map(FleetID.valid) != false else { return nil }
    self.id = ID(host:host,installation:identity,key:key)
    self.state = state
    platform = row["platform"] as? String ?? "Unknown platform"
    version = row["version"] as? String ?? ""
    connection = row["connection"] as? String ?? ""
    detail = row["detail"] as? String ?? ""
    overview = row["overview"] as? String ?? ""
    timestamp = row["timestamp"] as? Int
    managed = identity != nil && row["mode"] as? String == "managed" && row["enrolled"] as? Bool == true
    role = row["role"] as? String ?? "observer"
    pages = row["pages"] as? [String:ObjectMap] ?? [:]
    route = managed && connection == "ssh" && row["readRoute"] as? Bool == true
    controlRoute = route && row["controlRoute"] as? Bool == true
    summary = row["sharedReport"] as? ObjectMap
    quotaRevision = row["quotaRevision"] as? String
    if let stamp = timestamp,let summary = TimerSummary(panel:row["timers"]),summary.valid(at:stamp) {
      timers = summary
    } else { timers = nil }
    waiting = DashboardWait(row["waiting"])
    waitStatus = (row["waiting"] as? ObjectMap)?["summary"] as? String
  }
  func display(_ page:DashboardPage) -> ObjectMap? { pages[page.area.title + "/" + page.title] }
  func decorate(_ source:ObjectMap, page:DashboardPage) -> ObjectMap {
    var report = source
    report["machinePage"] = display(page)
    report["hostReport"] = summary
    report["summaryHost"] = host
    report["summaryMachineID"] = id.installation
    return report
  }
  func status(at now:Int) -> String {
    guard let timestamp, timestamp > 0 else { return "Missing" }
    if state == "clock-skew" || timestamp > now + 10 { return "Check clock" }
    if state == "missing" { return "Missing" }
    if state == "stale" || now - timestamp > 150 { return "Stale" }
    return state == "partial" ? "Partial" : "Fresh"
  }
  func fresh(at now:Int) -> Bool { ["Fresh","Partial"].contains(status(at:now)) }
  func age(at now:Int) -> String {
    guard let timestamp, timestamp > 0, timestamp <= now + 10 else { return status(at:now) }
    return status(at:now) + " · " + duration(max(0,now - timestamp)) + " ago"
  }
  var origin:String {
    FleetDashboard.source(FleetDashboard.route(connection))
  }
}

struct DashboardMachines {
  var rows = [DashboardMachine]()
  var localWaiting:DashboardWait?
  var localWaitStatus:String?
  var waitingTarget:DashboardMachine.ID?
  var timerTarget:DashboardMachine.ID?
  var localTimers:TimerSummary?
  var selected:DashboardMachine.ID?
  var local:Bool { selected == nil }
  var active:DashboardMachine? { rows.first { $0.id == selected } }
  var title:String { selected?.host ?? "This computer" }
  var loading = false
  var loadedAt = 0
  var error = ""
  var consent:Consent?
  var paused = false
  struct Consent:Identifiable {
    let id = UUID()
    let target:DashboardMachine.ID
    let requested:Int
  }
  mutating func replace(_ value:ObjectMap?, now:Int) {
    loading = false
    localWaiting = nil
    localTimers = nil
    localWaitStatus = nil
    loadedAt = now
    guard let raw = value?["dashboard"] as? [ObjectMap],
          raw.first?["local"] as? Bool == true, raw.first?["host"] as? String == "@local" else {
      rows = []
      consent = nil
      error = "The machine list is unavailable. Refresh to check Fleet access."
      return
    }
    localWaiting = DashboardWait(raw.first?["waiting"])
    localTimers = TimerSummary(panel:raw.first?["timers"])
    localWaitStatus = (raw.first?["waiting"] as? ObjectMap)?["summary"] as? String
    let candidates = raw.dropFirst().compactMap(DashboardMachine.init)
    let aliases = Dictionary(grouping:candidates) { $0.host.lowercased() }
    rows = candidates.filter { aliases[$0.host.lowercased()]?.count == 1 }
    error = rows.count == raw.count - 1 ? "" : "Some machine identities could not be verified."
    if value?["dashboardIncomplete"] as? Bool == true || (value?["ignored"] as? Int ?? 0) > 0 {
      error = "Some reports were unavailable or omitted. Check Fleet connections."
    }
    if active?.route != true || active?.fresh(at:now) != true ||
       consent.map({ now < $0.requested || now >= $0.requested + 900 }) == true { consent = nil }
  }
  mutating func authorize(_ item:Consent, now:Int) {
    guard selected == item.target, active?.route == true, active?.fresh(at:now) == true,
          now >= item.requested, now < item.requested + 120 else { return }
    consent = Consent(target:item.target,requested:now)
    paused = false
  }
  func approved(_ key:DashboardMachine.ID, now:Int) -> Bool {
    guard let consent, selected == key, consent.target == key, active?.route == true,
          active?.fresh(at:now) == true, !paused else { return false }
    return now >= consent.requested && now < consent.requested + 900
  }
}

extension Store {
  var showingLocalPage:Bool { machines.local && page.area != .fleet }
  var managedStorageHeader:Bool {
    guard page == .storage, dashboardVisible, let host = machines.active, host.managed else { return false }
    return !host.pages.isEmpty || !machines.loading
  }
  func chooseMachine(_ id:DashboardMachine.ID?) {
    guard id == nil || machines.rows.contains(where:{ $0.id == id }) else { return }
    let leavingFleet = page.area == .fleet
    guard machines.selected != id || leavingFleet || inspector != nil || fleetTools != nil else { return }
    machines.waitingTarget = nil
    machines.timerTarget = nil
    ticket += 1
    loading = false
    inspector = nil
    comparison = nil
    fleetTools = nil
    managementSelection = nil
    managementTarget = id?.host ?? ""
    reportFind = nil
    inlineReport = nil
    findRequested = false
    selectResource(nil)
    frozen = nil
    focus = nil
    detailBirth = nil
    if machines.selected != id {
      machines.consent = nil
      machines.paused = false
    }
    machines.selected = id
    if leavingFleet { navigate(lastMachinePage) }
    else if id == nil { reload() }
    if machines.active?.pages.isEmpty == true { refreshMachines(force:true) }
  }
  /// Navigation only. No notice count, enrollment or private request is
  /// made by the overview. Revalidate the exact installation before leaving it.
  func showSecurity(on id:DashboardMachine.ID?) {
    guard page == .machines, id == nil || machines.rows.contains(where:{ $0.id == id }) else { return }
    lastMachinePage = .security
    chooseMachine(id)
  }
  func showWaiting(on id:DashboardMachine.ID?,now:Int = epoch()) {
    guard page == .machines else { return }
    if let id {
      guard let host = machines.rows.first(where:{ $0.id == id }), host.fresh(at:now),
            host.waiting?.current(at:now) == true else { return }
    } else if machines.localWaiting?.current(at:now) != true { return }
    lastMachinePage = .agents
    chooseMachine(id)
    if let id { machines.waitingTarget = id }
    else { filter = ""; agentView = "waiting" }
  }
  func refreshMachines(force:Bool = false) {
    let now = epoch()
    guard dashboardVisible, !machines.loading,
          force || now < machines.loadedAt || now - machines.loadedAt >= 5 else { return }
    machines.loading = true
    let context = EngineContext.active, query = machineQuery, target = machines.selected
    machineQueue.async { [weak self] in
      let args = ["manage","list","--dashboard"] + (target.map { ["--selected",$0.host] } ?? []) + ["--json"]
      let result = try? EngineContext.$active.withValue(context ?? EngineContext.fixture()) {
        if let query { return try query(args) }
        return try EngineRouter.query(args)
      }
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        // One in-flight inventory and at most one follow-up for the
        // latest choice. Never display a reply for an intervening host.
        if self.machines.selected != target {
          self.machines.loading = false
          self.refreshMachines(force:true)
        } else { self.machines.replace(result,now:epoch()) }
      }
    }
  }
}

struct DashboardMachineRefresh:ViewModifier {
  @ObservedObject var store:Store
  func body(content:Content) -> some View {
    content
      .onChange(of:store.dashboardVisible,initial:true) { _,visible in
        if visible { store.refreshMachines(force:true) }
        else { store.machines.consent = nil }
      }
      .onReceive(Timer.publish(every:30,on:.main,in:.common).autoconnect()) { _ in store.refreshMachines() }
      .onReceive(store.inventory.direct.$revision.dropFirst().debounce(for:.milliseconds(300),scheduler:RunLoop.main)) { _ in
        store.refreshMachines(force:true)
      }
      .onReceive(store.inventory.$revision.dropFirst()) { _ in store.refreshMachines(force:true) }
  }
}

struct DashboardMachineMenu:View {
  @ObservedObject var store:Store
  let compact:Bool
  private var all:Bool { store.page.area == .fleet }
  private var title:String { all ? "All computers" : store.machines.title }
  private var symbol:String { all ? "network" : store.machines.active?.symbol ?? "desktopcomputer" }
  private var unavailable:Bool { !all && !store.machines.local && store.machines.active?.fresh(at:epoch()) != true }
  private var description:String {
    guard !all, !store.machines.local else { return title }
    guard let host = store.machines.active else { return title + " · Unavailable" }
    return [title,host.platform,host.status(at:epoch()),host.managed ? "Managed" : "Read only"].joined(separator:" · ")
  }
  var body:some View {
    Menu {
      Button { store.chooseMachine(nil) } label: {
        Label("This computer",systemImage:!all && store.machines.local ? "checkmark" : "desktopcomputer")
      }
      .accessibilityAddTraits(!all && store.machines.local ? .isSelected:[])
      if !store.machines.rows.isEmpty {
        Divider()
        ForEach(store.machines.rows) { host in
          Button { store.chooseMachine(host.id) } label: {
            let selected = !all && store.machines.selected == host.id
            let access = host.managed ? "" : " · Read only"
            Label(host.host + " · " + host.platform + " · " + host.status(at:epoch()) + access,
                  systemImage:selected ? "checkmark" : host.symbol)
          }
          .accessibilityAddTraits(!all && store.machines.selected == host.id ? .isSelected:[])
        }
      }
      Divider()
      Button("All computers",systemImage:"network") { store.navigate(.machines) }
        .accessibilityAddTraits(all ? .isSelected:[])
      Button("Refresh machine list",systemImage:"arrow.clockwise") { store.refreshMachines(force:true) }
        .disabled(store.machines.loading)
      Divider()
      Button("Accessibility…",systemImage:"accessibility") { store.accessibilityPresented = true }
    } label: {
      HStack(spacing:compact ? 4:9) {
        Image(systemName:symbol).font(.system(size:15,weight:.medium))
          .foregroundStyle(unavailable ? .orange:accent).frame(width:20)
          .overlay(alignment:.topTrailing) {
            if compact && unavailable {
              Image(systemName:"exclamationmark.circle.fill").font(.system(size:10,weight:.bold))
                .foregroundStyle(.orange).background(panelSurface,in:Circle()).offset(x:5,y:-5)
            }
          }
        if !compact {
          Text(verbatim:title).font(.system(size:13,weight:.medium)).foregroundStyle(primaryText)
            .lineLimit(1).truncationMode(.middle)
          Spacer(minLength:0)
          if unavailable {
            Image(systemName:"exclamationmark.circle").foregroundStyle(.orange)
          }
        }
        Image(systemName:"chevron.up.chevron.down").font(.system(size:compact ? 9:10,weight:.semibold)).foregroundStyle(soft)
      }.padding(.horizontal,compact ? 0:11).frame(maxWidth:.infinity,minHeight:38)
        .modifier(DashboardControlSurface(raised:true))
    }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
      .accessibilityIdentifier("dashboard.machinePicker")
      .accessibilityLabel("Choose computer").accessibilityValue(description)
      .help("Switch computers · " + description)
      .onHover { entered in if entered { store.refreshMachines() } }
  }
}

struct DashboardMachineHeading:View {
  @ObservedObject var store:Store
  var body:some View {
    let host = store.machines.active
    let now = epoch()
    let name = store.machines.title
    let access = host?.managed == false ? "Read only" : nil
    let warning = host?.fresh(at:now) == true ? nil : host?.status(at:now) ?? "Unavailable"
    let description = [name,host?.platform,access,warning].compactMap { $0 }.joined(separator:" · ")
    let identity = HStack(spacing:6) {
      Image(systemName:host?.symbol ?? "exclamationmark.circle")
        .foregroundStyle(warning == nil ? accent : .orange)
      Text(verbatim:name).fontWeight(.semibold).truncationMode(.middle)
    }
    ViewThatFits(in:.horizontal) {
      HStack(spacing:6) {
        identity
        if let host { Text(verbatim:host.platform).foregroundStyle(soft) }
        if let access { Text(verbatim:access).foregroundStyle(soft) }
        if let warning { Text(verbatim:warning).foregroundStyle(.orange) }
      }.fixedSize()
      VStack(alignment:.trailing,spacing:1) {
        identity
        let detail = [access,warning ?? host?.platform].compactMap { $0 }.joined(separator:" · ")
        Text(verbatim:detail).font(.caption).foregroundStyle(warning == nil ? soft:.orange)
      }
    }.lineLimit(1).font(.callout).help(description)
      .accessibilityElement(children:.ignore).accessibilityLabel(Text(verbatim:description))
  }
}

struct DashboardMachineInfo:View {
  @ObservedObject var store:Store
  @ViewBuilder private func providers(_ host:DashboardMachine) -> some View {
    let rows = host.display(.history)?["rows"] as? [ObjectMap] ?? []
    if !rows.isEmpty {
      Divider().padding(.vertical,4)
      Text(host.fresh(at:epoch()) ? "Reported tokens" : "Last reported tokens").fontWeight(.semibold)
      ForEach(rows.indices,id:\.self) { i in
        let row = rows[i]
        VStack(alignment:.leading,spacing:2) {
          if rows.count > 1, let title = row["title"] as? String {
            Text(verbatim:title).fontWeight(.medium).foregroundStyle(primaryText).lineLimit(1)
          }
          Text(verbatim:row["value"] as? String ?? "—").font(.caption.monospacedDigit()).lineLimit(1)
        }.help(row["note"] as? String ?? "")
      }
      Button("Usage history") { store.navigate(.history) }.buttonStyle(.link)
    }
  }
  var body:some View {
    VStack(alignment:.leading,spacing:8) {
      if store.page.area == .fleet {
        Label("All computers",systemImage:"network").fontWeight(.medium)
        Text("Choose a computer to open its dashboard.")
      } else if let host = store.machines.active {
        Text(host.managed ? "Managed computer" : "Shared report").fontWeight(.semibold)
        Text(host.origin + (host.version.isEmpty ? "" : " · v" + host.version))
        TimelineView(.periodic(from:.now,by:5)) { clock in
          let now = stamp(clock.date)
          Text(host.age(at:now)).foregroundStyle(host.fresh(at:now) ? accent : .orange)
        }
        if !host.managed { Text(host.detail) }
        Button("Manage access…") {
          store.managementTarget = host.host
          store.navigate(.management)
        }.buttonStyle(.link)
        providers(host)
      }
      if !store.machines.error.isEmpty {
        Text(store.machines.error).foregroundStyle(.orange)
      }
    }.font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,10)
  }
}

/// A first failed connection has no dashboard row yet. Keep its recovery
/// action visible without requiring a successful report or a managed grant.
private struct MissingReporters:View {
  @ObservedObject var fleet:DirectFleet
  let inventory:MachineReport.Inventory
  @State private var setup:ReporterSetupTarget?

  var body:some View {
    let missing = fleet.peers.filter {
      fleet.failures[$0.id] == .missing && !fleet.pausedIDs.contains($0.id)
    }
    if !missing.isEmpty {
      VStack(alignment:.leading,spacing:8) {
        ForEach(missing) { peer in
          HStack {
            Label(peer.host,systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
            Text("No AgentMeter CLI found for this login.").foregroundStyle(soft)
            Spacer()
            Button("Set up reporter…") { setup = fleet.target(peer,in:inventory) }
              .disabled(fleet.busy.contains(peer.id))
          }
        }
      }.modifier(Panel()).sheet(item:$setup) { target in
        RemoteSetupView(fleet:fleet,target:target,inventory:inventory)
      }
    }
  }
}

struct DashboardFleetView:View {
  @ObservedObject var store:Store
  @State private var connections = false

  private func row(_ host:DashboardMachine?, now:Int) -> some View {
    let local = store.data
    let time = local?.meter.updated
    let current = time.map { ExecutionSnapshot.state($0,now:now) == "fresh" } == true
    let recent = host?.fresh(at:now) ?? current
    let status = host?.age(at:now) ?? (current ? "This Mac" : "Waiting for readings")
    let title = host?.host ?? "This computer"
    let waiting = host == nil ? store.machines.localWaiting : host?.waiting
    let waitStatus = host == nil ? store.machines.localWaitStatus : host?.waitStatus
    let currentWait = waiting?.current(at:now) == true && host?.fresh(at:now) != false
    return HStack(spacing:12) {
      Button {
        store.chooseMachine(host?.id)
      } label: {
        HStack(spacing:14) {
          Image(systemName:host?.symbol ?? "desktopcomputer").font(.title2)
            .foregroundStyle(recent ? accent : soft).frame(width:28)
          VStack(alignment:.leading,spacing:5) {
            HStack(spacing:8) {
              Text(verbatim:title).font(.headline).lineLimit(1).truncationMode(.middle)
              if let host {
                Text(host.platform + " · " + host.origin).foregroundStyle(soft).font(.callout)
                if !host.managed { Text("Read only").foregroundStyle(soft).font(.caption) }
              }
            }
            if let host {
              Text(verbatim:host.overview.isEmpty ? host.detail : host.overview)
            } else if let local, current {
              Text(localSummary(local,now:now))
            } else {
              Text("No current local sample")
            }
          }.lineLimit(2).font(.callout.monospacedDigit()).frame(maxWidth:.infinity,alignment:.leading)
          Text(verbatim:status).foregroundStyle(recent ? accent : .orange).font(.callout.monospacedDigit())
          Image(systemName:"chevron.right").foregroundStyle(soft)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityHint("Open " + store.lastMachinePage.menuTitle + " on " + title)
        .help(waiting != nil && !currentWait ? "Wait report expired" : waitStatus ?? "Wait status unavailable")
      if let waiting, currentWait {
        Button(waiting.summary) { store.showWaiting(on:host?.id) }
          .controlSize(.small).tint(.orange).help("Show waiting sessions on " + title)
          .accessibilityLabel(title + " · " + waiting.summary)
      }
      Button {
        store.showSecurity(on:host?.id)
      } label: {
        Image(systemName:"lock.shield").frame(width:32,height:32).contentShape(Rectangle())
      }
      .buttonStyle(.borderless)
      .help("Open Security & Privacy for " + title + ". Review private alerts there.")
      .accessibilityLabel("Security and privacy for " + title)
      .accessibilityIdentifier("fleet.openSecurity")
    }.modifier(Panel())
  }
  private func localSummary(_ data:ViewData, now:Int) -> String {
    var text = String(data.meter.busyCount) + " busy"
    if let impact = data.impact, ExecutionSnapshot.state(impact.load.t,now:now) == "fresh" {
      let load = impact.load
      if let cpu = load.systemCPU { text += "   ·   System CPU " + pct(cpu) }
      if impact.noAIDetected == true { return text + "   ·   No AI detected" }
      text += "   ·   AI CPU " + pct(load.machineShare) + "   ·   AI memory " + bytes(load.memory)
      if let rate = perSecond(load.written,load.seconds) { text += "   ·   Writes " + bytes(rate) + "/s" }
    }
    return text
  }
  private var overview:some View {
    TimelineView(.periodic(from:.now,by:10)) { clock in
      let now = stamp(clock.date)
      let rows = store.machines.rows
      let count = rows.filter { $0.fresh(at:now) }.count
      VStack(alignment:.leading,spacing:12) {
        HStack {
          Text("All computers").font(.headline)
          Text(rows.isEmpty ? "This computer only" : "\(count) of \(rows.count) remote reports current")
            .font(.callout).foregroundStyle(soft)
          Spacer()
          if store.machines.loading { ProgressView().controlSize(.small) }
          Button("Refresh list",systemImage:"arrow.clockwise") { store.refreshMachines(force:true) }
            .disabled(store.machines.loading).help("Read the controller’s latest saved reports.")
          Button("Connections…",systemImage:"network.badge.shield.half.filled") { connections = true }
            .disabled(store.data == nil)
        }
        if !store.machines.error.isEmpty { Text(store.machines.error).foregroundStyle(.orange) }
        ScrollView {
          LazyVStack(alignment:.leading,spacing:9) {
            row(nil,now:now)
            MissingReporters(fleet:store.inventory.direct,inventory:store.inventory.result)
            ForEach(rows) { host in row(host,now:now) }
            if rows.isEmpty {
              Text("Open Connections to add a computer, a headless reporter or a shared folder.")
                .foregroundStyle(soft).padding(.vertical,12)
            }
          }
        }
      }
    }.sheet(isPresented:$connections,onDismiss:{ store.refreshMachines(force:true) }) {
      if let data = store.data {
        VStack(alignment:.leading,spacing:12) {
          HStack {
            Text("Connections and reports").font(.title2.weight(.semibold))
            Spacer()
            Button("Done") { connections = false }.keyboardShortcut(.cancelAction)
          }
          TimelineView(.periodic(from:.now,by:5)) { clock in
            MachineList(now:stamp(clock.date),state:store.inventory,local:data)
          }
        }.padding(18).frame(width:810,height:560).background(ink)
      }
    }
  }
  @ViewBuilder var body:some View {
    if store.page == .management {
      FleetControlView(initialHost:store.managementTarget,initialMachineID:
        store.machines.selected.flatMap { $0.host == store.managementTarget ? $0.installation : nil },takeSelection:{
        defer { store.managementSelection = nil }
        return store.managementSelection
      }) { host in
        store.managementTarget = host
        store.fleetTools = FleetToolLaunch(host:host,page:.storage)
      }
    } else { overview }
  }
}

/// This selection mirrors the visible page. Fleet never inherits the host
/// that happened to be selected before opening All computers.
enum DashboardReportScope:Hashable,Identifiable {
  case local, selected(DashboardMachine.ID), fleet([DashboardMachine.ID])
  var id:Self { self }
  init?(_ store:Store) {
    if store.page.area == .fleet { self = .fleet(store.machines.rows.map(\.id)) }
    else if store.page.area != .activity { return nil }
    else if store.machines.local { self = .local }
    else if let active = store.machines.active { self = .selected(active.id) }
    else { return nil }
  }
  func arguments(_ days:Int) -> [String] {
    let base = ["days","--days",String(days)]
    switch self {
    case .local: return base
    case .selected(let machine): return base + ["--machine",machine.installation ?? machine.host]
    case .fleet: return base + ["--fleet"]
    }
  }
  func matches(_ store:Store) -> Bool { Self(store) == self }
  var label:String {
    switch self {
    case .local: return "This computer"
    case .selected(let machine): return machine.host
    case .fleet: return "All computers"
    }
  }
}

struct DayHistoryPanel {
  struct Row {
    let label:String, note:String
    let cells:[String],bars:[Double]
    init?(_ item:ObjectMap,count:Int) {
      guard let label = item["label"] as? String, let cells = item["cells"] as? [String],
            cells.count == count else { return nil }
      self.label = label
      self.cells = cells
      note = item["note"] as? String ?? ""
      let raw = item["bars"] as? [Any] ?? []
      bars = cells.indices.map { i in
        guard raw.indices.contains(i), let n = QuotaPolicy.number(raw[i])?.doubleValue,
              (0...1).contains(n) else { return -1 }
        return n
      }
    }
  }
  let title:String, summary:String, subtitle:String
  let columns:[String],notes:[String]
  let dates:[Row], weekdays:[Row]
  init?(_ report:ObjectMap) {
    guard let display = report["display"] as? ObjectMap, let title = display["title"] as? String,
          let columns = display["columns"] as? [String], !columns.isEmpty,
          let dates = display["dates"] as? [ObjectMap], let weekdays = display["weekdays"] as? [ObjectMap]
    else { return nil }
    self.title = title
    self.columns = columns
    self.dates = dates.compactMap { Row($0,count:columns.count) }
    self.weekdays = weekdays.compactMap { Row($0,count:columns.count) }
    summary = display["summary"] as? String ?? ""
    subtitle = display["subtitle"] as? String ?? ""
    notes = display["notes"] as? [String] ?? []
  }
}

private struct DayHistoryTable:View {
  let panel:DayHistoryPanel
  @State private var weekdays = false
  @State private var selected:Int?
  private var rows:[DayHistoryPanel.Row] { weekdays ? panel.weekdays:panel.dates }
  private func line(_ row:DayHistoryPanel.Row?,active:Bool) -> some View {
    let name = row?.label ?? (weekdays ? "Weekday":"Date")
    return HStack(spacing:5) {
      // Keep the date attached to its values as a wide fleet scrolls.
      Text(verbatim:name).fontWeight(.medium).padding(.leading,8)
        .frame(width:139,height:32,alignment:.leading).background(panelSurface)
        .visualEffect { content,space in
          content.offset(x:max(0,-space.frame(in:.named("activityDays")).minX))
        }.zIndex(1)
      ForEach(panel.columns.indices,id:\.self) { i in
        let value = row?.cells[i] ?? panel.columns[i]
        let fraction = row?.bars[i] ?? -1
        Text(verbatim:value).lineLimit(1).minimumScaleFactor(0.8).truncationMode(.middle)
          .monospacedDigit().fontWeight(row == nil || i == 0 ? .semibold:.regular)
          .foregroundStyle(row == nil || fraction < 0 ? soft : primaryText)
          .padding(.horizontal,7).frame(width:123,height:29,alignment:.trailing)
          .background(alignment:.leading) {
            if fraction >= 0 {
              RoundedRectangle(cornerRadius:4).fill((i == 0 ? accent : palette[i % palette.count]).opacity(0.20))
                .frame(width:123*CGFloat(fraction),height:23)
            }
          }
          .help(row == nil ? value : [name,panel.columns[i],value,row?.note ?? ""].joined(separator:" · "))
      }
    }.font(.callout).background(active ? accent.opacity(0.11):panelSurface)
      .accessibilityElement(children:.combine)
  }
  var body:some View {
    VStack(alignment:.leading,spacing:8) {
      Text(verbatim:panel.subtitle).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      HStack {
        Picker("Group by",selection:$weekdays) {
          Text("Dates").tag(false)
          Text("Weekdays").tag(true)
        }.labelsHidden().pickerStyle(.segmented).frame(width:198)
        Text(verbatim:panel.summary).font(.callout.monospacedDigit()).lineLimit(2).help(panel.summary)
      }.onChange(of:weekdays) { _,_ in selected = nil }
      if rows.isEmpty {
        ContentUnavailableView("No recorded usage for this period",systemImage:"calendar")
      } else {
        ScrollView([.horizontal,.vertical]) {
          LazyVStack(alignment:.leading,spacing:1,pinnedViews:[.sectionHeaders]) {
            Section {
              ForEach(rows.indices,id:\.self) { i in
                let row = rows[i]
                Button { selected = i } label: {
                  line(row,active:selected == i).contentShape(Rectangle())
                }.buttonStyle(.plain)
                  .accessibilityLabel(ViewerAccessibility.row(row.label,columns:panel.columns,values:row.cells,note:row.note))
                  .accessibilityAddTraits(selected == i ? .isSelected : [])
                Divider()
              }
            } header: { line(nil,active:false) }
          }
        }.coordinateSpace(name:"activityDays")
          .background(panelSurface,in:RoundedRectangle(cornerRadius:8))
        if let selected, rows.indices.contains(selected), !rows[selected].note.isEmpty {
          Text(verbatim:rows[selected].label + " · " + rows[selected].note).font(.callout).textSelection(.enabled)
        }
      }
      ForEach(panel.notes.indices,id:\.self) { i in
        Text(verbatim:panel.notes[i]).font(.caption).foregroundStyle(soft)
          .fixedSize(horizontal:false,vertical:true)
      }
    }
  }
}

struct DayHistorySheet:View {
  @ObservedObject var store:Store
  let target:DashboardReportScope
  @Environment(\.dismiss) private var dismiss
  @State private var days = 28
  @State private var refresh = 0
  @State private var panel:DayHistoryPanel?
  @State private var failure = ""
  private var current:Bool { target.matches(store) }

  var body:some View {
    VStack(alignment:.leading,spacing:12) {
      HStack {
        Label(panel?.title ?? (target.label + " · Day history"),systemImage:"calendar")
          .font(.title2.bold()).lineLimit(1).truncationMode(.middle)
        Spacer()
        Picker("Period",selection:$days) {
          ForEach([7,28,84],id:\.self) { Text("\($0) days").tag($0) }
        }.labelsHidden().pickerStyle(.segmented).frame(width:240)
        Button("Refresh",systemImage:"arrow.clockwise") { refresh += 1 }
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      if current, let panel {
        DayHistoryTable(panel:panel).id(days)
      } else if !failure.isEmpty {
        ContentUnavailableView("Day history unavailable",systemImage:"calendar.badge.exclamationmark",
                               description:Text(verbatim:failure))
      } else {
        ProgressView("Reading daily history…").frame(maxWidth:.infinity,maxHeight:.infinity)
      }
    }.padding(18).background(ink)
      .modifier(ViewerAccessibilityModifier(minimum:CGSize(width:635,height:421)))
      .frame(width:844,height:554)
      .onChange(of:current) { _,valid in if !valid { dismiss() } }
      .task(id:[days,refresh]) {
        panel = nil
        failure = ""
        guard current else { return }
        let args = target.arguments(days)
        let context = EngineContext.active
        do {
          let loaded = try await Task.detached(priority:.userInitiated) {
            try EngineContext.$active.withValue(context ?? EngineContext.fixture()) {
              DayHistoryPanel(try ActivityDays.run(args,now:epoch()))
            }
          }.value
          guard !Task.isCancelled, current else { return }
          if let loaded { panel = loaded }
          else { failure = "The selected report did not provide daily totals." }
        } catch {
          guard !Task.isCancelled, current else { return }
          failure = (error as? EngineFailure)?.message ?? "The selected history could not be read."
        }
      }
  }
}

struct DayHistoryButton:View {
  @ObservedObject var store:Store
  @State private var target:DashboardReportScope?
  var body:some View {
    Button("Day history…",systemImage:"calendar") { target = DashboardReportScope(store) }
      .fixedSize().disabled(DashboardReportScope(store) == nil)
      .help("Review recorded activity by date and weekday.")
      .sheet(item:$target) { scope in DayHistorySheet(store:store,target:scope) }
      .onChange(of:DashboardReportScope(store)) { _,scope in if target != scope { target = nil } }
  }
}

struct DashboardSharedPage:View {
  let host:DashboardMachine
  let page:DashboardPage
  @ViewBuilder var body:some View {
    if let display = host.display(page) {
      let report = host.decorate(["display":display,"sharedReport":true],page:page)
      VStack(alignment:.leading,spacing:10) {
        HStack {
          Label("Shared report · " + host.origin,systemImage:"doc.text")
          TimelineView(.periodic(from:.now,by:5)) { clock in
            let now = stamp(clock.date)
            Text(host.age(at:now)).foregroundStyle(host.fresh(at:now) ? accent : .orange)
          }
          Spacer(minLength:0)
          if display["partial"] as? Bool == true { Text("Partial coverage").foregroundStyle(.orange) }
        }.font(.callout).foregroundStyle(soft)
        if page == .storage, let report = host.summary, !report.isEmpty {
          DashboardSharedStorage(report:report,display:display,windows:host.platform == "Windows")
        } else if display["activity"] is ObjectMap {
          MachineSharedActivityView(report:report)
        } else if display["usage"] is ObjectMap {
          MachineUsageContent(display:display,choose:nil,allowsPace:{ host.fresh(at:$0) })
        } else if [.local,.settings,.diagnostics,.security].contains(page.area) {
          if page == .local { MachineRuntimePower(host:host) }
          MachineSharedSystemView(report:report)
        } else {
          FleetToolTable(report:report,canManage:false,canRestore:false,open:{ _ in })
        }
      }
    } else {
      ContentUnavailableView("No shared " + page.menuTitle + " readings",systemImage:"desktopcomputer",
        description:Text(host.detail.isEmpty ? "This reporter did not share this section." : host.detail))
    }
  }
}

/// A regular report supplies point-in-time rates. Never extrapolate the
/// samples into a cumulative Storage report or a device-wear estimate.
private struct DashboardSharedStorage:View {
  let report:ObjectMap
  let display:ObjectMap
  let windows:Bool
  private func rate(_ key:String) -> String {
    guard let value = report[key] as? Int, value >= 0 else { return "—" }
    return bytes(value) + "/s"
  }
  private var trend:[(Int,Double)] {
    (report["history"] as? [[Int]] ?? []).compactMap { point in
      guard point.count == 5, point[0] > 0, point[3] >= 0 else { return nil }
      return (point[0],Double(point[3]))
    }
  }
  var body:some View {
    ScrollView {
      VStack(alignment:.leading,spacing:12) {
        Text("Reported disk activity").font(.headline)
        MetricStrip {
          Stat("Host disk writes",rate("diskWriteBytesPerSecond"),"All workloads")
          Stat(windows ? "AI transfers" : "AI process writes",rate("writeBytesPerSecond"),"Measured processes")
          Stat("Direct apps",rate("directWriteBytesPerSecond"),"Agent clients")
          Stat("Child processes",rate("childWriteBytesPerSecond"),"Linked tools")
        }
        if !trend.isEmpty {
          Plot(windows ? "AI transfers" : "AI process writes",accent,trend,"B/s",bars:true,bucket:PlotBucket.minute)
            .frame(height:158).modifier(Panel())
        }
        let tools = (report["tools"] as? [ObjectMap] ?? []).filter { $0["writeBps"] is Int }
        if !tools.isEmpty {
          VStack(alignment:.leading,spacing:9) {
            Text("Tools in this report").font(.headline)
            ForEach(tools.indices,id:\.self) { index in
              HStack {
                Text(verbatim:tools[index]["id"] as? String ?? "Tool")
                Spacer()
                Text(bytes(tools[index]["writeBps"] as? Int) + "/s").monospacedDigit()
              }
            }
          }.modifier(Panel())
        }
        if report["diskReadBytesPerSecond"] != nil {
          Text("Host disk reads · " + rate("diskReadBytesPerSecond")).font(.callout)
        }
        ForEach(display["notes"] as? [String] ?? [],id:\.self) {
          Text(verbatim:$0).font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
        }
      }.frame(maxWidth:.infinity,alignment:.leading)
    }
  }
}

struct DashboardRemotePage:View {
  @ObservedObject var store:Store
  private struct Route:Hashable {
    let identity:DashboardMachine.ID
    let page:DashboardPage
    let managed:Bool
  }
  @ViewBuilder var body:some View {
    if let host = store.machines.active {
      let route = Route(identity:host.id,page:store.page,managed:host.managed)
      Group {
        if host.pages.isEmpty && store.machines.loading {
          ProgressView("Opening " + host.host + "…").frame(maxWidth:.infinity,maxHeight:.infinity)
        } else if host.managed && store.dashboardVisible {
          FleetToolsView(launch:.init(host:host.host,page:store.page,machine:host),query:store.machineQuery,
                         dashboard:store) { management,name,intent in
            if management {
              store.managementSelection = intent
              store.managementTarget = name
              store.navigate(.management)
            } else {
              store.fleetTools = FleetToolLaunch(host:name,page:store.page)
            }
          }
        } else if store.page == .diagnostics {
          MachineDiagnosticsOverview(store:store,host:host,snapshot:nil) { EmptyView() }
        } else {
          DashboardSharedPage(host:host,page:store.page)
        }
      }.id(route).environmentObject(store)
    } else {
      ContentUnavailableView {
        Label(store.machines.title + " is unavailable",systemImage:"desktopcomputer.trianglebadge.exclamationmark")
      } description: {
        Text("The report was removed or the machine identity changed. Select a computer from the sidebar.")
      } actions: {
        Button("Refresh list") { store.refreshMachines(force:true) }
        Button("All computers") { store.navigate(.machines) }
      }
    }
  }
}
#endif
