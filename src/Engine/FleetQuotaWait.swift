import Foundation
import AgentMeterCore

/// The waiting loop belongs to the requesting controller. A reporter receives
/// one typed quota inspection per poll, with neither threshold nor timeout.
enum FleetQuotaWait {
  static let help = """
    agentmeter manage wait HOST ACCOUNT_ID --window 5h|7d --below N --timeout SECONDS --source live
      [--expected-id MACHINE] [--json]
    Use an opaque account ID from manage inspect HOST quotas --source live --json.
    Requires a fresh direct enrollment and an active insights grant on the reporter.
    Checks recorded usage only. No provider calls, saved view or remote waiting process.
    N is the used percentage, greater than 0 and at most 100. Usage must be strictly lower.
    Timeout 0 checks once. Otherwise wait up to 604800 seconds with at least 15 seconds
    between checks. Exit 2 on missing, stale or revoked access and 3 on timeout.
    """
  static let unavailable = EngineFailure("No fresh managed quota for that account and window. Check the enrollment, insights grant and live quota report.",2)
  private static let cancelled = EngineFailure("Managed quota wait cancelled.",2)

  /// No private profile or provider names enter the packet. The expiry lets
  /// the controller reject a reading that aged out during transport.
  static func read(_ query:FleetToolQuery, selection:FleetToolFilters, now:Int) throws -> ObjectMap {
    guard query.quotaWait == true, query.valid(at:now),
          let account = try selection.account().last, let index = QuotaPolicy.index(account),
          QuotaPolicy.supported(index),
          let sample = QuotaWait.current(index,minutes:query.by == "5h" ? 300 : 10080,now:now)
    else { throw unavailable }
    let lifetime = Int(am_quota_lifetime(Int32(sources[index].kind)))
    let row:ObjectMap = ["account":keys[index],"minutes":sample.minutes,"state":"fresh",
                         "observed":sample.time,"reset":sample.reset,"usedPct":sample.used,
                         "remainingPct":sample.leftPct,"validUntil":min(sample.reset,sample.time+lifetime)]
    return ["asOf":sample.time,"stale":false,"windows":[row]]
  }

  struct Clock {
    var seconds:()->TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var date:()->Int = { epoch() }
    var pause:(TimeInterval)->Void = { seconds in
      let end = ProcessInfo.processInfo.systemUptime + seconds
      while !Task.isCancelled {
        let left = end - ProcessInfo.processInfo.systemUptime
        if left <= 0 { break }
        Thread.sleep(forTimeInterval:min(0.5,left))
      }
    }
    var stopped:()->Bool = { Task.isCancelled }
  }

  struct Request {
    let host:String, account:String, expected:String?
    let threshold:QuotaWait.Threshold
    var query:FleetToolQuery {
      var q = FleetToolQuery(name:.quotas)
      q.selections = ["--account":account,"--latest":""]
      q.by = threshold.window
      q.limit = 1
      q.quotaWait = true
      return q
    }

    init(_ options:FleetControlCommand.Options) throws {
      let flags:Set<String> = ["--source","--expected-id","--window","--below","--timeout"]
      guard options.action == "wait", !options.apply, !options.csv, options.positional.count == 2,
            Set(options.values.keys).isSubset(of:flags), options.values["--source"] == "live",
            MachineReport.validName(options.positional[0].lowercased()), FleetID.valid(options.positional[1]),
            options.values["--expected-id"].map(FleetID.valid) != false,
            let threshold = QuotaWait.Threshold(options.values) else { throw EngineFailure(help) }
      host = options.positional[0].lowercased()
      account = options.positional[1]
      expected = options.values["--expected-id"]
      self.threshold = threshold
    }

    func verify(_ original:FleetTools.Binding, at time:Int) throws {
      let latest = try FleetTools.Binding(host,expected:original.target)
      guard latest.actor == original.actor, latest.device == original.device, latest.peer == original.peer,
            latest.report?.platform == original.report?.platform, latest.live(time) else { throw unavailable }
    }

