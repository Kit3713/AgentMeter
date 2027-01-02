import Foundation

/// Observation times come from the reporting producer. Polling an unchanged
/// file never advances a sustained watch.
struct TimerObservation:Codable,Equatable,Sendable {
  let state:String
  var since:Int? = nil
  var through:Int? = nil
  var value:Double? = nil
  var triggeredAt:Int? = nil
  var source:String
  var reset:Int? = nil

  static let unavailable = Self(state:"unavailable",source:"archive")
  var valid:Bool {
    guard ["archive","dashboard","quota","waiting"].contains(source),
          [since,through,triggeredAt,reset].compactMap({ $0 }).allSatisfy({ (1...4_102_444_800).contains($0) })
    else { return false }
    if state == "unavailable" || state == "stale" {
      return (state == "stale" || through == nil) && since == nil && value == nil && triggeredAt == nil && reset == nil
    }
    guard let through, let value, value.isFinite, (0...1e15).contains(value),
          reset.map({ $0 > through }) != false else { return false }
    if state == "clear" { return since == nil && triggeredAt == nil }
    guard let since, since <= through else { return false }
    if state == "observing" { return triggeredAt == nil }
    return state == "triggered" && triggeredAt == through
  }
  var json:ObjectMap {
    var fields:ObjectMap = ["state":state,"source":source]
    fields["since"] = since
    fields["through"] = through
    fields["value"] = value
    fields["triggeredAt"] = triggeredAt
    fields["reset"] = reset
    return fields
  }
}

enum TimerEvidence {
  private struct Input:Sendable {
    let meter:Meter?
    let impact:Impact?
    let source:String
  }
  @TaskLocal private static var live:Input?

  static func withReadings<T>(meter:Meter?,impact:Impact?,source:String = "dashboard",_ action:() throws -> T) rethrows -> T {
    try $live.withValue(Input(meter:meter,impact:impact,source:source == "archive" ? "archive":"dashboard"),operation:action)
  }

  static func tokens(_ input:Int,_ cached:Int,_ output:Int) -> Int? {
    guard (0...1_000_000_000_000_000).contains(input),
          (0...1_000_000_000_000_000).contains(cached),
          (0...1_000_000_000_000_000).contains(output) else { return nil }
    let total = input+cached+output
    return total <= 1_000_000_000_000_000 ? total : nil
  }

  private struct Signal {
    let source:String
    var through:Int? = nil
    var value:Double? = nil
    var start:Int? = nil
    var reset:Int? = nil
    var gap = 90
    var boundary:Int? = nil
    var lastActivity:Int? = nil
    var interrupted = false
    var stale = false
    var absent = false

    func observation(_ timer:WatchdogTimer,_ watch:TimerWatch,now:Int) -> TimerObservation {
      let anchor = timer.checkedAt
      if let prior = timer.observation, let end = prior.through, prior.valid, end > (through ?? 0),
         through != nil || (absent && TimerEvidence.live == nil && !watch.watchesRemaining),
         now-end <= 90, end >= anchor, end <= now, (prior.reset ?? Int.max) > now,
         prior.state == "observing" || prior.state == "clear" {
        // A status read can see a disk snapshot older than the last direct
        // collector delivery. Never replace a verified later observation.
        return prior
      }
      if stale {
        let stamp = through.flatMap { (anchor...now).contains($0) ? $0:nil }
        return TimerObservation(state:"stale",through:stamp,source:source)
      }
      guard let through, (anchor...now).contains(through), let value, value.isFinite,
            (0...1e15).contains(value), reset.map({ $0 > now }) != false else {
        return TimerObservation(state:"unavailable",source:source)
      }
      let idle = watch.metric == "inactive"
      let passes = watch.above.map { watch.atLeast ? value >= $0 : value > $0 } ?? idle
      if !passes || (idle && lastActivity == through) {
        return TimerObservation(state:"clear",through:through,value:value,source:source,reset:reset)
      }
      var since = max(anchor,start ?? through)
      if !interrupted, let prior = timer.observation, prior.valid, prior.state == "observing",
         prior.source == source, prior.reset == reset, let beginning = prior.since, let end = prior.through,
         beginning >= anchor, through >= end, through-end <= gap,
         continuous(watch,previous:prior,value:value,through:through) {
        since = min(since,beginning)
      }
      if let lastActivity { since = max(since,lastActivity) }
      guard since <= through else { return TimerObservation(state:"unavailable",source:source) }
      let elapsed = through-since
      let trigger = elapsed >= timer.durationSeconds
      return TimerObservation(state:trigger ? "triggered":"observing",since:since,through:through,
                              value:idle ? Double(elapsed):value,triggeredAt:trigger ? through:nil,
                              source:source,reset:reset)
    }

