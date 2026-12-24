import CoreFoundation
import AgentMeterCore
import Foundation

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
    case "query", "impact", "agents": break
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
      let data = FileHandle.standardInput.readDataToEndOfFile()
      let now = epoch()
      guard let out = ClaudeFeed.parse(data,now:now) else { return }
      try ensureSupport()
      if out.isEmpty {
        // At most one timestamp per five minutes, even during frequent refreshes.
        let last = ClaudeFeed.lastEmpty() ?? 0
        if last > now || now - last >= 300 {
          try Data(String(now).utf8).write(to:ClaudeFeed.heartbeat,options:.atomic)
        }
      } else {
        try ClaudeFeed.save(out,now:now)
        print(
          out.map { "CC \($0.minutes==300 ? "5h":"7d") \($0.remaining)% left" }.joined(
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
      s.today.count == sources.count && s.week.count == sources.count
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
          if i < 4 { row["checked"] = s.checks?[check] }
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
      let sessions=candidates.filter { $0.visible(scope,now:s.updated) && $0.matches(filter) }
      if args.contains("--json") {
        let rows = try JSONSerialization.jsonObject(with:JSONEncoder().encode(sessions))
        Report.json(["asOf":s.updated,"providers":providers,"busy":s.busyCount,"recentOnly":s.recent.count-s.busyCount,
          "estimatedAgents":s.estimatedAgents,"estimatedByProvider":s.estimatedByProvider,"launches":s.launches ?? [:],
          "recentSubagents":s.childCount,"terminalJobs":s.jobCount,"sessions":rows,"view":scope,
          "matches":sessions.count,"warnings":s.problems])
        return
      }
      print("\(scope) · \(sessions.count) matching sessions · machine totals below")
      print("\(flags)≈\(s.estimatedAgents) active agents · \(s.busyCount) busy · \(s.recent.count-s.busyCount) recent · \(s.childCount) recent subagents · \(s.jobCount) terminal jobs • tokens today")
      let names = (try? Archive(resolveSessions:false))?.names() ?? [:]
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
