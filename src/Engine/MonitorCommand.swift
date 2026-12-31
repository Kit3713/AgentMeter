import Foundation

/// Live commands use the same snapshot and clock policy in the app, the
/// standalone command and the Qt host. A scan is always explicit. It never
/// publishes a second collector's state or triggers a provider request.
enum MonitorCommand {
  /// Preserve the normal visibility policy and ranking for compact reports
  /// while allowing a caller to select by private IDs before the row limit.
  struct SessionSelection {
    let include:(Agent) throws -> Bool
    let evidence:((Agent,ExecutionSnapshot) -> ObjectMap)?
  }
  static let help = [
    "summary":"agentmeter summary [--compact] [--json] [--scan]   Current token usage, quota windows and activity.",
    "-q":"agentmeter -q [--json] [--scan]   Concise quota, pace and activity summary.",
    "brief":"agentmeter brief [--json] [--scan]   Top consumers and immediate warnings.",
    "agents":"""
      agentmeter agents [--view recent|running|attention|waiting] [--filter TEXT] [--limit 1..1000] [--compact] [--json] [--scan]
      Machine totals precede filtering. --compact omits names, tool details and process IDs.
      A scan can recover recorded turns. Verified waits and terminal jobs require a live collector.
      """,
    "tokens":"agentmeter tokens [--json] [--scan]   Today's tokens by source, seven-day total and the previous 60 completed minutes (projectedHour in JSON).",
    "history":"agentmeter history [1m|5m|15m|1h|1d] [--json] [--scan]   Recent time buckets in local time.",
    "claude":"agentmeter claude [--json] [--scan]   All enabled Claude accounts and primary plan status.",
    "resets":"agentmeter resets [--json] [--scan]   Remaining quota and reset times for fresh readings.",
    "alerts":"agentmeter alerts [--json] [--scan]   Plan warnings and coverage problems.",
    "sources":"agentmeter sources [--json]   Configured source keys and availability, without paths.",
  ]

  private struct Options {
    var json = false, compact = false, scan = false
    var view = "recent", filter = "", interval = "1d"
    var limit: Int?

    init(_ name:String, _ flags:[String]) throws {
      let invalid = EngineFailure(help[name] ?? "Try agentmeter --help")
      var seen = Set<String>(), it = flags.makeIterator()
      compact = name == "-q"
      while let option = it.next() {
        guard seen.insert(option).inserted else { throw invalid }
        switch option {
        case "--json": json = true
        case "--scan" where name != "sources": scan = true
        case "--compact" where name == "agents" || name == "summary": compact = true
        case "--filter" where name == "agents":
          guard let text = it.next(), !text.hasPrefix("--"), !text.isEmpty, text.utf8.count <= 256 else { throw invalid }
          filter = text
        case "--view" where name == "agents":
          guard let value = it.next(), let scope = AgentScope(value), scope != .all else { throw invalid }
          view = value
        case "--limit" where name == "agents":
          guard let text = it.next(), let n = Int(text), (1...1000).contains(n) else { throw invalid }
          limit = n
        default:
          guard name == "history", Timeline.labels.contains(option), seen.insert("interval").inserted else { throw invalid }
          interval = option
        }
      }
      if scan && view == "waiting" { throw EngineFailure("Verified waits require a running collector. Omit --scan.") }
    }
  }

  /// A named source is never inferred from a position in a different catalog.
  static func valid(_ meter:Meter) -> Bool {
    guard meter.matchesProfiles, meter.week.count == sources.count,
          (1...253_402_300_799).contains(meter.updated),
          meter.limits.allSatisfy({ sources.indices.contains($0.provider) && (0...100).contains($0.used) })
    else { return false }
    return [meter.recent, meter.quietReview ?? [], meter.waiting ?? []].allSatisfy { list in
      list.allSatisfy { sources.indices.contains($0.provider) }
    }
  }

  private static func scan(_ now: Int) throws -> ViewData {
    let update = try UsageIndex.update(now:now, budgetMS:0)
    if update.busy { throw EngineFailure("A collector is updating this archive. Retry without --scan.",2) }
    return try fromArchive(now,partial:update.partial)
  }