    private func continuous(_ watch:TimerWatch,previous:TimerObservation,value:Double,through:Int) -> Bool {
      guard let old = previous.value else { return false }
      // Consumption lowers remaining allowance. A refill, correction at the
      // same timestamp or changed reset cannot carry a prior hold forward.
      if watch.watchesRemaining {
        if let boundary, let since = previous.since, since < boundary { return false }
        return value <= old && (previous.through != through || value == old)
      }
      if watch.metric.hasPrefix("quota-") || watch.metric == "tokens-today" { return value >= old }
      return true
    }
  }

  private static func metric(_ name:String,impact:Impact?,source:String,now:Int) -> Signal {
    let missing = Signal(source:source)
    guard let impact else { return Signal(source:source,absent:true) }
    let load = impact.load
    guard load.t > 0, load.t <= now else { return missing }
    guard now-load.t <= 90 else { return Signal(source:source,through:load.t,stale:true) }
    guard (0.1...95).contains(load.seconds), (1...65536).contains(load.cores) else { return missing }
    let value:Double
    switch name {
    case "system-cpu":
      guard let cpu = load.systemCPU, (0...100).contains(cpu) else { return missing }
      value = cpu
    case "ai-cpu":
      if impact.noAIDetected == true { value = 0 }
      else {
        guard load.processScopeComplete != false, load.sampleSkew != true,
              load.linked == nil || load.linked == load.measuredCPU,
              let cpu = load.machineShare, (0...100).contains(cpu) else { return missing }
        value = cpu
      }
    case "local-watts","ai-watts":
      guard let power = load.power, power.valid, power.coverage == 1, power.attributed == 1, !power.partial,
            let watts = name == "local-watts" ? power.localTotalW : power.aiW else { return missing }
      value = watts
    case "host-writes":
      guard let bytes = load.diskWrite, bytes >= 0 else { return missing }
      value = Double(bytes)/load.seconds
    case "ai-writes":
      guard StorageEvidence.kind == "storage", load.processScopeComplete != false else { return missing }
      if impact.noAIDetected == true { value = 0 }
      else {
        guard let bytes = load.written, bytes >= 0, (load.linked ?? 0) <= impact.rows.count,
              impact.rows.allSatisfy({ $0.written != nil && $0.taskIOPartial != true }) else { return missing }
        value = Double(bytes)/load.seconds
      }
    default: return missing
    }
    let duration = Int(load.seconds.rounded(.down))
    return Signal(source:source,through:load.t,value:value,start:load.t-duration,gap:duration+1)
  }

  private static func allowance(_ watch:TimerWatch,meter:Meter?,read:QuotaReadings?,now:Int) -> Signal {
    let missing = Signal(source:"quota")
    guard let provider = watch.provider.flatMap({ keys.firstIndex(of:$0) }), QuotaPolicy.supported(provider) else { return missing }
    let minutes = watch.metric.hasSuffix("5h") ? 300 : 10080
    let sample = read.map { $0.values[QuotaBridge.key(provider,minutes)] } ?? meter?.limit(provider,minutes)
    guard let sample else { return Signal(source:"quota",absent:read?.status == "missing") }
    guard QuotaPolicy.valid(sample), sample.time <= now,
          read != nil || meter?.matchesQuotaBinding(sample) == true else { return missing }
    guard sample.valid(now) else { return Signal(source:"quota",through:sample.time,stale:true) }
    let value:Double
    if watch.metric.hasPrefix("pace-") {
      let pace = read.map { $0.timerPace(sample,at:now) } ?? meter?.pace(provider,minutes,at:now)
      guard let pace,
            pace.asOf == sample.time, pace.usedPct == sample.used, pace.reset == sample.reset else { return missing }
      if let speed = pace.pointsPerHour { value = speed }
      else if pace.state == "idle" { value = 0 }
      else { return missing }
    } else { value = watch.watchesRemaining ? TimerWatch.remaining(used:sample.used) : sample.used }
    // The longest normal automatic check is five minutes, plus one
    // collector tick. A longer silence cannot prove a sustained condition.
    let gap = 360
    var boundary:Int?
    if watch.watchesRemaining {
      // A refill followed by more usage can look like ordinary consumption
      // at the two endpoints. Do not bridge a known intervening correction.
      let begin = sample.time-gap
      let earlier = read?.timerHistory(sample,since:begin) ?? meter?.retainedQuotaSamples(sample) ?? []
      var previous:Sample?
      let points = earlier.filter { $0.time >= begin && $0.time <= sample.time && QuotaPolicy.valid($0) }
      for point in points.sorted(by:{ $0.time < $1.time }) + [sample] {
        if point.beginsPaceInterval == true { boundary = point.time }
        if let previous, QuotaPace.newInterval(point,after:previous) ||
            (point.time == previous.time && point.used != previous.used) { boundary = point.time }
        previous = point
      }
    }
    return Signal(source:"quota",through:sample.time,value:value,reset:sample.reset,gap:gap,boundary:boundary,
                  interrupted:sample.beginsPaceInterval == true)
  }

