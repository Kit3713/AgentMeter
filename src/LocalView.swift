import SwiftUI

struct LocalView: View {
  @ObservedObject var store: Store
  let d: ViewData
  var body: some View {
    HStack {
      TimelineView(.periodic(from:.now,by:5)) { clock in
        let state = ExecutionSnapshot.state(d.impact?.load.t,now:stamp(clock.date))
        Text("This Mac · " + (state == "fresh" ? "Live" : "Last sample") + " · up to \(store.chartMinutes) min")
          .foregroundStyle(soft)
      }
      Spacer()
      Button("View all machines in Fleet") { store.show(8) }
    }
      ScrollView {
        VStack(alignment:.leading, spacing:14) {
          if let impact = d.impact {
            RuntimePanel(store:store, impact:impact, samples:store.liveTrend(d))
          } else {
            Button("Enable process monitoring in Settings…") { store.show(6) }
          }
          if !Savings.indices.isEmpty { LocalSavings(now:d.meter.updated,store:store) }
          LocalTokens(store:store,meter:d.meter,rates:d.localRates)
          Text("Closing the window keeps monitoring active. Click the Dock icon to reopen it or press ⌘Q to quit.")
            .font(.caption).foregroundStyle(soft)
        }
      }
  }
}

/// Only the local runtime slice belongs here. System and other client
/// estimates retain their separate labels in Performance.
struct RuntimePowerSummary:View {
  let power:ObjectMap
  let host:String
  let sample:Int
  let current:(Int)->Bool
  let open:()->Void

  var body:some View {
    if let value = power["local"] as? String, !value.isEmpty {
      let context = ["localNote","source","coverage"].compactMap { power[$0] as? String }
        .filter { !$0.isEmpty }.joined(separator:" · ")
      TimelineView(.periodic(from:.now,by:5)) { clock in
        let now = stamp(clock.date)
        let valid = current(now)
        let age = sample > now+10 ? "Check clock" : duration(now-sample) + " ago"
        VStack(alignment:.leading,spacing:5) {
          HStack(spacing:9) {
            Label("Estimated local runtime power",systemImage:"bolt").font(.headline)
            Text(verbatim:value).font(.headline.monospacedDigit()).foregroundStyle(valid ? accent : soft)
            Spacer(minLength:0)
            Text(verbatim:[host,valid ? age:"Historical · " + age].joined(separator:" · "))
              .font(.caption).foregroundStyle(valid ? soft : .orange)
            Button("Open Performance",action:open).fixedSize()
          }
          if !context.isEmpty {
            Text(verbatim:context).font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
          }
        }.help((power["notes"] as? [String] ?? []).joined(separator:"\n"))
      }.modifier(Panel())
    }
  }
}

struct MachineRuntimePower:View {
  @EnvironmentObject var store:Store
  let host:DashboardMachine

  var body:some View {
    if let panel = host.display(.performance)?["activity"] as? ObjectMap,
       let power = panel["power"] as? ObjectMap, let sample = panel["sample"] as? ObjectMap,
       let at = sample["at"] as? Int, at > 0 {
      RuntimePowerSummary(power:power,host:host.host,sample:at,current:{ now in
        host.fresh(at:now) && panel["historical"] as? Bool != true && now < (sample["freshUntil"] as? Int ?? 0)
      },open:{
        guard store.machines.active?.id == host.id else { return }
        store.navigate(.performance)
      })
    }
  }
}

private struct RuntimeGPU: View {
  let load: Load
  let samples: [Load]
  var body: some View {
    // Keep only the current continuous run of worker readings.
    let gpu = samples.reversed().prefix { $0.runtimeGPUMsPerSecond != nil }.reversed()
      .compactMap { s in s.runtimeGPUMsPerSecond.map { (s.t,$0) } }
    VStack(alignment:.leading,spacing:9) {
      HStack {
        Image(systemName:"cpu").foregroundStyle(accent)
        Text("Local worker GPU").font(.headline)
        Spacer()
        Text(load.workerStatus).monospacedDigit().foregroundStyle(soft)
      }
      if load.runtimeGPUMsPerSecond != nil && !gpu.isEmpty {
        Plot("Worker GPU time · ms/s",accent,gpu,"gpu").frame(height:126)
      }
      Text("Only named model workers count here. App graphics and whole-Mac activity appear in Performance. GPU time alone cannot confirm inference.")
        .font(.caption).foregroundStyle(soft)
    }.modifier(Panel())
  }
}

