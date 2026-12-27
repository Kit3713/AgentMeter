import Foundation
import AgentMeterCore

/// Per-reader caches. Serializing the reader leaves independent date-range
/// queries free to read their own consistent SQLite snapshot.
final class DesktopSession {
  private let lock = NSLock()
  private let indexCache = UsageIndex.Cache()
  private var history: History?
  private var prior: EngineContext?
  private var generation: Int?
  private var period: Range<Int>?
  private var priorLive = false
  private var priorLocalOnly = false
  private var nextEvent: Int?
  private var nextMinute = 0
  private var lastPublish = 0
  private let savingsReader = Savings.Reader()
  private var firstLocal: Int?
  private var localUsage = [[String:Int]]()
  private var calendarUsage = [[String:Int]]()
  private var localComparison = ObjectMap()
  private var widgetComparison = ObjectMap()
  private var names = [String:String]()
  private var limits = [Sample]()
  private var truncated = false
  private var reporting: (reporter: MachineCommand.Reporter, home: URL, support: URL, sources: [Source])?

  private func object<T:Encodable>(_ item:T) throws -> ObjectMap {
    let data = try JSONEncoder().encode(item)
    guard let result = try JSONSerialization.jsonObject(with:data) as? ObjectMap else {
      throw EngineFailure("Invalid desktop measurement.",2)
    }
    return result
  }

