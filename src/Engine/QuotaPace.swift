import Foundation
import AgentMeterCore

/// One allowance on one account. Durations are anchored at the provider
/// observation. A projected depletion time never renews a stale reading.
struct QuotaPace: Codable, Sendable, Equatable {
  let state:String
  let minutes:Int
  let from:Int
  let asOf:Int
  let reset:Int
  private(set) var validUntil:Int
  let samples:Int
  let startUsedPct:Double
  let usedPct:Double
  let pointsPerHour:Double?
  let remainingSeconds:Int?
  private(set) var pattern:QuotaPattern? = nil
  var canExplain:Bool { samples >= 2 && from < asOf }

  static let lookback = 86_400
  static let sampleLimit = 2500
  private static let lastTime = QuotaPolicy.lastTimestamp
  private static let minimumSpan = 900
  private static func span(_ minutes:Int) -> Int { minutes == 300 ? 10_800 : lookback }
  private static func gap(_ minutes:Int) -> Int { minutes == 300 ? 3600 : 21_600 }
  private static func measurable(_ change:Double,seconds:Int,minutes:Int) -> Bool {
    seconds >= minimumSpan && (change >= 1 || (minutes == 10080 && seconds >= 10_800 && change >= 0.25))
  }
  private static func same(_ a:Double,_ b:Double) -> Bool {
    a.isFinite && b.isFinite && abs(a-b) <= 1e-9
  }

  /// The two endpoints determine the reported rate. The intervening samples
  /// establish continuity and rule out a decrease or a reset in between.
  private static func make(minutes:Int, from:Int, asOf:Int, reset:Int, lifetime:Int,
                           samples:Int, start:Double, used:Double,legacy:Bool = false) -> Self? {
    guard QuotaPolicy.windows.contains(minutes), (1...lastTime).contains(from),
          from <= asOf, asOf < reset, reset <= lastTime, asOf-from <= span(minutes),
          samples == 1 || reset-from <= minutes*60+90,
          (0...100).contains(start), (start...100).contains(used),
          (1...sampleLimit).contains(samples), samples <= asOf-from+1,
          (samples == 1) == (asOf == from), samples != 1 || start == used,
          asOf-from <= (samples-1)*gap(minutes) else { return nil }
    let amount = legacy ? (spent:used-start,left:100-used,scale:1.0) : QuotaPolicy.amounts(from:start,to:used)
    let delta = amount.spent/amount.scale, seconds = asOf-from
    let state:String
    var rate:Double?, remaining:Int?
    var deadline = min(reset,asOf+lifetime)
    if used == 100 {
      state = "exhausted"
    } else if seconds >= minimumSpan && delta == 0 {
      state = "idle"
    } else if measurable(delta,seconds:seconds,minutes:minutes) {
      // Derive the duration before rounding the display rate. The bounded
      // interval and minimum change also keep the integer conversion safe.
      // The largest scaled product is 100 × 10^8 × 86,400, below 2^53.
      // Divide last so an exact half second rounds to the correct second.
      let estimate = amount.left*Double(seconds)/amount.spent
      guard let whole = Int(exactly:estimate.rounded()), whole >= 0 else { return nil }
      let duration = max(1,whole)
      remaining = duration
      rate = amount.spent*3600/(amount.scale*Double(seconds))
      state = duration < reset-asOf ? "projected" : "reset-first"
      deadline = min(deadline,asOf+duration)
    } else {
      state = "insufficient"
    }
    return Self(state:state,minutes:minutes,from:from,asOf:asOf,reset:reset,validUntil:deadline,
                samples:samples,startUsedPct:start,usedPct:used,pointsPerHour:rate,remainingSeconds:remaining)
  }

  var json:ObjectMap {
    var row:ObjectMap = ["state":state,"minutes":minutes,"from":from,"asOf":asOf,"reset":reset,
                         "validUntil":validUntil,"samples":samples,"startUsedPct":startUsedPct,"usedPct":usedPct]
    row["pointsPerHour"] = pointsPerHour
    row["remainingSeconds"] = remainingSeconds
    row["pattern"] = pattern?.json
    return row
  }

  func withPattern(_ value:QuotaPattern) -> Self? {
    guard pattern == nil, let checked = QuotaPattern.checked(value.json,for:self) else { return nil }
    var enriched = self
    enriched.pattern = checked
    if let seconds = checked.remainingSeconds { enriched.validUntil = min(validUntil,asOf+seconds) }
    return enriched
  }