private struct RuntimePanel: View {
  @ObservedObject var store: Store
  let impact: Impact
  let samples: [Load]
  var body: some View {
    let l = impact.load
    let clients = impact.localClients("memory")
    let cpu = ChartGeometry.timeline(samples) { $0.share($0.runtimeCPU) }
    let ram = ChartGeometry.timeline(samples) { $0.runtimeMemory.map(Double.init) }
    MetricStrip {
      Stat("Runtime CPU",pct(l.share(l.runtimeCPU)),l.coreLabel(l.runtimeCPU) + " cores")
      Stat("Runtime RAM",bytes(l.runtimeMemory),"Process footprints",palette[3])
      Stat("Reads / sec",ChartGeometry.rateLabel(l.storageRate(\.runtimeRead)),"All volumes",palette[0])
      Stat("Writes / sec",ChartGeometry.rateLabel(l.storageRate(\.runtimeWritten)),"All volumes",palette[1])
    }
    if let power = PowerPresentation.local(l,now:epoch()) {
      RuntimePowerSummary(power:power,host:"This Mac",sample:l.t,current:{
        ExecutionSnapshot.state(l.t,now:$0) == "fresh"
      },open:{ store.navigate(.performance) })
    }
    RuntimeGPU(load:l,samples:samples)
    if !clients.isEmpty || !cpu.isEmpty || !ram.isEmpty {
      HStack {
        Plot("Runtime CPU · Mac",accent,cpu,"%")
        Plot("Runtime memory",palette[3],ram,"B")
      }.frame(height:155)
    }
    VStack(alignment:.leading,spacing:9) {
      HStack {
        Text("Detected runtimes").font(.headline)
        Spacer()
        Text("Part of AI totals").foregroundStyle(soft)
      }
      if clients.isEmpty {
        Text("No recognized runtime is visible. Start a local model server or open LM Studio, then wait for two samples.").foregroundStyle(soft)
      }
      ForEach(clients) { c in
        let workers = impact.rows.filter { $0.provider == c.id && $0.gpuScope == "worker" }
        let workerGPU = ClientLoad(c.id, workers).gpuMsPerSecond
        Button {
          store.show(1)
          store.grouped = false
          store.provider = c.id
          store.sorting = "GPU"
          store.span = "Live"
          store.processSearch = ""
          store.processScope = "All"
        } label: {
          HStack {
            Image(systemName:"cpu").foregroundStyle(accent)
            Text(c.id).bold().frame(width:125,alignment:.leading)
            Text(workers.isEmpty ? "No named worker" : gpuText(workerGPU) + " worker ms/s").foregroundStyle(palette[2])
            Spacer()
            Text(pct(l.share(c.cpu)) + " CPU").frame(width:95,alignment:.trailing)
            Text(bytes(c.memory)).frame(width:94,alignment:.trailing)
            Text(ChartGeometry.rateLabel(c.written,l.seconds) + "/s written").frame(width:150,alignment:.trailing)
            Image(systemName:"chevron.right").foregroundStyle(soft)
          }.lineLimit(1).monospacedDigit().padding(.vertical,5).contentShape(Rectangle())
        }.buttonStyle(.plain).help("Inspect processes for " + c.id)
      }
      Text("Runtime processes can be idle or serving remote requests. CPU and memory alone cannot establish token counts or GPU load.")
        .font(.caption).foregroundStyle(soft)
    }.modifier(Panel())
  }
}

private struct LocalSavings: View {
  let now: Int
  @ObservedObject var store: Store
  var savings: Savings? { store.savings }
  var failed: Bool { store.savingsFailed }
  var body: some View {
    VStack(alignment:.leading,spacing:10) {
      HStack {
        Text("Local AI savings · estimated Claude API cost").font(.headline)
        Spacer()
        if let first = savings?.first {
          Text("Recorded since " + dateAt(first).formatted(date:.abbreviated,time:.omitted)).foregroundStyle(soft)
        }
      }
      if let savings, savings.first != nil {
        row("USD · list prices",savings.periods.map(\.id),soft)
        ForEach(ClaudePrice.list,id:\.name) { price in
          row(price.name,savings.periods.map { ClaudePrice.dollars(price.estimate($0)) },.primary)
            .help("$\(price.input.formatted()) input, $\(price.cached.formatted()) cache reads, $\(price.output.formatted()) output per million tokens")
        }
        Divider()
        row("Tokens",savings.periods.map { compact($0.counts.total) },soft)
        DisclosureGroup("Token breakdown and pricing") {
          VStack(alignment:.leading,spacing:6) {
            row("Fresh input",savings.periods.map { $0.counts.fresh.formatted() },.primary)
            row("Cache reads",savings.periods.map { $0.counts.cacheReading.label },.primary)
            row("Output",savings.periods.map { $0.counts.output.formatted() },.primary)
            row("Requests",savings.periods.map { $0.records.formatted() },.primary)
            row("Long prompts",savings.periods.map { $0.longRecords.formatted() },.primary)
            if savings.periods.contains(where: { $0.longRecords>0 }) {
              row("Long · fresh input",savings.periods.map { $0.longCounts.fresh.formatted() },.primary)
              row("Long · cache reads",savings.periods.map { $0.longCounts.cacheReading.label },.primary)
              row("Long · output",savings.periods.map { $0.longCounts.output.formatted() },.primary)
            }
            Divider()
            Text("* Recorded cache reads with incomplete coverage. — No confirmed count.")
              .font(.caption).foregroundStyle(soft)
            row("USD per million",["Input","Cache reads","Output"],soft)
            ForEach(ClaudePrice.list,id:\.name) { price in
              row(price.name,[price.input,price.cached,price.output].map { ClaudePrice.dollars($0) },.primary)
            }
            Text(Savings.assumptions).font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
          }.padding(.top,6)
        }
      } else if savings != nil {
        Text("Waiting for the first completed local usage record.").foregroundStyle(soft)
      } else {
        Text(failed ? "Index unavailable. Open Diagnostics to check collection." : "Adding up local usage…").foregroundStyle(soft)
      }
      Text("Local tokens at API prices checked \(ClaudePrice.checked). Actual savings depend on subscriptions, electricity, hardware and differences in tokenization and quality.")
        .font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      Link("Current Claude prices",destination:URL(string:ClaudePrice.page)!).font(.caption)
    }.modifier(Panel()).task(id:now/60) {
      let time = now
      let next = await Task.detached(priority:.utility) { try? Savings.load(Archive(),time) }.value
      guard !Task.isCancelled else { return }
      store.savings = next
      store.savingsFailed = next == nil
    }
  }
  func row(_ label:String,_ values:[String],_ color:Color) -> some View {
    HStack {
      Text(label).frame(maxWidth:.infinity,alignment:.leading)
      ForEach(Array(values.enumerated()),id:\.offset) { item in
        Text(item.element).minimumScaleFactor(0.7).frame(width:125,alignment:.trailing)
      }
    }.lineLimit(1).monospacedDigit().foregroundStyle(color)
  }
}

