import SwiftUI

struct LocalView: View {
  @ObservedObject var store: Store
  let d: ViewData
  var body: some View {
    HStack {
      Picker("Scope",selection:$store.machines) {
        Text("This Mac").tag(false)
        Text("Machines").tag(true)
      }.pickerStyle(.segmented).labelsHidden().frame(width:245)
      Spacer()
      Text(store.machines ? "One report per host" : "Live · up to \(store.chartMinutes) min")
        .foregroundStyle(soft)
    }
    if store.machines {
      MachineList(now:d.meter.updated, state:store.inventory)
    } else {
      ScrollView {
        VStack(alignment:.leading, spacing:14) {
          if let impact = d.impact {
            RuntimePanel(store:store, impact:impact, samples:store.liveTrend(d))
          } else {
            Button("Enable process monitoring in Settings…") { store.show(6) }
          }
          if !Savings.indices.isEmpty { LocalSavings(now:d.meter.updated,store:store) }
          LocalTokens(store:store,meter:d.meter)
          Text("Closing the window keeps monitoring active. Click the Dock icon to reopen it or press ⌘Q to quit.")
            .font(.caption).foregroundStyle(soft)
        }
      }
    }
  }
}

private struct RuntimeGPU: View {
  let load: Load
  let samples: [Load]
  var body: some View {
    let gpu = samples.compactMap { sample in sample.runtimeGPUMsPerSecond.map { (sample.t,$0) } }
    let device = samples.compactMap { sample in sample.systemGPUPercent.map { (sample.t,$0) } }
    VStack(alignment:.leading,spacing:9) {
      HStack {
        Image(systemName:"cpu").foregroundStyle(accent)
        Text("GPU activity").font(.headline)
        Spacer()
        Text("Mac  " + pct(load.systemGPUPercent)).foregroundStyle(palette[0])
        Divider().frame(height:14)
        Text("AI  " + gpuText(load.aiGPUMsPerSecond) + " ms/s").foregroundStyle(palette[3])
        Divider().frame(height:14)
        Text("Local  " + gpuText(load.runtimeGPUMsPerSecond) + " ms/s").foregroundStyle(accent)
      }.monospacedDigit()
      if !device.isEmpty || !gpu.isEmpty {
        HStack(spacing:12) {
          Plot("Whole Mac · GPU busy",palette[0],device,"%")
          if gpu.isEmpty {
            Text("Waiting for two readings from a local GPU client.").foregroundStyle(.secondary)
              .frame(maxWidth:.infinity)
          } else {
            Plot("Local GPU time · ms/s",accent,gpu,"gpu")
          }
        }.frame(height:126)
      }
      Text("Measured local GPU processes · \(load.runtimeGPUProcesses ?? 0). GPU time estimates can overlap and include interface rendering. — means unavailable. Local is part of AI.")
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
    let cpu = samples.compactMap { s in s.share(s.runtimeCPU).map { (s.t,$0) } }
    let ram = samples.compactMap { s in s.runtimeMemory.map { (s.t,Double($0)) } }
    HStack(spacing:10) {
      Stat("Runtime CPU",pct(l.share(l.runtimeCPU)),l.coreLabel(l.runtimeCPU) + " cores")
      Stat("Runtime RAM",bytes(l.runtimeMemory),"Process footprints",palette[3])
      Stat("Reads / sec",bytes(perSecond(l.runtimeRead,l.seconds)),"All volumes",palette[0])
      Stat("Writes / sec",bytes(perSecond(l.runtimeWritten,l.seconds)),"All volumes",palette[1])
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
        Button {
          store.show(1)
          store.grouped = false
          store.provider = c.id
          store.sorting = "Memory"
        } label: {
          HStack {
            Image(systemName:"cpu").foregroundStyle(accent)
            Text(c.id).bold().frame(width:125,alignment:.leading)
            Text(gpuText(c.gpuMsPerSecond) + " GPU ms/s").foregroundStyle(palette[2]).help("Measured GPU time per second from linked processes")
            Spacer()
            Text(pct(l.share(c.cpu)) + " CPU").frame(width:95,alignment:.trailing)
            Text(bytes(c.memory)).frame(width:94,alignment:.trailing)
            Text(bytes(perSecond(c.written,l.seconds)) + "/s written").frame(width:150,alignment:.trailing)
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
        Text("Estimated Claude API cost").font(.headline)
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
            row("Cache reads",savings.periods.map { $0.counts.cached.formatted() },.primary)
            row("Output",savings.periods.map { $0.counts.output.formatted() },.primary)
            row("Long prompts",savings.periods.map { $0.longRecords.formatted() },.primary)
            Divider()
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
  var body: some View {
    let indices = sources.indices.filter { sources[$0].enabled && sources[$0].kind == 6 }
    let totals = sum(indices.map { meter.today[$0] })
    let keysForLocal = indices.map { keys[$0] + " " }
    let models = meter.models.keys.filter { key in keysForLocal.contains { key.hasPrefix($0) } }.sorted()
    VStack(alignment:.leading,spacing:10) {
      HStack {
        Text("Reported local tokens · today").font(.headline)
        Spacer()
        Button("Connect usage logs…") {
          store.draft = sources
          store.setupPoll = store.settings.bool(forKey:"poll")
          store.sourceKind = 6
          store.setup = true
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
      }
      Text("These counts also appear in History. Use a single source for each request to avoid duplicates across providers.")
        .font(.caption).foregroundStyle(soft)
    }.modifier(Panel())
  }
}

final class MachineState: ObservableObject {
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

private struct MachineList: View {
  let now: Int
  @ObservedObject var state: MachineState
  var body: some View {
    ScrollView {
      VStack(alignment:.leading,spacing:14) {
        HStack {
          Text("Machine reports").font(.headline)
          Spacer()
          if state.refreshing { ProgressView().controlSize(.small) }
          if state.path != nil {
            Button("Refresh") { state.revision += 1 }.disabled(state.refreshing)
            Button("Disconnect") { state.disconnect() }
          }
          Button(state.path == nil ? "Choose reports folder…" : "Change folder…") { state.choose() }
        }
        if let path = state.path { Text(path.path).font(.caption).foregroundStyle(soft).lineLimit(1).truncationMode(.middle) }
        if !state.error.isEmpty { Text(state.error).foregroundStyle(.orange) }
        if state.result.unavailable { Text("Folder unavailable. Check the mount or choose a different folder.").foregroundStyle(.orange) }
        if state.result.ignored > 0 { Text("Skipped \(state.result.ignored) invalid, unreadable or excess files.").foregroundStyle(.orange) }
        if state.result.items.isEmpty {
          VStack(alignment:.leading,spacing:12) {
            Label("See a server’s impact here",systemImage:"server.rack").font(.title3.bold())
            Text("Run the AgentMeter reporter on each Mac or Linux host. Give each a unique name and a private synced folder. Choose the local copy of that folder above.")
            Text("The reporter exports aggregate counts and recognized runtime families. It opens no port. You control file transfer and access.")
              .foregroundStyle(soft)
            Link("Reporter setup and examples",destination:URL(string:"https://github.com/Kit3713/AgentMeter#machine-reports")!)
          }.frame(maxWidth:.infinity,alignment:.leading).modifier(Panel())
        }
        ForEach(state.result.items) { item in
          MachineCard(item:item,now:now)
        }
        Text("Each percentage uses that machine’s CPU capacity. Reports older than 150 seconds are stale. Reports are snapshots and never added to this Mac’s history.")
          .font(.caption).foregroundStyle(soft)
      }
    }.task(id:"\(state.revision)-\(now/30)") {
      guard let path = state.path else { state.refreshing = false; return }
      state.refreshing = true
      let scanned = await Task.detached(priority:.utility) { MachineReport.scan(path) }.value
      guard !Task.isCancelled else { return }
      state.result = scanned
      state.refreshing = false
    }
  }
}

private struct MachineCard: View {
  let item: MachineReport, now: Int
  var body: some View {
    let fresh = item.fresh(now)
    let age = now - item.timestamp
    let time = age < -10 ? "Check clock" : duration(max(age,0)) + " ago"
    let basis = item.platform == "Linux" ? "Summed RSS" : "Footprint"
    VStack(alignment:.leading,spacing:10) {
      HStack {
        Label(item.id,systemImage:"desktopcomputer").font(.headline)
        Text("\(item.platform) · \(item.cores) cores").foregroundStyle(soft)
        Spacer()
        Text((fresh ? "Reported " : "Stale · ") + time).foregroundStyle(fresh ? accent : Color.orange)
      }
      HStack {
        metric("AI CPU",pct(item.aiCPUPercent))
        metric("System CPU",pct(item.systemCPUPercent))
        metric("Runtime CPU",pct(item.runtimeCPUPercent))
        metric(basis,bytes(item.aiMemoryBytes))
        metric("AI writes / sec",bytes(item.writeBytesPerSecond))
      }.opacity(fresh ? 1 : 0.55)
      Text(item.runtimes.isEmpty ? "No recognized local runtime" : item.runtimes.joined(separator:"  ·  "))
        .font(.callout).foregroundStyle(soft)
      if let usage = item.tokenSummary {
        Text("Tokens since host midnight · \(usage)").font(.callout.monospacedDigit())
      }
      Text("\(item.measured)/\(item.linked) AI processes sampled. Runtime memory \(bytes(item.runtimeMemoryBytes)).")
        .font(.caption).foregroundStyle(soft)
      if item.platform == "Linux" {
        Text("RSS can count shared pages twice. I/O may include completed children. CPU uses host capacity.").font(.caption).foregroundStyle(soft)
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