  func project(_ input:ObjectMap, owner:UnsafeMutableRawPointer?, visitor:@escaping AMVisitBucketV1,
               report:MachineCommand.Options? = nil) throws -> ObjectMap {
    lock.lock()
    defer { lock.unlock() }
    if let report, input["prepare"] as? Bool == true, let context = EngineContext.active {
      guard !report.announce else { throw EngineFailure("Use the native macOS CLI for --announce.") }
      let reporter = try MachineCommand.Reporter(report,now:epoch())
      reporting = (reporter,context.home,context.support,context.sources)
      return ["name":reporter.name, "interval":report.interval, "folder":report.folder?.path ?? ""]
    }
    guard let context = EngineContext.active,
          let start = input["from"] as? Int, let end = input["until"] as? Int,
          let now = input["now"] as? Int, now > 0, now < 253_402_300_799,
          start >= 0, start < end, end <= now+1,
          let cores = input["cores"] as? Int, (1...65536).contains(cores) else {
      throw EngineFailure("Invalid desktop measurement range.")
    }
    let current = input["live"] as? Bool == true
    let collecting = current && input["collect"] as? Bool == true
    let localOnly = input["localOnly"] as? Bool == true
    let impact = Impact.desktop(input["impact"] as? ObjectMap ?? [:], at:now, cores:cores)
    if report != nil || reporting != nil {
      // Report sessions cannot fall through to ingestion, even on a malformed
      // second request. Never reuse ephemeral cursors across profiles.
      guard let reporting, reporting.reporter.options == report, input["resourcesOnly"] as? Bool == true,
            reporting.home == context.home, reporting.support == context.support,
            reporting.sources == context.sources else { throw EngineFailure("Report configuration changed.",2) }
      #if os(Windows)
      let platform = "Windows"
      #elseif os(macOS)
      let platform = "macOS"
      #else
      let platform = "Linux"
      #endif
      let data = try reporting.reporter.encode(impact,platform:platform)
      return ["text":data.map { String(decoding:$0,as:UTF8.self) } ?? ""]
    }
    if input["resourcesOnly"] as? Bool == true {
      return ["impact":try object(impact)]
    }
    let sample = collecting && now >= nextMinute && impact.load.seconds > 0
    let update = try UsageIndex.update(now:now, budgetMS:input["unlimited"] as? Bool == true ? 0 : 400,
                                       localOnly:localOnly, samples:sample ? [impact.load] : [], cache:indexCache)
    if sample && !update.busy { nextMinute = now - now%60 + 60 }
    let db = try Archive(resolveSessions:!localOnly)
    var response: ObjectMap = ["index":update.json, "impact":try object(impact)]
    let profileChanged = prior?.home != context.home || prior?.support != context.support ||
                         prior?.sources != context.sources || priorLive != current || priorLocalOnly != localOnly ||
                         prior?.pricing.matches(context.pricing) != true
    do {
      try db.withSnapshot {
        let version = try db.generation()
        let reset = profileChanged || period?.lowerBound != start || end < (period?.upperBound ?? 0)
        let changed = try generation.map { try db.dirtyStart(since:$0) } ?? 0
        var earliest = reset || generation == nil ? 0 : changed
        // A second append must not hide an earlier, still-future record.
        if let upcoming = nextEvent, upcoming < end || earliest != nil {
          earliest = min(earliest ?? upcoming, upcoming)
        }
        if generation != version || reset {
          limits = try db.quotaSamples(now - 86_400, now+1)
        }
        if let dirty = earliest {
          let from = max(start,dirty - dirty % 60)
          let rebuild = dirty == 0 || dirty < start || reset || history == nil
          if rebuild {
            let h = History()
            h.tick(now)
            h.restoring = true
            history = h
            names = db.names()
            truncated = false
          }
          if !localOnly {
            guard let h = history else { throw EngineFailure("Missing desktop history.",2) }
            h.tick(now)
            var buckets = DesktopBuckets(owner:owner, visit:visitor)
            // Only the projected sessions need labels. A quiet session can
            // still be searched after it leaves the active half-hour window.
            var titles = [String:[String:String]]()
            response["replaceFrom"] = from/60
            nextEvent = nil
            // Include the previous half hour across midnight in activity
            // windows, without projecting yesterday's events into today's bars.
            let lower = current && rebuild ? min(start, now - now % 60 - 1800) : from
            if current && rebuild { h.buckets = try db.minuteTotals(h.since,lower) }
            let upper = current ? now+121 : end
            try db.visit(lower,upper,helpers:true) { id,f in
              if f.time >= end {
                nextEvent = min(nextEvent ?? f.time, f.time)
                return
              }
              if f.time >= from {
                buckets.add(f)
                if !buckets.truncated, let title = names[f.session] {
                  let local = String(f.session.dropFirst(keys[f.source].count+1))
                  titles[sources[f.source].desktopName,default:[:]][local] = title
                }
              }
              guard current else { return }
              h.record(id,f.source,f.model,f.session,f.time,f.counts,turnKey:f.turnKey)
              if let helper = f.helper { h.child(f.session,helper,f.time,f.model) }
            }
            buckets.flush()
            if !titles.isEmpty { response["sessionNames"] = titles }
            truncated = truncated || buckets.truncated
          }
          if current && !Savings.indices.isEmpty {
            let estimates = try savingsReader.read(db, now)
            let usage = estimates.rolling
            firstLocal = usage.first
            localUsage = usage.first == nil ? [] : usage.numeric
            calendarUsage = usage.first == nil ? [] : Array(estimates.calendar.numeric[1...2])
            localComparison = usage.first == nil ? [:] : usage.comparison(display: true)
            widgetComparison = usage.first == nil ? [:] : estimates.calendar.widget
          } else {
            firstLocal = nil
            localUsage = []
            calendarUsage = []
            localComparison = [:]
            widgetComparison = [:]
          }
        }
        if current && !localOnly, let h = history {
          h.tick(now)
          h.issues.removeAll()
          if update.partial { h.issues.insert("Usage index is incomplete.") }
          if truncated { h.issues.insert("Display limit reached. Narrow the requested period.") }
          response["quotas"] = try QuotaBridge.local(input["quotas"] as? ObjectMap ?? [:],now:now,
                                                     samples:limits,history:h)
          let waiting = try Self.applySignals(h, db:db, signals:input["signals"] as? [ObjectMap] ?? [], impact:impact)
          let view = h.snapshot(reuseTimeline:true,activityOnly:true)
          var meter = view.meter
          meter.waiting = waiting
          if !waiting.isEmpty {
            let ids = Set(waiting.map(\.id))
            meter.recent.removeAll { ids.contains($0.id) }
            meter.quietReview?.removeAll { ids.contains($0.id) }
          }
          meter.attach(impact)
          response["meter"] = try object(meter)
          response["estimates"] = meter.estimatedByProvider
          response["active"] = try active(view, meter:meter)
          response["localRates"] = rates(view.localRates)
          if collecting && !update.busy && (now-lastPublish >= 15 || now < lastPublish) {
            do {
              try JSONEncoder().encode(impact).write(to:Impact.file, options:.atomic)
              try JSONEncoder().encode(meter).write(to:cache,options:.atomic)
              lastPublish = now
            } catch { response["cacheError"] = true }
          }
        }
        generation = version
        prior = context
        priorLive = current
        priorLocalOnly = localOnly
        period = start..<end
      }
    } catch {
      generation = nil
      history = nil
      throw error
    }
    response["truncated"] = truncated
    response["localUsage"] = localUsage
    response["calendarUsage"] = calendarUsage
    response["localComparison"] = localComparison
    response["widgetComparison"] = widgetComparison
    response["firstLocal"] = firstLocal
    return response
  }