private struct LocalTokens: View {
  @ObservedObject var store: Store
  let meter: Meter
  let rates:[String:Report.Values]
  func speed(_ r:Report.Values, _ key:String) -> String {
    guard let value=r.value(key) else { return "—" }
    return value.formatted()+" tok/s · "+String(r.known(key))+(key=="reported-tps" ? " reported" : " timed")
  }
  var body: some View {
    let indices = sources.indices.filter { sources[$0].enabled && sources[$0].kind == 6 }
    let totals = sum(indices.map { meter.today[$0] })
    let keysForLocal = indices.map { keys[$0] + " " }
    let models = meter.models.keys.filter { key in keysForLocal.contains { key.hasPrefix($0) } }.sorted()
    VStack(alignment:.leading,spacing:10) {
      HStack {
        Text("Local AI feed · tokens today").font(.headline)
        Spacer()
        Button("Connect usage logs…") {
          store.manageSources()
          store.sourceKind = 6
        }
      }
      if models.isEmpty {
        Text(indices.isEmpty ? "No token source connected. Choose a dedicated folder of completed local usage reports in JSONL format." : "No usage records today. Check the selected folder and usage format.")
          .foregroundStyle(soft)
      } else {
        UsageRow(label:"Source · model",c:nil,color:soft)
        ForEach(models,id:\.self) { model in
          UsageRow(label:model,c:meter.models[model],color:.white)
        }
        Divider()
        UsageRow(label:"Total",c:totals,color:accent)
        Text("* Partial reporting. — Unknown.").font(.caption).foregroundStyle(soft)
      }
      if !rates.isEmpty {
        Divider()
        Text("Inference · last 15 minutes").font(.headline)
        Text("Excludes marked remote requests. " + LabCommand.originNote).font(.caption).foregroundStyle(soft)
        ForEach(rates.keys.sorted(),id:\.self) { model in
          if let r = rates[model] {
            VStack(alignment:.leading,spacing:4) {
              Text(model + "   ·   " + r.requests.formatted() + " records   ·   " +
                r.counts.output.formatted() + " output tokens").fontWeight(.medium)
              Text("Prefill " + speed(r,"prefill-tps") + "   ·   Decode " + speed(r,"decode-tps"))
                .font(.caption).monospacedDigit().foregroundStyle(soft)
              if r.known("reported-tps") > 0 {
                Text("Mean reported speed · " + speed(r,"reported-tps")).font(.caption).monospacedDigit().foregroundStyle(accent)
              }
            }.help("This rolling interval can cross midnight. The totals above include only today's records.")
          }
        }
      }
      Text("These counts also appear in History. Use a single source for each request to avoid duplicates across providers.")
        .font(.caption).foregroundStyle(soft)
    }.modifier(Panel())
  }
}

