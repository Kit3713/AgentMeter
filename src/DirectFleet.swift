import SwiftUI
import AgentMeterCore

/// A reporting login is context for setup, never an installation credential.
/// Only a direct report from the same saved connection can describe the target.
struct ReporterSetupTarget:Identifiable {
  let id = UUID()
  let peer:FleetPeer?
  let os:String
  let failure:FleetPeer.Failure?
  private let report:MachineReport?
  var observed:Int? { report?.timestamp }

  init(peer:FleetPeer? = nil,os:String = "linux",inventory:MachineReport.Inventory = .init(),
       failure:FleetPeer.Failure? = nil) {
    self.peer = peer
    self.failure = failure
    report = peer.flatMap { peer -> MachineReport? in
      guard peer.valid, peer.hub != true, inventory.connections[peer.id] == "ssh",
            let report = inventory.items.first(where:{ $0.id == peer.id }),
            (report.platform == "Windows") == peer.windows, report.valid else { return nil }
      return report
    }
    self.os = report?.platform.lowercased() ?? (peer?.windows == true ? "windows" : os)
  }

  func current(at now:Int) -> Bool {
    failure != .missing && failure != .revoked && report?.fresh(now) == true
  }

  func status(at now:Int) -> String {
    if failure == .missing { return "No AgentMeter CLI found for the reporting login. Check the system or set up the reporter." }
    if failure == .revoked { return "Enrollment revoked. Restore access on the reporter first." }
    guard let report else {
      return failure == .unavailable ? "Check the SSH alias and trusted host key. Installation status is unknown." :
        "No direct report to confirm the CLI or local history."
    }
    let observed = report.timestamp
    let release = report.agentMeterVersion.map { "AgentMeter " + $0 } ?? "AgentMeter"
    let age = observed > now+10 ? "check clock" : duration(now-observed) + " ago"
    guard current(at:now) else { return "Last report · " + release + " · " + age + " · current collector unknown" }
    let state:String
    switch report.collectorState {
    case "desktop": state = "Desktop collector"
    case "history": state = "Local history reported"
    case "on-demand": state = "On-demand sample · continuous collection unconfirmed"
    default: state = report.collectorSnapshot == true ? "Recent collector snapshot" : "Continuous collection unconfirmed"
    }
    var text = release + " · " + state + " · " + age
    if let historyAt = report.lastHistoryAt, historyAt > 0, historyAt <= now+10 {
      text += " · Last history " + duration(now-historyAt) + " ago"
    }
    return text
  }
}

