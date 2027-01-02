import Foundation

/// All local hosts share this parser and output. Managed operations reuse
/// the same duration and rule validators before requesting an approval.
enum TimerCommand {
  static let help = """
    agentmeter timer set DURATION [--heartbeat] [--name NAME] [--wait [--timeout SECONDS]] [--json]
    agentmeter timer set [DURATION] --watch METRIC [--provider KEY] [--window 5h|7d]
        [--above N | --at-least N] [--name NAME] [--wait [--timeout SECONDS]] [--json]
    agentmeter timer list [--fleet | --machine HOST] [--json]
    agentmeter timer status ID [--json]
    agentmeter timer check-in ID [--json]
    agentmeter timer cancel ID [--json]
    agentmeter timer acknowledge ID [--json]
    agentmeter timer wait ID|--any [--timeout SECONDS] [--json]

    Use 1s through 30d, for example 15m or 2h. Check in before expiry to restart the interval.
    Omit DURATION on a threshold rule to alert at the first matching observation.
    A duration requires sustained evidence. Missing observations cannot prove inactivity.
    --above is strict and --at-least includes equality. One trigger stays expired until acknowledged.
    Watch quota-left, quota-used or quota-burn with --window 5h or 7d and --provider claude, codex, AGG or AGC.
    To catch a refill, arm below the requested balance. A matching fresh reading can alert immediately.
    Example: agentmeter timer set --watch quota-left --provider codex --window 5h --above 15
    Watch tokens-today or tokens-minute across providers or filter by provider, including GR or LOCAL.
    Watch inactive with a duration and provider. No threshold is used.
    Resource choices are system-cpu, ai-cpu, ai-watts, local-watts, host-writes, ai-writes and waiting.
    CPU uses host percent. Power is estimated watts. Writes use bytes per second.
    On Windows use host-writes. Per-process transfers cannot confirm AI storage writes.
    Local names stay private. Use the full timer ID. List Fleet counts from existing reports only.
    Wait returns one alert on stdout. Exit 0 on alert, 4 on timeout and 5 if stopped.
    Status exits 3 for an expired timer. Invalid arguments exit 1. Unavailable data or edits exit 2.
    """

  static var catalog:[ObjectMap] { TimerWatch.choices.map(\.json) }
  static func catalog(on platform:String,includeRemaining:Bool = true) -> [ObjectMap] {
    TimerWatch.choices.filter {
      let watch = TimerWatch(metric:$0.id)
      return (includeRemaining || !watch.watchesRemaining) && watch.supported(on:platform)
    }.map(\.json)
  }

  static func duration(_ raw:String) -> Int? {
    guard (2...8).contains(raw.utf8.count), let unit = raw.last,
          let scale = ["s":1,"m":60,"h":3600,"d":86400][String(unit)],
          let value = Int(raw.dropLast()), value > 0, String(value) == raw.dropLast(),
          value <= WatchdogTimer.maximumDuration/scale else { return nil }
    return value*scale
  }

