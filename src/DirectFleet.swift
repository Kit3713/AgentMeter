import SwiftUI

final class DirectFleet: ObservableObject {
  @Published private(set) var peers=[FleetPeer]()
  @Published private(set) var messages=[String:String]()
  @Published private(set) var busy=Set<String>()
  @Published var revision=0
  @Published var adding=false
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
    let current=FleetHub.list()
    if peers != current { peers=current; revision+=1 }
    for peer in peers { poll(peer) }
  }
  func poll(_ peer:FleetPeer) {
    guard peers.contains(peer), !busy.contains(peer.id) else { return }
    let token=UUID()
    pending[peer.id]=token
    busy.insert(peer.id)
    DispatchQueue.global(qos:.utility).async {
      let response=FleetHub.pull(peer)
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
}

struct ConnectMachine: View {
  @ObservedObject var fleet:DirectFleet
  @Environment(\.dismiss) var dismiss
  @StateObject private var draft=FleetForm()
  private var peer:FleetPeer { FleetPeer(host:draft.name.trimmingCharacters(in:.whitespaces),windows:draft.windows,models:draft.models) }
  var body: some View {
    VStack(alignment:.leading,spacing:16) {
      Label("Add computer or server",systemImage:"desktopcomputer").font(.title2.bold())
      Text("Use an existing SSH connection, including over Tailscale. The other computer needs AgentMeter and a trusted login without a password prompt.").foregroundStyle(soft)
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
      Toggle("Include model names",isOn:$draft.models)
      Text("Every minute, collect usage, quotas, recent agent activity and resource impact while AgentMeter runs. Prompts, commands and credentials stay on the remote machine.").font(.callout).foregroundStyle(soft)
      if !draft.name.isEmpty && !peer.valid { Text("Use a short name, IPv4 address or SSH alias up to 32 characters.").foregroundStyle(.orange) }
      if fleet.peers.contains(where:{$0.id==peer.id}) { Text("Already added.").foregroundStyle(.orange) }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Connect") { fleet.add(peer); dismiss() }.keyboardShortcut(.defaultAction)
          .disabled(!peer.valid || fleet.peers.contains(where:{$0.id==peer.id}))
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
                  Text(verbatim:detail(key,row.values[key] ?? 0)).monospacedDigit()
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
