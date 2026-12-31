import Foundation

enum DiagnosticsCommand {
  static let help = IncidentOptions.help

  static func run(_ args: [String], now: Int, expectedState:String? = nil,
                  excludingCosts:Bool = false) throws -> [String: Any] {
    let options = try IncidentOptions(args, now: now)
    let period = IncidentPeriod(at: options.at ?? now)
    var scan: IncidentScan
    do {
      if options.fleet {
        let hosts = try FleetTimeline.hosts(now: period.at, since: period.baselineFrom, until: period.until,
                                            replay: options.at != nil)
        scan = try fleet(hosts, period: period, options: options)
      } else {
        let live = options.at == nil ? ExecutionSnapshot.load(now: now) : nil
        let db = fm.fileExists(atPath: Archive.file.path) ? try Archive(resolveSessions: false) : nil
        scan = try local(db, live: live, period: period, details: options.details)
      }
      // Filter before applying the ledger. A controller without cost control
      // must neither consume a due cost notice nor dismiss a measured recovery.
      if excludingCosts { scan.checks.removeAll { $0.rule == .cost } }
      var result = try IncidentState.apply(options, to: scan, file: support.appendingPathComponent("incident-state.json"),
                                           expectedState:expectedState)
      if options.display {
        result["display"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(IncidentDisplay(result)))
      }
      return result
    } catch let failure as EngineFailure { throw failure }
    catch { throw EngineFailure("Cannot read incident evidence. Check the selected archive and permissions.", 2) }
  }

  static func local(_ db: Archive?, live: ExecutionSnapshot?, period: IncidentPeriod,
                    details: Bool) throws -> IncidentScan {
    var scan = IncidentScan(period: period)
    var resources = IncidentResources(period)
    if let db {
      try db.withSnapshot {
        let coverage = try db.coverage()
        let partial = coverage["partial"] as? Bool == true ||
          live?.meter?.problems.contains("Indexing local history") == true
        scan.coverage["archive"] = partial ? "partial" : "available"
        if details { scan.coverage["index"] = coverage }
        var usage = IncidentUsage(period)
        try usage.load(db, into: &scan, partial: partial)
        try db.visitLoads(period.baselineFrom, period.until) { resources.local($0) }
      }
    } else {
      scan.coverage["archive"] = "missing"
      scan.gaps.insert("No local archive. Index usage and enable resource history to establish baselines.")
    }
    if let live {
      scan.coverage["agents"] = live.meterState
      scan.coverage["processes"] = live.impactState
      checkLive(live, scan: &scan)
      if let load = live.impact?.load { resources.local(load) }
      if live.meterState != "fresh" {
        scan.gaps.insert("Live session checks unavailable (\(live.meterState)).")
      }
    }
    let beforeResources = scan.checks.count
    let signals = resources.evaluate(&scan)
    if details { scan.coverage["resources"] = signals }
    scan.overhead = resources.overhead()
    if scan.checks.count == beforeResources {
      scan.gaps.insert("Resource review needs 10 measured minutes and a recent sample.")
    }
    if scan.checks.isEmpty { scan.gaps.insert("Insufficient measurements for an assessment.") }
    return scan
  }

  static func fleet(_ hosts: [FleetTimeline.Host], period: IncidentPeriod,
                    options: IncidentOptions) throws -> IncidentScan {
    var scan = IncidentScan(period: period), summaries = [[String: Any]]()
    var fresh = 0, insufficient = 0
    for host in hosts where options.matches(host: host.id) {
      var summary: [String: Any] = ["host": host.id, "state": host.state,
        "lastAt": host.timestamp as Any? ?? NSNull(), "samples": host.history.count]
      // Never compare measurements from two identities or use a revoked, silent
      // or future-dated host as evidence of either a workload or a recovery.
      if host.state == "revoked" {
        summaries.append(summary)
        continue
      }
      if options.at != nil, host.timestamp == nil, (host.latestObserved ?? 0) > period.at {
        summary["state"] = "no-observation"
        summaries.append(summary)
        scan.gaps.insert("Some machines lack observations as of the replay time.")
        continue
      }
      let reachable = host.state == "fresh" || host.state == "partial"
      // FleetTimeline permits ten seconds of live clock drift. The report
      // can establish connectivity, but future samples never enter a window.
      let age = host.timestamp.flatMap { t -> Int? in
        guard t > 0, t <= period.at + (options.at == nil ? 10 : 0) else { return nil }
        return max(0, period.at - t)
      }
      scan.add(IncidentObservation(.coverage, host: host.id, identity: host.key, scope: "report",
        title: "Fleet report · " + host.state, triggered: host.state != "fresh",
        severity: reachable ? "review" : "warning", confidence: "high", observed: age.map(Double.init),
        unit: "seconds since report", samples: age == nil ? 0 : 1,
        cause: reachable ? "Token coverage may be incomplete or the report truncated."
          : "The host may be asleep, the route paused or its clock out of sync.",
        action: reachable ? "Review reporter permissions and import progress."
          : "Verify the reporter clock, last successful sample and polling route.",
        evidence: ["state": host.state, "freshForSeconds": 150]))
      if reachable, let age, age <= 150 {
        var resources = IncidentResources(period, host: host.id, identity: host.key,
                                          windows: host.platform?.lowercased() == "windows")
        for point in host.history { resources.remote(point) }
        let before = scan.checks.count
        let signals = resources.evaluate(&scan)
        if signals.values.contains(where: { signal in
          guard let evidence = signal as? ObjectMap, let last = evidence["lastAt"] as? Int else { return false }
          return last >= period.at - 150
        }) { fresh += 1 }
        if scan.checks.count == before { insufficient += 1 }
        if options.details { summary["resources"] = signals }
        if options.host != nil { try IncidentFleetUsage.load(host, into: &scan) }
      }
      summaries.append(summary)
    }
    guard options.host == nil || !summaries.isEmpty else { throw EngineFailure("Unknown fleet host.", 2) }
    scan.coverage["hosts"] = summaries.filter { $0["state"] as? String != "revoked" }.count
    scan.coverage["freshResources"] = fresh
    if insufficient > 0 {
      scan.gaps.insert("Insufficient resource history on \(insufficient) reporting machine(s).")
    }
    if options.details { scan.coverage["machines"] = summaries }
    if summaries.isEmpty { scan.gaps.insert("No registered or cached hosts in this scope.") }
    return scan
  }