final class DirectFleet: ObservableObject {
  @Published private(set) var peers=[FleetPeer]()
  @Published private(set) var messages=[String:String]()
  @Published private(set) var failures=[String:FleetPeer.Failure]()
  @Published private(set) var busy=Set<String>()
  @Published var revision=0
  @Published var adding=false
  @Published var setup:ReporterSetupTarget?
  @Published var hubState=""
  func publish() {
    if HubRole.load() != nil && !Aggregator.claim() { hubState="Using background watcher or storage unavailable"; return }
    Aggregator.shared.tick(gui:true) { status in
      DispatchQueue.main.async { self.hubState=status }
    }
  }
  private var timer: Timer?
  private var pending=[String:UUID]()
  private var systems=[String:String]()
  @Published var error=""
  func start() {
    guard timer==nil else { return }
    refresh()
    timer=Timer.scheduledTimer(withTimeInterval:60,repeats:true) { [weak self] _ in self?.refresh() }
    timer?.tolerance=5
  }
  func add(_ peer:FleetPeer,os:String) {
    guard peer.valid, peers.count<16, !peers.contains(where:{$0.id==peer.id}) else { return }
    do {
      try FleetHub.add(peer)
      systems[peer.host] = os
      peers = FleetHub.list()
      error = ""
      poll(peer)
    }
    catch { self.error="Could not save this computer. Check the name and connection limit." }
  }
  func target(_ peer:FleetPeer,in inventory:MachineReport.Inventory) -> ReporterSetupTarget {
    ReporterSetupTarget(peer:peer,os:systems[peer.host] ?? "linux",inventory:inventory,failure:failures[peer.id])
  }
  func remove(_ peer:FleetPeer) {
    do { try FleetHub.remove(peer); error="" }
    catch { self.error="Unable to disconnect this computer."; return }
    peers=FleetHub.list()
    pending[peer.id]=nil
    busy.remove(peer.id)
    messages[peer.id]=nil
    failures[peer.id]=nil
    systems[peer.host]=nil
    revision+=1
  }
  func refresh() {
    publish()
    let current=FleetHub.list()
    if peers != current { peers=current; revision+=1 }
    for peer in peers { poll(peer, automatic: true) }
    if let folder = MachineReport.folder, Aggregator.claim() {
      DispatchQueue.global(qos: .utility).async {
        do { try FleetTimeline.recordFolder(folder, now: epoch()) }
        catch { DispatchQueue.main.async { self.error = "Unable to update shared history." } }
      }
    }
  }
  @Published var pausedIDs=Set<String>()
  func togglePolling(_ peer:FleetPeer) {
    do {
      let value = !FleetHub.paused(peer)
      try FleetHub.pause(peer,value)
      error=""
      if value { pausedIDs.insert(peer.id) }
      else { pausedIDs.remove(peer.id); poll(peer) }
    } catch { self.error="Could not change polling for this connection." }
  }
  func poll(_ peer:FleetPeer, automatic: Bool = false) {
    guard peers.contains(peer), !busy.contains(peer.id) else { return }
    if FleetHub.paused(peer) { pausedIDs.insert(peer.id); return }
    pausedIDs.remove(peer.id)
    guard Aggregator.claim() else { messages[peer.id]="Using background watcher or storage unavailable"; return }
    let token=UUID()
    pending[peer.id]=token
    busy.insert(peer.id)
    DispatchQueue.global(qos:.utility).async {
      let response=FleetHub.pull(peer, automatic: automatic)
      DispatchQueue.main.async {
        guard self.pending[peer.id]==token else { return }
        self.pending[peer.id]=nil
        self.busy.remove(peer.id)
        switch response {
        case .failure(let reason):
          if reason != .deferred || self.failures[peer.id] == nil {
            self.failures[peer.id]=reason
            self.messages[peer.id]=reason.rawValue
          }
          if reason == .sync { self.revision+=1 }
        case .success:
          self.failures[peer.id]=nil
          self.messages[peer.id]="Updated "+Date().formatted(date:.omitted,time:.standard)
          self.revision+=1
        }
      }
    }
  }
}

final class FleetForm: ObservableObject {
  @Published var aliases=[String]()
  @Published var name=""
  @Published var os="windows"
  var windows:Bool { os == "windows" }
  @Published var models=true
  @Published var hub=false
  @Published var exclude=""

  init(after setup:RemoteSetup? = nil) {
    guard let setup else { return }
    // Carry over the target OS only. A setup login can have much broader
    // access than an alias used for background reporting.
    os = setup.os
    models = false
  }
}