  /// Recheck both the arithmetic and the parent window on a cached or
  /// received value. No provider names or presentation strings travel here.
  static func checked(_ raw:ObjectMap, window:ObjectMap, at now:Int) -> Self? {
    func integer(_ map:ObjectMap,_ key:String) -> Int? { QuotaPolicy.number(map[key]) as? Int }
    guard (1...lastTime).contains(now), let minutes = integer(raw,"minutes"),
          let first = integer(raw,"from"), let end = integer(raw,"asOf"),
          let reset = integer(raw,"reset"), let deadline = integer(raw,"validUntil"),
          let samples = integer(raw,"samples"), let state = raw["state"] as? String,
          let start = QuotaPolicy.number(raw["startUsedPct"])?.doubleValue,
          let used = QuotaPolicy.number(raw["usedPct"])?.doubleValue,
          now < deadline, end <= now+5, window["uncapped"] as? Bool != true,
          window["state"] == nil || window["state"] as? String == "fresh",
          integer(window,"minutes") == minutes, integer(window,"observed") == end,
          integer(window,"reset") == reset,
          let current = QuotaPolicy.number(window["usedPct"])?.doubleValue, same(used,current) else { return nil }
    if window["remainingPct"] != nil {
      guard let left = QuotaPolicy.number(window["remainingPct"])?.doubleValue,
            same(left,((100-used)*10000).rounded()/10000) || same(left,100-used) else { return nil }
    }
    func validate(legacy:Bool) -> Self? {
      for kind:Int32 in [0,2] {
        guard var p = make(minutes:minutes,from:first,asOf:end,reset:reset,lifetime:Int(am_quota_lifetime(kind)),
                           samples:samples,start:start,used:used,legacy:legacy),
              p.state == state else { continue }
        if let value = raw["pattern"] {
          guard let data = value as? ObjectMap, let forecast = QuotaPattern.checked(data,for:p),
                let enriched = p.withPattern(forecast) else { return nil }
          p = enriched
        }
        guard p.validUntil == deadline, Set(raw.keys) == Set(p.json.keys) else { continue }
        if let rate = p.pointsPerHour {
          guard let supplied = QuotaPolicy.number(raw["pointsPerHour"])?.doubleValue,
                same(rate,supplied), integer(raw,"remainingSeconds") == p.remainingSeconds else { return nil }
        }
        return p
      }
      return nil
    }
    // Through 0.9.2, reporters used binary subtraction directly. Accept a
    // receipt only if its complete old calculation reproduces, including
    // the original expiry. Never grant a blanket one-second tolerance.
    return validate(legacy:false) ?? validate(legacy:true)
  }

  func presentation(at now:Int) -> (title:String,detail:String)? {
    guard (1...Self.lastTime).contains(now), asOf <= now+5, now < validUntil,
          validUntil <= reset, from > 0, from <= asOf else { return nil }
    let interval = duration(asOf-from)
    let count = samples == 1 ? "1 reading" : "\(samples) readings"
    switch state {
    case "exhausted": return ("Allowance used","No allowance remaining · \(count)")
    case "idle": return ("No recent use","No change in \(interval) · \(count)")
    case "insufficient":
      if let estimate = earlySeconds, estimate > max(0,now-asOf) {
        let label = estimate < reset-asOf ?
          "About \(duration(estimate-max(0,now-asOf))) left" : "Reset first"
        return ("Learning pace","Early estimate · \(label) from \(count) over \(interval). A small change can shift this estimate.")
      }
      return ("Learning pace",asOf-from < Self.minimumSpan
        ? "Needs 15m of comparable readings · \(count)" : "Change too small for a reliable estimate · \(count)")
    case "projected","reset-first":
      guard let rate = pointsPerHour, let remainingSeconds, rate.isFinite, rate > 0,
            remainingSeconds > max(0,now-asOf) else { return nil }
      let left = duration(remainingSeconds-max(0,now-asOf))
      let speed = rate.formatted(.number.precision(.fractionLength(0...2)))
      let unit = speed == 1.formatted() ? "point/h" : "points/h"
      let evidence = "\(speed) \(unit) over \(interval)"
      if state == "reset-first" {
        return ("Lasts to reset","\(evidence) · About \(left) of use at this pace")
      }
      guard let gap = secondsBeforeReset else { return nil }
      return ("About \(left) left","\(evidence) · \(count) · \(duration(gap)) before reset at this pace")
    default: return nil
    }
  }

