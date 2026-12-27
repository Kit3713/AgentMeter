import Foundation

/// A short cache-only answer for automation. Detailed evidence is available
/// through diagnose, impact and incidents using the same measurement policy.
enum Brief {
  static func report(_ meter: Meter, now: Int, json: Bool) -> ObjectMap {
    let snapshot = ExecutionSnapshot.read(Impact.self, Impact.file)
    let live = snapshot.flatMap { ExecutionSnapshot.state($0.load.t, now: now) == "fresh" ? $0 : nil }
    let notices = EngineDiagnostics(meter).evaluate(live, now: now).map(\.summary)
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
    if !json {
      lines += shown
      if more > 0 { lines.append("+\(more) more · agentmeter diagnose") }
      result["text"] = lines.joined(separator: "\n")
    }
    return result
  }
}