  private static func waiting(_ watch:TimerWatch,meter:Meter?,impact:Impact?,headless:HeadlessSample?,now:Int,
                              orderedStarts:inout [Int]?) -> Signal {
    let info:FleetWaiting?
    if let headless { info = headless.partial ? nil : headless.waiting }
    else if let meter, let impact { info = FleetWaiting.capture(meter,impact) }
    else { info = nil }
    guard let info, info.observed <= now, info.valid(at:info.observed) else {
      return Signal(source:"waiting",absent:meter == nil && headless == nil && impact == nil)
    }
    guard now-info.observed <= 90 else { return Signal(source:"waiting",through:info.observed,stale:true) }
    let count = info.tools.first?.count ?? 0
    let required = Int(watch.above ?? 0) + (watch.atLeast ? 0:1)
    var began:Int?
    if required > 0, count >= required {
      // The first k currently waiting sessions have overlapped only since
      // the kth oldest began. Equal counts across polls can hide replacements.
      if required == 1 { began = info.tools.first?.oldestWaitSince }
      else {
        if orderedStarts == nil {
          let starts = headless == nil ? meter?.waiting?.map(\.last) : headless?.timerWaitStarts
          orderedStarts = starts?.sorted()
        }
        guard let starts = orderedStarts, starts.count == count,
              starts.first == info.tools.first?.oldestWaitSince,
              let newest = starts.last, newest <= info.observed else { return Signal(source:"waiting") }
        began = starts[required-1]
      }
    }
    return Signal(source:"waiting",through:info.observed,value:Double(count),start:began,interrupted:began != nil)
  }

  private static func usage(_ watch:TimerWatch,now:Int,meter:Meter?,source:String,
                            db:Archive?,settings:[String:Int],floor:Int,coverage:Int?) -> Signal {
    let eligible = sources.indices.filter { index in
      guard sources[index].enabled else { return false }
      if watch.provider == "LOCAL" { return sources[index].kind == 6 }
      return watch.provider == nil || watch.provider == keys[index]
    }
    let missing = Signal(source:"archive")
    guard !eligible.isEmpty else { return missing }
    guard meter?.problems.isEmpty != false else { return missing }
    let ready = meter
    let indexed = max(settings["lastIndexed"] ?? 0,settings["lastSampledIndex"] ?? 0)
    let stamp = ready?.updated ?? indexed
    guard stamp > 0, stamp <= now else { return Signal(source:"archive",absent:stamp == 0) }
    guard now-stamp <= 90 else { return Signal(source:"archive",through:stamp,stale:true) }
    let detected = eligible.contains(where:Set(available).contains)
    if watch.metric == "tokens-today", let ready {
      guard midnight(ready.updated) == midnight(now) else { return missing }
      var sum = 0
      for provider in eligible {
        let c = ready.today[provider]
        guard let total = tokens(c.fresh,c.cached,c.output), total <= 1_000_000_000_000_000-sum else { return missing }
        sum += total
      }
      guard detected || sum > 0 else { return missing }
      return Signal(source:source,through:stamp,value:Double(sum),reset:midnight(stamp,1))
    }
    guard let db, settings["partial"] == 0 || (ready != nil && settings["partial"] == nil) else { return missing }
    let cutoff = settings["retentionCutoff"] ?? 0
    do {
      if watch.metric == "inactive" {
        guard detected, let provider = eligible.first, eligible.count == 1, floor <= stamp else { return missing }
        let begin = max(floor,cutoff)
        let last = try db.timerLastActivity(provider,from:begin,through:stamp)
        return Signal(source:"archive",through:stamp,value:0,start:max(begin,coverage ?? stamp),
                      lastActivity:max(last ?? begin,begin))
      }
      let minute = watch.metric == "tokens-minute"
      let end = minute ? stamp-stamp%60 : stamp
      let begin = minute ? end-60 : midnight(stamp)
      guard begin >= cutoff, minute || begin == midnight(now),
            let count = try db.timerTokenCount(eligible,from:begin,until:minute ? end:end+1,generation:settings["generation"] ?? 0),
            detected || count > 0 else { return missing }
      return Signal(source:"archive",through:end,value:Double(count),start:minute ? begin:nil,
                    reset:minute ? nil:midnight(stamp,1),gap:minute ? 60:90)
    } catch { return missing }
  }

