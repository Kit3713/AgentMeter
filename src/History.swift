import Foundation
import AgentMeterCore

struct Bar: Identifiable {
  var id: Int, rows = blank()
  var value: Int { sum(rows).total }
}
struct Activity {
  var current = Report.Values(), previous = Report.Values()
  var byModel = [String:Counts](), minutes = [Int:Counts]()
  var delta: Int { current.counts.uncached - previous.counts.uncached }
  var cacheCoverageComplete: Bool {
    current.cacheKnown == current.requests && previous.cacheKnown == previous.requests
  }
  mutating func add(_ fact: Fact, now: Int) {
    if fact.time > now || fact.time <= now - 1800 { return }
    let measured = fact.counts.withCacheObservation()
    minutes[fact.time / 60, default:Counts()] += measured
    if AgentActivity.inReviewWindow(fact.time,now:now) {
      current.add(fact.counts)
      byModel[fact.model,default:Counts()] += measured
    } else { previous.add(fact.counts) }
  }
}
struct ViewData {
  var timers:TimerSummary? = nil
  var localRates=[String:Report.Values]()
  var activity = [String: Activity]()
  var names = [String: String]()
  var impact: Impact?
  var trend = [Load]()
  var indexing = 0
  var scanned = 0
  var meter: Meter
  var time: Timeline
  var hourly: [Bar], daily: [Bar], agents: [Agent]
  /// Busy or recent sessions, busy first, then the latest activity. Local usage logs are not agents.
  var activeAgents: [Agent] {
    meter.recent.filter { sources[$0.provider].kind != 6 }.sorted {
      if $0.running != $1.running { return $0.running }
      return $0.last == $1.last ? $0.id < $1.id : $0.last > $1.last
    }
  }
}
final class History {
  // Short-lived activity evidence is independent of token accounting.
  var children = [String:[String:ChildActivity]]()
  func child(_ session: String, _ id: String, _ t: Int, _ model: String) {
    guard t > now - 120, t <= now, t >= (children[session]?[id]?.time ?? 0) else { return }
    children[session,default:[:]][id] = ChildActivity(id:id,time:t,model:model)
  }
  func turn(_ session:String, _ provider:Int, _ t:Int, _ running:Bool, id:String? = nil, archivedKey:String? = nil) {
    guard t >= now - 21600, t <= now + 5 else { return }
    var a = lastSeen[session] ?? Agent(id:session,provider:provider,model:"Codex",last:t)
    let token = archivedKey ?? ExecutionTurn.key(id)
    let same = token != nil && a.turnKey == token
    guard t >= a.last || (!running && same && t >= (a.busySince ?? 0)) else { return }
    if !running, a.running, let current = a.turnKey, let token, current != token { return }
    if running && same && (a.running || a.signal == "Codex turn ended") { return }
    a.turnKey = token
    a.last = max(t,a.last)
    a.running = running
    a.busySince = running ? t : nil
    a.signal = running ? "Codex turn started" : "Codex turn ended"
    lastSeen[session] = a
  }