struct ConnectMachine: View {
  @ObservedObject var fleet:DirectFleet
  @Environment(\.dismiss) var dismiss
  @StateObject private var draft:FleetForm
  @State private var verifiedHost:String?
  @State private var target:ReporterSetupTarget?
  let inventory:MachineReport.Inventory
  init(fleet:DirectFleet,after setup:RemoteSetup? = nil,inventory:MachineReport.Inventory = .init()) {
    self.fleet = fleet
    self.inventory = inventory
    _verifiedHost = State(initialValue:setup?.host)
    _draft = StateObject(wrappedValue:FleetForm(after:setup))
  }
  private var peer:FleetPeer { FleetPeer(host:draft.name.trimmingCharacters(in:.whitespaces),windows:draft.windows,models:!draft.hub && draft.models,hub:draft.hub ? true:nil,exclude:draft.hub && !draft.exclude.isEmpty ? draft.exclude:nil) }
  var body: some View {
    VStack(alignment:.leading,spacing:16) {
      Label("Add computer or server",systemImage:"desktopcomputer").font(.title2.bold())
      if let verifiedHost {
        Text("Setup verified for \(verifiedHost). Choose the trusted SSH alias for viewing. Prefer an account or key restricted to AgentMeter reports.").foregroundStyle(soft)
        Text("Connecting adds shared readings. Detailed tabs need separate permission on the reporter.").font(.callout).foregroundStyle(soft)
      } else {
        Text("Use a trusted SSH alias that can read AgentMeter reports without a password prompt. Connecting reads snapshots. Continuous history runs on the other computer.").foregroundStyle(soft)
      }
      HStack {
        TextField("Computer name or SSH alias",text:$draft.name).textFieldStyle(.roundedBorder)
        if !draft.aliases.isEmpty {
          Menu("Saved computers") {
            ForEach(draft.aliases,id:\.self) { alias in Button(alias) { draft.name=alias } }
          }.fixedSize()
        }
      }
      Picker("System",selection:$draft.os) {
        Text("Windows").tag("windows")
        Text("macOS").tag("macos")
        Text("Linux").tag("linux")
      }.pickerStyle(.segmented)
      Toggle("Link an aggregator",isOn:$draft.hub)
      if draft.hub {
        Text("Read its local and direct machines in one SSH request. Enter this computer’s name on the aggregator to avoid counting it twice.").foregroundStyle(soft)
        TextField("This computer’s name there (optional)",text:$draft.exclude).textFieldStyle(.roundedBorder)
      } else { Toggle("Include model names",isOn:$draft.models) }
      Text("Every minute, collect usage, quotas, recent agent activity and resource impact while AgentMeter runs. Prompts, commands and credentials stay on the remote machine.").font(.callout).foregroundStyle(soft)
      if verifiedHost == nil {
        HStack {
          Button("Set up reporter…") {
            let alias = peer.valid ? peer : nil
            let saved = fleet.peers.first { $0.host == alias?.host }
            target = ReporterSetupTarget(peer:saved ?? alias,os:draft.os,
              inventory:saved == nil ? .init() : inventory,failure:saved.flatMap { fleet.failures[$0.id] })
          }
          Text("Install the CLI or keep local history on a computer you administer.").font(.callout).foregroundStyle(soft)
        }
      }
      if !draft.name.isEmpty && !peer.valid { Text("Use a short name, IPv4 address or SSH alias up to 32 characters.").foregroundStyle(.orange) }
      if fleet.peers.contains(where:{$0.id==peer.id}) { Text("Already added.").foregroundStyle(.orange) }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Connect") { fleet.add(peer,os:draft.os); dismiss() }.keyboardShortcut(.defaultAction)
          .disabled(!peer.valid || fleet.peers.count >= 16 || fleet.peers.contains(where:{$0.id==peer.id}))
      }
    }.padding(24).frame(width:510).onAppear { draft.aliases=FleetPeer.saved }
      .sheet(item:$target) { selection in
        RemoteSetupView(fleet:fleet,target:selection,inventory:inventory) { plan in
          // Preserve the viewing draft. Never copy the setup SSH login.
          verifiedHost = plan.host
          draft.os = plan.os
          target = nil
        }
      }
  }
}

