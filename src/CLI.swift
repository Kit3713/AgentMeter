import CoreFoundation
import AgentMeterCore
import Foundation

private enum AccountCommand {
  static let help="""
    agentmeter accounts [--provider claude|codex | --account KEY] [--models] [--scan] [--json]
    agentmeter accounts add claude|codex LABEL LOG_FOLDER
    agentmeter accounts remove KEY
    agentmeter accounts link KEY [16-hex-code] | unlink KEY
    Choose a dedicated projects (Claude) or sessions (Codex) folder. Reopen the dashboard after edits.
    Link only one subscription per code. No login changes. --scan reads today's logs on this computer.
    """
  static func index(_ text:String) -> Int? {
    if let i=keys.firstIndex(of:text.uppercased()) { return i }
    return providers.firstIndex { $0.caseInsensitiveCompare(text) == .orderedSame }
  }
  static func run(_ args:[String]) throws {
    let a=args.filter { $0 != "--json" && $0 != "--scan" && $0 != "--models" }
    if let op=a.first,["add","remove","link","unlink"].contains(op) {
      guard !args.contains("--scan"),!args.contains("--models") else { Report.fail(help) }
      try ensureSupport()
      let fd=open(support.appendingPathComponent("sources.lock").path,O_CREAT|O_RDWR|O_NOFOLLOW,0o600)
      guard fd>=0,lockf(fd,F_TLOCK,0)==0 else { Report.fail("Account setup busy.",2) }
      defer { _=close(fd) }
      if fm.fileExists(atPath:Source.file.path) {
        guard let current=try? JSONDecoder().decode([Source].self,from:Data(contentsOf:Source.file)),current==sources,
              (try? Source.file.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink)==false
        else { Report.fail("Account settings changed or unreadable. No changes saved.",2) }
      }
      var list=sources, key="", result:ObjectMap=["reopen":true]
      if op=="add" {
        guard a.count==4, let kind=["codex":0,"claude":1][a[1].lowercased()], list.count<32,
          a[2].range(of:#"\A[A-Za-z0-9][A-Za-z0-9 ._-]{0,31}\z"#,options:.regularExpression) != nil,
          index(a[2])==nil, !["claude","gemini","agc","agg","cx","cc"].contains(a[2].lowercased()) else { Report.fail(help) }
        let folder=URL(fileURLWithPath:a[3],isDirectory:true).standardizedFileURL.resolvingSymlinksInPath()
        let path=folder.path+"/"
        guard folder.lastPathComponent==(kind==1 ? "projects":"sessions"),
          (try? folder.resourceValues(forKeys:[.isDirectoryKey]).isDirectory)==true, fm.isReadableFile(atPath:folder.path),
          !sources.flatMap(\.folders).contains(where:{ root in
            let p=root.resolvingSymlinksInPath().path+"/"; return path.hasPrefix(p) || p.hasPrefix(path)
          }) else { Report.fail("Choose a separate readable projects or sessions folder.") }
        key=Source.newKey()
        list.append(Source(label:a[2],key:key,kind:kind,path:folder.path,enabled:true))
        if kind==1 { result["statusLine"]="agentmeter statusline --account "+key }
      } else {
        guard a.count==2 || (a.count==3 && op=="link"),let i=index(a[1]),sources[i].kind<2 else { Report.fail(help) }
        key=keys[i]
        if op=="remove" {
          guard i>=5 else { Report.fail("Built-in sources cannot be removed.") }
          list.remove(at:i)
        } else if op=="unlink" { list[i].fleetID=nil }
        else {
          let code=a.count==3 ? a[2].lowercased() : list[i].fleetID ?? Source.newLink()
          guard Source.validLink(code), !list.indices.contains(where:{ $0 != i && list[$0].fleetID==code })
          else { Report.fail("Use one unique link code per subscription.") }
          list[i].fleetID=code; result["link"]=code
        }
      }
      try JSONEncoder().encode(list).write(to:Source.file,options:.atomic)
      result["account"]=key
      Report.json(result)
      return
    }
    let target = a.count==2 && a[0]=="--account" ? index(a[1]) : nil
    guard a.isEmpty || (target.map { sources[$0].enabled && sources[$0].kind<2 } ?? false)
      || (a.count==2 && a[0]=="--provider" && ["claude","codex"].contains(a[1].lowercased()))
    else { Report.fail(help) }
    let now=epoch()
    var meter:Meter?
    var partial=false
    if args.contains("--scan") {
      let counter=TokenCounter()
      _=counter.update(now); meter=counter.meter; partial=counter.partial
    } else if let bytes=try? Data(contentsOf:cache),let snapshot=try? JSONDecoder().decode(Meter.self,from:bytes),
              snapshot.matchesProfiles,(now-90...now+5).contains(snapshot.updated),midnight(now)==midnight(snapshot.updated) {
      meter=snapshot; partial = !snapshot.problems.isEmpty
    }
    var rows=[ObjectMap]()
    for i in sources.indices where sources[i].enabled && sources[i].kind<2 {
      let provider=sources[i].kind==1 ? "claude":"codex"
      if let target, target != i { continue }
      if a.first=="--provider" && a[1].lowercased() != provider { continue }
      var row:ObjectMap=["account":keys[i],"label":providers[i],"provider":provider,"detected":available.contains(i),
                         "attribution":"profile","linked":sources[i].fleetID != nil]
      if let meter,available.contains(i) {
        let c=meter.today[i]
        row["total"]=c.total; row["input"]=c.fresh; row["cached"]=c.cached; row["output"]=c.output
        if args.contains("--models") {
          let prefix=keys[i]+" "
          var models=[String:ObjectMap]()
          for (name,count) in meter.models where name.hasPrefix(prefix) {
            models[String(name.dropFirst(prefix.count))]=["total":count.total,"input":count.fresh,"cached":count.cached,"output":count.output]
          }
          row["models"]=models
        }
        row["busy"]=meter.recent.filter{$0.provider==i && $0.running}.count
        if let costs=meter.costs,costs.indices.contains(i) { row.merge(costs[i].details){a,_ in a} }
      }
      let feed=ClaudeFeed.readings(i)
      var windows=[ObjectMap]()
      for m in [300,10080] {
        var w:ObjectMap=["minutes":m,"state":"unknown"]
        if let q=(feed+(meter?.limits ?? [])).filter({ $0.provider==i && $0.minutes==m }).max(by:{$0.time<$1.time}),q.valid(now) {
          w["usedPct"]=q.used; w["remainingPct"]=q.leftPct; w["reset"]=q.reset; w["observed"]=q.time; w["state"]="fresh"
        } else if m==300,let tier=meter?.noFiveHourCap(i,at:now) { w["state"]="uncapped"; w["plan"]=tier }
        windows.append(w)
      }
      row["windows"]=windows; rows.append(row)
    }
    Report.json(["accounts":rows,"asOf":meter?.updated as Any? ?? NSNull(),"partial":partial || meter==nil])
  }
}

private enum QuotaWait {
  static func run(_ args:[String]) {
    let args=args.first=="--account" ? Array(args.dropFirst()) : args
    let aliases = ["codex":"CX","claude":"CC","gemini":"AGG","agc":"AGC"]
    guard let name=args.first, let p=AccountCommand.index(aliases[name.lowercased()] ?? name),
          sources[p].enabled, (0...3).contains(sources[p].kind) else { Report.fail(Report.waitGuide) }
    var values=[String:String]()
    var it=args.dropFirst().makeIterator()
    while let key=it.next() {
      guard values[key]==nil else { Report.fail(Report.waitGuide) }
      if key=="--json" { values[key]="yes"; continue }
      guard ["--window","--below","--timeout"].contains(key), let value=it.next() else { Report.fail(Report.waitGuide) }
      values[key]=value
    }
    guard let window=values["--window"], ["5h","7d"].contains(window),
          let threshold=Double(values["--below"] ?? ""), threshold>0, threshold<=100,
          let timeout=Int(values["--timeout"] ?? "86400"), (0...604800).contains(timeout)
    else { Report.fail(Report.waitGuide) }
    let minutes=window=="5h" ? 300 : 10080
    let deadline=ProcessInfo.processInfo.systemUptime+Double(timeout)
    while true {
      let now=epoch()
      var latest:Sample?
      if let data=try? Data(contentsOf:cache), let s=try? JSONDecoder().decode(Meter.self,from:data),
         s.matchesProfiles, (now-90...now+5).contains(s.updated) {
        latest=s.limit(p,minutes)
      }
      if let q=ClaudeFeed.readings(p).first(where:{ $0.minutes==minutes }),
         q.time > (latest?.time ?? 0) { latest=q }
      if let q=latest, q.valid(now), q.used<threshold {
        if values["--json"] != nil {
          Report.json(["account":keys[p],"minutes":minutes,"usedPct":q.used,"remainingPct":q.leftPct,
                       "observed":q.time,"reset":q.reset,"source":q.origin])
        } else { print(keys[p],window,q.summary) }
        return
      }
      let remaining=deadline-ProcessInfo.processInfo.systemUptime
      if remaining<=0 { Report.fail("Timeout waiting for a fresh reading below the threshold.",3) }
      Thread.sleep(forTimeInterval:min(15,remaining))
    }
  }
}

@main struct Command {
  static func main() throws {
    let arg = CommandLine.arguments.dropFirst().first ?? ""
    let args = Array(CommandLine.arguments.dropFirst())
    if arg == "--version" {
      if args.contains("--json") { Report.json(["version":AM_VERSION,"client":"native","schema":1]) }
      else { print("AgentMeter",AM_VERSION) }
      return
    }
    if arg == "help" || args.contains("--help") || args.contains("-h") {
      let topic = arg == "help" ? args.dropFirst().first ?? "" : arg
      if topic=="accounts" { print(AccountCommand.help); return }
      if topic=="wait" {
        if args.contains("--json") { Report.json(["wait":Report.waitGuide]) } else { print(Report.waitGuide) }
        return
      }
      if topic=="fleet" {
        if args.contains("--json") { Report.json(["fleet":FleetHub.guide,"groups":FleetHub.groups]) }
        else { print(FleetHub.guide) }
        return
      }
      if topic=="phone" {
        if args.contains("--json") { Report.json(["phone":PhoneFeed.guide]) } else { print(PhoneFeed.guide) }
        return
      }
      if !args.contains("--json") && ["machines","report"].contains(topic) { print(MachineCommand.guide); return }
      if !args.contains("--json") && ["impact", "disk", "diagnose"].contains(topic) {
        print(ProcessReport.guide)
        return
      }
      Report.help(args)
      return
    }
    guard arg.isEmpty || Report.commands.contains(arg) else { Report.fail("Try agentmeter --help") }
    switch arg {
    case "accounts": try AccountCommand.run(Array(args.dropFirst())); return
    case "wait": QuotaWait.run(Array(args.dropFirst())); return
    case "prices":
      guard args.count == 1 || Array(args.dropFirst()) == ["--json"] else { Report.fail("Use agentmeter prices [--json]") }
      let catalog = PriceBook.defaults.merging(PriceBook.overrides) { _,new in new }
      if args.contains("--json") {
        Report.json(["fields":PriceBook.fields,"rates":catalog,"overrides":PriceBook.overrides.keys.sorted(),"currency":"USD","perTokens":1000000])
      } else {
        print((["Model"] + PriceBook.fields).joined(separator:"\t"))
        for key in catalog.keys.sorted() { print(([key]+catalog[key]!.map { String($0) }).joined(separator:"\t")) }
      }
      return
    case "models":
      guard args.count == 1 || Array(args.dropFirst()) == ["--json"] else {
        Report.fail("Use agentmeter models [--json] or agentmeter query --help")
      }
    case "query", "impact", "agents", "helpers", "statusline": break
    case "fleet": FleetHub.run(Array(args.dropFirst())); return
    case "phone": PhoneFeed.run(Array(args.dropFirst())); return
    case "machines","report": MachineCommand.run(args); return
    case "savings":
      if args.contains("--fleet") { MachineReport.fleetSavings(args) } else { Savings.run(args) }
      return
    case "brief","disk", "diagnose","claude","quotas","tps":
      guard args.count == 1 || Array(args.dropFirst()) == ["--json"] else {
        Report.fail("Expected agentmeter \(arg) [--json]. Try agentmeter --help.")
      }
    case "history":
      guard args.count == 1 || (args.count == 2 && Timeline.labels.contains(args[1])) else {
        Report.fail("Expected agentmeter history [1m|5m|15m|1h|1d]")
      }
    default:
      guard args.count <= 1 else {
        Report.fail("Unexpected options after \(arg). For filtered usage, try agentmeter query --help.")
      }
    }
    if arg == "sources" {
      for i in sources.indices {
        print(
          keys[i], providers[i],
          sources[i].enabled ? (available.contains(i) ? "detected" : "missing") : "off")
      }
      return
    }
    if arg == "statusline" {
      let target:Int?
      if args.count==3,args[1]=="--account" { target=AccountCommand.index(args[2]) }
      else if args.count==1 {
        if let path=ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"],!path.isEmpty {
          let root=URL(fileURLWithPath:path).standardizedFileURL.resolvingSymlinksInPath().path
          target=sources.indices.first { sources[$0].kind==1 && sources[$0].configRoot?.resolvingSymlinksInPath().path==root }
        } else { target=1 }
      } else { target=nil }
      guard let index=target,sources[index].kind==1,sources[index].enabled else {
        Report.fail("Unknown Claude profile. Use statusline --account KEY.")
      }
      let data = FileHandle.standardInput.readDataToEndOfFile()
      let now = epoch()
      guard let out = ClaudeFeed.parse(data,now:now) else { return }
      try ensureSupport()
      if out.isEmpty {
        // At most one timestamp per five minutes, even during frequent refreshes.
        guard index==1 else { return }
        let last = ClaudeFeed.lastEmpty() ?? 0
        if last > now || now - last >= 300 {
          try Data(String(now).utf8).write(to:ClaudeFeed.heartbeat,options:.atomic)
        }
      } else {
        try ClaudeFeed.save(out,now:now,index:index)
        print(
          out.map { "\(keys[index]) \($0.minutes==300 ? "5h":"7d") \($0.remaining)% left" }.joined(
            separator: "  "))
      }
      return
    }
    guard let data = try? Data(contentsOf: cache),
      let s = try? JSONDecoder().decode(Meter.self, from: data)
    else {
      fputs("AgentMeter has no snapshot yet. Open AgentMeter.app.\n", stderr)
      exit(2)
    }
    guard
      s.matchesProfiles && s.week.count == sources.count
        && s.recent.allSatisfy({ keys.indices.contains($0.provider) })
        && (s.quietReview ?? []).allSatisfy({ keys.indices.contains($0.provider) })
        && s.limits.allSatisfy({ keys.indices.contains($0.provider) && (0...100).contains($0.used) })
    else {
      fputs("Refreshing sources. Reopen AgentMeter if needed.\n", stderr)
      exit(2)
    }
    let now = epoch()
    let age = now - s.updated
    let stale = age > 90 || age < -10
    let flags = (stale ? "STALE \(duration(age)) " : "") + (s.problems.isEmpty ? "" : "PARTIAL ")
    func percent(_ i: Int, _ m: Int) -> String {
      if !stale && m == 300 && s.noFiveHourCap(i,at:now) != nil { return "uncapped" }
      guard !stale, let l = s.limit(i, m), l.valid(now) else { return "?" }
      return "\(l.remaining)"
    }
    let quota = s.visible.map { "\(keys[$0]):\(percent($0,300))/\(percent($0,10080))" }.joined(
      separator: " ")
    func details(_ c: Counts) -> String {
      "input:\(c.fresh) cached:\(c.cached) out:\(c.output) total:\(c.total) excl-cache:\(c.uncached) of-input-write:\(c.write.map(String.init) ?? "?") of-out-thinking:\(c.reasoning.map(String.init) ?? "?")"
    }
    switch arg {
    case "claude":
      guard !stale else { Report.fail("Stale snapshot. Open AgentMeter.",2) }
      let state = ClaudeFeed.status(s,now:now)
      let total = sum(s.today.indices.filter { sources[$0].enabled && sources[$0].kind == 1 }.map { s.today[$0] })
      let limits: [[String:Any]] = s.limits.filter { $0.provider == 1 && $0.valid(now) }.map { l in
        ["minutes":l.minutes,"usedPct":l.used,"remainingPct":l.leftPct,"source":l.origin,"reset":l.reset,"observed":l.time]
      }
      if args.contains("--json") {
        Report.json(["asOf":s.updated,"stale":stale,"warnings":s.problems,
          "todayAllClaudeAccounts":["input":total.fresh,"cached":total.cached,"output":total.output,
                                    "total":total.total,"uncached":total.uncached],
          "primaryQuota":limits,"status":state])
      } else {
        print(flags + "Claude Code today · all enabled accounts · " + details(total))
        for l in s.limits where l.provider == 1 && l.valid(now) {
          print("Primary \(l.window) · \(l.summary) · \(l.origin) \(duration(now-l.time)) ago · resets in " + duration(l.reset-now))
        }
        print(state)
      }
      if stale { exit(2) }
    case "tps":
      if stale { Report.fail("Stale snapshot. Open AgentMeter.",2) }
      let end = s.updated - s.updated % 60
      var groups = [String:Report.Values]()
      do {
        try Archive(resolveSessions:false).visit(end-60,end) { _,f in
          groups[keys[f.source] + " · " + f.model, default:Report.Values()].add(f.counts)
        }
      } catch { Report.fail("Unable to read local history.",2) }
      let output = groups.values.reduce(0) { $0 + $1.counts.output }
      var rows = [[String:Any]]()
      for key in groups.keys.sorted() {
        guard let v=groups[key] else { continue }
        rows.append(["key":key,"records":v.requests,"output":v.counts.output,
          "observedTPS":Double(v.counts.output)/60,
          "meanReportedTPS":v.value("reported-tps") as Any? ?? NSNull(),
          "reportedSamples":v.known("reported-tps"),
          "decodeTPS":v.value("decode-tps") as Any? ?? NSNull(),
          "prefillTPS":v.value("prefill-tps") as Any? ?? NSNull()])
      }
      if args.contains("--json") {
        Report.json(["from":end-60,"until":end,"observedTPS":Double(output)/60,"rows":rows,"warnings":s.problems])
      } else {
        print(flags + "Last complete minute · observed output",String(format:"%.2f",Double(output)/60),"tok/s")
        for key in groups.keys.sorted() {
          guard let v=groups[key] else { continue }
          print(key, String(format:"%.2f",Double(v.counts.output)/60),"observed tok/s",
            v.value("reported-tps").map { "· "+String($0)+" mean reported tok/s" } ?? "",
            v.value("decode-tps").map { "· "+String($0)+" decode tok/s" } ?? "")
        }
      }
    case "brief": Brief.run(args,s)
    case "query":
      if stale { Report.fail("Stale snapshot. Open AgentMeter.", 2) }
      Report.run(Array(args.dropFirst()), s)
    case "disk", "impact", "diagnose":
      if stale { Report.fail("Stale snapshot. Open AgentMeter.", 2) }
      ProcessReport.run(args, s)
    case "--json":
      var obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
      obj["providers"] = providers
      obj["keys"] = keys
      obj["visible"] = s.visible
      obj["stale"] = stale
      obj["ageSeconds"] = age
      obj["totalToday"] = s.totalToday
      obj["validLimits"] = s.limits.filter { !stale && $0.valid(now) }.map {
        [
          "provider": $0.provider, "minutes": $0.minutes, "remaining": $0.remaining,
          "reset": $0.reset,
        ]
      }
      print(
        String(
          decoding: try JSONSerialization.data(withJSONObject: obj, options: .sortedKeys),
          as: UTF8.self))
    case "-q":
      print(
        "\(flags)left% 5h/7d \(quota) recent:\(s.recent.count) today:\(compact(s.totalToday)) pace:\(compact(s.perMinute))/min"
      )
    case "tokens":
      for i in s.visible { print(keys[i], details(s.today[i])) }
      print("ALL", details(sum(s.today)))
      print("\(flags)today \(s.totalToday)  7d \(sum(s.week).total)  next hour ~\(s.projectedHour)")
    case "quotas":
      var rows = [[String:Any]]()
      for i in sources.indices where sources[i].enabled && [0,1,2,3].contains(sources[i].kind) {
        for minutes in [300,10080] {
          let l = s.limit(i,minutes)
          let state = stale ? "stale snapshot" : l?.state(now) ?? "not reported"
          var row:[String:Any] = ["account":keys[i],"provider":providers[i],"minutes":minutes,"state":state]
          let check = ["Codex","Claude","Antigravity","Antigravity"][sources[i].kind]
          row["checked"] = s.checks?[i<4 ? check : keys[i]]
          if !stale && minutes == 300, let counts = s.fiveHourTokens, counts.indices.contains(i) {
            row["last300CompleteMinutesTokens"] = counts[i].total
          }
          if !stale && minutes == 300, let plan = s.noFiveHourCap(i,at:now) {
            row["state"] = "no 5h cap"
            row["plan"] = plan
            row["observed"] = s.limit(i,10080)?.time
            row["source"] = s.limit(i,10080)?.origin
            rows.append(row)
            if !args.contains("--json") { print(providers[i],"5h",plan,"· Unlimited") }
            continue
          }
          var text = state
          if let l {
            row["observed"] = l.time
            row["reset"] = l.reset
            row["source"] = l.origin
            if !stale && l.valid(now) {
              row["usedPct"] = l.used
              row["remainingPct"] = l.leftPct
              text = l.summary + " · resets in " + duration(l.reset-now)
            }
            text += " · " + l.origin + " " + duration(now-l.time) + " ago"
          }
          rows.append(row)
          if !args.contains("--json") { print(providers[i],minutes == 300 ? "5h" : "7d",text) }
        }
      }
      if args.contains("--json") { Report.json(["asOf":s.updated,"stale":stale,"windows":rows,"warnings":s.problems]) }
    case "helpers":
      guard !stale else { Report.fail("Stale snapshot. Open AgentMeter.",2) }
      var it=args.dropFirst().makeIterator(), seen=Set<String>()
      var session:String?, account:Int?, limit=20
      let usage="agentmeter helpers --json [--account KEY] [--session ID] [--limit 1-1000]"
      while let flag=it.next() {
        guard seen.insert(flag).inserted else { Report.fail(usage) }
        if flag=="--json" { continue }
        guard let value=it.next(), !value.isEmpty, !value.hasPrefix("--") else { Report.fail(usage) }
        if flag=="--session" { session=value }
        else if flag=="--account",let i=AccountCommand.index(value),sources[i].kind==1 { account=i }
        else if flag=="--limit", let n=Int(value), (1...1000).contains(n) { limit=n }
        else { Report.fail(usage) }
      }
      guard seen.contains("--json") else { Report.fail(usage) }
      var grouped=[String:Report.Values](), models=[String:Set<String>]()
      let allowed=Set(sources.indices.filter { sources[$0].enabled && sources[$0].kind==1 && (account==nil || account==$0) })
      do {
        try Archive().visit(midnight(s.updated),s.updated+1,only:allowed,helpers:true) { _,f in
          guard session==nil || session==f.session else { return }
          grouped[f.helperKey,default:Report.Values()].add(f.counts,at:f.time,price:f.cost)
          models[f.helperKey,default:[]].insert(f.model)
        }
      } catch { Report.fail("Unable to read local history.",2) }
      let ranked=grouped.sorted { a,b in
        let x=a.value.counts.total, y=b.value.counts.total
        return x==y ? a.key<b.key : x>y
      }
      let rows=ranked.prefix(limit).map { key,v -> ObjectMap in
        let c=v.counts
        return ["key":key,"models":models[key]?.sorted() ?? [],"total":c.total,"uncached":c.uncached,
                "cached":c.cached,"output":c.output,"records":v.requests,"pricedRecords":v.cost.priced,
                "estimatedUSD":v.cost.details["estimatedUSD"] ?? NSNull()]
      }
      Report.json(["asOf":s.updated,"matches":ranked.count,"total":ranked.reduce(0){ $0+$1.value.counts.total },
                   "partial": !s.problems.isEmpty,"rows":rows])
    case "agents":
      guard !stale else { Report.fail("Stale snapshot. Open AgentMeter.",2) }
      var scope="recent", filter="", flagsSeen=Set<String>()
      var it=args.dropFirst().makeIterator()
      while let key=it.next() {
        guard flagsSeen.insert(key).inserted else { Report.fail("Duplicate option \(key)") }
        if key=="--json" { continue }
        guard let val=it.next(), !val.isEmpty, !val.hasPrefix("--") else { Report.fail("Expected a value after \(key)") }
        switch key {
        case "--view" where ["attention","running","recent"].contains(val): scope=val
        case "--filter": filter=val
        default: Report.fail("Use agents [--view recent|running|attention] [--filter TEXT] [--json]")
        }
      }
      if scope=="attention" && s.quietReview == nil { Report.fail("Update the dashboard to enable attention checks.",2) }
      let candidates=s.recent + (scope=="attention" ? (s.quietReview ?? []) : [])
      let names = (try? Archive(resolveSessions:false))?.names() ?? [:]
      let sessions=candidates.filter { $0.visible(scope,now:s.updated) && $0.matches(filter,title:names[$0.id] ?? "") }
      if args.contains("--json") {
        guard var rows = try JSONSerialization.jsonObject(with:JSONEncoder().encode(sessions)) as? [ObjectMap] else { Report.fail("Could not encode sessions.",2) }
        for i in sessions.indices where sources[sessions[i].provider].kind == 0 { rows[i]["name"] = names[sessions[i].id] }
        Report.json(["asOf":s.updated,"providers":providers,"busy":s.busyCount,"recentOnly":s.recent.count-s.busyCount,
          "estimatedAgents":s.estimatedAgents,"estimatedByProvider":s.estimatedByProvider,"launches":s.launches ?? [:],
          "recentSubagents":s.childCount,"terminalJobs":s.jobCount,"sessions":rows,"view":scope,
          "matches":sessions.count,"warnings":s.problems])
        return
      }
      print("\(scope) · \(sessions.count) matching sessions · machine totals below")
      print("\(flags)≈\(s.estimatedAgents) active agents · \(s.busyCount) busy · \(s.recent.count-s.busyCount) recent · \(s.childCount) recent subagents · \(s.jobCount) terminal jobs • tokens today")
      for a in sessions {
        print(
          "\(keys[a.provider]) \(a.model) \(a.id) \(a.counts.total) \(a.running ? "busy":(a.last >= s.updated-120 ? "recent":"quiet")) \(duration(now-a.last)) ago\(names[a.id].map { "  " + $0 } ?? "")"
        )
        if let review=a.review, review.flagged { print("  Review",review.summary) }
        if let since = a.busySince { print("  busy for",duration(now-since)) }
        if let c = a.last15m {
          print("  15m",c.uncached,"uncached",c.output,"out",a.records15m ?? 0,"records",a.models15m?.count ?? 0,"models")
        }
        for job in a.jobs ?? [] {
          print("  ↳ job",job.id,job.label,"PID",job.pid,duration(max(0,now-job.start)))
        }
        if a.jobsPartial == true { print("  Job inspection partial") }
        for c in a.children ?? [] { print("  ↳",c.id,c.model,duration(now-c.time),"ago") }
      }
    case "models":
      if args.contains("--json") {
        if stale { Report.fail("Stale snapshot. Open AgentMeter.", 2) }
        Report.run(["--by","account-model","--details","--json","--limit","1000"],s)
        return
      }
      for (k, v) in s.models.sorted(by: { $0.value.total > $1.value.total }) {
        print(k, details(v))
      }
    case "history":
      let interval = CommandLine.arguments.dropFirst(2).first ?? "1d"
      guard let bytes = try? Data(contentsOf: Timeline.file),
        let series = try? JSONDecoder().decode(Timeline.self, from: bytes),
        series.minutes.allSatisfy({ $0.count == sources.count }),
        series.hours.allSatisfy({ $0.count == sources.count + 1 }),
        series.days.allSatisfy({ $0.count == sources.count + 1 })
      else {
        Report.fail("History snapshot unavailable. Open AgentMeter and wait for a refresh.", 2)
      }
      let df = DateFormatter()
      df.dateFormat = interval == "1d" ? "yyyy-MM-dd" : "MM-dd HH:mm Z"
      print(flags + "local-start " + s.visible.map { keys[$0] }.joined(separator: " ") + " total")
      for row in series.rows(interval) where row.counts.count == sources.count {
        print(
          df.string(from: Date(timeIntervalSince1970: Double(row.id))),
          s.visible.map { String(row.counts[$0]) }.joined(separator: " "), row.total)
      }
    case "resets":
      guard !stale else { Report.fail("Stale snapshot. Open AgentMeter.",2) }
      for l in s.limits where l.valid(now) {
        print(
          keys[l.provider], l.minutes == 300 ? "5h" : "7d", l.remaining, "% left • resets in",
          duration(l.reset - now))
      }
    case "alerts":
      let alerts = s.alarms(now) + s.problems
      print(
        flags
          + (alerts.isEmpty ? "No warnings in available windows" : alerts.joined(separator: "\n")))
    case "":
      print(
        "\(flags)Remaining % (5h/7d) • \(duration(age)) ago\n\(quota)\nToday \(compact(s.totalToday)) • \(compact(s.perMinute))/min (15m) • next hour ~\(compact(s.projectedHour)) • \(s.recent.count) busy/recent"
      )
      for a in s.alarms(now) + s.problems { print(a) }
    default:
      fputs("Try agentmeter --help\n", stderr)
      exit(1)
    }
    if stale { exit(2) }
  }
}