  // The desktop projection rebuilds open turns from the archive at every
  // poll. Streaming readers rely on new evidence arriving within 15 minutes.
  func clearBusySignals(replayingTurns:Bool = false) {
    for (id, a) in lastSeen where a.running &&
      (replayingTurns || sources[a.provider].kind != 0 || now - a.last > 900) {
      lastSeen[id]?.running = false
      lastSeen[id]?.signal = nil
      lastSeen[id]?.processID = nil
      lastSeen[id]?.processBorn = nil
      lastSeen[id]?.busySince = nil
      lastSeen[id]?.jobs = nil
      lastSeen[id]?.jobsPartial = nil
    }
  }
  func claudeBusy(_ session:String, _ start:Int, pid:Int? = nil, provider:Int=1) {
    var a = lastSeen[session] ?? Agent(id:session,provider:provider,model:"Claude",last:start > 0 ? min(now,start) : now)
    a.running = true
    a.busySince = start > 0 && start <= now ? start : nil
    a.processID = pid
    a.signal = "Claude busy status + live PID"
    lastSeen[session] = a
  }
  /// Archive boundaries survive a collector restart or a switch from headless
  /// polling. Use the same turn selection for every desktop and scan.
  @discardableResult
  func restoreTurnSignals(from db:Archive) throws -> Set<String> {
    var turns = [String:ExecutionTurn]()
    try db.visitTurns(now-21600,now+1) { turn in
      let old = turns[turn.session]
      let previous = old?.started ?? old?.ended ?? 0
      let at = turn.started ?? turn.ended ?? 0
      // A late end marker for an older turn must not close a newer turn.
      if previous > at { return }
      if previous == at, let old, (old.ended == nil) != (turn.ended == nil) {
        // A named open turn survives a late end for a different named turn.
        // If the boundary is anonymous, do not infer an open turn on a tie.
        let preferOpen = old.providerKey != nil && turn.providerKey != nil
        if preferOpen == (old.ended == nil) { return }
      }
      turns[turn.session] = turn
    }
    for (id,turn) in turns {
      let last = lastSeen[id]?.last ?? 0
      let t = turn.ended ?? turn.started ?? 0
      guard max(t,last) >= now-900 else { continue }
      if let end = turn.ended {
        self.turn(id,turn.source,end,false,archivedKey:turn.providerKey)
      } else if let start = turn.started {
        guard ExecutionTurn.canRefresh(turn.providerKey,from:start,with:lastSeen[id]?.turnKey,at:last) else { continue }
        self.turn(id,turn.source,max(start,last),true,archivedKey:turn.providerKey)
        if lastSeen[id]?.running == true { lastSeen[id]?.busySince = start }
      }
    }
    return Set(turns.keys)
  }

  func resume(_ previous:Meter, excluding archived:Set<String> = []) {
    guard previous.updated <= now, now - previous.updated <= 900 else { return }
    for a in previous.recent where sources.indices.contains(a.provider) && sources[a.provider].enabled {
      if sources[a.provider].kind == 0 && a.running && a.last > now - 900 && !archived.contains(a.id) {
        var restored = a
        restored.last15m=nil; restored.previous15m=nil; restored.records15m=nil; restored.models15m=nil
        restored.last = max(a.last,lastSeen[a.id]?.last ?? 0)
        restored.signal = "Resumed Codex turn"
        lastSeen[a.id] = restored
      }
      for c in a.children ?? [] { child(a.id,c.id,c.time,c.model) }
    }
  }
  var helperLinks = [(Int,String,String,String)]()
  var labEvents = [LabEvent]()
  var turns = [ExecutionTurn]()
  var toolCalls = [(Int,String,Set<Int>)]()
  var timings = [(Int,String,[String:Int])]()
  var pending = [(String, Fact)]()
  private var deferred = [String: Fact]()
  var recentFacts = [Fact]()
  var restoring = false
  var names = [String: String](), renamed = [String: String]()
  func name(_ session: String, _ title: String) {
    let clean = String(
      title.components(separatedBy: .controlCharacters).joined(separator: " ")
        .trimmingCharacters(in: .whitespaces).prefix(80))
    guard !clean.isEmpty, names[session] != clean else { return }
    names[session] = clean
    renamed[session] = clean
  }
  var now = epoch()
  var since: Int = midnight(epoch(), -6)
  var buckets = [Int: [Int: Counts]]()
  var lastSeen = [String: Agent](), sessions = [String: Counts](), models = [String: Counts]()
  var seen = [String: Int](), quotas = [String: [Sample]](), issues = Set<String>()
  private var earlierQuotas = [String:[Sample]]()
  private var paceCache = [String:(sample:Sample, pace:QuotaPace)]()
  private var traceCache = [String:QuotaPace.Trace]()
  var costs = Array(repeating:APICost(),count:providers.count)
  private var cacheKnown = Array(repeating:0,count:providers.count)
  var today = midnight(epoch())
  var needsSave = false
  private var retentionDays: Int?
  private var retentionStart = 0
  // A quota read just before midnight may still be fresh after midnight.
  var quotaStart: Int { min(since, now - 1800) }

  /// Only the native writer keeps in-memory history while it applies a
  /// retention change. Other clients rebuild from the archive generation.
  func setRetention(_ days: Int?, cutoff: Int = 0) {
    retentionDays = days
    retentionStart = days.map { max(cutoff, midnight(now, 1 - $0)) } ?? 0
    since = max(midnight(now, -6), retentionStart)
    buckets = buckets.filter { $0.key >= since }
    seen = seen.filter { $0.value >= since }
    recentFacts.removeAll { $0.time < retentionStart }
    cachedTimeline = nil
  }