  private static func checkLive(_ live: ExecutionSnapshot, scan: inout IncidentScan) {
    guard let meter = live.meter else { return }
    let parents = Set(live.processes.values.map(\.parent)).union(live.processes.values.compactMap(\.parentAI))
    for agent in meter.recent.prefix(1024) {
      guard sources.indices.contains(agent.provider), sources[agent.provider].enabled,
            !live.duplicatedSessions.contains(agent.id), agent.id.utf8.count <= 128,
            agent.id.hasPrefix(keys[agent.provider] + "-"), agent.last > 0,
            agent.last <= meter.updated else { continue }
      let since = max(agent.last, agent.busySince ?? 0)
      guard since <= meter.updated else { continue }
      let quiet = meter.updated - since
      let scope = String(agent.id.prefix(32))
      let jobs = agent.jobs ?? []
      if !agent.running || (jobs.isEmpty && agent.jobsPartial != true) {
        guard !agent.running || (agent.busySince ?? 0) > 0 else { continue }
        scan.add(IncidentObservation(.agent, scope: scope, key: agent.id,
          title: "Busy signal without recent activity", triggered: agent.running && quiet >= 600,
          confidence: "low", observed: Double(quiet), unit: "seconds", samples: 1,
          cause: "A long operation, pending approval or missing event may explain the quiet interval.",
          action: "Check the session for a prompt or new activity. A busy signal cannot prove a stall.",
          evidence: ["lastActivity": agent.last, "busy": agent.running, "minimumSeconds": 600]))
        continue
      }
      guard agent.jobsPartial != true, let impact = live.impact, impact.includeChildren != false,
            impact.load.processScopeComplete != false, impact.load.sampleSkew != true,
            (impact.load.linked ?? impact.rows.count) <= live.processes.count,
            (0.1...95).contains(impact.load.seconds) else { continue }
      let load = impact.load
      for job in jobs.prefix(256) {
        guard job.start > 0, let row = live.process(for: job, owner: agent),
              let born = row.born, !parents.contains(row.id), row.taskIOPartial != true,
              let cpu = row.cpu, cpu.isFinite, cpu >= 0,
              let read = row.read, let written = row.written, read >= 0, written >= 0 else { continue }
        let age = meter.updated - job.start
        let idle = cpu < 0.5 && read == 0 && written == 0
        let evidence: [String: Any] = ["lastActivity": agent.last, "pid": row.id,
          "cpuCores": cpu / 100, "sampleSeconds": load.seconds, "readBytes": read, "writtenBytes": written,
          "minimumJobSeconds": 900, "minimumQuietSeconds": 600]
        scan.add(IncidentObservation(.subprocess, scope: scope + " · PID \(row.id)",
          key: "\(agent.id)|\(row.id)|\(born)", title: "Long-running job was quiet in the latest sample",
          triggered: age >= 900 && quiet >= 600 && idle, confidence: "low",
          observed: Double(age), unit: "seconds running", samples: 1,
          cause: "A subprocess may be waiting on input, a lock or the network. Quiet counters cannot prove a stall.",
          action: "Check the job's terminal and process tree. Confirm progress with another observation.",
          evidence: evidence))
      }
    }
    if meter.recent.count > 1024 { scan.gaps.insert("Only the first 1,024 recent sessions were checked.") }
  }
}