struct FleetMetrics: View {
  let groups:[String:[FleetReading]]
  let now:Int
  private let names=["usage":"Token usage","models":"Models","agents":"Busy and recent sessions","processes":"AI processes","quotas":"Subscription windows"]
  private func summary(_ row:FleetReading,_ group:String) -> String {
    let v=row.values
    if group=="quotas" {
      let window=v["minutes"]==300 ? "5h" : "7d"
      if v["uncapped"]==1 { return window+" · Unlimited" }
      return window+" · "+pct(v["remainingPct"])+" left"
    }
    if group=="processes" { return "CPU "+pct(v["cpuPct"])+"   ·   Memory "+bytes(v["memoryBytes"].map(Int.init)) }
    let state=group=="agents" ? (v["running"]==1 ? "Busy · " : "Recent · ") : ""
    return state+(v["total"].map{Int($0).formatted()+" tokens"} ?? "—")
  }
  private func detail(_ key:String,_ value:Double) -> String {
    if ["observed","reset","last","busySince","peakMinuteAt"].contains(key),value>0,value<4102444800 {
      return Date(timeIntervalSince1970:value).formatted(date:.abbreviated,time:.standard)
    }
    if key.hasSuffix("USD") { return APICost.usd(value) }
    if key.hasSuffix("Pct") { return pct(value) }
    if key.hasSuffix("Bps") { return bytes(Int(value))+"/s" }
    if key=="memoryBytes" { return bytes(Int(value)) }
    return value.formatted(.number.precision(.fractionLength(0...4)))
  }
  private func detail(_ key:String,_ row:FleetReading) -> String {
    if key == "cached" { return row.cacheLabel }
    if key == "cachePct" {
      guard row.cacheReading.value != nil else { return "—" }
      return pct(row.values[key]) + (row.cachePartial ? "*" : "")
    }
    guard let value = row.values[key] else { return "—" }
    return detail(key,value)
  }
  private func list(_ rows:[FleetReading],_ group:String) -> some View {
    DisclosureGroup("\(names[group] ?? group) · \(rows.count)") {
      LazyVStack(alignment:.leading,spacing:8) {
        ForEach(rows.indices,id:\.self) { index in
          let row=rows[index]
          DisclosureGroup {
            LazyVGrid(columns:[GridItem(.adaptive(minimum:175),alignment:.leading)],alignment:.leading,spacing:10) {
              ForEach(row.values.keys.sorted().filter{$0 != "sourceIndex"},id:\.self) { key in
                VStack(alignment:.leading,spacing:2) {
                  Text(key.replacingOccurrences(of:"([a-z])([A-Z])",with:"$1 $2",options:.regularExpression).capitalized).font(.caption).foregroundStyle(soft)
                  Text(verbatim:detail(key,row)).monospacedDigit()
                }
              }
              if row.values["cached"] != nil {
                VStack(alignment:.leading,spacing:2) {
                  Text("Cache coverage").font(.caption).foregroundStyle(soft)
                  Text(verbatim:row.cacheReading.coverageLabel).monospacedDigit()
                }
              }
            }.padding(.vertical,8)
          } label: {
            VStack(alignment:.leading,spacing:4) {
              HStack {
                Text(verbatim:row.label).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(verbatim:summary(row,group)).foregroundStyle(accent).monospacedDigit()
              }
              if group == "quotas",let pace = PlanPaceText.current(row.quotaPace(at:now),at:now) {
                Text(verbatim:"At current pace · " + pace.title).fontWeight(.medium).foregroundStyle(pace.tint)
                Text(verbatim:pace.detail).font(.caption).foregroundStyle(soft)
              }
            }
          }.font(.callout)
        }
      }.padding(.top,6)
    }
  }
  var body: some View {
    ForEach(FleetReading.groups,id:\.self) { group in
      let rows=(groups[group] ?? []).filter { group != "quotas" || $0.current(now) }
      if !rows.isEmpty { list(rows,group) }
    }
  }
}

final class HubForm: ObservableObject {
  @Published var role=HubRole.load()
  @Published var name=HubRole.load()?.name ?? ""
  @Published var phone=HubRole.load()?.phone ?? false
  @Published var share=HubRole.load()?.share ?? false
  @Published var note=""
}

struct HubSettings: View {
  @ObservedObject var direct:DirectFleet
  @StateObject private var form=HubForm()
  var body:some View {
    DisclosureGroup {
      VStack(alignment:.leading,spacing:10) {
        Text("Collect once here while AgentMeter runs. Choose an always-on computer to keep readings available when a laptop sleeps.").foregroundStyle(soft)
        TextField("Unique machine name, for example studio-server",text:$form.name).textFieldStyle(.roundedBorder)
        Toggle("Serve phone summary on 127.0.0.1:8098",isOn:$form.phone)
        Toggle("Allow fleet export over existing SSH connections",isOn:$form.share)
        Text("Phone includes linked fleets. SSH exports this computer and direct machines only. Neither includes session titles or model names.").font(.callout).foregroundStyle(soft)
        HStack {
          Button(form.role?.phone==true && form.phone ? "Save and rotate phone path" : "Enable aggregator") {
            do {
              try HubRole.set(form.name,phone:form.phone,share:form.share)
              form.role=HubRole.load(); form.note=""; direct.publish()
            } catch { form.note="Choose a unique machine name and check storage access." }
          }.disabled(!MachineReport.validName(form.name) || !(form.phone || form.share))
          if form.role != nil {
            Button("Turn off") {
              do { try HubRole.off(); form.role=nil; form.note=""; direct.publish() }
              catch { form.note="Could not disable the aggregator." }
            }
          }
        }
        if form.role?.phone==true {
          Text("Point a private HTTPS proxy on your LAN or VPN at http://127.0.0.1:8098. Append this secret path to the HTTPS address on your phone.").foregroundStyle(soft)
          Button("Copy private phone path") {
            guard let r=HubRole.load(),r.phone else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("/"+r.key+"/feed.json",forType:.string)
            form.note="Private path copied."
          }
        }
        if !form.note.isEmpty { Text(form.note).font(.callout) }
      }.padding(.top,8)
    } label: {
      Label("Fleet aggregator",systemImage:"point.3.connected.trianglepath.dotted").bold()
      Spacer()
      Text(form.role.map{$0.name+" · "+direct.hubState} ?? "Off").foregroundStyle(soft)
    }.onChange(of:direct.hubState) { _,_ in form.role=HubRole.load() }
  }
}