  static func fromArchive(_ now:Int,partial:Bool,matching:Int? = nil) throws -> ViewData {
    let db = try Archive()
    return try db.withSnapshot {
      if let t = matching, try db.loads(t,t+1).first?.t != t {
        throw EngineFailure("The local history observation is no longer available.",2)
      }
      let h = History()
      h.tick(now)
      h.restoring = true
      let start = min(midnight(now),now - now % 60 - 1800)
      h.buckets = try db.minuteTotals(h.since,start)
      try db.visit(start,now+1,helpers:true) { id,f in
        h.record(id,f.source,f.model,f.session,f.time,f.counts,turnKey:f.turnKey)
        if let helper = f.helper { h.child(f.session,helper,f.time,f.model) }
      }
      _ = try DesktopSession.applySignals(h,db:db,signals:[],impact:nil)
      let series = try db.quotaSeries(Array(sources.indices),now:now)
      let samples = series.observations
      h.quotaEvidence(samples + series.evidence)
      for q in samples { h.observe(q) }
      _ = try QuotaBridge.local([:],now:now,samples:samples,history:h)
      if partial { h.issues.insert("Usage index is incomplete.") }
      return h.snapshot()
    }
  }

  private static func counts(_ c:Counts, _ reading:CacheReading? = nil) -> ObjectMap {
    let observed = reading ?? c.cacheReading
    var fields:ObjectMap = ["input":c.fresh,"cached":c.cached,"output":c.output,"total":c.total,"uncached":c.uncached,
     "write":c.write as Any? ?? NSNull(),"thinking":c.reasoning as Any? ?? NSNull()]
    fields["cacheKnown"] = observed.known
    fields["records"] = observed.records
    fields["cachePct"] = observed.value.flatMap { _ in c.cachePercent } as Any? ?? NSNull()
    return fields
  }

  /// A headless watcher commits usage without publishing a dashboard meter.
  /// Use the same calendar and complete-minute calculations as the desktop,
  /// but never replay session, process or quota state from old observations.
  private static func archived(_ name:String, interval:String, now:Int) throws -> ObjectMap {
    let db = try Archive(resolveSessions:false)
    return try db.withSnapshot {
      var coverage = try db.coverage()
      let sampled = try db.settings()["lastSampledIndex"]
      let indexed = coverage["lastIndexed"] as? Int
      let checked = [sampled,indexed].compactMap { $0 }.max()
      let observed = checked ?? (coverage["lastEvent"] as? Int)
      let state = ExecutionSnapshot.state(checked,now:now)
      let stale = state != "fresh"
      let h = History()
      h.tick(now)
      let end = now - now % 60
      let start = name == "summary" ? min(midnight(now),end-900) : h.since
      if name == "tokens" {
        // A cache count of zero needs the event's explicit observation.
        // Keep only bounded minute totals, never individual session names.
        try db.visit(start,now+1) { _,fact in
          let minute = fact.time - fact.time % 60
          h.buckets[minute,default:[:]][fact.source,default:Counts()] += fact.counts.withCacheObservation()
        }
      } else {
        h.buckets = try db.minuteTotals(start,now+1)
      }
      let view = h.snapshot(), s = view.meter
      var result:ObjectMap = ["schema":1,"source":"archive","asOf":observed as Any? ?? NSNull(),
                              "from":start,"until":now+1,"stale":stale]
      coverage["lastSampledIndex"] = sampled as Any? ?? NSNull()
      coverage["state"] = state
      var lower = start
      switch name {
      case "history":
        let buckets = view.time.rows(interval)
        lower = buckets.last?.id ?? start
        let recorded = buckets.filter { $0.total > 0 }
        coverage["emptyBuckets"] = buckets.count-recorded.count
        coverage["buckets"] = buckets.count
        result["from"] = lower
        let visible = s.visible.filter { s.week[$0].total > 0 }
        result["keys"] = visible.map { keys[$0] }
        result["rows"] = recorded.map { row -> ObjectMap in
          ["start":row.id,"counts":visible.map { row.counts[$0] },"total":row.total]
        }
      case "tokens":
        func recorded(_ c:Counts) -> ObjectMap {
          c.total > 0 ? counts(c) : ["state":"no-records","records":0,"total":NSNull()]
        }
        result["today"] = recorded(sum(s.today))
        result["week"] = recorded(sum(s.week))
        result["rows"] = s.visible.filter { s.week[$0].total > 0 }.map { i -> ObjectMap in
          var row = recorded(s.today[i])
          row["key"] = keys[i]
          return row
        }
      default:
        result["totalToday"] = s.totalToday > 0 ? s.totalToday as Any : NSNull()
        for key in ["estimatedAgents","busy","recentCount"] { result[key] = NSNull() }
        result["validLimits"] = [ObjectMap]()
      }
      let cutoff = coverage["retentionCutoff"] as? Int ?? 0
      let incomplete = stale || coverage["partial"] as? Bool != false
      if name == "tokens" || name == "summary" {
        let minutes = name == "tokens" ? 60 : 15
        let measured = h.buckets.keys.contains { $0 >= end-minutes*60 && $0 < end }
        let usable = measured && !incomplete && cutoff <= end-minutes*60
        let value = name == "tokens" ? s.projectedHour : s.perMinute
        result[name == "tokens" ? "projectedHour" : "perMinute"] = usable ? value as Any : NSNull()
      }
      let empty = !h.buckets.keys.contains { $0 >= lower }
      coverage["archiveState"] = checked == nil ? "available" : "indexed"
      coverage["partial"] = incomplete || cutoff > lower || empty
      result["partial"] = name == "summary" || coverage["partial"] as? Bool == true
      result["coverage"] = coverage
      return result
    }
  }

