import SwiftUI

final class DirectFleet: ObservableObject {
  @Published private(set) var peers=[FleetPeer]()
  @Published private(set) var messages=[String:String]()
  @Published private(set) var busy=Set<String>()
  @Published var revision=0
  @Published var adding=false
  @Published var settingUp=false
  @Published var hubState=""
  func publish() {
    if HubRole.load() != nil && !Aggregator.claim() { hubState="Using background watcher or storage unavailable"; return }
    Aggregator.shared.tick(gui:true) { status in
      DispatchQueue.main.async { self.hubState=status }
    }
  }
  private var timer: Timer?
  private var pending=[String:UUID]()
  @Published var error=""
  func start() {
    guard timer==nil else { return }
    refresh()
    timer=Timer.scheduledTimer(withTimeInterval:60,repeats:true) { [weak self] _ in self?.refresh() }
    timer?.tolerance=5
  }
  func add(_ peer:FleetPeer) {
    guard peer.valid, peers.count<16, !peers.contains(where:{$0.id==peer.id}) else { return }
    do { try FleetHub.add(peer); peers=FleetHub.list(); error=""; poll(peer) }
    catch { self.error="Could not save this computer. Check the name and connection limit." }
  }
  func remove(_ peer:FleetPeer) {
    do { try FleetHub.remove(peer); error="" }
    catch { self.error="Unable to disconnect this computer."; return }
    peers=FleetHub.list()
    pending[peer.id]=nil
    busy.remove(peer.id)
    messages[peer.id]=nil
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
        case .failure(let reason): self.messages[peer.id]=reason.rawValue
        case .success:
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
  @Published var windows=true
  @Published var models=true
  @Published var hub=false
  @Published var exclude=""

  init(after setup:RemoteSetup? = nil) {
    guard let setup else { return }
    // Carry over the target OS only. A setup login can have much broader
    // access than an alias used for background reporting.
    windows = setup.os == "windows"
    models = false
  }
}

struct ConnectMachine: View {
  @ObservedObject var fleet:DirectFleet
  @Environment(\.dismiss) var dismiss
  @StateObject private var draft:FleetForm
  private let verifiedHost:String?
  init(fleet:DirectFleet,after setup:RemoteSetup? = nil) {
    self.fleet = fleet
    verifiedHost = setup?.host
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
        Text("Use an existing SSH connection, including over Tailscale. The other computer needs AgentMeter and a trusted login without a password prompt.").foregroundStyle(soft)
      }
      HStack {
        TextField("Computer name or SSH alias",text:$draft.name).textFieldStyle(.roundedBorder)
        if !draft.aliases.isEmpty {
          Menu("Saved computers") {
            ForEach(draft.aliases,id:\.self) { alias in Button(alias) { draft.name=alias } }
          }.fixedSize()
        }
      }
      Picker("System",selection:$draft.windows) {
        Text("Windows").tag(true)
        Text("Mac or Linux server").tag(false)
      }.pickerStyle(.segmented)
      Toggle("Link an aggregator",isOn:$draft.hub)
      if draft.hub {
        Text("Read its local and direct machines in one SSH request. Enter this computer’s name on the aggregator to avoid counting it twice.").foregroundStyle(soft)
        TextField("This computer’s name there (optional)",text:$draft.exclude).textFieldStyle(.roundedBorder)
      } else { Toggle("Include model names",isOn:$draft.models) }
      Text("Every minute, collect usage, quotas, recent agent activity and resource impact while AgentMeter runs. Prompts, commands and credentials stay on the remote machine.").font(.callout).foregroundStyle(soft)
      if !draft.name.isEmpty && !peer.valid { Text("Use a short name, IPv4 address or SSH alias up to 32 characters.").foregroundStyle(.orange) }
      if fleet.peers.contains(where:{$0.id==peer.id}) { Text("Already added.").foregroundStyle(.orange) }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Connect") { fleet.add(peer); dismiss() }.keyboardShortcut(.defaultAction)
          .disabled(!peer.valid || fleet.peers.count >= 16 || fleet.peers.contains(where:{$0.id==peer.id}))
      }
    }.padding(24).frame(width:490).onAppear { draft.aliases=FleetPeer.saved }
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
            HStack {
              Text(verbatim:row.label).lineLimit(1).truncationMode(.middle)
              Spacer()
              Text(verbatim:summary(row,group)).foregroundStyle(accent).monospacedDigit()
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
  @Published var plan=RemoteSetup()
  @Published var review=false
  @Published var working=false
  @Published var result=""
  @Published var completed=false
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
    let task=plan
    working=true
    DispatchQueue.global(qos:.utility).async {
      let message=task.apply()
      DispatchQueue.main.async {
        self.working=false
        self.completed=message==nil
        self.result=message.map { $0+" Check earlier steps before retrying." } ??
          (task.host+" verified. "+(task.start ? "Watcher configured. " : "Run the dashboard or fleet watch there for continuous data. ")+"Choose a reporting connection for this computer when ready.")
      }
    }
  }
}