final class SetupForm: ObservableObject {
  private let original:ReporterSetupTarget
  @Published private(set) var target:ReporterSetupTarget
  @Published var plan:RemoteSetup
  @Published private(set) var reviewedPlan:RemoteSetup?
  @Published var working=false
  @Published var result=""
  @Published var completed=false

  init(target:ReporterSetupTarget = .init()) {
    original = target
    self.target = target
    plan = RemoteSetup(os:target.os)
  }

  func identify(_ peers:[FleetPeer],inventory:MachineReport.Inventory,failures:[String:FleetPeer.Failure]) {
    if original.peer == nil {
      if let match = peers.first(where:{ $0.host.caseInsensitiveCompare(plan.host) == .orderedSame }) {
        target = ReporterSetupTarget(peer:match,inventory:inventory,failure:failures[match.id])
        plan.os = target.os
      } else { target = original }
    }
    if alreadyInstalled(at:epoch()) { plan.install = false }
  }

  var sameLogin:Bool {
    guard let peer = target.peer else { return false }
    return peer.host.caseInsensitiveCompare(plan.host) == .orderedSame
  }
  func alreadyInstalled(at now:Int) -> Bool { sameLogin && target.current(at:now) }
  func canReview(at now:Int) -> Bool {
    guard !working, !completed, plan.command != nil, !plan.history || plan.start else { return false }
    if sameLogin && target.failure == .revoked { return false }
    return !plan.install || !alreadyInstalled(at:now)
  }
  func start(_ value:Bool) {
    plan.start = value
    if !value { plan.history = false }
  }
  func reviewed() {
    guard canReview(at:epoch()) else { return }
    reviewedPlan = plan
  }
  func edit() {
    guard !working, !completed else { return }
    reviewedPlan = nil
    result = ""
  }
  func copyPath() {
    let host=plan.target
    working=true
    DispatchQueue.global(qos:.utility).async {
      let path=host.phonePath()
      DispatchQueue.main.async {
        self.working=false
        guard let path else { self.result="Check SSH access and the remote phone setting."; return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path,forType:.string)
        self.result="Private path copied. Append it to the remote machine’s private HTTPS address."
      }
    }
  }
  func apply() {
    guard let task = reviewedPlan, canReview(at:epoch()), plan.host == task.host,
          plan.command == task.command else { return }
    working=true
    DispatchQueue.global(qos:.utility).async {
      let message=task.apply()
      DispatchQueue.main.async {
        self.working=false
        self.completed=message==nil
        let status = task.history ? "Watcher configured to keep local history." :
          task.start ? "Watcher configured to poll saved peers. Local history was not enabled." :
          "Existing background settings were left unchanged."
        self.result=message.map { $0+" Check earlier steps before retrying." } ??
          (task.host+" verified. "+status+" Viewing access is unchanged.")
      }
    }
  }
}

struct RemoteSetupView: View {
  @Environment(\.dismiss) var dismiss
  @ObservedObject var fleet:DirectFleet
  @State private var connecting = false
  @StateObject private var form:SetupForm
  private let inventory:MachineReport.Inventory
  private let returnToViewing:((RemoteSetup)->Void)?

