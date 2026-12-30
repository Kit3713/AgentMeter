#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI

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
  }
  func display(_ page:DashboardPage) -> ObjectMap? { pages[page.area.title + "/" + page.title] }
  func decorate(_ source:ObjectMap, page:DashboardPage) -> ObjectMap {
    var report = source
    report["machinePage"] = display(page)
    report["hostReport"] = summary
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
    loadedAt = now
    guard let raw = value?["dashboard"] as? [ObjectMap],
          raw.first?["local"] as? Bool == true, raw.first?["host"] as? String == "@local" else {
      rows = []
      consent = nil
      error = "The machine list is unavailable. Refresh to check Fleet access."
      return
    }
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
  var body:some View {
    Menu {
      Button { store.chooseMachine(nil) } label: {
        Label("This computer",systemImage:!all && store.machines.local ? "checkmark" : "desktopcomputer")
      }
      if !store.machines.rows.isEmpty {
        Divider()
        ForEach(store.machines.rows) { host in
          Button { store.chooseMachine(host.id) } label: {
            let selected = !all && store.machines.selected == host.id
            let access = host.managed ? "" : " · Read only"
            Label(host.host + " · " + host.platform + " · " + host.status(at:epoch()) + access,
                  systemImage:selected ? "checkmark" : host.symbol)
          }
        }
      }
      Divider()
      Button("All computers",systemImage:"network") { store.navigate(.machines) }
      Button("Refresh machine list",systemImage:"arrow.clockwise") { store.refreshMachines(force:true) }
        .disabled(store.machines.loading)
    } label: {
      HStack(spacing:8) {
        Image(systemName:symbol).frame(width:20)
        if !compact {
          Text(verbatim:title).font(.callout).lineLimit(1).truncationMode(.middle)
          Spacer(minLength:0)
          if !all && !store.machines.local && store.machines.active?.fresh(at:epoch()) != true {
            Image(systemName:"exclamationmark.circle").foregroundStyle(.orange)
          }
          Image(systemName:"chevron.up.chevron.down").font(.caption)
        }
      }.padding(.horizontal,compact ? 0:10).frame(maxWidth:.infinity,minHeight:30)
        .background(panelSurface,in:RoundedRectangle(cornerRadius:7)).contentShape(Rectangle())
    }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
      .accessibilityIdentifier("dashboard.machinePicker")
      .accessibilityLabel("Choose computer").accessibilityValue(title)
      .help("Switch computers · " + title)
      .onHover { entered in if entered { store.refreshMachines() } }
  }
}

struct DashboardMachineHeading:View {
  @ObservedObject var store:Store
  var body:some View {
    HStack(spacing:6) {
      if let host = store.machines.active {
        Image(systemName:host.symbol)
        Text(verbatim:host.host).fontWeight(.medium).truncationMode(.middle)
        Text(host.platform).foregroundStyle(soft)
        if !host.managed { Text("Read only").foregroundStyle(soft) }
        if !host.fresh(at:epoch()) { Text(host.status(at:epoch())).foregroundStyle(.orange) }
      } else {
        Text(store.machines.title + " · Unavailable").foregroundStyle(.orange)
      }
    }.lineLimit(1).font(.callout)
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
    return Button {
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
      }.modifier(Panel()).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityHint("Open " + store.lastMachinePage.menuTitle + " on " + title)
  }
  private func localSummary(_ data:ViewData, now:Int) -> String {
    var text = String(data.meter.busyCount) + " busy"
    if let load = data.impact?.load, ExecutionSnapshot.state(load.t,now:now) == "fresh" {
      text += "   ·   AI CPU " + pct(load.machineShare) + "   ·   Memory " + bytes(load.memory)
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
          MachineList(now:data.meter.updated,state:store.inventory,local:data)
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
          MachineUsageContent(display:display,choose:nil)
        } else if [.local,.settings,.diagnostics].contains(page.area) {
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
          Plot(windows ? "AI transfers" : "AI process writes",accent,trend,"B/s",bars:true)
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