  static func watch(metric:String,above:String?,provider:String?,window:String? = nil,
                    atLeast:Bool = false) -> TimerWatch? {
    var key = metric
    if let prefix = ["quota-used":"quota-","quota-left":"quota-left-","quota-burn":"pace-"][metric] {
      guard let window, ["5h","7d"].contains(window) else { return nil }
      key = prefix + window
    } else if window != nil { return nil }
    if key == "tokens-per-minute" { key = "tokens-minute" }
    var number:Double?
    if let above {
      guard above.utf8.count <= 23,
            above.range(of:#"\A(?:0|[1-9][0-9]{0,15})(?:\.[0-9]{1,6})?\z"#,options:.regularExpression) != nil,
            let value = Double(above), value.isFinite else { return nil }
      // At large magnitudes a nonzero fractional part can round to an
      // integer, even back down to the metric's exact maximum.
      if value.rounded() == value, let dot = above.firstIndex(of:"."),
         above[above.index(after:dot)...].contains(where:{ $0 != "0" }) { return nil }
      number = value
    }
    let aliases = ["claude":"CC","claude-code":"CC","codex":"CX","grok":"GR",
                   "ag-gemini":"AGG","ag-claude":"AGC","local":"LOCAL"]
    let account = provider.map { aliases[$0.lowercased()] ?? $0.uppercased() }
    let rule = TimerWatch(metric:key,above:number,provider:account,atLeast:atLeast)
    return rule.valid ? rule : nil
  }

  static func title(_ timer:WatchdogTimer) -> String {
    timer.name ?? timer.watch?.choice?.title ?? (timer.mode == "heartbeat" ? "Heartbeat" : "Countdown")
  }

  static func list(_ rows:[WatchdogTimer],now:Int,includeName:Bool = false) -> ObjectMap {
    var report = TimerSummary(rows,now:now).json
    report["schema"] = 1
    report["rows"] = rows.map { $0.json(at:now,includeName:includeName) }
    if includeName {
      report["source"] = "local"
      report["metrics"] = catalog(on:FleetInspection.platformName)
    }
    return report
  }

  private static func single(_ timer:WatchdogTimer,_ action:String,now:Int) -> ObjectMap {
    var result = timer.json(at:now,includeName:true)
    result["action"] = action
    result["schema"] = 1
    result["source"] = "local"
    result["asOf"] = now
    return result
  }

  private static func fleet(_ machine:String?,now:Int) throws -> ObjectMap {
    let localOnly = machine == "@local"
    let inventory = localOnly ? MachineReport.Inventory() : MachineReport.combined(MachineReport.folder,now:now)
    let paused = FleetHub.Pauses(localOnly ? [] : FleetHub.list())
    let own = localOnly ? nil : HubRole.load()?.name.lowercased()
    var peers = inventory.items.filter { $0.id.lowercased() != own && $0.valid }
    if let machine, !localOnly {
      let wanted = machine.lowercased()
      let exact = peers.contains { $0.machineID == wanted }
      peers = peers.filter { exact ? $0.machineID == wanted : $0.id.lowercased() == wanted }
      guard peers.count == 1 else { throw EngineFailure("No unique permitted Fleet report for this machine.",2) }
    }
    var hosts = [ObjectMap]()
    if machine == nil || localOnly {
      var local:ObjectMap = ["host":"@local","source":"local","fresh":false]
      if let summary = TimerStore.peek(now:now) {
        local.merge(summary.json) { _,next in next }
        local["fresh"] = true
      }
      hosts.append(local)
    }
    for report in peers.sorted(by:{ $0.id < $1.id }) {
      let at = report.timers?.asOf ?? report.timestamp
      let source = FleetDashboard.route(inventory.connections[report.id.lowercased()])
      let stopped = paused.contains(report.id,via:source)
      let current = !stopped && report.timers != nil && report.fresh(now) && (now-150...now+10).contains(at) &&
        report.timers?.nextDeadline.map({ $0 > now }) != false
      var host:ObjectMap = ["host":report.id,"source":source,"fresh":current,
                            "asOf":at,"ageSeconds":max(0,now-at)]
      if let summary = report.timers { host.merge(summary.json) { _,value in value } }
      else { host["reason"] = "Timer counts unavailable on this reporter." }
      if stopped { host["reason"] = "Collection paused." }
      else if !current, report.timers != nil { host["reason"] = "A new report is needed to confirm the counts." }
      hosts.append(host)
    }
    let live = hosts.filter { $0["fresh"] as? Bool == true }
    var output:ObjectMap = ["schema":1,"scope":"fleet","asOf":now,"hosts":hosts,"reporting":live.count,
                            "partial":inventory.unavailable || live.count != hosts.count]
    if !live.isEmpty {
      for key in ["active","expired"] { output[key] = live.compactMap { $0[key] as? Int }.reduce(0,+) }
      for key in ["nextDeadline","earliestExpired"] { output[key] = live.compactMap { $0[key] as? Int }.min() }
    }
    return output
  }

  struct Clock {
    var monotonic:()->Double = { ProcessInfo.processInfo.systemUptime }
    var wall:()->Int = { epoch() }
    var pause:(Double)->Void = { Thread.sleep(forTimeInterval:$0) }
  }

  private static func wait(_ id:String?,timeout:Int,now:Int,clock:Clock) throws -> ObjectMap {
    let start = clock.monotonic()
    var at = now, elapsed = 0.0
    while true {
      let observed = try TimerStore.local(now:at,clock:clock.wall) { stamp -> (WatchdogTimer?,Bool) in
        if let id { return (try TimerStore.status(id,now:stamp),false) }
        let timers = try TimerStore.rows(now:stamp)
        let item = timers.first { $0.state == "expired" }
        return (item,item == nil && !timers.contains { $0.state == "active" })
      }
      at = observed.at
      elapsed = max(elapsed,Double(at-now))
      let (item,stopped) = observed.value
      var result = item.map { single($0,"wait",now:at) }
        ?? ["schema":1,"action":"wait","source":"local","asOf":at,"alert":false]
      result["waitedSeconds"] = Int(elapsed)
      // After a sleep, distinguish a confirmed expiry inside the wait
      // interval from a later alert that is still available to the next wait.
      if item?.state == "expired", let deadline = item?.deadline, deadline <= now+timeout {
        result["outcome"] = "alert"
        return result
      }
      if item?.finishedAt != nil || stopped { result["outcome"] = "stopped"; return result }
      let remaining = Double(timeout)-elapsed
      if remaining <= 0 {
        result["outcome"] = "timeout"
        result["alert"] = false
        return result
      }
      // Neither sleeping nor a clock change can grant a longer interval.
      // No lease is held during this delay. A check-in changes the next read.
      clock.pause(min(1,remaining))
      let delta = clock.monotonic()-start
      let wall = clock.wall()
      guard delta.isFinite, delta >= 0, delta <= Double(WatchdogTimer.lastTime),
            (1...WatchdogTimer.lastTime).contains(wall) else { throw TimerStore.unavailable }
      elapsed = max(elapsed,delta,Double(wall-now))
      at = max(wall,now+Int(elapsed))
    }
  }

  static func exitCode(_ result:ObjectMap) -> Int32 {
    if result["outcome"] as? String == "timeout" { return 4 }
    if result["outcome"] as? String == "stopped" { return 5 }
    if result["action"] as? String == "status", result["state"] as? String == "expired" { return 3 }
    return 0
  }

  static func run(_ args:[String],now:Int,clock:Clock = Clock()) throws -> ObjectMap {
    let invalid = EngineFailure(help)
    guard args.count <= 20, (1...WatchdogTimer.lastTime).contains(now),
          args.filter({ $0 == "--json" }).count <= 1 else { throw invalid }
    let values = args.filter { $0 != "--json" }
    let verb = values.first ?? "list"
    let flags = Array(values.dropFirst())
    if verb == "list" {
      if flags.isEmpty {
        let result = try TimerStore.local(now:now,clock:clock.wall) { try TimerStore.rows(now:$0) }
        return list(result.value,now:result.at,includeName:true)
      }
      if flags == ["--fleet"] { return try fleet(nil,now:now) }
      guard flags.count == 2, flags[0] == "--machine",
            flags[1] == "@local" || MachineReport.validName(flags[1]) else { throw invalid }
      return try fleet(flags[1],now:now)
    }
    if ["status","check-in","cancel","acknowledge"].contains(verb) {
      guard flags.count == 1, FleetID.valid(flags[0]) else { throw invalid }
      let result = try TimerStore.local(now:now,clock:clock.wall) { stamp in
        verb == "status" ? try TimerStore.status(flags[0],now:stamp)
          : try TimerStore.change(verb,id:flags[0],now:stamp,apply:true,preserveLocalAlert:true).after
      }
      return single(result.value,verb,now:result.at)
    }
    guard verb == "set" || verb == "wait" else { throw invalid }
    var input = flags[...]
    let first = input.first.flatMap { !$0.hasPrefix("--") || $0 == "--any" ? input.removeFirst() : nil }
    var options = [String:String]()
    while let option = input.popFirst() {
      guard options[option] == nil else { throw invalid }
      if option == "--wait" || option == "--heartbeat" { options[option] = ""; continue }
      guard ["--timeout","--name","--watch","--above","--at-least","--provider","--window"].contains(option),
            let value = input.popFirst(), !value.isEmpty, !value.hasPrefix("--") else { throw invalid }
      options[option] = value
    }
    let timeoutString = options["--timeout"] ?? String(WatchdogTimer.maximumDuration)
    guard let timeout = Int(timeoutString), String(timeout) == timeoutString,
          (0...WatchdogTimer.maximumDuration).contains(timeout) else { throw invalid }
    if verb == "wait" {
      guard let first, first == "--any" || FleetID.valid(first),
            options.keys.allSatisfy({ $0 == "--timeout" }) else { throw invalid }
      return try wait(first == "--any" ? nil : first,timeout:timeout,now:now,clock:clock)
    }
    guard options["--name"].map(WatchdogTimer.validName) != false,
          options["--timeout"] == nil || options["--wait"] != nil else { throw invalid }
    let watch:TimerWatch?
    if let metric = options["--watch"] {
      guard options["--heartbeat"] == nil, options["--above"] == nil || options["--at-least"] == nil,
            let rule = Self.watch(metric:metric,above:options["--above"] ?? options["--at-least"],
                                  provider:options["--provider"],window:options["--window"],
                                  atLeast:options["--at-least"] != nil) else { throw invalid }
      watch = rule
    } else {
      guard ["--provider","--window","--above","--at-least"].allSatisfy({ options[$0] == nil }) else { throw invalid }
      watch = nil
    }
    let seconds:Int
    if let first {
      guard let amount = duration(first) else { throw invalid }
      seconds = amount
    } else {
      guard watch?.choice?.requiresDuration == false else { throw invalid }
      seconds = 0
    }
    let mode = watch != nil ? "condition" : options["--heartbeat"] != nil ? "heartbeat" : "countdown"
    let id = FleetID.make()
    let result = try TimerStore.local(now:now,clock:clock.wall) { stamp in
      try TimerStore.change("set",id:id,durationSeconds:seconds,mode:mode,watch:watch,
                            name:options["--name"],now:stamp,apply:true).after
    }
    if options["--wait"] != nil { return try wait(id,timeout:timeout,now:result.at,clock:clock) }
    return single(result.value,verb,now:result.at)
  }

  static func table(_ result:ObjectMap) -> String {
    func line(_ row:ObjectMap) -> String {
      var values = [String]()
      if let outcome = row["outcome"] as? String { values.append(outcome.uppercased()) }
      if let id = row["id"] as? String { values.append(id) }
      if let name = row["name"] as? String { values.append(name) }
      if let state = row["state"] as? String { values.append(state) }
      if let watch = row["watch"] as? ObjectMap, let key = watch["metric"] as? String,
         let choice = TimerWatch.choices.first(where:{ $0.id == key }) {
        if let provider = watch["provider"] as? String { values.append(provider) }
        values.append(choice.title)
        if let above = QuotaPolicy.number(watch["above"]) {
          values.append((watch["atLeast"] as? Bool == true ? "≥ " : "> ") + above.stringValue + " " + choice.unit)
        }
        if let observation = row["observation"] as? ObjectMap {
          if let value = QuotaPolicy.number(observation["value"]) { values.append("observed " + value.stringValue) }
          if let state = observation["state"] as? String { values.append(state) }
        }
      } else if let mode = row["mode"] as? String { values.append(mode) }
      if let span = row["durationSeconds"] as? Int, span > 0 { values.append("\(span)s") }
      if let end = row["deadline"] as? Int {
        values.append("deadline " + ISO8601DateFormatter().string(from:dateAt(end)))
      }
      return values.joined(separator:" · ")
    }
    if let rows = result["rows"] as? [ObjectMap] {
      return rows.isEmpty ? "No timers." : rows.map(line).joined(separator:"\n")
    }
    if let hosts = result["hosts"] as? [ObjectMap] {
      return hosts.map { host in
        let name = host["host"] as? String ?? "Host"
        var parts = [name,host["source"] as? String ?? "report"]
        if let age = host["ageSeconds"] as? Int { parts.append("\(age)s ago") }
        guard let active = host["active"] as? Int, let expired = host["expired"] as? Int else {
          parts.append(host["reason"] as? String ?? "Timer counts unavailable")
          return parts.joined(separator:" · ")
        }
        parts += ["\(active) active","\(expired) expired"]
        if let due = host["nextDeadline"] as? Int {
          parts.append("Next deadline " + ISO8601DateFormatter().string(from:dateAt(due)))
        }
        if let due = host["earliestExpired"] as? Int {
          parts.append("Earliest expiry " + ISO8601DateFormatter().string(from:dateAt(due)))
        }
        if host["fresh"] as? Bool != true { parts.append("Historical only") }
        if let reason = host["reason"] as? String { parts.append(reason) }
        return parts.joined(separator:" · ")
      }.joined(separator:"\n")
    }
    return line(result)
  }
}
