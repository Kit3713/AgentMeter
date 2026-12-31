import Foundation
import AgentMeterCore

// One hop only. The SSH export is built from this node and its direct
// inventory, never from a view containing a linked hub's reports.
struct FleetBundle: Codable {
  var schema = 1
  let generated: Int
  var machines: [MachineReport]
  static let limit = 4_194_304

  static func read(_ data:Data, now:Int, live:Bool, models:Bool = false) -> Self? {
    guard data.count <= limit, var b = try? JSONDecoder().decode(Self.self,from:data),
      b.schema == 1, b.generated > 0, b.generated <= now+10, !live || b.generated >= now-150,
      b.machines.count <= 64, Set(b.machines.map{$0.id.lowercased()}).count == b.machines.count else { return nil }
    for i in b.machines.indices {
      guard b.machines[i].valid, b.machines[i].timestamp <= b.generated+10,
        let bytes = try? JSONEncoder().encode(b.machines[i]), bytes.count <= 524288 else { return nil }
      if !models { b.machines[i].hideModels() }
    }
    return b
  }
}

extension MachineReport {
  mutating func hideModels() {
    models=nil
    readings?.removeValue(forKey:"models")
    readings=readings?.mapValues { rows in rows.map { var row=$0; row.model=nil; return row } }
  }
}