  init(fleet:DirectFleet,target:ReporterSetupTarget = .init(),inventory:MachineReport.Inventory = .init(),
       returnToViewing:((RemoteSetup)->Void)? = nil) {
    self.fleet = fleet
    self.inventory = inventory
    self.returnToViewing = returnToViewing
    _form = StateObject(wrappedValue:SetupForm(target:target))
  }
  var body:some View {
    if connecting && form.completed {
      ConnectMachine(fleet:fleet,after:form.plan)
    } else { setup }
  }
  private var setup:some View {
    VStack(alignment:.leading,spacing:12) {
      Label("Set up reporter",systemImage:"desktopcomputer").font(.title2.bold())
      if let review = form.reviewedPlan {
        Text(review.preview).lineSpacing(5).fixedSize(horizontal:false,vertical:true)
        if !form.result.isEmpty { Text(form.result).foregroundStyle(form.completed ? accent : .orange) }
        HStack {
          if form.working { ProgressView().controlSize(.small); Text("Applying setup…") }
          Spacer()
          if form.completed && form.plan.phone { Button("Copy phone path") { form.copyPath() } }
          if form.completed {
            Button("Done") { dismiss() }
            if let returnToViewing {
              Button("Set up viewing…") { returnToViewing(form.plan) }.buttonStyle(.borderedProminent)
            } else if let peer = form.target.peer, fleet.peers.contains(peer) {
              Button("Refresh report") { fleet.poll(peer); dismiss() }.buttonStyle(.borderedProminent)
                .disabled(fleet.pausedIDs.contains(peer.id) || fleet.busy.contains(peer.id))
            } else if fleet.peers.count < 16 {
              Button("Set up viewing…") { connecting = true }.buttonStyle(.borderedProminent)
            }
          }
          else {
            Button("Back") { form.edit() }
            Button("Apply to "+review.host) { form.apply() }.buttonStyle(.borderedProminent)
          }
        }.disabled(form.working)
      } else {
        if let peer = form.target.peer {
          VStack(alignment:.leading,spacing:4) {
            Text(verbatim:"Viewing login · " + peer.host).fontWeight(.medium)
            Text(verbatim:form.target.status(at:epoch())).font(.callout).foregroundStyle(soft)
          }
        }
        Text("Use a trusted setup login for a computer you administer. Your viewing login, SSH keys and Fleet permissions stay unchanged.")
          .font(.callout).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
        TextField("Setup SSH alias",text:$form.plan.host)
          .onChange(of:form.plan.host) { _,_ in
            form.identify(fleet.peers,inventory:inventory,failures:fleet.failures)
          }
        Picker("Target system",selection:$form.plan.os) {
          Text("Linux").tag("linux"); Text("macOS").tag("macos"); Text("Windows").tag("windows")
        }.pickerStyle(.segmented)
        VStack(alignment:.leading,spacing:6) {
          let installed = form.alreadyInstalled(at:epoch())
          let package = form.plan.os == "macos" ? "AgentMeter app and CLI" : "AgentMeter CLI"
          Toggle("Install " + package + " " + String(AM_VERSION) + " for this user",isOn:$form.plan.install)
            .disabled(installed)
          Text(installed ? "An existing CLI was detected for this login. Setup will reuse it." :
            form.plan.os == "linux" ? "Headless Linux uses the CLI only. Leave this off to use an existing installation." :
            "Leave this off to use an existing installation. Setup preserves installed copies.")
            .font(.caption).foregroundStyle(soft)
        }
        VStack(alignment:.leading,spacing:6) {
          Toggle("Start the Fleet watcher",isOn:Binding(get:{ form.plan.start },set:form.start))
          Toggle("Keep local history",isOn:$form.plan.history).disabled(!form.plan.start).padding(.leading,20)
          Text("The watcher polls saved peers. Turn on local history to record usage and one resource sample per minute on that computer, even with the dashboard closed. Model sharing stays unchanged.")
            .font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
        }
        DisclosureGroup("Optional aggregator and peer settings") {
          VStack(alignment:.leading,spacing:7) {
            TextField("Aggregator name",text:$form.plan.hub)
            HStack {
              Toggle("Private phone summary",isOn:$form.plan.phone)
              Toggle("Read-only SSH fleet export",isOn:$form.plan.share)
            }
            TextField("Peer SSH alias on the target",text:$form.plan.peer)
            HStack {
              Toggle("Peer is another aggregator",isOn:$form.plan.link)
              Toggle("Peer runs Windows",isOn:$form.plan.windows)
            }
          }.padding(.top,6)
        }
        if !form.plan.host.isEmpty && form.plan.command == nil {
          Text("Use short aliases. An aggregator needs a name and a sharing option. Peer settings need a peer alias.").font(.caption).foregroundStyle(.orange)
        }
        HStack {
          Spacer()
          Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
          Button("Review") { form.reviewed() }.disabled(!form.canReview(at:epoch())).keyboardShortcut(.defaultAction)
        }
      }
    }.padding(22).frame(width:535).textFieldStyle(.roundedBorder).interactiveDismissDisabled(form.working)
  }
}