struct Brief {
  static func run(_ args: [String], _ meter: Meter) {
    guard args == ["brief"] || args == ["brief", "--json"] else {
      Report.fail("Usage: agentmeter brief [--json]")
    }
    let now = epoch()
    guard (now - 90...now + 10).contains(meter.updated) else {
      Report.fail("Stale snapshot. Open AgentMeter.", 2)
    }
    let snapshot = try? JSONDecoder().decode(Impact.self, from: Data(contentsOf: Impact.file))
    let live = snapshot.flatMap { (now - 90...now + 10).contains($0.load.t) ? $0 : nil }
    let notices = (live?.notes ?? ["Resource sampling disabled, unavailable or stale."]) + meter.signals
    let shown = Array(notices.prefix(2))
    let more = notices.count - shown.count
    var result: [String: Any] = [
      "usageAgeSeconds": max(0, now - meter.updated), "recent": meter.recent.count, "busy":meter.busyCount, "estimatedAgents":meter.estimatedAgents,"recentSubagents":meter.childCount,"terminalJobs":meter.jobCount,
      "tokensPerMinute": meter.perMinute, "impactFresh": live != nil,
      "notes": shown, "moreNotes": more,
    ]
    var lines = ["recent=\(meter.recent.count) pace=\(meter.perMinute) tokens/min"]
    if let live {
      let l = live.load
      let local = l.share(cpuSum(live.localRows))
      let writes = perSecond(l.written, l.seconds)
      let measured = l.measuredCPU ?? live.rows.filter { $0.cpu != nil }.count
      let age = max(0, now - l.t)
      result["ageSeconds"] = age
      result["systemCPUPercent"] = l.systemCPU
      result["aiCPUPercent"] = l.machineShare
      result["directCPUPercent"] = l.share(l.directCPU)
      result["childCPUPercent"] = l.share(l.childCPU)
      result["localRuntimeCPUPercent"] = local
      result["measuredCPU"] = measured
      result["linked"] = live.rows.count
      result["memoryBytes"] = l.memory
      result["writeBytesPerSecond"] = writes
      lines.append("age=\(age)s CPU system=\(pct(l.systemCPU)) AI=\(pct(l.machineShare)) direct=\(pct(l.share(l.directCPU))) tools=\(pct(l.share(l.childCPU))) localSubset=\(pct(local)) measured=\(measured)/\(live.rows.count)")
      lines.append("AI RAM=\(bytes(l.memory)) writes=\(bytes(writes))/s")
      var top = [[String: Any]]()
      func leader(_ metric: String, _ label: String, _ value: (ImpactRow) -> Double) {
        guard let r = live.rows.max(by: { value($0) < value($1) }), value(r) > 0 else { return }
        let link = r.child ? "child" : "direct"
        let formatted: String
        var row: [String: Any] = [
          "provider": r.provider, "process": r.name, "pid": r.id, "rootPID": r.root, "link": link,
        ]
        if metric == "cpuPercent" {
          row[metric] = l.share(r.cpu)
          formatted = pct(l.share(r.cpu))
        } else if metric == "memoryBytes" {
          row[metric] = r.memory
          formatted = bytes(r.memory)
        } else {
          guard let rate = perSecond(r.written, l.seconds) else { return }
          row[metric] = rate
          formatted = bytes(rate) + "/s"
        }
        top.append(row)
        let source = r.child ? "child of \(r.root)" : "direct"
        lines.append("top \(label)=\(formatted) \(r.provider) \(r.name) pid=\(r.id) \(source)")
      }
      leader("cpuPercent", "CPU") { $0.cpu ?? 0 }
      leader("memoryBytes", "RAM") { Double($0.memory ?? 0) }
      leader("writeBytesPerSecond", "writes") { Double($0.written ?? 0) }
      result["top"] = top
    }
    if args.contains("--json") {
      Report.json(result)
    } else {
      lines += shown
      if more > 0 { lines.append("+\(more) more · agentmeter diagnose") }
      print(lines.joined(separator: "\n"))
    }
  }
}