  static func run(_ name:String, _ args:[String], now:Int, selection:SessionSelection? = nil,
                  alertDetails:Bool = false, archiveFallback:Bool = false) throws -> ObjectMap {
    let opts = try Options(name,args)
    if name == "sources" {
      let data = sources.indices.map { i -> [String:String] in
        let state = sources[i].enabled ? (available.contains(i) ? "detected" : "missing") : "off"
        return ["key":keys[i],"label":providers[i],"state":state]
      }
      var result:ObjectMap = ["schema":1,"sources":data]
      if !opts.json { result["text"] = data.map { [$0["key"],$0["label"],$0["state"]].compactMap { $0 }.joined(separator:" ") }.joined(separator:"\n") }
      return result
    }
    let saved = opts.scan ? nil : ExecutionSnapshot.read(Meter.self,cache)
    var view = opts.scan ? try scan(now) : nil
    if !opts.scan, ExecutionSnapshot.state(saved?.updated,now:now) != "fresh",
       let sample = HeadlessSample.read(now:now) {
      view = try? sample.usage(now:now)
    }
    let current = (view?.meter ?? saved).flatMap { valid($0) ? $0 : nil }
    if archiveFallback, opts.json, !opts.scan,
       name == "history" || name == "tokens" || (name == "summary" && opts.compact),
       current.map({ ExecutionSnapshot.state($0.updated,now:now) != "fresh" ||
                     midnight($0.updated) != midnight(now) }) ?? true,
       fm.fileExists(atPath:Archive.file.path) {
      return try archived(name,interval:opts.interval,now:now)
    }
    guard var s = current else {
      throw EngineFailure("No matching dashboard snapshot. Open AgentMeter or use --scan.",2)
    }
    // A snapshot can still be seconds old while belonging to a different
    // civil day. Never relabel yesterday's tokens as today's activity.
    if midnight(s.updated) != midnight(now), !["alerts","resets"].contains(name) {
      let reason = "The dashboard is from a different calendar day. Refresh it or use --scan."
      if name == "summary" || name == "-q" {
        var row:ObjectMap = ["schema":1,"asOf":s.updated,"ageSeconds":max(0,now-s.updated),
          "stale":true,"snapshotState":"stale","partial":true,"warnings":[reason],"source":"dashboard",
          "totalToday":NSNull(),"perMinute":NSNull(),"busy":NSNull(),"estimatedAgents":NSNull(),
          "recentCount":NSNull(),"validLimits":[ObjectMap]()]
        if !opts.json { row["text"] = reason }
        return row
      }
      throw EngineFailure(reason,2)
    }
    if s.quotaTrace != nil { s.limits = s.limits.filter(s.matchesQuotaBinding) }
    let age = now - s.updated
    let state = ExecutionSnapshot.state(s.updated,now:now)
    let stale = state != "fresh"
    if stale && ["agents","brief","claude","resets"].contains(name) {
      throw EngineFailure("Stale snapshot. Open AgentMeter or use --scan.",2)
    }
    let flags = (stale ? "STALE \(duration(age)) " : "") + (s.problems.isEmpty ? "" : "PARTIAL ")
    var result:ObjectMap = ["schema":1,"asOf":s.updated,"ageSeconds":age,"stale":stale,"snapshotState":state,
                            "partial":!s.problems.isEmpty,"warnings":s.problems,"source":opts.scan ? "scan" : view == nil ? "dashboard" : "archive"]
    func finish(_ lines: [String]) -> ObjectMap {
      if !opts.json { result["text"] = lines.joined(separator:"\n") }
      return result
    }
    func details(_ c:Counts, _ reading:CacheReading? = nil) -> String {
      let observed = reading ?? c.cacheReading
      let cached = observed.value.map { String($0) + (observed.partial ? "*" : "") } ?? "?"
      return "input:\(c.fresh) cached:\(cached) out:\(c.output) total:\(c.total) excl-cache:\(c.uncached) of-input-write:\(c.write.map(String.init) ?? "?") of-out-thinking:\(c.reasoning.map(String.init) ?? "?")"
    }
    switch name {
    case "agents":
      let agents = try sessions(s,opts,now:now,flags:flags,selection:selection)
      result.merge(agents) { _,new in new }
      return result
    case "brief":
      result.merge(Brief.report(s,now:now,json:opts.json)) { _,new in new }
      return result
    case "claude":
      let state = ClaudeFeed.status(s,now:now)
      let total = sum(s.today.indices.filter { sources[$0].enabled && sources[$0].kind == 1 }.map { s.today[$0] })
      let valid = s.limits.filter { $0.provider == 1 && $0.valid(now) }
      result["todayAllClaudeAccounts"] = counts(total)
      result["primaryQuota"] = valid.map { l -> ObjectMap in
        ["minutes":l.minutes,"usedPct":l.used,"remainingPct":l.leftPct,"source":l.origin,"reset":l.reset,"observed":l.time]
      }
      result["status"] = state
      let lines = valid.map { l in
        "Primary \(l.window) · \(l.summary) · \(l.origin) \(duration(now-l.time)) ago · resets in " + duration(l.reset-now)
      }
      return finish([flags + "Claude Code today · all enabled accounts · " + details(total)] + lines + [state])
    case "tokens":
      let all = sum(s.today), week = sum(s.week)
      result["today"] = counts(all,s.cacheReads())
      result["week"] = counts(week)
      result["projectedHour"] = s.projectedHour
      result["rows"] = s.visible.map { i -> ObjectMap in
        var row = counts(s.today[i],s.cacheReads(i))
        row["key"] = keys[i]
        return row
      }
      return finish(s.visible.map { keys[$0] + " " + details(s.today[$0],s.cacheReads($0)) } +
        ["ALL " + details(all,s.cacheReads()), "\(flags)today \(all.total)  7d \(week.total)  previous hour \(s.projectedHour)"])
    case "history":
      let history = try series(s,view?.time,interval:opts.interval,json:opts.json,flags:flags)
      result.merge(history) { _,new in new }
      return result
    case "resets":
      let limits = s.limits.filter { $0.valid(now) }
      result["windows"] = limits.map { l -> ObjectMap in
        ["key":keys[l.provider],"minutes":l.minutes,"remainingPct":l.leftPct,"reset":l.reset,"observed":l.time]
      }
      return finish(limits.map { "\(keys[$0.provider]) \($0.window) \($0.remaining) % left • resets in \(duration($0.reset-now))" })
    case "alerts":
      let alerts = (stale ? [] : s.alarms(now)) + s.problems
      result["alerts"] = alerts
      if alertDetails {
        let measured = stale ? 0 : s.limits.filter { $0.valid(now) }.count
        let state:String
        if stale { state = "stale snapshot" }
        else if s.limits.isEmpty { state = "not reported" }
        else if measured == s.limits.count { state = "fresh" }
        else if measured > 0 { state = "partial" }
        else if s.limits.allSatisfy({ $0.reset <= now }) { state = "expired" }
        else if s.limits.allSatisfy({ $0.state(now) == "stale" }) { state = "stale" }
        else { state = "unknown" }
        result["quotaState"] = state
        result["validWindows"] = measured
        result["reportedWindows"] = s.limits.count
        result["windows"] = (stale ? [] : s.quotaAlerts(now)).map { alert -> ObjectMap in
          let row = alert.sample
          return ["account":keys[row.provider],"minutes":row.minutes,"remainingPct":row.leftPct,
                  "usedPct":row.used,"observed":row.time,"reset":row.reset,
                  "projectedAt":alert.projected as Any? ?? NSNull()]
        }
      }
      return finish([flags + (alerts.isEmpty ? (stale ? "No fresh readings" : "No warnings in available windows") : alerts.joined(separator:"\n"))])
    default:
      func percent(_ i:Int, _ m:Int) -> String {
        if !stale && m == 300 && s.noFiveHourCap(i,at:now) != nil { return "uncapped" }
        guard !stale, let l = s.limit(i,m), l.valid(now) else { return "?" }
        return "\(l.remaining)"
      }
      let quota = s.visible.map { "\(keys[$0]):\(percent($0,300))/\(percent($0,10080))" }.joined(separator:" ")
      if opts.json && !opts.compact {
        // Restart evidence and directory fingerprints belong only in the
        // local cache. Recheck estimates at the summary's actual read time.
        var summary = s
        summary.quotaTrace = nil
        if s.quotaPace != nil {
          var valid = [String:QuotaPace]()
          for row in s.limits where !stale {
            valid["\(row.provider)-\(row.minutes)"] = s.pace(row.provider,row.minutes,at:now)
          }
          summary.quotaPace = valid.isEmpty ? nil : valid
          summary.exhaust = valid.compactMapValues { value in value.remainingSeconds.map { value.asOf+$0 } }
        }
        let bytes = try JSONEncoder().encode(summary)
        guard let stored = try JSONSerialization.jsonObject(with:bytes) as? ObjectMap else { throw EngineFailure("Snapshot unavailable.",2) }
        result.merge(stored) { existing,_ in existing }
        result["providers"] = providers
        result["keys"] = keys
        result["visible"] = s.visible
      } else {
        result["recentCount"] = s.recent.count
        result["perMinute"] = s.perMinute
        result["estimatedAgents"] = stale ? NSNull() : s.estimatedAgents as Any
        result["busy"] = stale ? NSNull() : s.busyCount as Any
      }
      result["totalToday"] = s.totalToday
      result["validLimits"] = s.limits.filter { !stale && $0.valid(now) }.map { l -> ObjectMap in
        ["provider":l.provider,"key":keys[l.provider],"minutes":l.minutes,"remaining":l.remaining,"reset":l.reset]
      }
      if opts.compact {
        return finish(["\(flags)left% 5h/7d \(quota) recent:\(s.recent.count) today:\(compact(s.totalToday)) pace:\(compact(s.perMinute))/min"])
      }
      let summary = "\(flags)Remaining % (5h/7d) • \(duration(age)) ago\n\(quota)\nToday \(compact(s.totalToday)) • \(compact(s.perMinute))/min (15m) • previous hour \(compact(s.projectedHour)) • \(s.recent.count) busy/recent"
      return finish([summary] + (stale ? [] : s.alarms(now)) + s.problems)
    }
  }