struct RemoteSetupView: View {
  @Environment(\.dismiss) var dismiss
  @ObservedObject var fleet:DirectFleet
  @State private var connecting = false
  @StateObject private var form=SetupForm()
  var body:some View {
    if connecting && form.completed {
      ConnectMachine(fleet:fleet,after:form.plan)
    } else { setup }
  }
  private var setup:some View {
    VStack(alignment:.leading,spacing:14) {
      Label("Set up a machine over SSH",systemImage:"desktopcomputer").font(.title2.bold())
      if form.review {
        Text(form.plan.preview).lineSpacing(5)
        if !form.result.isEmpty { Text(form.result).foregroundStyle(form.completed ? accent : .orange) }
        HStack {
          if form.working { ProgressView().controlSize(.small); Text("Applying setup…") }
          Spacer()
          if form.completed && form.plan.phone { Button("Copy phone path") { form.copyPath() } }
          if form.completed {
            Button("Done") { dismiss() }
            if fleet.peers.count < 16 {
              Button("Set up viewing…") { connecting = true }.buttonStyle(.borderedProminent)
            }
          }
          else {
            Button("Back") { form.review=false; form.result="" }
            Button("Apply to "+form.plan.host) { form.apply() }.buttonStyle(.borderedProminent)
          }
        }.disabled(form.working)
      } else {
        Text("Set up one computer you administer. Review the plan before applying changes.").foregroundStyle(soft)
        TextField("Trusted SSH alias",text:$form.plan.host)
        Picker("Target system",selection:$form.plan.os) {
          Text("Linux").tag("linux"); Text("macOS").tag("macos"); Text("Windows").tag("windows")
        }.pickerStyle(.segmented)
        Toggle("Install matching release for this user",isOn:$form.plan.install)
        Divider()
        TextField("Aggregator name (optional)",text:$form.plan.hub)
        Toggle("Private phone summary",isOn:$form.plan.phone)
        Toggle("Read-only SSH fleet export",isOn:$form.plan.share)
        Divider()
        TextField("Peer SSH alias on the target (optional)",text:$form.plan.peer)
        Toggle("Peer is another aggregator",isOn:$form.plan.link)
        Toggle("Peer runs Windows",isOn:$form.plan.windows)
        Toggle("Start watcher at user login",isOn:$form.plan.start)
        if form.plan.command==nil {
          Text("Use short aliases. Set an aggregator name together with at least one sharing option.").font(.caption).foregroundStyle(soft)
        }
        HStack {
          Spacer()
          Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
          Button("Review") { form.review=true }.disabled(form.plan.command==nil).keyboardShortcut(.defaultAction)
        }
      }
    }.padding(24).frame(width:510).textFieldStyle(.roundedBorder).interactiveDismissDisabled(form.working)
  }
}
