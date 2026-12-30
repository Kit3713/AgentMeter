import Foundation

/// A wait runs on the controller. Each check is a regular typed, authorized
/// timer inspection. Nothing keeps an SSH worker or reporter lease alive.
enum FleetTimerWait {
  static let help = """
    agentmeter manage timer-wait HOST ID|--any --source live --timeout SECONDS
      [--details] [--expected-id MACHINE] [--json]
    Wait for one expired timer. Use the ID returned by a verified timer-set action or
    manage inspect HOST timers --source live. Use --any for the oldest outstanding alert.
    Requires an active timers grant. Add --details with insights to include conditions.
    Waiting for any timer stops when no active timers or outstanding alerts remain in scope.
    A live direct enrollment must stay fresh. Timeout 0 checks once. A longer wait checks
    at most once per 15 seconds for up to 604800 seconds. Nothing is acknowledged.
    Exit 0 on alert, 2 on lost access or unavailable readings, 4 on timeout, 5 if stopped.
    """
  static let unavailable = EngineFailure("No current timer confirmation. Check the selected machine, its grants and the timer ID.",2)
  static let interval:TimeInterval = 15
  typealias Clock = FleetQuotaWait.Clock
  typealias Options = FleetControlCommand.Options

  private struct Request {
    let host:String
    let target:String?
    let id:String?
    let timeout:Int
    let query:FleetToolQuery

    init(_ options:Options) throws {
      let values = options.values
      let any = values["--any"] != nil
      let flags:Set<String> = ["--source","--expected-id","--timeout","--any","--details"]
      guard options.action == "timer-wait", !options.apply, !options.csv, !options.dashboard,
            options.positional.count == (any ? 1 : 2), Set(values.keys).isSubset(of:flags),
            MachineReport.validName(options.positional[0].lowercased()), values["--source"] == "live",
            values["--expected-id"].map(FleetID.valid) != false,
            any || FleetID.valid(options.positional[1]),
            let raw = values["--timeout"], let seconds = Int(raw), String(seconds) == raw,
            (0...604800).contains(seconds) else { throw EngineFailure(help) }
      host = options.positional[0].lowercased()
      target = values["--expected-id"]
      id = any ? nil : options.positional[1]
      timeout = seconds
      var filters = [String:String]()
      filters["--timer"] = id
      filters["--details"] = values["--details"]
      var tool = FleetToolQuery(name:.timers)
      tool.limit = 1
      tool.selections = filters.isEmpty ? nil : filters
      query = tool
    }

    func verify(_ binding:FleetTools.Binding,at time:Int) throws {
      let latest = try FleetTools.Binding(host,expected:binding.target)
      guard latest.actor == binding.actor, latest.device == binding.device,
            latest.peer == binding.peer, latest.report?.platform == binding.report?.platform,
            latest.live(time), FleetTools.supports090(latest.report?.agentMeterVersion)
      else { throw unavailable }
    }
  }