  func tick(_ t: Int) {
    now = t
    let day = midnight(t)
    if today != day {
      today = day
      setRetention(retentionDays, cutoff: retentionStart)
      costs = Array(repeating:APICost(),count:providers.count)
      cacheKnown = Array(repeating:0,count:providers.count)
      models.removeAll()
      sessions.removeAll()
      lastSeen = lastSeen.filter { $0.value.last >= day - 3600 }
    }
    // Index slightly future-dated records with their file cursor, but do not
    // put them in the live day or session until the clock catches up.
    for (key, fact) in deferred where fact.time <= now {
      deferred.removeValue(forKey: key)
      include(fact)
    }
  }
  func record(_ id: String, _ p: Int, _ model: String, _ s: String, _ t: Int, _ c: Counts,
    turnKey: String? = nil) {
    guard t > 0, t >= retentionStart, t <= now + 120, c.total > 0, !id.isEmpty else { return }
    let key = "\(p):\(id)"
    guard seen[key] == nil else { return }
    let fact = Fact(time: t, source: p, model: model, session: s, counts: c, turnKey:turnKey)
    if !restoring { pending.append((id, fact)) }
    guard t >= since else { return }
    seen[key] = t
    if t > now {
      deferred[key] = fact
      return
    }
    include(fact)
  }
  private func include(_ fact: Fact) {
    cachedTimeline = nil
    let t = fact.time, p = fact.source, c = fact.counts.withCacheObservation(), model = fact.model, s = fact.session
    if t > now - 1800 { recentFacts.append(fact) }
    let minute = t - t % 60
    buckets[minute, default: [:]][p, default: Counts()] += c
    if t >= today {
      costs[p] += fact.cost
      if c.cacheCoverage?.known == 1 { cacheKnown[p] += 1 }
      models[keys[p] + " " + model, default: Counts()] += c
      sessions[s, default: Counts()] += c
    }
    if t >= (lastSeen[s]?.last ?? 0) {
      let prior = lastSeen[s]
      var a = Agent(id:s,provider:p,model:model,last:t,running:prior?.running ?? false)
      a.contextCapacity = prior?.contextCapacity
      a.turnKey = fact.turnKey
      if let prior, prior.running,
         !ExecutionTurn.canRefresh(prior.turnKey,from:prior.last,with:fact.turnKey,at:t) {
        a.running = false
      }
      // The final response can be logged after the completion. A matching
      // response adds usage but cannot reopen the finished turn.
      if let prior, prior.signal == "Codex turn ended",
         (prior.turnKey == nil || fact.turnKey == nil) ? prior.last == t : prior.turnKey == fact.turnKey {
        a.signal = prior.signal
        a.turnKey = prior.turnKey
      }
      if a.running {
        a.signal = prior?.signal
        a.busySince = prior?.busySince
        a.processID = prior?.processID
        a.processBorn = prior?.processBorn
        a.turnKey = prior?.turnKey
      }
      lastSeen[s] = a
    }
  }
  /// Previous readings are evidence for an estimate only. Loading history
  /// must never renew a quota or produce a live percentage by itself.
  func quotaEvidence(_ samples:[Sample]) {
    earlierQuotas = Dictionary(grouping:samples.filter(QuotaPolicy.valid)) { "\($0.provider)-\($0.minutes)" }
    paceCache.removeAll(keepingCapacity:true)
    traceCache.removeAll(keepingCapacity:true)
  }

  private func evidence(_ key:String) -> [Sample] {
    guard let prior = earlierQuotas[key] else { return quotas[key] ?? [] }
    return prior + (quotas[key] ?? [])
  }

  func pace(_ sample:Sample, at time:Int) -> QuotaPace? {
    guard sample.valid(time) else { return nil }
    let key = "\(sample.provider)-\(sample.minutes)"
    if let saved = paceCache[key], QuotaPace.sameReading(saved.sample,sample) {
      return saved.pace.validUntil > time ? saved.pace : nil
    }
    let result = QuotaPace.measured(evidence(key),through:sample,at:time)
    paceCache[key] = result.map { (sample,$0) }
    return result
  }

  private func trace(_ key:String,through sample:Sample) -> QuotaPace.Trace? {
    if let saved = traceCache[key] { return saved }
    let result = QuotaPace.Trace(evidence(key),through:sample,pace:paceCache[key]?.pace)
    traceCache[key] = result
    return result
  }