final class MachineState: NSObject, ObservableObject, NetServiceBrowserDelegate {
  @Published var localSavings:Savings?
  let direct=DirectFleet()
  let phone=PhoneSender()
  @Published private(set) var discovery = DiscoveryCatalog()
  private var browser:NetServiceBrowser?
  func discover(_ enabled:Bool) {
    browser?.stop()
    browser = nil
    discovery = DiscoveryCatalog()
    guard enabled, ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] == nil else { return }
    let b = NetServiceBrowser()
    b.delegate = self
    browser = b
    b.searchForServices(ofType:DiscoveryCatalog.service,inDomain:DiscoveryCatalog.domain)
  }
  func netServiceBrowser(_ browser: NetServiceBrowser, didFind service:NetService, moreComing:Bool) {
    guard browser === self.browser else { return }
    discovery.observe(service.name,added:true,type:service.type,scope:service.domain)
  }
  func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service:NetService, moreComing:Bool) {
    guard browser === self.browser else { return }
    discovery.observe(service.name,added:false,type:service.type,scope:service.domain)
  }
  func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict:[String:NSNumber]) {
    guard browser === self.browser else { return }
    discovery.state = DiscoveryCatalog.errorState(errorDict.values.map(\.intValue))
  }
  @Published var path = MachineReport.folder
  @Published var result = MachineReport.Inventory()
  @Published var error = ""
  @Published var revision = 0
  @Published var refreshing = false
  func choose() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.message = "Select a dedicated folder containing .agentmeter.json reports."
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      try ensureSupport()
      try url.path.write(to:MachineReport.preference,atomically:true,encoding:.utf8)
      path = url
      result = MachineReport.Inventory()
      error = ""
      revision += 1
    } catch { self.error = error.localizedDescription }
  }
  func disconnect() {
    do {
      try fm.removeItem(at:MachineReport.preference)
      path = nil
      result = MachineReport.Inventory()
      error = ""
      revision += 1
    } catch { self.error = error.localizedDescription }
  }
}