  private static func sessions(_ s:Meter, _ opts:Options, now:Int, flags:String,
                               selection:SessionSelection?) throws -> ObjectMap {
    if opts.view == "attention" && s.quietReview == nil { throw EngineFailure("Update the dashboard to enable attention checks.",2) }
    if opts.view == "waiting" && s.waiting == nil { throw EngineFailure("This collector did not report waiting sessions.",2) }
    let candidates = opts.view == "waiting" ? s.waiting ?? [] : s.recent + (opts.view == "attention" ? s.quietReview ?? [] : [])
    let names = opts.compact && opts.filter.isEmpty ? [:] : (try? Archive(resolveSessions:false))?.names() ?? [:]
    let matches = try candidates.filter { a in
      guard a.visible(opts.view,now:s.updated,waiting:opts.view == "waiting"),
            a.matches(opts.filter,title:names[a.id] ?? "") else { return false }
      return try selection?.include(a) ?? true
    }.sorted { $0.last == $1.last ? $0.id < $1.id : $0.last > $1.last }
    let shown = Array(matches.prefix(opts.limit ?? matches.count))
    let totals = s.activityTotals
    var result:ObjectMap = totals
    result["estimatedAgents"] = s.estimatedAgents
    result["view"] = opts.view
    result["matches"] = matches.count
    result["truncated"] = shown.count < matches.count
    func state(_ a: Agent) -> String {
      a.activityState(now:s.updated,waiting:opts.view == "waiting")
    }
    if opts.compact {
      let snapshot = selection?.evidence.map { _ in
        ExecutionSnapshot(now:now,meter:s,impact:ResourceCapture.savedImpact(at:now))
      }
      result["sessions"] = shown.map { a -> ObjectMap in
        var row:ObjectMap = ["id":a.id,"key":keys[a.provider],"model":a.model,"state":state(a),"last":a.last,"tokens":a.counts.total]
        if let snapshot, let extra = selection?.evidence?(a,snapshot) { row.merge(extra) { existing,_ in existing } }
        return row
      }
    } else if opts.json {
      guard var rows = try JSONSerialization.jsonObject(with:JSONEncoder().encode(shown)) as? [ObjectMap] else {
        throw EngineFailure("Could not encode sessions.",2)
      }
      for i in shown.indices where sources[shown[i].provider].kind == 0 { rows[i]["name"] = names[shown[i].id] }
      result["providers"] = providers
      result["estimatedByProvider"] = s.estimatedByProvider
      result["launches"] = s.launches ?? [:]
      result["sessions"] = rows
    }
    if opts.json { return result }
    var lines = ["\(opts.view) · \(matches.count) matching sessions · machine totals below",
      "\(flags)≈\(s.estimatedAgents) active agents · \(totals["busy",default:0]) busy · \(totals["recentOnly",default:0]) recent · \(totals["recentSubagents",default:0]) recent subagents · \(totals["terminalJobs",default:0]) terminal jobs • tokens today"]
    for a in shown {
      let label = opts.compact ? "" : names[a.id].map { "  " + $0 } ?? ""
      lines.append("\(keys[a.provider]) \(a.model) \(a.id) \(a.counts.total) \(state(a)) \(duration(now-a.last)) ago\(label)")
      if opts.compact { continue }
      if let review=a.review, review.flagged { lines.append("  Review " + review.summary) }
      if let since = a.busySince { lines.append("  busy for " + duration(now-since)) }
      if let c = a.last15m {
        lines.append("  15m \(c.uncached) uncached \(c.output) out \(a.records15m ?? 0) records \(a.models15m?.count ?? 0) models")
      }
      for job in a.jobs ?? [] { lines.append("  ↳ job \(job.id) \(job.label) PID \(job.pid) \(duration(now-job.start))") }
      if a.jobsPartial == true { lines.append("  Job inspection partial") }
      for c in a.children ?? [] { lines.append("  ↳ \(c.id) \(c.model) \(duration(now-c.time)) ago") }
    }
    result["text"] = lines.joined(separator:"\n")
    return result
  }

