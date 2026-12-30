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
  private var collectorProfile: (home: URL, support: URL)?
  private var storageWindow = StorageWindow()
  private var lastPublish = 0
  private var cacheRecovery = ResourceCacheRecovery()
  private let savingsReader = Savings.Reader()
  private var firstLocal: Int?
  private var localUsage = [[String:Int]]()
  private var calendarUsage = [[String:Int]]()
  private var localComparison = ObjectMap()
  private var widgetComparison = ObjectMap()
  private var names = [String:String]()
  private var limits = [Sample]()
  private var quotaHistory = [Sample]()
  private var restoredQuotas = [Sample]()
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
      if let bytes = reporter.published(now:epoch(),platform:FleetInspection.platformName) {
        return ["name":reporter.name,"interval":0,"folder":"","snapshot":String(decoding:bytes,as:UTF8.self)]
      }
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
    var impact = Impact.desktop(input["impact"] as? ObjectMap ?? [:], at:now, cores:cores)
    if current || input["resourcesOnly"] as? Bool == true { PowerEstimator.capture(&impact) }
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
      var fields:ObjectMap = ["impact":try object(impact)]
      fields["noAIDetected"] = impact.noAIDetected
      return fields
    }
    // A date selection in a running dashboard reads the collector's committed
    // snapshot. An explicit CLI --scan may still import on a headless host.
    let archiveOnly = input["archiveOnly"] as? Bool == true
    guard !archiveOnly || (!current && !localOnly && input["collect"] as? Bool != true) else {
      throw EngineFailure("Select an archive range or a live collection.")
    }
    // Pending windows belong to the collector that observed them. Check
    // ownership before UsageIndex can consume a window, including after a
    // read-only query in another context or an interrupted projection.
    if collecting && (collectorProfile?.home != context.home || collectorProfile?.support != context.support) {
      collectorProfile = (context.home, context.support)
      storageWindow = StorageWindow()
      lastPublish = 0
      cacheRecovery = ResourceCacheRecovery()
    }
    // The live meter is resolved later in this transaction. Pair it with the
    // same poll, then write completed windows at the next collector commit.
    var sampledMeter:Meter?
    defer {
      if collecting { storageWindow.observe(impact,profile:context.support,meter:sampledMeter) }
    }
    var update = IndexResult(now:now)
    let inputWindows = input["quotas"] as? ObjectMap ?? [:]
    let receipts = current && !localOnly ? QuotaBridge.localReceipts(at:now) : []
    if !archiveOnly {
      let evidence = collecting && !localOnly
        ? QuotaPatternHistory.evidence(inputWindows,receipts:receipts,now:now) : []
      update = try UsageIndex.update(now:now, budgetMS:input["unlimited"] as? Bool == true ? 0 : 400,
                                     localOnly:localOnly, samples:collecting ? storageWindow.pending : [],
                                     quotaEvidence:evidence,cache:indexCache)
      if collecting && !update.busy { storageWindow.committed() }
    }
    let db = try Archive(resolveSessions:!localOnly)
    var response: ObjectMap = ["index":update.json, "impact":try object(impact)]
    response["noAIDetected"] = impact.noAIDetected
    let profileChanged = prior?.home != context.home || prior?.support != context.support ||
                         prior?.sources != context.sources || priorLive != current || priorLocalOnly != localOnly ||
                         prior?.pricing.matches(context.pricing) != true
    do {
      try db.withSnapshot {
        let version = try db.generation()
        if archiveOnly {
          // Missing coverage on a pre-index archive is unknown. Never turn
          // it into an assertion that every source was imported successfully.
          var coverage = try db.coverage()
          coverage["generation"] = version
          coverage["archiveOnly"] = true
          coverage["partial"] = coverage["partial"] as? Bool ?? true
          response["index"] = coverage
        }
        let reset = profileChanged || period?.lowerBound != start || end < (period?.upperBound ?? 0)
        let changed = try generation.map { try db.dirtyStart(since:$0) } ?? 0
        var earliest = reset || generation == nil ? 0 : changed
        // A second append must not hide an earlier, still-future record.
        if let upcoming = nextEvent, upcoming < end || earliest != nil {
          earliest = min(earliest ?? upcoming, upcoming)
        }
        let newLimits = current && !localOnly && (generation != version || reset)
        var refreshEvidence = newLimits
        if newLimits {
          let series = try db.quotaSeries(Array(sources.indices),now:now)
          quotaHistory = series.observations + series.evidence
          limits = Array(QuotaPolicy.latest(series.observations,now:now,allowStale:true).values)
          if profileChanged {
            restoredQuotas = []
            if let meter = ExecutionSnapshot.read(Meter.self,cache), meter.matchesProfiles {
              restoredQuotas = meter.limits.flatMap { meter.retainedQuotaSamples($0) }
            }
          }
        }
        if let dirty = earliest {
          let from = max(start,dirty - dirty % 60)
          let rebuild = dirty == 0 || dirty < start || reset || history == nil
          if rebuild {
            if current && !localOnly && !profileChanged, let previous = history {
              restoredQuotas = previous.carryQuotaEvidence(restoredQuotas)
              refreshEvidence = true
            }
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
          if refreshEvidence { h.quotaEvidence(quotaHistory + restoredQuotas) }
          h.issues.removeAll()
          if update.partial { h.issues.insert("Usage index is incomplete.") }
          if truncated { h.issues.insert("Display limit reached. Narrow the requested period.") }
          response["quotas"] = try QuotaBridge.local(inputWindows,now:now,samples:limits,history:h,receipts:receipts)
          let waiting = try Self.applySignals(h, db:db, signals:input["signals"] as? [ObjectMap] ?? [], impact:impact)
          var view = h.snapshot(reuseTimeline:true,activityOnly:true)
          view.applyWaiting(waiting)
          var meter = view.meter
          meter.attach(impact)
          sampledMeter = meter
          response["meter"] = try object(meter)
          response["estimates"] = meter.estimatedByProvider
          response["activityTotals"] = meter.activityTotals
          var waits = [ObjectMap]()
          response["active"] = try active(view, meter:meter, waits:&waits)
          response["waiting"] = waits
          response["localRates"] = rates(view.localRates)
          if collecting && !update.busy &&
              (now-lastPublish >= 15 || now < lastPublish || cacheRecovery.shouldPublish(impact.load)) {
            do {
              try StateFile.replace(JSONEncoder().encode(impact),to:Impact.file)
              try StateFile.replace(JSONEncoder().encode(h.cachedMeter(meter)),to:cache)
              cacheRecovery.didPublish(impact.load)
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
    if collecting && !localOnly {
      let timers = TimerEvidence.withReadings(meter:sampledMeter,impact:impact) {
        TimerStore.observe(now:now,deliver:input["notifyTimers"] as? Bool == true)
      }
      response["timers"] = timers.summary?.json
      // Private to the in-process Qt bridge. A notification does not
      // acknowledge a rule and is never forwarded over the local socket.
      if !timers.events.isEmpty {
        response["timerEvents"] = timers.events.map { $0.json(at:now) }
      }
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
    h.clearBusySignals(replayingTurns:true)
    try h.restoreTurnSignals(from:db)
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

  private func active(_ view:ViewData, meter:Meter, waits:inout [ObjectMap]) throws -> [ObjectMap] {
    let live = Set(meter.recent.map(\.id))
    return try view.agents.compactMap { a in
      guard live.contains(a.id) || a.reportedWait == true || a.last >= meter.updated-1800 ||
            a.review?.flagged == true else { return nil }
      let detail = view.activity[a.id]
      var row:ObjectMap = ["provider":sources[a.provider].desktopName, "id":String(a.id.dropFirst(keys[a.provider].count+1)),
        "busy":a.running, "last":a.last, "model":a.model,
        "last15mUncached":detail?.current.counts.uncached ?? 0,
        "last15mOutput":detail?.current.counts.output ?? 0,
        "last15mRecords":detail?.current.requests ?? 0,
        "delta15mUncached":detail?.delta ?? 0]
      row["name"] = names[a.id]
      row["sourceKey"] = keys[a.provider]
      row["localSession"] = sources[a.provider].kind == 6
      row["signal"] = a.signal
      row["waiting"] = a.reportedWait
      row["reviewSummary"] = a.review?.summary
      row["last15mCachePct"] = detail?.current.cacheRate as Any? ?? NSNull()
      row["last15mCacheKnown"] = detail?.current.cacheKnown ?? 0
      row["last15mCachePartial"] = detail?.current.cachePartial ?? false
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
      if a.reportedWait == true { waits.append(row); return nil }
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