struct MachineList: View {
  @ObservedObject var direct:DirectFleet
  let local: ViewData
  init(now:Int,state:MachineState,local:ViewData) {
    self.local=local
    self.now=now
    self.state=state
    self.direct=state.direct
  }
  @AppStorage("fleetDiscovery") var discover = false
  let now: Int
  private func connection(_ id:String) -> String {
    let via=state.result.connections[id.lowercased()] ?? ""
    if via.hasPrefix("hub:") { return "Via "+via.dropFirst(4) }
    return via=="ssh" ? "SSH" : "Shared folder"
  }
  private func localReport(_ sample:Impact) -> MachineReport {
    var report=MachineReport(name:"This-Mac",platform:"macOS",sample:sample)
    report.enrich(sample,meter:local.meter,shareModels:true)
    report.capture(sample,local.meter,true)
    if let s=state.localSavings, s.first != nil { report.localUsage=s.numeric }
    return report
  }
  @ObservedObject var state: MachineState
  var body: some View {
    ScrollView {
      VStack(alignment:.leading,spacing:14) {
        HStack {
          Text("Computers and servers").font(.headline)
          Spacer()
          if state.refreshing { ProgressView().controlSize(.small) }
          Button("Set up reporter…") { direct.setup=ReporterSetupTarget() }
            .sheet(item:$direct.setup) { target in RemoteSetupView(fleet:direct,target:target,inventory:state.result) }
          Button("Refresh") { direct.refresh(); state.revision += 1 }.disabled(state.refreshing)
        }
        HStack(alignment:.top,spacing:12) {
          VStack(alignment:.leading,spacing:8) {
            Label("Direct SSH",systemImage:"terminal").bold()
            Text("Poll a trusted computer every minute. Set up its watcher to keep local history.").foregroundStyle(soft)
            Button("Add computer or server…") { direct.adding=true }.buttonStyle(.borderedProminent)
              .disabled(direct.peers.count>=16)
          }.frame(maxWidth:.infinity,alignment:.leading).modifier(Panel())
          VStack(alignment:.leading,spacing:8) {
            Label("Shared folder",systemImage:"folder").bold()
            Text(state.path?.path ?? "Read reports from a synced folder or mounted share.").lineLimit(2).truncationMode(.middle).foregroundStyle(soft)
            HStack {
              Button(state.path == nil ? "Choose reports folder…" : "Change folder…") { state.choose() }
              if state.path != nil { Button("Disconnect") { state.disconnect() } }
            }
          }.frame(maxWidth:.infinity,alignment:.leading).modifier(Panel())
        }.sheet(isPresented:$direct.adding) { ConnectMachine(fleet:direct,inventory:state.result) }
        HubSettings(direct:direct).modifier(Panel())
        if let sample=local.impact {
          DisclosureGroup("This Mac · local readings · excluded from remote totals") {
            MachineCard(item:localReport(sample),now:now)
          }.modifier(Panel())
        }
        if !direct.error.isEmpty { Text(direct.error).foregroundStyle(.orange) }
        if !direct.peers.isEmpty { Text("Updates automatically every minute while AgentMeter runs.").font(.caption).foregroundStyle(soft) }
        ForEach(direct.peers) { peer in
          let target = direct.target(peer,in:state.result)
          let paused = direct.pausedIDs.contains(peer.id)
          HStack {
            Image(systemName:peer.windows ? "pc" : "server.rack")
            VStack(alignment:.leading,spacing:3) {
              HStack {
                Text(verbatim:peer.host).bold()
                if peer.hub==true { Text("Aggregator").foregroundStyle(accent) }
                if direct.busy.contains(peer.id) { ProgressView().controlSize(.small) }
                if paused {
                  Text("Polling paused").font(.callout).foregroundStyle(soft)
                } else if peer.hub == true || (target.failure != .missing && target.failure != .revoked) {
                  Text(direct.messages[peer.id] ?? "Connecting…").font(.callout).foregroundStyle(soft)
                }
              }
              if peer.hub != true && (target.observed != nil || !direct.busy.contains(peer.id)) {
                Text(verbatim:target.status(at:now)).font(.caption)
                  .foregroundStyle(target.failure == .missing ? .orange : soft)
                  .fixedSize(horizontal:false,vertical:true)
              }
            }
            Spacer()
            Button("Set up reporter…") { direct.setup = target }
              .disabled(direct.busy.contains(peer.id) || target.failure == .revoked)
              .help("Review CLI installation and local history choices for this computer.")
            Button(paused ? "Resume" : "Pause") { direct.togglePolling(peer) }
              .help("Pause polling here. Running tasks on the other computer continue.")
            Button("Disconnect") { direct.remove(peer) }
              .help("Stop polling and remove this computer’s local report. SSH settings are unchanged.")
          }
        }
        Toggle("Find nearby reporters with Bonjour",isOn:$discover)
          .onChange(of:discover) { _,v in state.discover(v) }
        if discover {
          if !state.discovery.names.isEmpty {
            Text("Nearby · unverified names · " + state.discovery.names.joined(separator:" · "))
              .foregroundStyle(accent).textSelection(.enabled)
          }
          if state.discovery.state == .partial {
            Text("Some nearby names could not be shown.").foregroundStyle(.orange)
          } else if state.discovery.state != .available {
            Text("Local discovery unavailable. Check Local Network permission. Folder discovery still works.")
              .foregroundStyle(.orange)
          }
        }
        if !state.error.isEmpty { Text(state.error).foregroundStyle(.orange) }
        if state.result.unavailable { Text("Folder unavailable. Check the mount or choose a different folder.").foregroundStyle(.orange) }
        if state.result.ignored > 0 { Text("Skipped \(state.result.ignored) invalid, unreadable or excess files.").foregroundStyle(.orange) }
        if state.result.items.isEmpty {
          VStack(alignment:.leading,spacing:12) {
            Label("See a server’s impact here",systemImage:"server.rack").font(.title3.bold())
            Text("Add a saved computer to follow its AI agents, memory, CPU and writes. Include model names to compare models on your local inference server.")
            Text("Requires AgentMeter on the remote machine and an existing trusted SSH connection. Shared reports are also supported.")
              .foregroundStyle(soft)
            Link("Reporter setup and examples",destination:URL(string:"https://github.com/Kit3713/AgentMeter#machine-reports")!)
          }.frame(maxWidth:.infinity,alignment:.leading).modifier(Panel())
        }
        if !state.result.items.isEmpty {
          FleetOverview(summary:FleetSummary(state.result.items,now:now))
          SubscriptionList(rows:FleetAccount.rollup(state.result.items,now))
          let (estimate,count,live)=MachineReport.comparison(state.result.items,now)
          if count>0 {
            FleetSavings(value:estimate,label:"Fleet savings · API equivalent · \(count) of \(live) live hosts").modifier(Panel())
          } else {
            Text("No fresh hosts have reported local cost comparisons. Connect a local usage log on each reporter.").font(.caption).foregroundStyle(soft)
          }
        }
        ForEach(state.result.items) { item in
          let route=state.result.connections[item.id.lowercased()] ?? ""
          let target=route.hasPrefix("hub:") ? String(route.dropFirst(4)) : route=="ssh" ? item.id : ""
          let peer=direct.peers.first { $0.id==target }
          MachineCard(item:item,now:now,connection:connection(item.id),
                      refreshPeer:peer.map { p in
                        Button("Refresh "+p.host) { direct.poll(p) }
                          .disabled(direct.busy.contains(p.id) || direct.pausedIDs.contains(p.id))
                      }.map { AnyView($0) })
        }
        Text("Each percentage uses that machine’s CPU capacity. Reports older than 150 seconds are stale. Reports are snapshots and never added to this Mac’s history.")
          .font(.caption).foregroundStyle(soft)
      }
    }.onAppear { state.discover(discover) }.onDisappear { state.discover(false) }
    .task(id:now/60) {
      guard !Savings.indices.isEmpty else { state.localSavings=nil; return }
      let time=now
      let value=await Task.detached(priority:.utility) { try? Savings.load(Archive(),time) }.value
      if !Task.isCancelled { state.localSavings=value }
    }
    .task(id:"\(state.revision)-\(direct.revision)-\(now/30)") {
      let path=state.path
      state.refreshing = true
      let scanned = await Task.detached(priority:.utility) { MachineReport.combined(path) }.value
      guard !Task.isCancelled else { return }
      state.result = scanned
      state.refreshing = false
    }
  }
}