  func display(at now:Int) -> ObjectMap? {
    guard let text = presentation(at:now) else { return nil }
    var display:ObjectMap = ["title":text.title,"detail":text.detail,"asOf":asOf,"validUntil":validUntil,
                             "sustainablePointsPerHour":sustainablePointsPerHour,"budget":budget]
    display["secondsBeforeReset"] = secondsBeforeReset
    display["pattern"] = patternDisplay(at:now)
    return display
  }

  func patternDisplay(at now:Int) -> ObjectMap? {
    guard let pattern, (1...Self.lastTime).contains(now), asOf <= now+5, now < validUntil,
          let value = QuotaPattern.checked(pattern.json,for:self) else { return nil }
    let title:String, detail:String, state:String
    var gap:Int?
    if let seconds = value.remainingSeconds {
      let elapsed = max(0,now-asOf)
      guard seconds > elapsed,
            let separation = Self.secondsBeforeReset(asOf:asOf,reset:reset,remaining:seconds) else { return nil }
      gap = separation
      title = "Usual pattern · About \(duration(seconds-elapsed)) left"
      detail = "\(duration(separation)) before reset if your usual activity continues"
      state = "projected"
    } else {
      let reserve = value.remainingAtResetPct.formatted(.number.precision(.fractionLength(0...2)))
      title = "Usual pattern · Lasts to reset"
      detail = "About \(reserve)% left at reset"
      state = "reset-first"
    }
    let horizon = value.remainingSeconds ?? (reset-asOf)
    let matched = value.matchedSeconds*100/horizon
    var display:ObjectMap = ["title":title,"detail":detail,"state":state,"asOf":asOf,"validUntil":validUntil,
            "evidence":"\(value.days) observed days · \(value.matchingDays) matching weekdays · \(matched)% of forecast matched"]
    display["secondsBeforeReset"] = gap
    return display
  }

  static func sameReading(_ a:Sample,_ b:Sample) -> Bool {
    a.provider == b.provider && a.minutes == b.minutes && a.time == b.time &&
      a.used == b.used && a.reset == b.reset && a.origin == b.origin &&
      a.weeklyOnlyPlan == b.weeklyOnlyPlan
  }

  static func newInterval(_ current:Sample,after prior:Sample) -> Bool {
    current.beginsPaceInterval == true || current.reset != prior.reset || current.used < prior.used ||
      current.origin != prior.origin || current.weeklyOnlyPlan != prior.weeklyOnlyPlan
  }

  /// Walk backwards only through a single, monotone, same-source run.
  /// A corrected or conflicting record is a boundary, even if an earlier
  /// value happens to agree with the latest observation again.
  private static func run(_ samples:[Sample], through last:Sample, since start:Int? = nil) -> [Sample] {
    guard last.beginsPaceInterval != true else { return [last] }
    let lower = max(start ?? last.time-span(last.minutes),last.reset-last.minutes*60-90)
    var candidates = samples.filter {
      $0.provider == last.provider && $0.minutes == last.minutes && $0.time >= lower &&
        $0.time <= last.time && QuotaPolicy.valid($0)
    }
    if !zip(candidates,candidates.dropFirst()).allSatisfy({ $0.0.time <= $0.1.time }) {
      candidates.sort { $0.time < $1.time }
    }
    var tail = [last]
    var next = last
    while var point = candidates.popLast(), tail.count < sampleLimit {
      while let other = candidates.last, other.time == point.time {
        // A marked replacement supersedes an old copy of that instant.
        // Two incompatible unmarked (or both marked) values are ambiguous.
        if !sameReading(other,point) && (other.beginsPaceInterval == true) == (point.beginsPaceInterval == true) {
          return tail
        }
        if other.beginsPaceInterval == true { point = other }
        candidates.removeLast()
      }
      if point.time == next.time {
        if point.beginsPaceInterval == true || !sameReading(point,next) { break }
        continue
      }
      guard point.reset == last.reset, point.origin == last.origin, point.weeklyOnlyPlan == last.weeklyOnlyPlan,
            next.time-point.time <= gap(last.minutes), point.used <= next.used else { break }
      tail.append(point)
      if point.beginsPaceInterval == true { break }
      next = point
    }
    return tail
  }