  static func run(_ options:Options,now:Int,clock:Clock = Clock(),
                  transport:FleetExchange.Transport? = nil) throws -> ObjectMap {
    let request = try Request(options)
    guard (1...WatchdogTimer.lastTime).contains(now),
          transport != nil || ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] == nil else {
      throw unavailable
    }
    let origin = clock.seconds(), wall = clock.date()
    let deadline = origin+Double(request.timeout)
    let binding = try FleetTools.Binding(request.host,expected:request.target)
    var ticks = origin, at = now, checks = 0
    var grant:String?, expiry:Int?, lastSample:Int?, lastGeneration:Int?
    var previous:WatchdogTimer?
    func advance() throws {
      let elapsed = Double(clock.date())-Double(wall), current = clock.seconds()
      guard !clock.stopped(), current.isFinite, current >= ticks, (0...604860).contains(elapsed),
            abs(current-origin-elapsed) <= 2, at <= now+Int(elapsed), now+Int(elapsed) <= WatchdogTimer.lastTime
      else { throw unavailable }
      ticks = current
      at = now+Int(elapsed)
    }
    func outcome(_ result:String,_ item:ObjectMap = [:]) -> ObjectMap {
      var row = item
      row["schema"] = 1
      row["host"] = binding.alias
      row["machineID"] = binding.target
      row["source"] = "live"
      row["action"] = "timer-wait"
      row["checks"] = checks
      row["outcome"] = result
      row["alert"] = result == "alert"
      row["waitedSeconds"] = Int(ticks-origin)
      row["includesConditions"] = request.query.timerDetails
      if let id = request.id { row["id"] = id }
      return row
    }
    // A lock collision before any packet was sent may be retried once.
    // Never convert a refusal, missing binding or stale answer into an alert.
    var retried = false
    while true {
      try advance()
      if checks > 0 && ticks >= deadline { return outcome("timeout") }
      guard (expiry ?? Int.max) > at else { throw FleetOperator.denied }
      try request.verify(binding,at:at)
      var received:String?, sent = false
      let result:ObjectMap
      do {
        result = try FleetTools.inspect(binding,query:request.query,source:"live",now:at) { alias,packet in
          try advance()
          let budget = request.timeout == 0 ? interval : min(interval,deadline-ticks)
          guard budget > 0, !sent else { throw unavailable }
          sent = true
          checks += 1
          let reply = try transport?(alias,packet) ?? FleetExchange.send(alias,packet,timeout:budget)
          received = reply.inspection?.grant
          return reply
        }
      } catch {
        try advance()
        if request.timeout > 0 && ticks >= deadline { return outcome("timeout") }
        if !sent, !retried, deadline-ticks >= 1 {
          retried = true
          clock.pause(1)
          continue
        }
        throw error
      }
      try advance()
      try request.verify(binding,at:at)
      guard let received, grant == nil || grant == received,
            let fleet = result["fleet"] as? ObjectMap, fleet["source"] as? String == "live",
            fleet["host"] as? String == binding.alias, fleet["machineID"] as? String == binding.target,
            fleet["permission"] as? String == "timers", fleet["permissions"] as? [String] == request.query.combinedScopes,
            let end = fleet["expiresAt"] as? Int, end > at, let until = fleet["freshUntil"] as? Int,
            let sample = fleet["sampledAt"] as? Int, sample >= (lastSample ?? 1), sample <= at+5,
            result["asOf"] as? Int == sample, result["includesConditions"] as? Bool == request.query.timerDetails,
            let rows = result["rows"] as? [ObjectMap], rows.count <= 1,
            let summary = result["summary"] as? ObjectMap, let expired = summary["expired"] as? Int,
            let active = summary["active"] as? Int,
            request.id == nil || rows.count == 1 else { throw unavailable }
      if request.timeout > 0 && ticks >= deadline { return outcome("timeout") }
      lastSample = sample
      grant = received
      expiry = end
      if fleet["stale"] as? Bool == false, until > at {
        if let row = rows.first {
          guard let age = fleet["ageSeconds"] as? Int, (0...90).contains(age),
                let timer = WatchdogTimer.checked(row,at:sample+age),
                request.id == nil || timer.id == request.id else { throw unavailable }
          if request.id != nil {
            guard timer.generation >= (lastGeneration ?? 0), previous.map({ old in
              timer.createdAt == old.createdAt && timer.durationSeconds == old.durationSeconds &&
              timer.mode == old.mode && timer.watch == old.watch && timer.checkedAt >= old.checkedAt
            }) != false else { throw unavailable }
            lastGeneration = timer.generation
            previous = timer
          }
          if timer.state == "expired" || (request.id != nil && timer.finishedAt != nil) {
            guard timer.state != "expired" ||
                    (expired > 0 && timer.deadline == summary["earliestExpired"] as? Int) else { throw unavailable }
            var item = row
            item["fleet"] = fleet
            item["asOf"] = sample
            return outcome(timer.state == "expired" ? "alert":"stopped",item)
          }
        }
        guard expired == 0 else { throw unavailable }
        if request.id == nil && active == 0 {
          return outcome("stopped",["fleet":fleet,"asOf":sample])
        }
      } else {
        // A countdown can cross zero in transit. Only the next reporter
        // check may establish expiration. Never infer it on the controller.
        guard request.timeout > 0, sample >= at-Int(interval), until <= at,
              until == summary["nextDeadline"] as? Int else { throw unavailable }
      }
      if ticks >= deadline { return outcome("timeout") }
      let next = min(deadline,ticks+interval,ticks+Double(end-at))
      while ticks < next {
        let before = ticks
        clock.pause(next-ticks)
        try advance()
        guard ticks > before else { throw unavailable }
      }
    }
  }

  static func table(_ result:ObjectMap) -> String {
    let host = result["host"] as? String ?? "Fleet"
    let outcome = result["outcome"] as? String ?? "unknown"
    let item = outcome == "timeout" ? "Timed out waiting for an alert" :
      outcome == "stopped" && result["id"] == nil ? "No active timers or outstanding alerts in scope" :
      TimerCommand.table(result)
    return host + " · " + item
  }
}