private struct SubscriptionList:View {
  let rows:[FleetAccount]
  var body:some View {
    if !rows.isEmpty {
      DisclosureGroup("Remote accounts · \(rows.count)") {
        ForEach(rows) { row in
          VStack(alignment:.leading,spacing:4) {
            HStack {
              Text(row.id).bold().textSelection(.enabled)
              Spacer()
              Text("Cached " + row.cacheLabel).help(row.cacheReading.coverageLabel)
              Text(row.totals["total"].map { $0.formatted()+" tokens" } ?? "Usage unknown")
            }
            HStack {
              Text(row.hosts.joined(separator:" · "))
              Spacer()
              ForEach([300,10080],id:\.self) { minutes in
                let win=row.windows[minutes]
                let label=win?["remainingPct"].map { $0.formatted()+"% left" } ?? (win?["uncapped"]==1 ? "Unlimited":"—")
                Text((minutes==300 ? "5h ":"7d ")+label)
              }
            }.foregroundStyle(soft)
          }.padding(.vertical,4)
        }
        Text("Linked plans use one reading per window. Hosts use their own local day. * Partial cache reporting. — Unknown.").font(.caption)
      }.modifier(Panel())
    }
  }
}

private struct FleetOverview: View {
  let summary:FleetSummary
  func leader(_ key:String,_ title:String) -> some View {
    let top = summary.leaders[key]
    let measured = summary.reporting[key] ?? 0
    let number = top?.value ?? 0
    let value = key == "cpuPercent" ? pct(number) : bytes(Int(number)) + (key == "writeBps" ? "/s" : "")
    return VStack(alignment:.leading,spacing:4) {
      Text(title).font(.caption).foregroundStyle(soft)
      Text(top?.host ?? "—").bold().lineLimit(1).foregroundStyle(accent)
      Text("\(measured > 0 ? value : "—") · \(measured)/\(summary.hosts) reporting")
        .font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
    }.frame(maxWidth:.infinity,alignment:.leading).padding(10)
      .background(.white.opacity(0.045),in:RoundedRectangle(cornerRadius:9))
  }
  var body: some View {
    let transfers = summary.windowsTransferBps != nil
    VStack(alignment:.leading,spacing:8) {
      Text(summary.label).font(.headline).foregroundStyle(accent)
      MetricStrip {
        Stat("AI CPU",pct(summary.aiCPUPercent),"Weighted by host cores")
        Stat("Memory",bytes(summary.memoryBytes),"Reported AI memory",palette[0])
        Stat(transfers ? "Process I/O out / sec" : "Writes / sec",bytes(summary.writeBps),
             "\(summary.reporting["writeBps"] ?? 0)/\(summary.hosts) reporting",palette[3])
        Stat("Jobs",(summary.reporting["jobs"] ?? 0) == 0 ? "—":String(summary.jobs),
             "\(summary.reporting["jobs"] ?? 0)/\(summary.hosts) reporting",palette[1])
      }
      if transfers {
        Text("Windows transfers include file, network and device activity. The combined process rate cannot measure disk writes.")
          .font(.caption).foregroundStyle(soft)
      }
      if summary.apiLabel?.hasSuffix("*") == true {
        Text("* The API estimate covers only priced records.").font(.caption).foregroundStyle(soft)
      }
      HStack(spacing:10) {
        leader("cpuPercent","Highest AI CPU share")
        leader("memoryBytes","Most AI memory")
        leader("writeBps",transfers ? "Highest process I/O out":"Highest AI write rate")
      }
      ForEach(summary.byProvider.keys.sorted(),id:\.self) { name in
        let count = summary.byProvider[name] ?? 0
        if count > 0 {
          HStack {
            Text(name).frame(width:120,alignment:.leading)
            ProgressView(value:Double(count),total:Double(max(1,summary.estimatedAgents))).tint(accent)
            Text(verbatim:"≈\(count)").monospacedDigit().frame(width:64,alignment:.trailing)
          }
        }
      }
      Text("Live reports only. Each detailed host counts from its own midnight. * Partial price coverage. Use unique logs per host.")
        .font(.caption).foregroundStyle(soft)
    }.modifier(Panel())
  }
}
private struct FleetDetails: View {
  let item:MachineReport
  let tools:[FleetTool]
  var body: some View {
    DisclosureGroup("Tools · ≈\(tools.map(\.agents).reduce(0,+)) active agents · \(item.jobs.map(String.init) ?? "—") reported jobs") {
      VStack(alignment:.leading,spacing:10) {
        ForEach(tools) { t in
          VStack(alignment:.leading,spacing:3) {
            HStack {
              Text(t.id).bold().foregroundStyle(accent)
              Text(verbatim:"≈\(t.agents) active · \(t.processes) processes · \(t.children) children")
              Spacer()
              Text("API est. " + t.costText)
            }
            Text(verbatim:"CPU \(pct(MachineReport.cpu(t.cpuPercent))) · RAM \(bytes(t.memoryBytes)) · Read \(bytes(t.readBps))/s · Write \(bytes(t.writeBps))/s · GPU \(gpuText(t.gpuMsPerSecond)) ms/s")
            Text(verbatim:"Input \(t.input.formatted()) · Cached \(t.cacheLabel) · Output \(t.output.formatted()) · \(t.priced)/\(t.records) priced")
              .help(t.cacheReading.coverageLabel)
          }.font(.callout.monospacedDigit())
        }
        if let models = item.models {
          ForEach(models.indices,id:\.self) { i in Text(models[i].line).font(.caption.monospacedDigit()) }
        }
        Text("* Partial cache reporting. — Unknown.").font(.caption).foregroundStyle(soft)
        if item.tokensPartial == true { Text("Usage coverage is partial.").foregroundStyle(.orange) }
      }.padding(.top,5)
    }
  }
}
private struct HostHistory: View {
  let points:[[Int]]
  @AppStorage("fleetHistoryField") private var field=1
  var body: some View {
    let unit=field==2 ? "B" : field==3 ? "B/s" : "%"
    let values:[(Int,Double)] = points.compactMap { row in
      guard (1...4).contains(field), row.count==5, row[field]>=0 else { return nil }
      return (row[0], Double(row[field])/(unit=="%" ? 10 : 1))
    }
    VStack(alignment:.leading) {
      HStack {
        Text("Last hour · \(values.count) measured minutes")
        Spacer()
        Picker("Trend",selection:$field) {
          Text("AI CPU").tag(1)
          Text("Memory").tag(2)
          Text("Writes").tag(3)
          Text("Runtime CPU").tag(4)
        }.frame(width:180)
      }
      if !values.isEmpty {
        Plot("Host samples",accent,values,unit,bars:true,bucket:PlotBucket.minute).frame(height:110)
      } else { Text("No measurements for this metric.").foregroundStyle(soft) }
    }
  }
}