  // A calendar or index rebuild discards activity buckets, including the
  // in-memory history. Keep recent provider checks as prior evidence only.
  func carryQuotaEvidence(_ previous:[Sample]) -> [Sample] {
    var rows = previous.filter { quotas["\($0.provider)-\($0.minutes)"] == nil }
    for (key,series) in quotas {
      guard let sample = series.last, let saved = trace(key,through:sample) else { continue }
      rows += saved.restore(sample)
    }
    return rows
  }

  /// Included only when the existing periodic snapshot is saved locally.
  func cachedMeter(_ meter:Meter) -> Meter {
    var result = meter
    var traces = [String:QuotaPace.Trace]()
    for sample in meter.limits where sample.reset > now && sample.time >= now-QuotaPace.lookback {
      let key = "\(sample.provider)-\(sample.minutes)"
      traces[key] = trace(key,through:sample)
    }
    result.quotaTrace = traces.isEmpty ? nil : traces
    return result
  }

  func observe(_ sample: Sample) {
    var l=sample
    guard QuotaPolicy.valid(l), l.time >= quotaStart, l.time <= now+5 else { return }
    l.profileKey=keys[l.provider]
    let k = "\(l.provider)-\(l.minutes)"
    if let last = quotas[k]?.last {
      if l.time < last.time { return }
      if QuotaPace.sameReading(last,l) && (l.beginsPaceInterval != true || last.beginsPaceInterval == true) { return }
      if QuotaPace.newInterval(l,after:last) { l.beginsPaceInterval = true }
      if l.time == last.time {
        if last.beginsPaceInterval == true { l.beginsPaceInterval = true }
        quotas[k]?.removeLast()
      } else if l.beginsPaceInterval != true && last.beginsPaceInterval != true &&
         l.reset == last.reset && l.used == last.used && l.origin == last.origin &&
         l.weeklyOnlyPlan == last.weeklyOnlyPlan && l.time - last.time < 45,
         let n = quotas[k]?.count, n >= 2, let prior = quotas[k]?[n-2],
         prior.used == last.used && prior.reset == last.reset && prior.origin == l.origin &&
         prior.weeklyOnlyPlan == l.weeklyOnlyPlan && l.time - prior.time < 90 {
        quotas[k]?[n-1] = l
        paceCache[k] = nil
        traceCache[k] = nil
        needsSave = true
        return
      }
    }
    paceCache[k] = nil
    traceCache[k] = nil
    quotas[k, default: []].append(l)
    if (quotas[k]?.count ?? 0) > 2500 { quotas[k]?.removeFirst(500) }
    needsSave = true
  }
  private var cachedTimeline: Timeline?
  func snapshot(reuseTimeline: Bool = false, activityOnly: Bool = false) -> ViewData {
    let dates = (-6...0).map { midnight(now, $0) }
    var daily = dates.map { Bar(id: $0) }
    let hours = AnalyticsClock.recentHours(through:now,in:calendar.timeZone)
    var hourly = hours.map { Bar(id:$0) }
    var week = blank(), fiveHours = blank()
    var pace = 0
    var forecast = 0
    let end = now - now % 60
    for (t, rows) in buckets {
      guard let i = dates.lastIndex(where: { $0 <= t }) else { continue }
      let j = t >= hours[0] ? hours.lastIndex(where:{ $0 <= t }) : nil
      for (p, c) in rows {
        daily[i].rows[p] += c
        week[p] += c
        if t >= end-18000 && t < end { fiveHours[p] += c }
        if let j { hourly[j].rows[p] += c }
        if t >= end - 900 && t < end { pace += c.total }
        if t >= end - 3600 && t < end { forecast += c.total }
      }
    }
    recentFacts.removeAll { $0.time <= now - 1800 }
    var activity = [String: Activity]()
    var localRates=[String:Report.Values]()
    for f in recentFacts {
      activity[f.session, default: Activity()].add(f, now: now)
      // A dedicated feed can contain Ollama cloud requests. Keep those in
      // the source totals but never count them as local inference work.
      if AgentActivity.inReviewWindow(f.time,now:now) && sources[f.source].kind == 6 &&
         f.counts.telemetry?["remote-execution"] != 1 {
        localRates[keys[f.source]+" "+f.model,default:Report.Values()].add(f.counts)
      }
    }
    for key in children.keys {
      let fresh = (children[key] ?? [:]).filter { $0.value.time > now - 120 }
      children[key] = fresh.isEmpty ? nil : fresh
    }
    var agents = [Agent]()
    for (k, var a) in lastSeen where a.last >= today || a.last > now - 1800 || a.running {
      // Qt already has today's session buckets and labels. Skip constructing
      // inactive rows which the live activity window would immediately drop.
      if activityOnly && !a.running && a.last < now - 1800 && children[k] == nil && activity[k] == nil {
        continue
      }
      a.counts = sessions[k] ?? Counts()
      if let detail = activity[k] {
        a.last15m = detail.current.counts
        a.previous15m = detail.previous.counts
        if detail.current.requests > 0 {
          a.last15m?.cacheCoverage = CacheCoverage(known:detail.current.cacheKnown, records:detail.current.requests)
        }
        if detail.previous.requests > 0 {
          a.previous15m?.cacheCoverage = CacheCoverage(known:detail.previous.cacheKnown, records:detail.previous.requests)
        }
        a.records15m = detail.current.requests
        a.models15m = detail.byModel
      }
      let v = activity[k]?.current
      var review = AgentReview(failed:v?.sums["failed"] ?? 0,blocked:v?.sums["blocked"] ?? 0,
        limited:v?.sums["limited"] ?? 0,reported:v?.known("failed") ?? 0,
        longRun:am_long_run(a.running,Int64(a.busySince ?? 0),Int64(now)))
      if activity[k]?.cacheCoverageComplete == true, let p=a.previous15m, let c=a.last15m,
        am_cache_drop(Int64(p.fresh),Int64(p.cached),Int64(c.fresh),Int64(c.cached)) {
        review.cacheBeforePct=Int((100*Double(p.cached)/(Double(p.cached)+Double(p.fresh))).rounded())
        review.cacheAfterPct=Int((100*Double(c.cached)/(Double(c.cached)+Double(c.fresh))).rounded())
      }
      a.review = review.flagged || review.reported>0 ? review : nil
      a.children = children[k]?.values.sorted { $0.time > $1.time }
      if let child = a.children?.first { a.last = max(a.last,child.time) }
      agents.append(a)
    }
    agents.sort { $0.last == $1.last ? $0.id < $1.id : $0.last > $1.last }
    var limits = [Sample]()
    var risks = [String: Int]()
    var paces = [String:QuotaPace]()
    for k in quotas.keys.sorted() {
      guard let samples = quotas[k], let l = samples.last else { continue }
      limits.append(l)
      guard let reading = self.pace(l,at:now) else { continue }
      paces[k] = reading
      if let duration = reading.remainingSeconds { risks[k] = reading.asOf + duration }
    }
    let days = Dictionary(uniqueKeysWithValues: daily.map { (dayKey($0.id), $0.value) })
    var meter = Meter(
      updated: now, today: daily[6].rows, week: week,
      recent: agents.filter { $0.visible("recent",now:now) }, perMinute: pace / 15,
      projectedHour: forecast, limits: limits, exhaust: risks, days: days, models: models,
      problems: issues.sorted(),quietReview:agents.filter { $0.review?.flagged == true &&
        $0.visible("attention",now:now) && !$0.visible("recent",now:now) },costs:costs,fiveHourTokens:fiveHours)
    meter.profileKeys=keys
    meter.quotaPace = paces
    meter.cacheKnownToday = cacheKnown
    meter.usageIncrease = EngineDiagnostics.usageIncrease(activity, agents: lastSeen)
    if reuseTimeline, let time = cachedTimeline, time.minuteStart == end - 899 * 60 {
      return ViewData(localRates:localRates,activity:activity,meter:meter,time:time,hourly:hourly,daily:daily,agents:agents)
    }
    let start = end - 899 * 60
    let minutes = (0..<900).map { j -> [Int] in
      let group = buckets[start + j * 60]
      return providers.indices.map { group?[$0]?.total ?? 0 }
    }
    func values(_ bar: Bar) -> [Int] { [bar.id] + bar.rows.map { $0.total } }
    let series = Timeline(
      minuteStart: start, minutes: minutes, hours: hourly.map(values), days: daily.map(values))
    cachedTimeline = series
    return ViewData(
      localRates:localRates, activity: activity, meter: meter, time: series, hourly: hourly, daily: daily, agents: agents)
  }
}