  // Only call this a day comparison when an earlier, comparable reading
  // exists close to the reporting computer's local midnight. A reset later
  // that day cannot explain what was used before it.
  func dayChange(_ history:[Sample],through sample:Sample,at now:Int) -> ObjectMap? {
    guard sample.valid(now), sample.minutes == minutes, sample.time == asOf, sample.reset == reset,
          sample.used == usedPct, canExplain, now < validUntil else { return nil }
    let day = midnight(asOf)
    guard day > 0, day == midnight(now), day < from, reset-day <= minutes*60+90 else { return nil }
    let points = Self.run(history,through:sample,since:day)
    guard let first = points.last, first.time <= day+900, first.time < from,
          points.contains(where:{ $0.time == from && $0.used == startUsedPct }) else { return nil }
    return ["midnight":day,"from":first.time,"startUsedPct":first.used,
            "changePoints":QuotaPolicy.points(from:first.used,to:usedPct)]
  }

  static func recent(_ samples:[Sample], through sample:Sample, at now:Int) -> Self? {
    guard (1...lastTime).contains(now), sample.valid(now), sample.reset <= lastTime else { return nil }
    let tail = run(samples,through:sample)
    // Short windows respond to the latest hour. Weekly percentages can
    // advance much more slowly, so allow a full day of sparse observations.
    let recent = sample.minutes == 300 ? 3600 : 10_800
    let pause = sample.minutes == 300 ? 1800 : 10_800
    let flat = tail.prefix { $0.used == sample.used }
    let near = tail.prefix { sample.time-$0.time <= recent }
    let count:Int
    if sample.used == 100 {
      // Preserve the interval that led to exhaustion for Explain change.
      // No time-to-empty prediction is needed once the allowance is gone.
      count = near.last?.used == 100 ? tail.count : near.count
    } else if let first = flat.last, sample.time-first.time >= pause {
      count = flat.count
    } else if near.count >= 3, let first = near.last,
              measurable(QuotaPolicy.points(from:first.used,to:sample.used),
                         seconds:sample.time-first.time,minutes:sample.minutes) {
      count = near.count
    } else {
      count = tail.count
    }
    let first = tail[count-1]
    guard let pace = make(minutes:sample.minutes,from:first.time,asOf:sample.time,reset:sample.reset,
                          lifetime:Int(am_quota_lifetime(Int32(sources[sample.provider].kind))),
                          samples:count,start:first.used,used:sample.used),
          now < pace.validUntil else { return nil }
    return pace
  }

  static func estimate(_ samples:[Sample],through sample:Sample,at now:Int) -> Self? {
    guard let pace = recent(samples,through:sample,at:now) else { return nil }
    guard let pattern = QuotaPattern.estimate(samples,through:sample,pace:pace),
          let learned = pace.withPattern(pattern) else { return pace }
    return now < learned.validUntil ? learned : nil
  }

  /// Only the producer may consult the local archive. Clock refreshes and
  /// controller validation never look up a schedule on the viewer's host.
  private func personalized(through sample:Sample,at now:Int) -> Self? {
    guard pattern == nil, pointsPerHour != nil, reset-asOf >= 900 else { return self }
    let past = QuotaPatternHistory.past(through:sample,at:now)
    guard let pattern = QuotaPattern.estimate(past.samples,through:sample,pace:self,revision:past.revision),
          let enriched = withPattern(pattern) else { return self }
    return now < enriched.validUntil ? enriched : nil
  }

  static func measured(_ samples:[Sample],through sample:Sample,at now:Int) -> Self? {
    recent(samples,through:sample,at:now)?.personalized(through:sample,at:now)
  }

  /// A small local restart aid for sources outside indexed session logs.
  /// All points share the matching limit's source, reset and profile.
  /// Only percentages and times are needed, never a provider response.
  struct Trace:Codable,Sendable {
    struct Point:Codable,Sendable {
      let t:Int
      let p:Double
      let boundary:Bool?
    }
    let binding:String
    let points:[Point]
    static let maximum = 20

    init?(_ samples:[Sample],through sample:Sample,pace:QuotaPace?) {
      guard QuotaPolicy.valid(sample) else { return nil }
      let tail = QuotaPace.run(samples,through:sample)
      var keep:Set<Int> = [0,tail.count-1]
      if let from = pace?.from, let index = tail.firstIndex(where:{ $0.time == from }) { keep.insert(index) }
      if let first = tail.firstIndex(where:{ $0.used < sample.used }), first > 0 { keep.insert(first-1) }
      // Preserve both ends, the active baseline and the last plateau.
      // Spacing by time prevents a large burst from crowding out older data.
      let width = max(1,sample.time-(tail.last?.time ?? sample.time))
      var index = 0
      for i in 1...(Self.maximum-4) {
        let target = sample.time - width*i/(Self.maximum-3)
        while index+1 < tail.count && tail[index].time > target { index += 1 }
        keep.insert(index)
      }
      binding = QuotaBridge.binding(sample.provider)
      points = keep.sorted(by:>).map { Point(t:tail[$0].time,p:tail[$0].used,boundary:tail[$0].beginsPaceInterval) }
    }