private struct MachineCard: View {
  let item: MachineReport, now: Int
  var connection = "Local"
  var refreshPeer: AnyView? = nil
  var body: some View {
    let fresh = item.fresh(now)
    let age = now - item.timestamp
    let time = age < -10 ? "Check clock" : duration(max(age,0)) + " ago"
    let basis = item.platform == "Linux" ? "Summed RSS" : item.platform == "Windows" ? "Working set" : "Footprint"
    VStack(alignment:.leading,spacing:10) {
      HStack {
        Label(item.id,systemImage:"desktopcomputer").font(.headline)
        Text("\(connection) · \(item.platform) · \(item.cores) cores").foregroundStyle(soft)
        Spacer()
        Text((fresh ? "Reported " : "Stale · ") + time).foregroundStyle(fresh ? accent : Color.orange)
      }
      HStack {
        metric("AI CPU",pct(MachineReport.cpu(item.aiCPUPercent)))
        metric("System CPU",pct(MachineReport.cpu(item.systemCPUPercent)))
        metric("Runtime CPU",pct(MachineReport.cpu(item.runtimeCPUPercent)))
        metric(basis,bytes(item.aiMemoryBytes))
        metric(item.platform == "Windows" ? "AI transfers / sec":"AI writes / sec",bytes(item.writeBytesPerSecond))
      }.opacity(fresh ? 1 : 0.55)
      if item.readBytesPerSecond != nil || item.diskWriteBytesPerSecond != nil {
        HStack {
          metric("AI reads / sec",bytes(item.readBytesPerSecond))
          metric("Direct writes / sec",bytes(item.directWriteBytesPerSecond))
          metric("Child writes / sec",bytes(item.childWriteBytesPerSecond))
          metric("Disk reads / sec",bytes(item.diskReadBytesPerSecond))
          metric("Disk writes / sec",bytes(item.diskWriteBytesPerSecond))
        }.opacity(fresh ? 1 : 0.55)
        if item.platform == "Windows" {
          Text("Windows process transfers include file, network and device activity. Disk totals are measured separately.").font(.caption).foregroundStyle(soft)
        }
      }
      Text(item.runtimes.isEmpty ? "No recognized local runtime" : item.runtimes.joined(separator:"  ·  "))
        .font(.callout).foregroundStyle(soft)
      if connection != "Local" {
        HostDiagnostics(findings:item.diagnostics(at:now),refresh:refreshPeer)
      }
      if fresh, let value=item.savings { FleetSavings(value:value,label:"Local usage at Claude API prices") }
      if let history=item.history { HostHistory(points:history.map(MachineReport.measuredPoint)) }
      if let tools = item.tools { FleetDetails(item:item,tools:tools) }
      if let groups=item.readings {
        if item.truncated==true { Text("Large report · some rows omitted").foregroundStyle(.orange) }
        if fresh { FleetMetrics(groups:groups,now:now) }
        else { Text("Waiting for a current sample to show activity and quotas.").foregroundStyle(.orange) }
      } else {
        Text("Aggregate report · connect a v0.4.7 or newer reporter for detailed activity.").font(.caption).foregroundStyle(soft)
      }
      if let usage = item.tokenSummary {
        Text("Tokens since host midnight · \(usage)").font(.callout.monospacedDigit())
      }
      Text("\(item.measured)/\(item.linked) AI processes sampled. Runtime memory \(bytes(item.runtimeMemoryBytes)).")
        .font(.caption).foregroundStyle(soft)
      if item.platform == "Linux" {
        Text("RSS can count shared pages twice. Earlier reporters may count completed child I/O again. CPU uses host capacity.").font(.caption).foregroundStyle(soft)
      }
    }.modifier(Panel())
  }
  func metric(_ name:String, _ value:String) -> some View {
    VStack(alignment:.leading,spacing:4) {
      Text(name).font(.caption).foregroundStyle(soft)
      Text(value).font(.title3.monospacedDigit().bold())
    }.frame(maxWidth:.infinity,alignment:.leading)
  }
}