struct HubRole: Codable, Equatable {
  let name:String
  let share:Bool
  let key:String
  static var file: URL { support.appendingPathComponent("aggregator.json") }
  static var local: URL { support.appendingPathComponent("HubLocal.json") }
  static let port:UInt16=8098
  var phone:Bool { !key.isEmpty }
  var valid:Bool {
    MachineReport.validName(name) && (share || phone) &&
      (!phone || key.range(of:#"\A[a-f0-9]{32}\z"#,options:.regularExpression) != nil)
  }
  static func load() -> Self? {
    guard let data=limited(file,1024), let r=try? JSONDecoder().decode(Self.self,from:data),r.valid else { return nil }
    return r
  }
  static func limited(_ url:URL,_ max:Int) -> Data? {
    guard let info=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
      info.isRegularFile==true,info.isSymbolicLink==false,(info.fileSize ?? Int.max)<=max,
      let f=try? FileHandle(forReadingFrom:url) else { return nil }
    defer { try? f.close() }
    guard let data=try? f.read(upToCount:max+1),data.count<=max else { return nil }
    return data
  }
  static func privateDirectory(_ path: URL) throws {
    #if os(Windows)
    try fm.createDirectory(at:path,withIntermediateDirectories:true)
    #else
    try fm.createDirectory(at:path,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    #endif
    let attrs = try fm.attributesOfItem(atPath:path.path)
    guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw FleetPeer.Failure.storage }
  }
  static func write(_ data:Data,_ url:URL) throws {
    let parent = url.deletingLastPathComponent()
    try privateDirectory(parent)
    if let info = try? fm.attributesOfItem(atPath: url.path), info[.type] as? FileAttributeType != .typeRegular {
      throw FleetPeer.Failure.storage
    }
    #if os(Windows)
    try StateFile.replace(data,to:url)
    #else
    let temp=parent.appendingPathComponent(UUID().uuidString)
    guard fm.createFile(atPath:temp.path,contents:nil,attributes:[.posixPermissions:0o600]) else { throw FleetPeer.Failure.storage }
    defer { try? fm.removeItem(at:temp) }
    let f=try FileHandle(forWritingTo:temp)
    do { try f.write(contentsOf:data); try f.close() } catch { try? f.close(); throw error }
    guard rename(temp.path,url.path)==0 else { throw FleetPeer.Failure.storage }
    #endif
  }
  static func set(_ name:String,phone:Bool,share:Bool) throws {
    let role=Self(name:name.lowercased(),share:share,key:phone ? UUID().uuidString.lowercased().replacingOccurrences(of:"-",with:"") : "")
    guard role.valid, !FleetHub.list().contains(where:{$0.hub != true && $0.id==role.name}) else { throw FleetPeer.Failure.rejected }
    try write(JSONEncoder().encode(role),file)
  }
  static func off() throws {
    if fm.fileExists(atPath:file.path) { try fm.removeItem(at:file) }
    if fm.fileExists(atPath:local.path) { try fm.removeItem(at:local) }
  }
  static func bundle(_ peer:FleetPeer) -> URL { MachineReport.direct.appendingPathComponent(peer.id+".linked") }
  static func save(_ data:Data,peer:FleetPeer) throws {
    guard peer.hub==true,FleetHub.list().contains(peer),
      let b=FleetBundle.read(data,now:epoch(),live:true,models:peer.models) else { throw FleetPeer.Failure.rejected }
    let path=bundle(peer)
    if let old=limited(path,FleetBundle.limit), let previous=FleetBundle.read(old,now:epoch(),live:false),previous.generated>b.generated { return }
    try privateDirectory(MachineReport.direct)
    let clean=try JSONEncoder().encode(b)
    guard clean.count<=FleetBundle.limit else { throw FleetPeer.Failure.rejected }
    try write(clean,path)
    if !FleetHub.list().contains(peer) { try? fm.removeItem(at:path); return }
    var inventory = MachineReport.Inventory()
    let policy = try FleetPolicy.load()
    let own = load()?.name
    for item in b.machines where item.id.lowercased() != own && item.id.lowercased() != peer.exclude?.lowercased() {
      inventory.insert(item, via: "hub:" + peer.id, now: epoch(), policy: policy)
    }
    try FleetTimeline.record(inventory, now: epoch())
  }
  static func appendLinks(_ result:inout MachineReport.Inventory,now:Int,policy: FleetPolicy? = nil) {
    let own=load()?.name
    for peer in FleetHub.list() where peer.hub==true {
      guard let bytes=limited(bundle(peer),FleetBundle.limit),
        let b=FleetBundle.read(bytes,now:now,live:false,models:peer.models) else { continue }
      for item in b.machines {
        let id=item.id.lowercased()
        guard id != own, id != peer.exclude?.lowercased() else { continue }
        result.insert(item, via: "hub:" + peer.id, now: now, policy: policy)
      }
    }
  }
  func inventory(linked:Bool, folder:URL? = MachineReport.folder, now:Int = epoch()) -> [MachineReport] {
    // Older readers cannot represent a paused route. A timestamp outside
    // the allowed clock lead would also invalidate the entire linked bundle.
    var rows=MachineReport.combined(folder,linked:linked,now:now).items.filter {
      !$0.routePaused && $0.timestamp <= now+10 && $0.id.lowercased() != name
    }
    if let bytes=Self.limited(Self.local,524288),let m=try? JSONDecoder().decode(MachineReport.self,from:bytes),
       m.valid,m.id==name,m.timestamp<=now+10 { rows.insert(m,at:0) }
    return Array(rows.prefix(64))
  }
  static func response(_ args:[String], folder: URL?) throws -> [String:Any] {
    if args==["export"] {
      guard let role=load(),role.share else { throw EngineFailure("Fleet sharing is off.",2) }
      let now = epoch()
      let rows=role.inventory(linked:false,folder:folder,now:now).map { item in var row=item; row.hideModels(); return row }
      let bundle=FleetBundle(generated:now,machines:rows)
      guard let bytes=try? JSONEncoder().encode(bundle),bytes.count<FleetBundle.limit,load()==role else { throw EngineFailure("Fleet export unavailable.",2) }
      guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String:Any] else {
        throw EngineFailure("Fleet export unavailable.",2)
      }
      return object
    }
    guard args.first == "hub" else { throw EngineFailure(FleetHub.guide) }
    do {
      if args==["hub","off"] { try off() }
      else if args==["hub","address"] {
        guard let role=load(),role.phone else { throw EngineFailure("Phone sharing is off.",2) }
        return ["path":"/"+role.key+"/feed.json","upstream":"http://127.0.0.1:8098"]
      } else if args.count>1 {
        guard !["off", "address"].contains(args[1]), Set(args.dropFirst(2)).count == args.count - 2 else {
          throw EngineFailure(FleetHub.guide)
        }
        guard args.dropFirst(2).allSatisfy({["--share","--phone"].contains($0)}) else { throw EngineFailure(FleetHub.guide) }
        try set(args[1],phone:args.contains("--phone"),share:args.contains("--share"))
      }
    } catch let failure as EngineFailure { throw failure }
    catch { throw EngineFailure("Choose a unique hub name and enable --phone and/or --share.",2) }
    let role=load()
    return ["enabled":role != nil,"name":role?.name ?? "","phone":role?.phone ?? false,
      "share":role?.share ?? false,"run":"Open the dashboard or run agentmeter fleet watch"]
  }
}

final class Aggregator {
  static let shared=Aggregator()
  private static var owner=false
  static func claim() -> Bool {
    if !owner {
      guard (try? ensureSupport()) != nil else { return false }
      owner=am_claim_watcher(support.appendingPathComponent("FleetWatcher.lock").path)==1
    }
    return owner
  }
  #if os(macOS) || os(Linux)
  private let worker=DispatchQueue(label:"AgentMeter.aggregator",qos:.utility)
  private var serving=false
  private var counter:TokenCounter?
  private var counterSources=[Source]()
  private var counterHome:URL?
  #if os(macOS)
  private let probe=MacProbe()
  #else
  private let probe=LinuxProbe()
  #endif
  private var warm=false
  private func measure() -> Impact {
    if !warm { _=probe.sample(epoch(),children:true); Thread.sleep(forTimeInterval:1); warm=true }
    return probe.sample(epoch(),children:true)
  }
  private func sample(_ role:HubRole,gui:Bool,observed:Impact?) -> MachineReport? {
    #if os(macOS)
    let osName="macOS"
    #else
    let osName="Linux"
    #endif
    let impact:Impact
    if gui {
      guard let sample=ExecutionSnapshot.read(Impact.self,Impact.file) else { return nil }
      impact=sample
    } else { impact = observed ?? measure() }
    let now=epoch()
    guard ExecutionSnapshot.state(impact.load.t,now:now) == "fresh",
          midnight(impact.load.t)==midnight(now) else { return nil }
    var row=MachineReport(name:role.name,platform:osName,sample:impact)
    let meter:Meter
    if let m=MachineReport.cachedMeter(now:now) {
      meter=m; row.tokensPartial = !m.problems.isEmpty
    } else {
      guard !gui else { return nil }
      if counter==nil || counterHome != home || counterSources != sources {
        counter=TokenCounter(includeDetailedSources:true)
        counterHome=home
        counterSources=sources
      }
      guard let c=counter else { return nil }
      row.tokens=c.update(now,budget:5); row.tokensSince=c.since; row.tokensPartial=c.partial; meter=c.meter
    }
    row.enrich(impact,meter:meter)
    row.capture(impact,meter,false)
    if row.tokensPartial != true,!Savings.indices.isEmpty,let db=try? Archive(resolveSessions:false),
       let s=try? Savings.load(db,now),s.first != nil { row.localUsage=s.numeric }
    return row.valid ? row : nil
  }
  func tick(gui:Bool,history:(([String:Any])->Void)? = nil,completion:@escaping (String)->Void) {
    let context = EngineContext.active
    worker.async {
      EngineContext.$active.withValue(context) {
        self.publish(gui:gui, history:history, completion:completion)
      }
    }
  }
  private func publish(gui:Bool,history:(([String:Any])->Void)?,completion:@escaping (String)->Void) {
      var observed: Impact?
      if !gui, let history {
        let impact = measure()
        observed = impact
        history(FleetSync.observe(impact:impact,now:epoch()) { StorageWatchMeter.local(impact) })
      }
      guard let role=HubRole.load() else { completion(""); return }
      if role.phone && !self.serving {
        let fd=am_phone_open(HubRole.port)
        if fd >= 0 {
          self.serving=true
          DispatchQueue.global(qos:.utility).async {
            defer { am_phone_close(fd); self.worker.async { self.serving=false } }
            while let current=HubRole.load(),current.phone {
              let client=am_phone_accept(fd,current.key)
              if client<0 { continue }
              let json=Self.phone(current.inventory(linked:true),now:epoch())
              let data=HubRole.load()==current ? json : Data()
              data.withUnsafeBytes { am_phone_reply(client,$0.baseAddress,$0.count) }
            }
          }
        }
      }
      let bound = !role.phone || self.serving
      guard let report=self.sample(role,gui:gui,observed:observed), let bytes=try? JSONEncoder().encode(report),
        bytes.count<=524288,HubRole.load()==role,(try? HubRole.write(bytes,HubRole.local)) != nil else {
        completion(bound ? "Waiting for a local sample" : "Loopback port 8098 unavailable"); return
      }
      completion(bound ? "Aggregator running" : "Loopback port 8098 unavailable")
  }
  #endif
}

extension Aggregator {
  static func phone(_ input:[MachineReport],now:Int) -> Data {
    let reports = input.filter { !$0.routePaused && $0.timestamp <= now+10 }
    let total=FleetSummary(reports,now:now)
    var agents=[[String:Any]](), limits=[[String:Any]](), machines=[[String:Any]]()
    var latestUsage:Int?, latestLimit:Int?
    var tokensKnown = false, agentCountKnown = false
    for r in reports {
      var machine:[String:Any]=["name":r.id,"seen":r.timestamp]
      machine["cpu"]=MachineReport.cpu(r.aiCPUPercent); machine["mem"]=r.aiMemoryBytes
      if r.fresh(now) {
        let summary=FleetSummary([r],now:now)
        if r.tokens != nil || r.tools != nil {
          tokensKnown = true
          latestUsage = max(latestUsage ?? 0,r.timestamp)
          machine["tokensToday"]=summary.tokens
        }
        if r.tools != nil {
          agentCountKnown = true
          machine["activeAgents"]=summary.estimatedAgents
        }
        machine["writeBps"]=r.writeBytesPerSecond
        machine["partial"]=summary.partialHosts>0
      }
      machines.append(machine)
      guard r.fresh(now) else { continue }
      for a in r.readings?["agents"] ?? [] where agents.count<96 {
        latestUsage = max(latestUsage ?? 0,r.timestamp)
        agents.append(["title":r.id+" · "+a.tool,"busy":a.values["running"]==1])
      }
      if r.readings?["quotas"]?.contains(where:{ $0.current(now) }) == true {
        latestLimit = max(latestLimit ?? 0,r.timestamp)
      }
      for i in 0..<4 {
        let windows=(r.readings?["quotas"] ?? []).filter{$0.account==nil && $0.values["sourceIndex"]==Double(i) && $0.current(now)}
        guard !windows.isEmpty else { continue }
        var item:[String:Any]=["name":r.id+" · "+["Codex","Claude Code","AG Gemini","AG Claude/GPT"][i]]
        item["windows"]=windows.compactMap { q -> [String:Any]? in
          guard let left=q.values["remainingPct"],let reset=q.values["reset"] else { return nil }
          return ["label":q.values["minutes"]==300 ? "5h":"7d","left":left,"reset":reset]
        }
        if windows.contains(where:{$0.values["uncapped"]==1}) { item["plan"]="5h unlimited" }
        if i<2 { item["tokensToday"]=r.tools?.first{$0.id==["Codex","Claude"][i]}?.total }
        limits.append(item)
      }
    }
    for row in FleetAccount.rollup(reports,now) where !row.windows.isEmpty {
      let label=row.linked ? String(row.account.prefix(8)) : row.account
      var item:[String:Any]=["name":row.tool+" · "+label]
      item["tokensToday"]=row.totals["total"]
      item["windows"]=[300,10080].compactMap { minutes -> [String:Any]? in
        guard let q=row.windows[minutes],let left=q["remainingPct"],let reset=q["reset"] else { return nil }
        return ["label":minutes==300 ? "5h":"7d","left":left,"reset":reset]
      }
      if row.windows[300]?["uncapped"]==1 { item["plan"]="5h unlimited" }
      limits.append(item)
    }
    var doc:[String:Any]=["v":1,"now":now,"machines":machines,"limits":limits,
      "fleet":["fresh":total.hosts,"stale":total.stale,"partial":total.partialHosts]]
    let (s,coverage,_)=MachineReport.comparison(reports,now)
    // Mobile v1 also uses this clock for limits and the comparison table.
    // A resources-only host has its own timestamp in machines, but supplies
    // neither the time nor a measured zero for these optional counters.
    var fallback = limits.isEmpty ? nil : latestLimit
    if coverage>0, let latest = reports.lazy.filter({ $0.fresh(now) && $0.savings != nil }).map(\.timestamp).max() {
      fallback = max(fallback ?? 0,latest)
      doc["savings"]=["seen":latest,"periods":["Today","7 days","All"],"tokens":s.periods.map{$0.counts.total},
        "rows":ClaudePrice.list.map { p in ["name":p.name.replacingOccurrences(of:"Claude ",with:""),
          "usd":s.periods.map{(p.estimate($0)*100).rounded()/100}] as [String:Any] }] as [String:Any]
    }
    if let seen = latestUsage ?? fallback {
      var usage:[String:Any] = ["seen":seen,"agents":agents]
      if tokensKnown { usage["tokensToday"] = total.tokens }
      if agentCountKnown { usage["activeAgents"] = total.estimatedAgents }
      doc["mac"] = usage
    }
    return (try? JSONSerialization.data(withJSONObject:doc)) ?? Data()
  }
}

// A local controller plans a single named target. No operation is derived
// from remote inventory, and importing a report never invokes setup.
struct RemoteSetup {
  var host="",os="linux",hub="",peer=""
  var install=false,phone=false,share=false,link=false,windows=false,start=false,history=false
  var target:FleetPeer { FleetPeer(host:host,windows:os=="windows",models:false) }
  var command:String? {
    var bytes=[CChar](repeating:0,count:8192)
    guard target.valid,[hub,os,peer].allSatisfy({!$0.utf8.contains(0)}),
      am_setup_with_history(&bytes,8192,os,host,hub,peer,install ? 1:0,phone ? 1:0,share ? 1:0,
                            link ? 1:0,windows ? 1:0,start ? 1:0,history ? 1:0)==1 else { return nil }
    let cmd=String(cString:bytes)
    if os=="windows" {
      guard let data=cmd.data(using:.utf16LittleEndian) else { return nil }
      return "powershell.exe -NoProfile -NonInteractive -EncodedCommand "+data.base64EncodedString()
    }
    return cmd
  }
  var preview:String {
    var lines=["SSH to "+host+" ("+os+")"]
    if install {
      let package = os=="macos" ? "signed Mac app and its CLI helper" : "CLI only"
      lines.append("Install AgentMeter "+String(AM_VERSION)+" ("+package+") from GitHub for this user. Existing installations are preserved.")
    }
    if !peer.isEmpty { lines.append("Register "+peer+" as "+(link ? "an aggregator":"a reporter")+" on "+host+" using its own SSH access.") }
    if !hub.isEmpty {
      lines.append("Set aggregator name to "+hub+". Replace sharing settings.")
      if phone { lines.append("Enable loopback phone feed and rotate its private path.") }
      if share { lines.append("Enable SSH export of local and direct reports.") }
    }
    if start {
      let watcher = history ? "fleet watch --history" : "fleet watch"
      let service = os=="linux" ? "a systemd user service" : os=="macos" ? "a login LaunchAgent" : "a limited logon task"
      lines.append("Start "+watcher+" as "+service+". Existing startup entries are preserved.")
      if history {
        lines.append("Index usage and save minute resource readings on "+host+". Previously scheduled storage checks can run. This grants no new access.")
      } else {
        lines.append("Poll configured Fleet connections without recording local usage or minute resource history.")
      }
      lines.append(os=="linux"
        ? "The systemd user manager must be running. Collection after logout depends on that manager staying active."
        : "Background collection requires a signed-in user.")
    }
    lines.append("Verify the remote CLI. No SSH keys are copied. Choose a reporting login separately after setup.")
    return lines.joined(separator:"\n")
  }
  func apply() -> String? {
    guard let cmd=command else { return "Check aliases, system and sharing options." }
    switch target.request(setup:cmd) {
    case .success(let data):
      return String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)=="agentmeter-ok" ? nil : "Unexpected response. Verify remote settings."
    case .failure(let e): return e.rawValue
    }
  }
  static let help="agentmeter fleet setup HOST --os linux|macos|windows [--install] [--hub NAME --phone|--share] [--add HOST | --link HUB] [--windows] [--start [--history]] [--apply]"
  static func response(_ args:[String]) throws -> [String:Any] {
    guard args.count>=4,args[2]=="--os" else { throw EngineFailure(help) }
    var plan=Self(host:args[1],os:args[3]),apply=false
    var it=args.dropFirst(4).makeIterator(),seen=Set<String>()
    while let option=it.next() {
      guard seen.insert(option).inserted else { throw EngineFailure(help) }
      switch option {
      case "--install": plan.install=true
      case "--phone": plan.phone=true
      case "--share": plan.share=true
      case "--start": plan.start=true
      case "--history": plan.history=true
      case "--apply": apply=true
      case "--windows": plan.windows=true
      case "--hub":
        guard let name=it.next(),!name.isEmpty else { throw EngineFailure(help) }
        plan.hub=name
      case "--add","--link":
        guard plan.peer.isEmpty,let name=it.next(),!name.isEmpty else { throw EngineFailure(help) }
        plan.peer=name; plan.link=option=="--link"
      default: throw EngineFailure(help)
      }
    }
    guard !plan.history || plan.start else { throw EngineFailure("Use --history with --start to save local usage and minute resource readings.") }
    guard plan.command != nil else { throw EngineFailure(help) }
    if apply,let error=plan.apply() { throw EngineFailure(error+" Check the target before retrying. Earlier steps may have completed.",2) }
    let viewing:ObjectMap = ["os":plan.os,"registeredBySetup":false,"includeModels":false,
      "nextStep":"Use fleet add with a trusted reporting alias. Detailed tools require a separate enrollment."]
    return ["target":plan.host,"plan":plan.preview,"applied":apply,"viewing":viewing]
  }
}