    /// Validate the single selected row again at receipt. A signed-in user
    /// with no reported cap still has no numeric percentage to compare.
    func reading(_ result:ObjectMap, at time:Int) throws -> ObjectMap {
      guard result["tool"] as? String == "quotas", result["stale"] as? Bool == false,
            result["truncated"] as? Bool != true, result["partial"] as? Bool != true,
            let rows = result["windows"] as? [ObjectMap], rows.count == 1, let row = rows.first,
            row["account"] as? String == account, row["state"] as? String == "fresh",
            QuotaPolicy.number(row["minutes"]) as? Int == threshold.minutes,
            let used = QuotaPolicy.number(row["usedPct"])?.doubleValue, (0...100).contains(used),
            let left = QuotaPolicy.number(row["remainingPct"])?.doubleValue, (0...100).contains(left),
            abs(100-used-left) < 0.0001,
            let observed = QuotaPolicy.number(row["observed"]) as? Int, observed > 0, observed <= time+5,
            QuotaPolicy.number(result["asOf"]) as? Int == observed,
            let reset = QuotaPolicy.number(row["reset"]) as? Int, reset > observed, reset > time,
            let validUntil = QuotaPolicy.number(row["validUntil"]) as? Int,
            validUntil > time, validUntil <= reset,
            validUntil <= observed + Int(am_quota_lifetime(0)) else { throw unavailable }
      return ["account":account,"window":threshold.window,"minutes":threshold.minutes,"state":"fresh",
              "observed":observed,"reset":reset,"validUntil":validUntil,"usedPct":used,"remainingPct":left]
    }
  }

  static func run(_ options:FleetControlCommand.Options, now:Int, clock:Clock = Clock(),
                  transport:FleetExchange.Transport? = nil) throws -> ObjectMap {
    let request = try Request(options)
    guard (1...4_102_444_800).contains(now),
          transport != nil || ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] == nil else {
      throw unavailable
    }
    let threshold = request.threshold
    let first = clock.seconds(), start = clock.date()
    let deadline = first + Double(threshold.timeout)
    var last = first, lastWall = start
    func instant() throws -> (seconds:TimeInterval,date:Int) {
      if clock.stopped() { throw cancelled }
      let t = clock.seconds(), wall = clock.date()
      let elapsed = Double(wall)-Double(start)
      guard t.isFinite, t >= last, wall >= lastWall, (0...604860).contains(elapsed),
            abs(t-first-elapsed) <= 2 else { throw unavailable }
      last = t
      lastWall = wall
      return (t,now+Int(elapsed))
    }

    let binding = try FleetTools.Binding(request.host,expected:request.expected)
    let query = request.query
    var grant:String?, expiry:Int?, priorObservation:Int?, checks = 0
    while true {
      let before = try instant()
      if checks > 0 && before.seconds >= deadline { throw QuotaWait.timedOut }
      if let expiry, expiry <= before.date { throw FleetOperator.denied }
      try request.verify(binding,at:before.date)
      var received:String?
      let result:ObjectMap
      do {
        result = try FleetTools.inspect(binding,query:query,source:"live",now:before.date) { alias, packet in
          let sendAt = try instant()
          let budget = threshold.timeout == 0 ? QuotaWait.interval : min(QuotaWait.interval,deadline-sendAt.seconds)
          guard budget > 0 else { throw QuotaWait.timedOut }
          let response = try transport?(alias,packet) ?? FleetExchange.send(alias,packet,timeout:budget)
          received = response.inspection?.grant
          return response
        }
      } catch {
        let finish = try instant()
        if threshold.timeout > 0 && finish.seconds >= deadline { throw QuotaWait.timedOut }
        if (error as? EngineFailure)?.message == FleetOperator.denied.message { throw FleetOperator.denied }
        throw unavailable
      }
      let finish = try instant()
      if threshold.timeout > 0 && finish.seconds >= deadline { throw QuotaWait.timedOut }
      try request.verify(binding,at:finish.date)
      guard let received, grant == nil || grant == received,
            let fleet = result["fleet"] as? ObjectMap, fleet["source"] as? String == "live",
            fleet["machineID"] as? String == binding.target, fleet["stale"] as? Bool == false,
            fleet["permission"] as? String == "insights",
            let end = fleet["expiresAt"] as? Int, end > finish.date,
            let sampled = fleet["sampledAt"] as? Int, sampled >= finish.date-150 else { throw unavailable }
      grant = received
      expiry = end
      var row = try request.reading(result,at:max(sampled,finish.date))
      guard let stamp = row["observed"] as? Int, stamp >= (priorObservation ?? 0),
            let used = row["usedPct"] as? Double else { throw unavailable }
      priorObservation = stamp
      checks += 1
      if threshold.satisfied(used) {
        row["checks"] = checks
        row["belowPct"] = threshold.below
        row["fleet"] = fleet
        return row
      }
      let remaining = deadline-finish.seconds
      guard remaining > 0 else { throw QuotaWait.timedOut }
      // No transport, policy file lock, archive or SSH worker is held here.
      let next = finish.seconds + min(QuotaWait.interval,remaining,Double(end-finish.date))
      var tick = finish.seconds
      repeat {
        clock.pause(next-tick)
        let resumed = try instant()
        guard resumed.seconds > tick else { throw unavailable }
        tick = resumed.seconds
      } while tick < next
    }
  }

  static func table(_ result:ObjectMap) -> String {
    let label = (result["fleet"] as? ObjectMap)?["host"] as? String ?? "Fleet"
    return label + " · " + QuotaWait.table(result)
  }
}