  private static func series(_ s:Meter, _ view:Timeline?, interval:String, json:Bool, flags:String) throws -> ObjectMap {
    let timeline:Timeline
    if let view { timeline = view }
    else if let db = try? Archive(resolveSessions:false) {
      let h = History()
      h.tick(s.updated)
      h.buckets = try db.minuteTotals(h.since,s.updated+1)
      timeline = h.snapshot().time
    } else if let cached = ExecutionSnapshot.read(Timeline.self,Timeline.file),
       cached.minuteStart == (s.updated/60-899)*60, cached.minutes.count == 900,
       cached.minutes.allSatisfy({$0.count == sources.count}),
       cached.hours.allSatisfy({$0.count == sources.count+1}),
       cached.days.allSatisfy({$0.count == sources.count+1}) { timeline = cached }
    else { throw EngineFailure("History snapshot unavailable. Open AgentMeter or use --scan.",2) }
    let rows = timeline.rows(interval)
    let visible = s.visible
    let labels = visible.map { keys[$0] }
    var data:ObjectMap = ["keys":labels,"interval":interval,"timeZone":TimeZone.current.identifier]
    if json {
      data["rows"] = rows.map { row -> ObjectMap in
        ["start":row.id,"counts":visible.map { row.counts[$0] },"total":row.total]
      }
    } else {
      let format = DateFormatter()
      format.locale = Locale(identifier:"en_US_POSIX")
      format.dateFormat = interval == "1d" ? "yyyy-MM-dd" : "MM-dd HH:mm Z"
      let lines = rows.map { row -> String in
        let start = format.string(from:Date(timeIntervalSince1970:Double(row.id)))
        let values = visible.map { String(row.counts[$0]) }
        return ([start] + values + [String(row.total)]).joined(separator:" ")
      }
      data["text"] = ([flags + "local-start " + labels.joined(separator:" ") + " total"] + lines).joined(separator:"\n")
    }
    return data
  }
}