    func restore(_ sample:Sample) -> [Sample] {
      guard QuotaPolicy.valid(sample), binding == QuotaBridge.binding(sample.provider),
            (1...Self.maximum).contains(points.count), points.last?.t == sample.time,
            sample.beginsPaceInterval != true || points.count == 1,
            points.last?.p == sample.used else { return [] }
      var result = [Sample]()
      for point in points {
        guard point.t > 0, point.t <= sample.time, sample.time-point.t <= QuotaPace.lookback,
              point.t > (result.last?.time ?? 0), (0...100).contains(point.p),
              point.boundary != true || result.isEmpty else { return [] }
        var earlier = sample
        earlier.time = point.t
        earlier.used = point.p
        earlier.beginsPaceInterval = point.boundary ?? sample.beginsPaceInterval
        result.append(earlier)
      }
      return result
    }
  }

  static func resolve(_ samples:[Sample], through sample:Sample, meter:Meter?, at now:Int) -> Self? {
    guard (1...lastTime).contains(now), sample.valid(now) else { return nil }
    guard let meter, meter.matchesProfiles, let last = meter.limit(sample.provider,sample.minutes),
          (1...lastTime).contains(meter.updated), last.time <= meter.updated+5,
          QuotaPolicy.valid(last), last.time <= sample.time else {
      return measured(samples,through:sample,at:now)
    }
    if sameReading(last,sample) {
      guard meter.matchesQuotaBinding(sample) else { return nil }
      if sample.beginsPaceInterval == true || last.beginsPaceInterval == true {
        return estimate([],through:sample,at:now)
      }
      if let pace = meter.pace(sample.provider,sample.minutes,at:now) {
        return pace.personalized(through:sample,at:now)
      }
      if let previous = meter.quotaPace?["\(sample.provider)-\(sample.minutes)"],
         previous.asOf == sample.time, previous.validUntil <= now { return nil }
    }
    var earlier = meter.retainedQuotaSamples(last)
    if earlier.isEmpty && meter.matchesQuotaBinding(last) &&
       (samples.isEmpty || last.beginsPaceInterval == true || newInterval(sample,after:last)) {
      earlier.append(last)
    }
    return measured(samples + earlier,through:sample,at:now)
  }
}

extension Sample {
  var quotaDeadline:Int? {
    guard QuotaPolicy.valid(self) else { return nil }
    let lifetime = Int(am_quota_lifetime(Int32(sources[provider].kind)))
    return min(reset,time > Int.max-lifetime ? Int.max : time+lifetime)
  }
}

extension Meter {
  // A fixed profile key can survive an account directory change. Restrict
  // the cache to the original directory without exposing that path.
  func matchesQuotaBinding(_ sample:Sample) -> Bool {
    guard let trace = quotaTrace?["\(sample.provider)-\(sample.minutes)"] else { return true }
    return QuotaPolicy.supported(sample.provider) && trace.binding == QuotaBridge.binding(sample.provider)
  }

  func pace(_ provider:Int,_ minutes:Int,at now:Int) -> QuotaPace? {
    let key = "\(provider)-\(minutes)"
    guard matchesProfiles, (1...253_402_300_799).contains(now),
          ExecutionSnapshot.state(updated,now:now) == "fresh",
          let sample = limit(provider,minutes), sample.valid(now), sample.time <= updated+5, matchesQuotaBinding(sample),
          let p = quotaPace?[key], p.validUntil <= (sample.quotaDeadline ?? 0),
          sample.beginsPaceInterval != true || p.samples == 1 else { return nil }
    let row:ObjectMap = ["minutes":minutes,"observed":sample.time,"reset":sample.reset,"usedPct":sample.used]
    return QuotaPace.checked(p.json,window:row,at:now)
  }

  func retainedQuotaSamples(_ sample:Sample) -> [Sample] {
    guard matchesProfiles, QuotaPolicy.valid(sample),
          let trace = quotaTrace?["\(sample.provider)-\(sample.minutes)"] else { return [] }
    return trace.restore(sample)
  }
}