  /// Batch repeated conditions by data source. Nothing here can start a
  /// sampler, walk transcripts, change the archive, or launch a provider.
  static func evaluate(_ timers:[WatchdogTimer],now:Int) throws -> [String:TimerObservation] {
    guard (1...WatchdogTimer.lastTime).contains(now), timers.count <= 256 else { return [:] }
    let active = timers.filter { $0.mode == "condition" && $0.state == "active" && $0.valid(at:now) }
    let watches = active.compactMap(\.watch)
    guard !watches.isEmpty else { return [:] }
    let names = Set(watches.map(\.metric))
    let tokenNames:Set<String> = ["tokens-today","tokens-minute","inactive"]
    let needsUsage = !names.isDisjoint(with:tokenNames)
    let needsLoad = !names.isDisjoint(with:["system-cpu","ai-cpu","ai-watts","local-watts","host-writes","ai-writes","waiting"])
    let needMeter = needsUsage || names.contains("waiting")
    let input = live ?? Input(meter:needMeter ? ExecutionSnapshot.read(Meter.self,cache) : nil,
                              impact:needsLoad ? ExecutionSnapshot.read(Impact.self,Impact.file) : nil,source:"dashboard")
    let meter = input.meter.flatMap { MonitorCommand.valid($0) && (now-90...now).contains($0.updated) ? $0:nil }
    let needsHeadless = needsLoad && live == nil && ExecutionSnapshot.state(input.impact?.load.t,now:now) != "fresh"
    let headless = needsHeadless || (input.source == "archive" && names.contains("waiting"))
      ? HeadlessSample.read(now:now) : nil
    let impact = headless?.impact ?? input.impact
    let quotaProfiles = Set(watches.filter { $0.metric.hasPrefix("quota-") || $0.metric.hasPrefix("pace-") }
      .compactMap { watch in watch.provider.flatMap { keys.firstIndex(of:$0) } })
    let read = !quotaProfiles.isEmpty && (meter == nil || live == nil)
      ? QuotaReadings(Array(quotaProfiles),now:now,latest:true) : nil
    let quiet = active.filter { $0.watch?.metric == "inactive" }
    let first = quiet.map(\.checkedAt).min()
    var observations = [String:TimerObservation]()
    var signals = [String:Signal]()
    var waitStarts:[Int]?
    func collect(_ archive:Archive?,settings:[String:Int]) {
      let stamp = meter?.updated ?? max(settings["lastIndexed"] ?? 0,settings["lastSampledIndex"] ?? 0)
      let recover = quiet.filter { timer in
        guard let evidence = timer.observation, evidence.state == "observing", let end = evidence.through else { return true }
        return end > stamp || stamp-end > 90
      }.map(\.checkedAt).min()
      let coverage = recover.flatMap { start in
        try? archive?.timerCoverageStart(from:start,through:stamp,paired:settings["lastSampledIndex"])
      }
      for timer in active {
        guard let watch = timer.watch else { continue }
        let name = watch.metric
        let key = name + "/" + (watch.provider ?? "")
        let signal:Signal
        if name == "waiting" {
          signal = waiting(watch,meter:meter,impact:impact,headless:headless,now:now,orderedStarts:&waitStarts)
        } else if let known = signals[key] { signal = known }
        else {
          if tokenNames.contains(name) {
            signal = usage(watch,now:now,meter:meter,source:input.source,db:archive,
                           settings:settings,floor:first ?? now,coverage:coverage)
          } else if name.hasPrefix("pace-") || name.hasPrefix("quota-") {
            signal = allowance(watch,meter:meter,read:read,now:now)
          } else {
            signal = metric(name,impact:impact,source:headless == nil ? input.source:"archive",now:now)
          }
          signals[key] = signal
        }
        let result = signal.observation(timer,watch,now:now)
        observations[timer.id] = result.valid ? result : .unavailable
      }
    }
    let needsArchive = names.contains("inactive") || names.contains("tokens-minute") || (names.contains("tokens-today") && meter == nil)
    if needsArchive, let db = try? Archive(resolveSessions:false) {
      do { try db.withSnapshot { collect(db,settings:try db.settings()) } }
      catch { collect(nil,settings:[:]) }
    } else { collect(nil,settings:[:]) }
    return observations
  }
}