  static func applySignals(_ h:History, db:Archive, signals:[ObjectMap], impact:Impact?) throws -> [Agent] {
    for (id,a) in h.lastSeen where a.running {
      h.lastSeen[id]?.running = false
      h.lastSeen[id]?.signal = nil
      h.lastSeen[id]?.processID = nil
      h.lastSeen[id]?.processBorn = nil
      h.lastSeen[id]?.busySince = nil
      h.lastSeen[id]?.jobs = nil
      h.lastSeen[id]?.jobsPartial = nil
    }
    var turns = [String:ExecutionTurn]()
    try db.visitTurns(h.now-21600,h.now+1) { turn in
      let old = turns[turn.session]
      let previous = old?.started ?? old?.ended ?? 0
      let at = turn.started ?? turn.ended ?? 0
      // A late end marker for an older turn must not close a newer turn.
      if previous > at || (previous == at && old?.ended == nil && turn.ended != nil) { return }
      turns[turn.session] = turn
    }
    for (id,turn) in turns {
      let last = h.lastSeen[id]?.last ?? 0
      let t = turn.ended ?? turn.started ?? 0
      guard max(t,last) >= h.now-900 else { continue }
      if let end = turn.ended {
        if end >= last { h.turn(id,turn.source,end,false,archivedKey:turn.key) }
      } else if let start = turn.started {
        h.turn(id,turn.source,max(start,last),true,archivedKey:turn.key)
        h.lastSeen[id]?.busySince = start
      }
    }
    var waiting = [Agent]()
    for entry in signals {
      guard let key = entry["key"] as? String, let index = keys.firstIndex(of:key), sources[index].kind == 1,
            let alias = entry["session"] as? String, !alias.isEmpty,
            let pid = entry["pid"] as? Int, pid > 0,
            let process = impact?.rows.first(where:{ $0.id == pid && !$0.child && $0.provider == "Claude" }),
            let status = entry["status"] as? String else { continue }
      let id = key + "-" + alias.suffix(10)
      let start = entry["at"] as? Int ?? 0
      let jobs = (entry["jobs"] as? [ObjectMap] ?? []).compactMap { row -> TerminalJob? in
        guard let job = row["id"] as? String, let pid = row["pid"] as? Int,
              let began = row["start"] as? Int, let tools = row["tools"] as? [String] else { return nil }
        return TerminalJob(id:job,pid:pid,start:began,tools:tools,
                           processBorn:(row["born"] as? String).flatMap(UInt64.init))
      }
      let verified = entry["verified"] as? Bool == true
      if let signal = ExecutionSnapshot.waitSignal(status), verified, start >= (h.lastSeen[id]?.last ?? 0),
         start > 0, start <= h.now, let born = process.born {
        waiting.append(Agent(jobs:jobs,processBorn:born,signal:signal,processID:pid,id:id,
                             provider:index,model:h.lastSeen[id]?.model ?? "Claude",last:start))
      } else if status == "busy" || !jobs.isEmpty {
        h.claudeBusy(id,start,pid:pid,provider:index)
        if verified { h.lastSeen[id]?.processBorn = process.born }
        if !jobs.isEmpty { h.lastSeen[id]?.jobs = jobs }
      }
    }
    return waiting
  }

  private func active(_ view:ViewData, meter:Meter) throws -> [ObjectMap] {
    let live = Set(meter.recent.map(\.id))
    return try view.agents.compactMap { a in
      guard live.contains(a.id) || a.last >= meter.updated-1800 || a.review?.flagged == true else { return nil }
      let detail = view.activity[a.id]
      var row:ObjectMap = ["provider":sources[a.provider].desktopName, "id":String(a.id.dropFirst(keys[a.provider].count+1)),
        "busy":a.running, "last":a.last, "model":a.model,
        "last15mUncached":detail?.current.counts.uncached ?? 0,
        "last15mOutput":detail?.current.counts.output ?? 0,
        "last15mRecords":detail?.current.requests ?? 0,
        "delta15mUncached":detail?.delta ?? 0]
      row["name"] = names[a.id]
      row["pid"] = a.processID
      row["since"] = a.busySince
      row["ended"] = a.signal == "Codex turn ended"
      if let review = a.review {
        var info = try object(review)
        info["flagged"] = review.flagged
        row["review"] = info
      }
      if let jobs = a.jobs { row["jobs"] = try jobs.map(object) }
      if let children = a.children { row["children"] = try children.map(object) }
      return row
    }
  }

  private func rates(_ values:[String:Report.Values]) -> ObjectMap {
    var rows = ObjectMap()
    for (key,r) in values {
      guard let split = key.firstIndex(of:" "), let index = keys.firstIndex(of:String(key[..<split])) else { continue }
      let model = String(key[key.index(after:split)...])
      var fields = ["records":r.requests, "output":r.counts.output]
      for field in ["prefill-tps","decode-tps","reported-tps"] {
        fields[field] = r.value(field)
        fields[field+"Known"] = r.known(field)
      }
      rows[sources[index].desktopName+" · "+model] = fields
    }
    return rows
  }
}