private struct FleetSavings: View {
  let value:Savings, label:String
  var body: some View {
    DisclosureGroup(label) {
      Grid(alignment:.trailing,horizontalSpacing:20,verticalSpacing:6) {
        GridRow {
          Text("Estimated USD").foregroundStyle(soft)
          ForEach(value.periods) { Text($0.id).bold() }
        }
        ForEach(ClaudePrice.list,id:\.name) { price in
          GridRow {
            Text(price.name)
            ForEach(value.periods) { p in
              Text(ClaudePrice.dollars(price.estimate(p))).foregroundStyle(accent).help(price.breakdown(p))
            }
          }.help("USD per million · input \(price.input) · cache read \(price.cached) · output \(price.output)")
        }
        row("Total tokens") { $0.counts.total }
        row("Fresh input") { $0.counts.fresh }
        cacheRow("Cache reads") { $0.counts }
        row("Output") { $0.counts.output }
        row("Requests") { $0.records }
        row("Long prompts") { $0.longRecords }
        if value.periods.contains(where: { $0.longRecords>0 }) {
          row("Long · fresh input") { $0.longCounts.fresh }
          cacheRow("Long · cache reads") { $0.longCounts }
          row("Long · output") { $0.longCounts.output }
        }
      }.monospacedDigit().padding(.vertical,6)
      Text("* Recorded cache reads with incomplete coverage. — No confirmed count.").font(.caption).foregroundStyle(soft)
      Text("Rates dated \(ClaudePrice.checked). "+Savings.assumptions+" Excludes electricity, hardware and subscriptions. Each host uses its own midnight.").font(.caption).foregroundStyle(soft)
    }
  }
  func row(_ name:String,_ number:(Savings.Period)->Int) -> some View {
    let amounts=value.periods.map(number)
    return GridRow {
      Text(name)
      ForEach(amounts.indices,id:\.self) { i in Text(amounts[i].formatted()) }
    }
  }
  func cacheRow(_ name:String,_ counts:(Savings.Period)->Counts) -> some View {
    let readings = value.periods.map { counts($0).cacheReading }
    return GridRow {
      Text(name)
      ForEach(readings.indices,id:\.self) { i in Text(readings[i].label).help(readings[i].coverageLabel) }
    }
  }
}

private struct HostDiagnostics: View {
  let findings:[MachineReport.Diagnostic]
  let refresh:AnyView?
  func value(_ v:Double?,_ unit:String) -> String {
    guard let v else { return "—" }
    return unit=="percent" ? pct(v) : bytes(Int(v))+(unit=="bytes/s" ? "/s" : "")
  }
  var body:some View {
    DisclosureGroup {
      VStack(alignment:.leading,spacing:8) {
        Text("Median · previous 15 minutes → most recent 5 minutes").foregroundStyle(soft)
        ForEach(findings,id:\.metric) { f in
          HStack {
            Text(f.label).bold()
            Text(f.state).foregroundStyle(f.rank>=2 ? Color.orange : soft)
            Spacer()
            if f.metric != "coverage" {
              Text(value(f.baseline,f.unit)+" → "+value(f.recent,f.unit)).monospacedDigit()
              Text("\(f.baselineCount)/15 → \(f.recentCount)/5 min").foregroundStyle(soft)
            }
          }
          if f.rank>0 { Text(f.action).font(.caption).foregroundStyle(soft) }
        }
        refresh
      }.padding(.top,6)
    } label: {
      Label("Diagnostics",systemImage:"waveform.path.ecg").bold()
      if let f=findings.first { Text(f.label+" · "+f.state).foregroundStyle(f.rank>=2 ? Color.orange : soft) }
    }
  }
}
