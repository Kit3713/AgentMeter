import Foundation


// Only explicitly selected, already trusted SSH destinations. No host-key prompts,
// forwarding, credentials, arbitrary shell input or network listeners.
struct FleetPeer: Codable, Identifiable, Equatable {
  let host: String
  let windows: Bool
  let models: Bool
  var hub:Bool? = nil
  var exclude:String? = nil
  var id: String { host.lowercased().replacingOccurrences(of: ".", with: "-") }
  var valid: Bool {
    MachineReport.validName(id) && (exclude.map { $0.isEmpty || MachineReport.validName($0) } ?? true) && host.range(of: #"\A[A-Za-z0-9][A-Za-z0-9_.-]{0,31}\z"#,options:.regularExpression) != nil
  }
  static func aliases(_ text:String) -> [String] {
    var names=Set<String>()
    for line in text.split(whereSeparator:\.isNewline) {
      let fields=line.prefix(while:{$0 != "#"}).split(whereSeparator:\.isWhitespace)
      guard fields.first?.lowercased()=="host" else { continue }
      for field in fields.dropFirst() {
        let peer=Self(host:String(field),windows:false,models:false)
        if peer.valid { names.insert(peer.host) }
      }
    }
    return names.sorted()
  }
  static var saved: [String] {
    guard let f=try? FileHandle(forReadingFrom:home.appendingPathComponent(".ssh/config")) else { return [] }
    defer { try? f.close() }
    guard let data=try? f.read(upToCount:262144) else { return [] }
    return aliases(String(decoding:data,as:UTF8.self))
  }
  var arguments: [String]? { sshArguments() }
  func sshArguments(phonePath:Bool=false) -> [String]? {
    guard valid else { return nil }
    let flags=models ? " --models" : ""
    let command:String
    if hub==true || phonePath {
      let action=phonePath ? "fleet hub address" : "fleet export"
      if windows {
        let script = "$x=Join-Path $env:LOCALAPPDATA 'Programs\\AgentMeter\\agentmeter.exe'; if (!(Test-Path -LiteralPath $x)) { $x=(Get-Command agentmeter.exe -CommandType Application -ErrorAction Stop).Source }; & $x \(action); exit $LASTEXITCODE"
        guard let encoded=script.data(using:.utf16LittleEndian)?.base64EncodedString() else { return nil }
        command="powershell.exe -NoProfile -NonInteractive -EncodedCommand "+encoded
      } else {
        command="PATH=\"$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH\"; export PATH; agentmeter \(action)"
      }
    } else if windows {
      // Older Qt clients write a single aggregate in a new private temporary directory.
      let script="""
      $ErrorActionPreference='Stop'
      $cli=Join-Path $env:LOCALAPPDATA 'Programs\\AgentMeter\\agentmeter.exe'
      if (!(Test-Path -LiteralPath $cli)) {
        $cli=(Get-Command agentmeter.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
        if (!$cli) { exit 41 }
      }
      $v=& $cli --version --json | ConvertFrom-Json
      if ($v.version -match '^([0-9]+[.][0-9]+[.][0-9]+)' -and [version]$Matches[1] -ge [version]'0.4.7') {
        & $cli report --name \(id) --details --snapshot\(flags)
        exit $LASTEXITCODE
      }
      $temp=New-Item -ItemType Directory -Path (Join-Path $env:TEMP ([guid]::NewGuid().ToString()))
      $file=Join-Path $temp.FullName '\(id).agentmeter.json'
      try {
        & $cli --report \(id) --folder $temp.FullName\(flags)
        if ($LASTEXITCODE -ne 0) { exit 42 }
        [Console]::Write([IO.File]::ReadAllText($file))
      } finally {
        if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file }
        Remove-Item -LiteralPath $temp.FullName
      }
      """
      guard let encoded=script.data(using:.utf16LittleEndian)?.base64EncodedString() else { return nil }
      command="powershell.exe -NoProfile -NonInteractive -EncodedCommand "+encoded
    } else {
      command="PATH=\"$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH\"; export PATH; agentmeter report --name \(id) --details --snapshot\(flags)"
    }
    return ["-T","-oBatchMode=yes","-oStrictHostKeyChecking=yes","-oConnectTimeout=6",
            "-oForwardAgent=no","-oClearAllForwardings=yes","-oPermitLocalCommand=no",
            "-oControlMaster=no","-oControlPath=none","-oRequestTTY=no","--",host,command]
  }
  func accept(_ bytes:Data, now:Int) -> MachineReport? {
    guard valid, bytes.count<=524288, var report=try? JSONDecoder().decode(MachineReport.self,from:bytes),
          report.valid, report.id==id, report.fresh(now), (report.platform=="Windows")==windows else { return nil }
    if !models {
      report.models=nil
      report.readings?.removeValue(forKey:"models")
      report.readings=report.readings?.mapValues { rows in rows.map { var row=$0; row.model=nil; return row } }
    }
    return report
  }
  enum Failure: String, Error {
    case exists="Installation or service already exists. Nothing was overwritten."
    case checksum="Package checksum does not match."
    case platform="Target OS or architecture does not match."
    case configuration="Check the installed version, names and remote fleet settings."
    case storage="Unable to save the local report."
    case deferred="Waiting for the next automatic poll."
    case revoked="Device enrollment revoked."
    case sync="Live sample saved. History synchronization unavailable."
    case unavailable="Check the computer name, SSH access and trusted host key."
    case missing="AgentMeter CLI missing. Check the selected system and installation."
    case rejected="No valid recent report. Check the clock and AgentMeter version."
  }
  func fetch() -> Result<MachineReport, Failure> {
    request().flatMap { data in
      guard let r=accept(data,now:epoch()) else { return .failure(.rejected) }
      return .success(r)
    }
  }
  func phonePath() -> String? {
    guard let cmd=sshArguments(phonePath:true)?.last,case .success(let bytes)=request(setup:cmd),
      let doc=try? JSONSerialization.jsonObject(with:bytes) as? [String:String],
      let path=doc["path"],path.range(of:#"\A/[a-f0-9]{32}/feed\.json\z"#,options:.regularExpression) != nil else { return nil }
    return path
  }
  func request(setup:String?=nil, control:FleetRequest?=nil, controlTimeout:TimeInterval?=nil) -> Result<Data, Failure> {
    let seconds:TimeInterval
    if let controlTimeout {
      let privateRead = (control?.kind == .privateReview || control?.kind == .notice) && control?.valid == true
      guard privateRead || control?.tool?.quotaWait == true || control?.tool?.name == .timers,
            controlTimeout > 0, controlTimeout <= (privateRead ? 8 : 55) else {
        return .failure(.rejected)
      }
      seconds = controlTimeout
    } else { seconds = control != nil ? 55 : setup == nil ? 22 : 210 }
    let maximum = (control?.kind == .privateReview || control?.kind == .notice) ? 4096 :
      (hub == true || control != nil ? FleetBundle.limit : 524288)
    guard var args=arguments else { return .failure(.unavailable) }
    if let setup { args[args.count-1]=setup }
    if let control {
      guard setup == nil, hub != true, let command = try? control.command() else { return .failure(.rejected) }
      args[args.count - 1] = command
    }
    let process=Process(), pipe=Pipe()
    #if os(Windows)
    guard let root = ProcessInfo.processInfo.environment["SystemRoot"], (root as NSString).isAbsolutePath else {
      return .failure(.unavailable)
    }
    process.executableURL=URL(fileURLWithPath:root).appendingPathComponent("System32/OpenSSH/ssh.exe")
    #else
    process.executableURL=URL(fileURLWithPath:"/usr/bin/ssh")
    #endif
    process.arguments=args
    process.standardInput=FileHandle.nullDevice
    process.standardOutput=pipe
    process.standardError=FileHandle.nullDevice
    do { try process.run() } catch { return .failure(.unavailable) }
    let timeout=DispatchWorkItem { if process.isRunning { process.terminate() } }
    DispatchQueue.global().asyncAfter(deadline:.now() + seconds,execute:timeout)
    defer { timeout.cancel(); try? pipe.fileHandleForReading.close() }
    var data=Data()
    while let chunk=try? pipe.fileHandleForReading.read(upToCount:maximum+1-data.count), !chunk.isEmpty {
      data.append(chunk)
      if data.count>maximum { if process.isRunning { process.terminate() }; return .failure(.rejected) }
    }
    process.waitUntilExit()
    switch process.terminationStatus {
    case 0:
      return .success(data)
    case 42: return .failure(.exists)
    case 43: return .failure(.checksum)
    case 44: return .failure(.platform)
    case 45,46: return .failure(.configuration)
    case 41,127: return .failure(.missing)
    default: return .failure(.unavailable)
    }
  }
}

import AgentMeterCore

struct FleetReading: Codable {
  let tool:String
  var model:String?
  var values:[String:Double]
  var account:String? = nil
  // Keep additions outside values. Version 1 controllers validate every
  // key in that numeric dictionary and ignore optional sibling properties.
  var cacheKnown:Int?, records:Int?
  var pace:QuotaPace?
  var withMeasuredCPU: Self {
    guard let cpu = values["cpuPct"], MachineReport.cpu(cpu) == nil else { return self }
    var result = self
    result.values.removeValue(forKey:"cpuPct")
    return result
  }

  /// Match evidence to this exact window. Historical records may outlive the
  /// rate, so validate on receipt and check freshness again when displaying.
  func quotaPace(at now:Int) -> QuotaPace? {
    guard let pace, values["uncapped"] == nil, current(now) else { return nil }
    var window = values as ObjectMap
    window["state"] = "fresh"
    return QuotaPace.checked(pace.json,window:window,at:now)
  }
  var cacheReading:CacheReading {
    let tokens = values["cached"].flatMap(Int.init(exactly:)) ?? -1
    return CacheReading(tokens,known:cacheKnown,records:records ?? values["records"].flatMap(Int.init(exactly:)))
  }
  var cacheLabel:String { cacheReading.label }
  var cachePartial:Bool { cacheReading.partial }
  static let groups=["agents","quotas","processes","usage","models"]
  static let allowed:Set<String> = {
    let basic="last total input cached output uncached records peakUncached write writeKnown thinking thinkingKnown activeMinutes peakMinute peakMinuteAt longInput cachePct estimatedUSD inputUSD cachedUSD outputUSD writeUSD pricedRecords assumedRecords avgOutput ttft-msSum turn-msSum last15mUncached last15mOutput running jobs subagents busySince contextCapacity cpuPct memoryBytes readBps writeBps gpuMsPerSecond minutes sourceIndex usedPct remainingPct reset observed uncapped"
    let extra="cache-5m cache-1h searches fetches turn-ms ttft-ms load-ms eval-ms prefill-ms total-ms decode-tps prefill-tps reported-tps audio-input audio-output accepted-prediction rejected-prediction tool-prompt tool-calls completed limited tool-stop blocked failed other-stop".split(separator:" ").map(String.init)
    return Set(basic.split(separator:" ").map(String.init)+extra+extra.map{$0+"Known"})
  }()
  func valid(_ group:String) -> Bool {
    if let account {
      guard ["Claude","Codex"].contains(tool),group != "processes",
        Source.validLink(account) || account==(tool=="Claude" ? "CC":"CX") ||
        account.range(of:#"\AP[A-F0-9]{1,16}\z"#,options:.regularExpression) != nil else { return false }
    }
    guard FleetTool(id:tool).valid, values.allSatisfy({ Self.allowed.contains($0.key) && $0.value.isFinite && abs($0.value)<=1e16 }) else { return false }
    if let model, !FleetModel(tool:tool,model:model,input:0,cached:0,output:0).valid { return false }
    if let pace, group != "quotas" || quotaPace(at:pace.asOf) == nil { return false }
    if cacheKnown != nil || records != nil {
      guard ["usage","models","agents"].contains(group),
            FleetCacheCoverage.valid(known:cacheKnown,records:cacheReading.records,
                                     cached:values["cached"].flatMap(Int.init(exactly:))) else { return false }
      if let stored = values["records"], stored != cacheReading.records.map(Double.init) { return false }
    }
    if group=="quotas" {
      guard let index=values["sourceIndex"], [0,1,2,3].contains(index), [300,10080].contains(values["minutes"] ?? 0),
            values["observed"] != nil, values["reset"] != nil else { return false }
      if values["uncapped"]==1 { return index<=1 && values["minutes"]==300 && values["usedPct"]==nil && values["remainingPct"]==nil }
      guard let used=values["usedPct"], let left=values["remainingPct"], (0...100).contains(used), abs(100-used-left)<0.001 else { return false }
    }
    return true
  }
  func current(_ now:Int) -> Bool {
    guard let p=values["sourceIndex"], let minutes=values["minutes"], let reset=values["reset"], let observed=values["observed"],
          (0...3).contains(p), [300,10080].contains(minutes) else { return false }
    return am_quota_fresh(Int32(p),Int32(minutes),values["usedPct"] ?? 0,Int64(reset),Int64(observed),Int64(now))
  }
  var label:String {
    let name=values["sourceIndex"]==2 ? "AG Gemini" : values["sourceIndex"]==3 ? "AG Claude/GPT" : tool
    return name+(account.map{" · "+String($0.prefix(8))} ?? "")+(model.map{" · "+$0} ?? "")
  }
}

// Only an explicit opaque link can join two hosts. A subscription has one
// observation per window even when multiple hosts receive the same quota.
struct FleetAccount:Identifiable {
  let tool:String, account:String, linked:Bool
  var hosts=[String]()
  var totals=[String:Double]()
  var windows=[Int:[String:Double]]()
  var coverage = FleetCacheCoverage()
  var cacheKnown:Int? { coverage.known }
  var records:Int? { totals["records"].flatMap(Int.init(exactly:)) }
  var cacheReading:CacheReading {
    CacheReading(totals["cached"].flatMap(Int.init(exactly:)) ?? -1,known:cacheKnown,records:records)
  }
  var cacheLabel:String { cacheReading.label }
  var cachePartial:Bool { cacheReading.partial }
  var id:String { tool+" "+account }
  var fields:[String:Any] {
    var result:[String:Any]=["tool":tool,"account":account,"linked":linked,"hosts":hosts,
                            "windows":windows.keys.sorted().compactMap{windows[$0]}]
    for (k,v) in totals { result[k]=v }
    result["cacheKnown"] = cacheKnown
    return result
  }
  static func rollup(_ reports:[MachineReport],_ now:Int) -> [FleetAccount] {
    var grouped=[String:FleetAccount]()
    for host in reports.sorted(by:{$0.id<$1.id}) where host.fresh(now) {
      for group in ["usage","quotas"] {
        for row in host.readings?[group] ?? [] {
          guard let key=row.account,group != "quotas" || row.current(now) else { continue }
          let linked=Source.validLink(key), name=linked ? key : host.id+"/"+key
          let id=row.tool+" "+name
          var value=grouped[id] ?? FleetAccount(tool:row.tool,account:name,linked:linked)
          if !value.hosts.contains(host.id) { value.hosts.append(host.id) }
          if group=="usage" {
            value.coverage.add(row.cacheReading)
            for k in ["input","cached","output","total","records","estimatedUSD","pricedRecords"] {
              if let n=row.values[k],n>=0 { value.totals[k,default:0]+=n }
            }
            if row.values["records"] == nil, let records = row.records {
              value.totals["records",default:0] += Double(records)
            }
          } else if let m=row.values["minutes"] {
            let span=Int(m)
            let old=value.windows[span]
            let real=row.values["usedPct"] != nil, prior=old?["usedPct"] != nil
            if old==nil || (real != prior ? real : (row.values["observed"] ?? 0) > (old?["observed"] ?? 0)) {
              value.windows[span]=row.values
            }
          }
          grouped[id]=value
        }
      }
    }
    return grouped.values.sorted{$0.id<$1.id}
  }
}

extension MachineReport {
  mutating func capture(_ sample:Impact,_ meter:Meter,_ modelsEnabled:Bool) {
    if waiting == nil { waiting = FleetWaiting.capture(meter,sample) }
    if platform == "Linux" { serviceMetrics = sample.load.serviceMetrics }
    var result=[String:[FleetReading]]()
    let families=["Codex","Claude","Antigravity","Antigravity","Grok","Other","Local AI"]
    func family(_ i:Int) -> String { families[sources[i].kind] }
    func numbers(_ c:Counts, cache:CacheReading) -> [String:Double] {
      var row=["total":Double(c.total),"input":Double(c.fresh),"cached":Double(c.cached),"output":Double(c.output),"uncached":Double(c.uncached)]
      row["write"]=c.write.map(Double.init)
      row["thinking"]=c.reasoning.map(Double.init)
      if cache.value != nil { row["cachePct"]=c.cachePercent }
      return row
    }
    func add(_ group:String,_ tool:String,_ values:[String:Double],_ model:String?=nil,
             account:Int?=nil,cache:CacheReading?=nil,pace:QuotaPace?=nil) {
      if (result[group]?.count ?? 0)>=96 { truncated=true; return }
      var row=FleetReading(tool:tool,model:modelsEnabled ? model : nil,values:values,
                           cacheKnown:cache?.known,records:cache?.records)
      row.pace = pace
      if pace != nil && row.quotaPace(at:timestamp) == nil { row.pace = nil }
      if let i=account,sources[i].kind<=1 { row.account=sources[i].fleetID ?? keys[i] }
      if !row.valid(group) { row.model=nil }
      if row.valid(group) { result[group,default:[]].append(row) }
    }
    for i in meter.today.indices where sources.indices.contains(i) && meter.today[i].total>0 {
      let cache = meter.cacheReads(i)
      var row=numbers(meter.today[i],cache:cache)
      if let costs=meter.costs,costs.indices.contains(i) {
        row["records"]=Double(cache.records ?? costs[i].records)
        row["pricedRecords"]=Double(costs[i].priced)
        if costs[i].priced>0 { row["estimatedUSD"]=costs[i].total }
      }
      add("usage",family(i),row,account:i,cache:cache)
    }
    if modelsEnabled {
      for (key,c) in meter.models.sorted(by:{$0.value.total>$1.value.total}) {
        let parts=key.split(separator:" ",maxSplits:1)
        guard parts.count==2,let i=keys.firstIndex(of:String(parts[0])) else { continue }
        add("models",family(i),numbers(c,cache:c.cacheReading),String(parts[1]),account:i,cache:c.cacheReading)
      }
    }
    for a in meter.recent where sources.indices.contains(a.provider) && a.visible("recent",now:timestamp) {
      let cache = a.counts.cacheReading
      var row=numbers(a.counts,cache:cache)
      row["running"]=a.running ? 1 : 0
      row["last"]=Double(a.last)
      row["busySince"]=a.busySince.map(Double.init)
      row["jobs"]=a.jobs.map{Double($0.count)}
      row["subagents"]=a.children.map{Double($0.count)}
      row["contextCapacity"]=a.contextCapacity.map(Double.init)
      row["last15mUncached"]=a.last15m.map{Double($0.uncached)}
      row["last15mOutput"]=a.last15m.map{Double($0.output)}
      add("agents",family(a.provider),row,a.model,account:a.provider,cache:cache)
    }
    for i in sources.indices where sources[i].enabled && sources[i].kind<4 {
      for minutes in [300,10080] {
        let uncapped=minutes==300 && meter.noFiveHourCap(i,at:timestamp) != nil
        guard let q=meter.limit(i,uncapped ? 10080 : minutes), q.valid(timestamp),
              meter.matchesQuotaBinding(q),q.time <= meter.updated+5 else { continue }
        var row=["sourceIndex":Double(sources[i].kind),"minutes":Double(minutes),"observed":Double(q.time),"reset":Double(q.reset)]
        if uncapped { row["uncapped"]=1 } else { row["usedPct"]=q.used; row["remainingPct"]=q.leftPct }
        add("quotas",family(i),row,account:i,pace:uncapped ? nil : meter.pace(i,minutes,at:timestamp))
      }
    }
    for p in sample.rows {
      var row=[String:Double]()
      row["cpuPct"]=Self.cpu(sample.load.share(p.cpu))
      row["memoryBytes"]=p.memory.map(Double.init)
      row["readBps"]=perSecond(p.read,sampleSeconds).map(Double.init)
      row["writeBps"]=perSecond(p.written,sampleSeconds).map(Double.init)
      row["gpuMsPerSecond"]=p.gpuMsPerSecond
      add("processes",p.provider,row)
    }
    readings=result
  }
}

enum FleetHub {
  static var root: URL { support.appendingPathComponent("FleetConnections",isDirectory:true) }
  static func config(_ peer:FleetPeer) -> URL { root.appendingPathComponent(peer.id+".json") }
  static func file(_ peer:FleetPeer) -> URL { MachineReport.direct.appendingPathComponent(peer.id+MachineReport.suffix) }
  static func list() -> [FleetPeer] {
    let files=(try? fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? []
    var result=[FleetPeer]()
    for url in files.sorted(by:{$0.lastPathComponent<$1.lastPathComponent}) where url.pathExtension=="json" {
      guard let meta=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
            meta.isRegularFile==true, meta.isSymbolicLink==false,(meta.fileSize ?? Int.max)<1024,
            let data=try? Data(contentsOf:url),let peer=try? JSONDecoder().decode(FleetPeer.self,from:data),
            peer.valid,config(peer).lastPathComponent==url.lastPathComponent else { continue }
      result.append(peer)
      if result.count>=16 { break }
    }
    return result
  }
  static func add(_ peer:FleetPeer) throws {
    guard peer.valid, peer.hub==true || peer.id != HubRole.load()?.name, list().count<16 else { throw FleetPeer.Failure.rejected }
    try ensureSupport()
    try HubRole.privateDirectory(root)
    try JSONEncoder().encode(peer).write(to:config(peer),options:.withoutOverwriting)
  }
  // Keep the pause marker independent of the registration and cached readings.
  static func marker(_ peer:FleetPeer) -> URL { root.appendingPathComponent(peer.id+".paused") }
  static func paused(_ peer:FleetPeer) -> Bool { peer.valid && fm.fileExists(atPath:marker(peer).path) }
  /// Freeze the connection state once per query. A pause on an SSH alias
  /// also covers reports received through that hub, but does not invalidate
  /// an independent shared-folder observation with the same label.
  struct Pauses {
    private let ids:Set<String>
    init(_ peers:[FleetPeer] = FleetHub.list()) {
      ids = Set(peers.filter(FleetHub.paused).map { $0.id.lowercased() })
    }
    func contains(_ host:String, via route:String?) -> Bool {
      if route == "ssh" { return ids.contains(host.lowercased()) }
      guard let route, route.hasPrefix("hub:") else { return false }
      return ids.contains(String(route.dropFirst(4)).lowercased())
    }
  }
  static func pause(_ peer:FleetPeer,_ value:Bool) throws {
    guard list().contains(peer) else { throw FleetPeer.Failure.rejected }
    guard value != paused(peer) else { return }
    FleetRetry.clear(peer)
    if value { try Data().write(to:marker(peer),options:.withoutOverwriting) }
    else { try fm.removeItem(at:marker(peer)) }
  }
  static func remove(_ peer:FleetPeer) throws {
    guard list().contains(peer) else { throw FleetPeer.Failure.rejected }
    if let policy = try? FleetPolicy.load(), policy.devices[peer.id]?.revoked == false {
      _ = try FleetControlCommand.run(["revoke",peer.id,"--expected",policy.revision,"--apply"],now:epoch())
    }
    try fm.removeItem(at:config(peer))
    ActivityReceipts.clear(peer.id)
    FleetRetry.clear(peer)
    if paused(peer) { try fm.removeItem(at:marker(peer)) }
    if peer.hub==true && fm.fileExists(atPath:HubRole.bundle(peer).path) { try fm.removeItem(at:HubRole.bundle(peer)) }
    if MachineReport.read(file(peer))?.id==peer.id { try fm.removeItem(at:file(peer)) }
  }
  static func save(_ received:MachineReport,for peer:FleetPeer) throws {
    guard list().contains(peer),received.id==peer.id,received.valid else { throw FleetPeer.Failure.rejected }
    try HubRole.privateDirectory(MachineReport.direct)
    let dest=file(peer)
    let last=MachineReport.read(dest)
    if let last, last.timestamp>received.timestamp && last.fresh(epoch()) { return }
    guard try FleetPolicy.load()?.accepts(received) != false else { throw FleetPeer.Failure.rejected }
    let same = last?.machineID == received.machineID && last?.platform == received.platform && last?.id == received.id
    var history = same ? last?.history ?? [] : []
    var system = same ? last?.systemHistory ?? [] : []
    var watts = same ? last?.powerHistory ?? [] : []
    var report = received
    report.includeHistory(&history)
    report.includeSystemHistory(&system)
    report.includePowerHistory(&watts)
    let data=try JSONEncoder().encode(report)
    guard data.count<=524288, report.valid else { throw FleetPeer.Failure.rejected }
    try HubRole.write(data,dest)
    if !list().contains(peer) { try? fm.removeItem(at:dest); return }
    ActivityReceipts.record(last,replacingWith:report)
    try FleetTimeline.record(.init(items:[report], connections:[peer.id:"ssh"]), now: epoch())
  }
  static func pull(_ peer: FleetPeer, automatic: Bool = false) -> Result<Void, FleetPeer.Failure> {
    guard !paused(peer), list().contains(peer) else { return .failure(.rejected) }
    let policy: FleetPolicy?
    do { policy = try FleetPolicy.load() } catch { return .failure(.configuration) }
    if policy?.devices[peer.id]?.revoked == true { return .failure(.revoked) }
    if automatic && (policy?.suspended == true || FleetRetry.load(peer)?.delayed(at: epoch()) == true) {
      return .failure(.deferred)
    }
    let result = retrieve(peer)
    let received: Bool
    switch result { case .success: received = true; case .failure: received = false }
    do { try FleetRetry.record(peer,success:received,now:epoch(),cadence:policy?.pollSeconds ?? 60) }
    catch { return .failure(.storage) }
    // A failed or denied history channel cannot slow down live observation.
    if received, automatic, peer.hub != true, let device = policy?.devices[peer.id], device.synchronization.automatic,
       FleetRetry.load(peer,sync:true)?.delayed(at:epoch()) != true {
      do {
        let options = try FleetControlCommand.Options(["sync", peer.id, "--sync", device.synchronization.rawValue])
        _ = try FleetSync.run(options, now:epoch(), automatic:true, revision:device.revision)
        FleetRetry.clear(peer,sync:true)
      } catch {
        try? FleetRetry.record(peer,success:false,now:epoch(),cadence:60,sync:true)
        return .failure(.sync)
      }
    }
    return result
  }
  private static func retrieve(_ peer: FleetPeer) -> Result<Void, FleetPeer.Failure> {
    if peer.hub==true {
      return peer.request().flatMap { data in
        do { try HubRole.save(data,peer:peer); return .success(()) }
        catch { return .failure(.rejected) }
      }
    }
    switch peer.fetch() {
    case .failure(let e): return .failure(e)
    case .success(let report):
      do { try save(report,for:peer); return .success(()) }
      catch { return .failure(.storage) }
    }
  }
  static let groups=["hosts","providers","history","diagnostics","accounts","waiting"]+FleetReading.groups
  static let guide="""
  agentmeter fleet                        Cached totals, no SSH requests
  agentmeter fleet --by agents --limit 3 --json
  agentmeter fleet --by models --host msi --filter Claude --details --json
  agentmeter fleet --by waiting [--host HOST|@local] --json
    Current verified decisions by computer and tool. Unknown coverage is separate from zero.
  agentmeter fleet --by hosts|providers|accounts|usage|models|agents|quotas|processes|history|diagnostics|waiting
    [--host HOST] [--filter TEXT] [--limit 1..100] [--details] [--json]
  agentmeter fleet add HOST [--windows] [--no-models]
  \(RemoteSetup.help)
  Setup previews only unless --apply is supplied. --start creates a per-user watcher.
  agentmeter fleet hub NAME [--phone] [--share]   Enable phone or read-only SSH export
  agentmeter fleet address HOST [--windows]      Read a remote private phone path over SSH
  agentmeter fleet hub [address|off]              Status, private feed path or disable
  agentmeter fleet add HOST --hub [--windows] [--exclude MY_NAME]
  Run the dashboard or fleet watch. Use a private HTTPS proxy to 127.0.0.1:8098.
  Hub links import direct hosts only. Never publish the private phone path.
  agentmeter fleet list | pause HOST | resume HOST | remove HOST | refresh [HOST]
  agentmeter fleet watch [--history] [--once]
  agentmeter fleet watch [--history] --private-alerts FINGERPRINT [--sensitive-access] [--ai-connections]
  agentmeter fleet watch --history --notify-controller CONTROLLER_ID [--sensitive-access] [--ai-connections]
  --notify-controller allows generic desktop reminders to one administrator with an
  existing insights and ai-privacy grant. It grants no detail access. Use only one
  watch mode. Changing the grant or reaching its deadline stops notifications.
  --private-alerts requires a separate manage approve-alerts authorization on this machine.
  Optional scopes must exactly match the approval. --sensitive-access checks selected
  file access notices on Linux or pre-audited Windows systems. --ai-connections uses
  30-second TCP snapshots of eligible AI processes and needs --history on a headless host.
  Verify the public fingerprint. Review encrypted notices in the Fleet Connect desktop only.
  The private watch ends on revocation or expiry. Restart with a new approval to rearm.
  Add a trusted SSH alias or hostname. Automatic polling defaults to 60 seconds and backs off on failure.
  For a headless hub run watch in the foreground. Refresh polls once.
  --history also indexes local usage and minute resource samples for authorized history sync.
  --once ends after one watch cycle. Neither option enables sharing or grants access.
  Diagnostics include stale machines. Other detail queries require fresh samples. Use machines --json for full cached reports.
  """
  static func validateWatch(_ args:[String]) throws {
    guard args.first == "watch" else { throw EngineFailure(guide) }
    var options = Array(args.dropFirst())
    let notice = options.contains("--notify-controller")
    if let index = options.firstIndex(of:notice ? "--notify-controller" : "--private-alerts") {
      guard !options.contains("--once"), index+1 < options.count else { throw EngineFailure(guide) }
      let id = options[index+1]
      if notice {
        guard options.contains("--history"), FleetID.valid(id) else { throw EngineFailure(guide) }
      } else if !GuardPublicKey.validPin(id) { throw EngineFailure(guide) }
      options.removeSubrange(index...index+1)
      let scope = GuardOptions(options)
      guard Set(options).count == options.count,scope.supportedLocally,
            !scope.contains(.network) || options.contains("--history") else { throw EngineFailure(guide) }
      options.removeAll(where:GuardOptions.flagNames.contains)
    }
    guard Set(options).count == options.count,
          options.allSatisfy({ $0 == "--history" || $0 == "--once" }) else { throw EngineFailure(guide) }
  }

  static func run(_ args:[String]) {
    let json = args.contains("--json")
    let arguments = args.filter { $0 != "--json" }
    do {
      let watch = arguments.first == "watch"
      if watch {
        try validateWatch(arguments)
        guard ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] == nil else {
          throw EngineFailure("Fleet watchers are disabled in isolated test profiles.",2)
        }
      }
      if watch && !Aggregator.claim() { throw EngineFailure("Another watcher owns this profile or storage is unavailable.",2) }
      repeat {
        let start = Date()
        var output = try response(arguments, now:epoch())
        #if os(macOS) || os(Linux)
        if watch && (arguments.contains("--history") || HubRole.load() != nil) {
          let done = DispatchSemaphore(value:0)
          let record: ([String:Any]) -> Void = { output["localHistory"] = $0 }
          Aggregator.shared.tick(gui:false,history:arguments.contains("--history") ? record : nil) { state in
            if !state.isEmpty { FileHandle.standardError.write(Data((state+"\n").utf8)) }
            done.signal()
          }
          done.wait()
        }
        #endif
        if watch && !AgentAccess.collectorOutput() {
          // Keep the background collector alive without streaming readings.
        } else if json || ["export", "hub", "setup"].contains(arguments.first ?? "") { Report.json(output) }
        else {
          let data = try JSONSerialization.data(withJSONObject:output,options:[.prettyPrinted,.sortedKeys])
          print(String(decoding:data,as:UTF8.self))
        }
        if refreshFailed(arguments, output) { exit(2) }
        if watch && arguments.contains("--once") { return }
        if watch { Thread.sleep(until:start.addingTimeInterval(60)) }
      } while watch
    } catch let failure as EngineFailure { Report.fail(failure.message, failure.code) }
    catch { Report.fail("The fleet operation could not be completed.",2) }
  }

  static func refreshFailed(_ args: [String], _ output: [String:Any]) -> Bool {
    guard args.first == "refresh", let results = output["results"] as? [String:String] else { return false }
    return results.values.contains { $0 != "ok" && ($0 != "paused" || args.count == 2) }
  }

  /// Shared operation for Qt, SwiftUI and headless CLI. A watch dispatch is
  /// one tick. Only the platform host owns its process sampler and event loop.
  static func response(_ a:[String], now:Int, folder:URL? = MachineReport.folder) throws -> [String:Any] {
    if a.first=="setup" { return try RemoteSetup.response(a) }
    if a.first=="hub" || a.first=="export" { return try HubRole.response(a, folder:folder) }
    let peers = list()
    func match(_ value:String) -> FleetPeer? { peers.first { $0.host.lowercased()==value.lowercased() || $0.id==value.lowercased() } }
    switch a.first {
    case "refresh","watch":
      let watch = a.first == "watch"
      let targets: [FleetPeer]
      if watch {
        try validateWatch(a)
        try GuardReporter.startIfRequested(a)
        targets = peers
      }
      else if a.count == 1 { targets = peers }
      else if a.count == 2, let selected = match(a[1]) { targets = [selected] }
      else { throw EngineFailure(guide) }
      let lock = NSLock()
      let context = EngineContext.active
      var results = [String:String]()
      DispatchQueue.concurrentPerform(iterations:targets.count) { i in
        EngineContext.$active.withValue(context) {
          let target = targets[i]
          let state: String
          if paused(target) { state = "paused" }
          else {
            switch pull(target, automatic: watch) {
            case .success: state = "ok"
            case .failure(let reason): state = reason.rawValue
            }
          }
          lock.lock(); results[target.id] = state; lock.unlock()
        }
      }
      if let folder, watch || a.count == 1 {
        do { try FleetTimeline.recordFolder(folder, now: now) }
        catch { results["(folder)"] = "Unable to update shared history." }
      }
      return ["results":results]
    case "address":
      guard a.count==2 || (a.count==3 && a[2]=="--windows") else { throw EngineFailure(guide) }
      let p=FleetPeer(host:a[1],windows:a.count==3,models:false)
      guard let path=p.phonePath() else { throw EngineFailure("Check SSH access and the remote phone setting.",2) }
      return ["path":path]
    case "add":
      var options=Array(a.dropFirst(2)),exclude:String?
      if let index=options.firstIndex(of:"--exclude") {
        guard index+1<options.count,options.contains("--hub") else { throw EngineFailure(guide) }
        exclude=options[index+1]; options.removeSubrange(index...index+1)
      }
      guard a.count>=2,Set(options).count == options.count,options.allSatisfy({["--windows","--no-models","--models","--hub"].contains($0)}),
        !(options.contains("--models") && options.contains("--no-models")) else { throw EngineFailure(guide) }
      let p=FleetPeer(host:a[1],windows:options.contains("--windows"),models:!options.contains("--no-models") && !options.contains("--hub"),
                      hub:options.contains("--hub") ? true:nil,exclude:exclude)
      if !peers.contains(where: { $0.host == p.host && $0.windows == p.windows && $0.models == p.models && ($0.hub == true) == (p.hub == true) && ($0.exclude ?? "") == (p.exclude ?? "") }) {
        do { try add(p) } catch { throw EngineFailure("Invalid or conflicting alias, connection limit or storage error.",2) }
      }
      return ["registered":p.id,"models":p.models,"automatic":"Dashboard or fleet watch"]
    case "list":
      guard a.count==1 else { throw EngineFailure(guide) }
      return ["connections":peers.map { peer -> [String:Any] in
        var entry:[String:Any] = ["host":peer.host,"id":peer.id,"paused":paused(peer),"windows":peer.windows,
                                  "models":peer.models,"hub":peer.hub==true,"exclude":peer.exclude ?? ""]
        if let retry = FleetRetry.load(peer) {
          entry["failures"] = retry.failures
          entry["retryAt"] = retry.next
        }
        if let retry = FleetRetry.load(peer,sync:true) {
          entry["syncFailures"] = retry.failures
          entry["syncRetryAt"] = retry.next
        }
        return entry
      }]
    case "pause","resume":
      guard a.count==2,let p=match(a[1]) else { throw EngineFailure(guide) }
      do { try pause(p,a.first=="pause") } catch { throw EngineFailure("Could not update polling.",2) }
      return ["id":p.id,"paused":paused(p)]
    case "remove":
      guard a.count==2,let p=match(a[1]) else { throw EngineFailure(guide) }
      do { try remove(p) } catch { throw EngineFailure("Could not remove the connection or cached report.",2) }
      return ["removed":p.id]
    default:
      var opts=[String:String]()
      var it=a.makeIterator()
      while let key=it.next() {
        guard opts[key]==nil else { throw EngineFailure(guide) }
        if key=="--details" { opts[key]="yes"; continue }
        guard ["--by","--filter","--limit","--host"].contains(key),let v=it.next(),!v.hasPrefix("--") else { throw EngineFailure(guide) }
        opts[key]=v
      }
      let group=opts["--by"] ?? "hosts", filter=opts["--filter"] ?? ""
      let host=opts["--host"].map{match($0)?.id ?? $0}
      guard groups.contains(group),let limit=Int(opts["--limit"] ?? "10"),(1...100).contains(limit) else { throw EngineFailure(guide) }
      let inventory=MachineReport.combined(folder, now:now)
      let requestedID = host.flatMap { inventory.directAliases[$0.lowercased()] }
      func included(_ name:String) -> Bool {
        group != "hosts" || filter.isEmpty || name.localizedCaseInsensitiveContains(filter)
      }
      let reports=inventory.items.filter { report in
        guard included(report.id) else { return false }
        if let requestedID { return report.machineID == requestedID }
        return host == nil || report.id.lowercased() == host?.lowercased()
      }
      let total=FleetSummary(reports,now:now)
      var out:[String:Any]=["fresh":total.hosts,"stale":total.stale,"partial":total.partialHosts,
        "missing":peers.filter{p in included(p.id) && (host==nil || host==p.id) && (p.hub==true ? !fm.fileExists(atPath:HubRole.bundle(p).path) : !inventory.items.contains {
          $0.id.lowercased() == p.id || ($0.machineID != nil && $0.machineID == inventory.directAliases[p.id])
        })}.map(\.id)]
      if inventory.unavailable || inventory.ignored>0 { out["incomplete"]=true }
      if group=="waiting" {
        let missing = Set(out["missing"] as? [String] ?? [])
        return try FleetWaiting.queue(inventory:inventory,reports:reports,missing:peers.filter { missing.contains($0.id) },
                                      host:host,filter:filter,limit:limit,now:now)
      }
      if group=="hosts" {
        out["tokens"]=total.tokens; out["estimatedAgents"]=total.estimatedAgents; out["estimatedUSD"]=total.estimatedUSD
        out["aiCPUPercent"]=total.aiCPUPercent; out["memoryBytes"]=total.memoryBytes
        out["cached"]=total.cached; out["cacheKnown"]=total.cacheKnown; out["records"]=total.records
        out["jobs"]=total.jobs
        out["reporting"]=total.reporting
        out["reportingCores"]=total.reportingCores
        out["writeBps"]=total.writeBps
        out["processStorageBps"]=total.processStorageBps
        out["windowsTransferBps"]=total.windowsTransferBps
      }
      var rows=[(Double,[String:Any])]()
      let detailed=opts["--details"] != nil
      for r in reports where group=="hosts" || group=="diagnostics" || r.fresh(now) {
        func append(_ fields:[String:Any],_ score:Double) {
          var row=fields
          row["connection"]=inventory.connections[r.id.lowercased()]
          row["host"]=r.id
          row["ageSeconds"]=max(0,now-(fields["timestamp"] as? Int ?? r.timestamp))
          if fields["writeBps"] != nil || fields["readBps"] != nil {
            row["writeBasis"] = r.platform == "Windows" ? "process transfers" : "process storage"
          }
          let label=[r.id,fields["account"] as? String,fields["tool"] as? String,fields["model"] as? String,fields["metric"] as? String,fields["state"] as? String].compactMap{$0}.joined(separator:" ")
          if filter.isEmpty || label.localizedCaseInsensitiveContains(filter) { rows.append((score,row)) }
        }
        switch group {
        case "hosts":
          var fields:[String:Any]=["fresh":r.fresh(now),"platform":r.platform,"details":r.readings != nil]
          if r.routePaused { fields["paused"] = true }
          fields["machineID"] = r.machineID
          fields["agentMeterVersion"] = r.agentMeterVersion
          fields["aiCPUPercent"]=MachineReport.cpu(r.aiCPUPercent); fields["memoryBytes"]=r.aiMemoryBytes
          fields["jobs"]=r.jobs
          fields["agents"]=r.tools?.reduce(0){$0+$1.agents}
          if r.tools != nil || r.tokens != nil {
            let usage = r.observedSummary
            fields["tokens"]=usage.tokens; fields["cached"]=usage.cached
            fields["cacheKnown"]=usage.cacheKnown; fields["records"]=usage.records
          }
          fields["truncated"]=r.truncated
          if detailed && r.fresh(now) { fields["savings"]=r.savings?.comparison }
          fields["readBps"]=r.readBytesPerSecond; fields["writeBps"]=r.writeBytesPerSecond
          fields["diskReadBps"]=r.diskReadBytesPerSecond; fields["diskWriteBps"]=r.diskWriteBytesPerSecond
          fields["directWriteBps"]=r.directWriteBytesPerSecond; fields["childWriteBps"]=r.childWriteBytesPerSecond
          append(fields,MachineReport.cpu(r.aiCPUPercent) ?? -1)
        case "providers":
          for tool in r.tools ?? [] {
            let t = tool.withMeasuredCPU
            var fields:[String:Any]=["tool":t.id,"total":t.total,"agents":t.agents]
            fields["cached"]=t.cached; fields["cacheKnown"]=t.cacheKnown; fields["records"]=t.records
            fields["cpuPct"]=t.cpuPercent; fields["estimatedUSD"]=t.estimatedUSD
            if detailed,let data=try? JSONEncoder().encode(t),let raw=try? JSONSerialization.jsonObject(with:data) as? [String:Any] {
              fields.merge(raw){a,_ in a}
            }
            append(fields,Double(t.total))
          }
        case "diagnostics":
          if r.routePaused {
            append(["metric":"coverage","unit":"status","state":"paused","paused":true],5)
            continue
          }
          for finding in r.diagnostics(at:now) {
            var fields=finding.fields(detailed)
            let route=inventory.connections[r.id.lowercased()] ?? ""
            let target=route.hasPrefix("hub:") ? String(route.dropFirst(4)) : route=="ssh" ? r.id : ""
            if let p=match(target) { fields["refreshTarget"]=p.id; fields["paused"]=paused(p) }
            append(fields,Double(finding.rank))
          }
        case "history":
          for raw in r.history ?? [] {
            let point = MachineReport.measuredPoint(raw)
            var f:[String:Any]=["timestamp":point[0]]
            if point[1]>=0 { f["cpuPct"]=Double(point[1])/10 }
            if point[2]>=0 { f["memoryBytes"]=point[2] }
            if point[3]>=0 { f["writeBps"]=point[3] }
            if point[4]>=0 { f["runtimeCPUPercent"]=Double(point[4])/10 }
            append(f,Double(point[0]))
          }
        default:
          if group=="models" && r.readings?["models"]==nil {
            for m in r.models ?? [] {
              var fields:[String:Any]=["tool":m.tool,"model":m.model,"input":m.input,"cached":m.cached,"output":m.output]
              fields["cacheKnown"]=m.cacheKnown; fields["records"]=m.records
              append(fields,Double(m.input+m.cached+m.output))
            }
          }
          for row in r.readings?[group] ?? [] {
            if group=="quotas" && !row.current(now) { continue }
            let v=row.withMeasuredCPU.values
            var fields:[String:Any]=["tool":row.tool]
            fields["model"]=row.model
            fields["account"]=row.account
            if group == "quotas", let pace = row.quotaPace(at:now) {
              fields["pace"] = pace.json
              fields["paceDisplay"] = pace.display(at:now)
            }
            for (key,value) in v where detailed || ["total","output","estimatedUSD","running","last15mUncached","cpuPct","memoryBytes","minutes","remainingPct","reset","uncapped","sourceIndex"].contains(key) { fields[key]=value }
            if ["usage","models","agents"].contains(group) {
              fields["cached"]=v["cached"]
              fields["cacheKnown"]=row.cacheKnown
              if let n = row.cacheReading.records { fields["records"]=n }
              if row.cacheReading.value == nil { fields.removeValue(forKey:"cachePct") }
            }
            let score:Double
            switch group {
            case "agents": score=v["last15mUncached"] ?? v["total"] ?? 0
            case "quotas": score=v["usedPct"] ?? -1
            case "processes": score=v["cpuPct"] ?? -1
            default: score=v["total"] ?? 0
            }
            append(fields,score)
          }
        }
      }
      if group=="accounts" {
        for account in FleetAccount.rollup(reports,now) {
          if filter.isEmpty || (account.id+" "+account.hosts.joined(separator:" ")).localizedCaseInsensitiveContains(filter) {
            rows.append((account.totals["total"] ?? -1,account.fields))
          }
        }
      }
      if group=="diagnostics", let missing=out["missing"] as? [String] {
        for id in missing {
          guard let p=match(id),filter.isEmpty || (id+" coverage missing").localizedCaseInsensitiveContains(filter) else { continue }
          let hold=paused(p)
          var row:[String:Any]=["host":id,"metric":"coverage","unit":"status","state":"missing",
                                "refreshTarget":id,"paused":hold,"connection":p.hub==true ? "hub":"ssh"]
          if detailed { row["action"]=hold ? "Resume polling when ready." : "Verify SSH access and the installed reporter, then refresh." }
          rows.append((5,row))
        }
      }
      out["matches"]=rows.count
      out["rows"] = rows.sorted { $0.0 > $1.0 }.prefix(limit).map { $0.1 }
      return out
    }
  }
}
