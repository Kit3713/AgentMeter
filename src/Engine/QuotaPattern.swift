import Foundation

/// Only aggregate support and the resulting estimate can leave the reporter.
/// There is no day, hour, account, model, or session sequence in this value.
struct QuotaPattern:Codable,Sendable,Equatable {
  let from:Int
  let asOf:Int
  let days:Int
  let matchingDays:Int
  let observedSeconds:Int
  let usedPoints:Double
  let remainingAtResetPct:Double
  let remainingSeconds:Int?
  let matchedSeconds:Int

  private static let horizon = 84
  private static let repetitions = 3
  private static let minimumDays = 7
  private static let minimumCoverage = 10_800
  private static let maximumTime = 253_402_300_799

  var json:ObjectMap {
    var fields:ObjectMap = ["from":from,"asOf":asOf,"days":days,"matchingDays":matchingDays,
                            "observedSeconds":observedSeconds,"usedPoints":usedPoints,
                            "remainingAtResetPct":remainingAtResetPct,"matchedSeconds":matchedSeconds]
    fields["remainingSeconds"] = remainingSeconds
    return fields
  }

  static func checked(_ raw:ObjectMap,for pace:QuotaPace) -> Self? {
    func integer(_ key:String) -> Int? { QuotaPolicy.number(raw[key]) as? Int }
    guard let recent = pace.pointsPerHour, pace.remainingSeconds != nil,
          (1...maximumTime).contains(pace.asOf), pace.reset > pace.asOf, pace.reset <= maximumTime,
          let from = integer("from"), from > 0, from < pace.asOf,
          pace.asOf-from <= (horizon+2)*86_400, integer("asOf") == pace.asOf,
          let days = integer("days"), (minimumDays...horizon).contains(days),
          let matches = integer("matchingDays"), (repetitions...min(days,12)).contains(matches),
          pace.asOf-from >= ((matches-1)*7-1)*86400-7200,
          let seconds = integer("observedSeconds"), seconds >= max(minimumCoverage,days*900),
          seconds <= min(pace.asOf-from,days*26*3600),
          let points = QuotaPolicy.number(raw["usedPoints"])?.doubleValue,
          (1...Double(days*2400)).contains(points),
          let remaining = QuotaPolicy.number(raw["remainingAtResetPct"])?.doubleValue,
          (0...100).contains(remaining), remaining <= QuotaPolicy.points(from:pace.usedPct,to:100) + 1e-9 else { return nil }
    let eta = integer("remainingSeconds")
    if let eta {
      guard eta > 0, eta < pace.reset-pace.asOf, remaining == 0 else { return nil }
    }
    // Do not describe a forecast dominated by gaps as a personal pattern.
    // A long night with no observations is different from an observed flat
    // allowance. Bound both its share of time and the assumed consumption.
    let span = eta ?? (pace.reset-pace.asOf)
    guard let matched = integer("matchedSeconds"), matched >= min(900,span), matched <= span,
          matched*3 >= span*2,
          recent*Double(span-matched)/3600 <= QuotaPolicy.points(from:pace.usedPct,to:100)/3 + 1e-9 else { return nil }
    let valid = Self(from:from,asOf:pace.asOf,days:days,matchingDays:matches,observedSeconds:seconds,
                     usedPoints:points,remainingAtResetPct:remaining,remainingSeconds:eta,matchedSeconds:matched)
    return Set(raw.keys) == Set(valid.json.keys) ? valid : nil
  }

  struct Interval:Sendable {
    let from:Int
    let until:Int
    let points:Double
    let day:Int
    let weekday:Int
    let hour:Int
    var seconds:Int { until-from }
  }

  /// Boundaries are elapsed instants in the reporter's calendar. Repeated
  /// local hours on a fall-back day still supply only one independent date.
  private struct Slot {
    let day:Int
    let weekday:Int
    let hour:Int
    let end:Int
    var index:Int { (weekday-1)*24 + hour }

    init(_ time:Int,_ calendar:Calendar) {
      let date = dateAt(time)
      let parts = calendar.dateComponents([.weekday,.hour,.minute,.second],from:date)
      day = stamp(calendar.startOfDay(for:date))
      weekday = parts.weekday ?? 1
      hour = parts.hour ?? 0
      let seconds = (parts.minute ?? 0)*60 + (parts.second ?? 0)
      end = time + max(1,3600-seconds)
    }
  }

  /// Return direct measured pairs for the day report. Only the statistical
  /// model spreads a pair over hour boundaries, in proportion to actual time.
  static func intervals(_ samples:[Sample],through sample:Sample,
                        calendar:Calendar = .autoupdatingCurrent,splitHours:Bool = true,
                        includeEndpoint:Bool = true) -> [Interval] {
    guard QuotaPolicy.valid(sample), sample.time <= maximumTime,
          let start = calendar.date(byAdding:.day,value:-horizon,to:calendar.startOfDay(for:dateAt(sample.time)))
      else { return [] }
    let earliest = max(1,stamp(start)), origin = sample.origin
    var input = samples.filter {
      $0.provider == sample.provider && $0.minutes == sample.minutes &&
        $0.time >= earliest && $0.time <= sample.time
    }
    if includeEndpoint { input.append(sample) }
    if !zip(input,input.dropFirst()).allSatisfy({ $0.0.time <= $0.1.time }) {
      input.sort { $0.time < $1.time }
    }
    var result = [Interval](), prior:Sample?, slot:Slot?
    var index = 0
    while index < input.count {
      var point = input[index]
      index += 1
      var ambiguous = false
      while index < input.count, input[index].time == point.time {
        let other = input[index]
        if !QuotaPace.sameReading(point,other) || !QuotaPolicy.valid(other) { ambiguous = true }
        if other.beginsPaceInterval == true { point.beginsPaceInterval = true }
        index += 1
      }
      guard !ambiguous, QuotaPolicy.valid(point), point.origin == origin,
            point.weeklyOnlyPlan == sample.weeklyOnlyPlan, point.reset <= maximumTime else {
        prior = nil
        continue
      }
      defer { prior = point }
      guard let old = prior, !QuotaPace.newInterval(point,after:old), old.used < 100,
            point.reset-old.time <= sample.minutes*60+90 else { continue }
      let elapsed = point.time-old.time
      guard elapsed > 0, elapsed <= 3600 else { continue }
      var t = old.time
      while t < point.time {
        let cell:Slot
        if let slot, t < slot.end { cell = slot }
        else { cell = Slot(t,calendar); slot = cell }
        let end = splitHours ? min(cell.end,point.time) : point.time
        let fraction = Double(end-t)/Double(elapsed)
        result.append(Interval(from:t,until:end,points:QuotaPolicy.points(from:old.used,to:point.used)*fraction,
                               day:cell.day,weekday:cell.weekday,hour:cell.hour))
        t = end
      }
    }
    return result
  }

  private struct Exposure {
    var seconds = 0
    var points = 0.0
    var rate:Double { points*3600/Double(seconds) }
  }

  private struct Cell:Sendable {
    let rate:Double
    let dates:Int
  }

  private struct Model:Sendable {
    let from:Int
    let days:Int
    let seconds:Int
    let points:Double
    let cells:[Cell?]
  }

  private static func train(_ samples:[Sample],through sample:Sample,calendar:Calendar) -> Model? {
    guard samples.count >= minimumDays else { return nil }
    let today = stamp(calendar.startOfDay(for:dateAt(sample.time)))
    guard samples.contains(where:{ $0.time < today-12*86_400 }) else { return nil }
    var groups = Array(repeating:[Int:Exposure](),count:168)
    var first = sample.time
    let completed = samples.filter { $0.time < today }
    for interval in intervals(completed,through:sample,calendar:calendar,includeEndpoint:false) {
      let key = (interval.weekday-1)*24+interval.hour
      groups[key][interval.day,default:Exposure()].seconds += interval.seconds
      groups[key][interval.day,default:Exposure()].points += interval.points
      first = min(first,interval.from)
    }
    typealias Rate = (day:Int,value:Double)
    var hours = Array(repeating:[Rate](),count:24)
    var matched = Array(repeating:[Rate](),count:168)
    var days = Set<Int>(), seconds = 0, points = 0.0
    var age = [Int:Int]()
    for (key,dates) in groups.enumerated() {
      // Partial hours count only when there is at least a quarter-hour of
      // real coverage. Frequent callbacks cannot outweigh quieter days.
      for date in dates.keys.sorted() {
        guard let measured = dates[date], measured.seconds >= 900 else { continue }
        days.insert(date)
        seconds += measured.seconds
        points += measured.points
        let offset = age[date] ?? calendar.dateComponents([.day],from:dateAt(today),to:dateAt(date)).day ?? 0
        guard offset < 0 else { continue }
        age[date] = offset
        matched[key].append((offset,measured.rate))
        hours[key%24].append((offset,measured.rate))
      }
    }
    guard days.count >= minimumDays, seconds >= minimumCoverage, points >= 1 else { return nil }
    // Each date contributes a single measured rate. Forget old patterns
    // gradually: after three weeks the vote has half its original weight.
    // Fall back to recent use wherever a habit hasn't been seen for a month.
    func typical(_ values:[Rate]) -> Double {
      ForecastWeight.robust(values,on:0,halfLife:21) ?? 0
    }
    let hourly = hours.map(typical)
    let cells = matched.enumerated().map { index, values -> Cell? in
      guard values.count >= repetitions, let latest = values.last, latest.day >= -28 else { return nil }
      // An hour seen on just a few matching weekdays borrows one observation's
      // weight from the same hour across the account's other observed days.
      let n = Double(values.count)
      let local = typical(values), hour = hourly[index%24]
      let rate = local == hour ? local : (n*local+hour)/(n+1)
      return Cell(rate:rate,dates:values.count)
    }
    guard cells.contains(where:{ $0 != nil }) else { return nil }
    return Model(from:first,days:days.count,seconds:seconds,points:points,cells:cells)
  }

  /// Cache only the aggregate cells in-process, keyed by the archive's
  /// revision for this account and completed-day evidence. No schedule is
  /// included in a meter, command, Fleet response or local preferences.
  private final class Cache:@unchecked Sendable {
    struct Key:Hashable {
      let revision:UInt64
      let provider:Int
      let minutes:Int
      let source:String
      let plan:String?
      let day:Int
      let zone:String
    }
    private struct Entry { let model:Model? }
    private let lock = NSLock()
    private var models = [Key:Entry]()

    func model(for key:Key, build:() -> Model?) -> Model? {
      if key.revision == 0 { return build() }
      lock.lock()
      let existing = models[key]
      lock.unlock()
      if let existing { return existing.model }
      let value = build()
      lock.lock()
      if models.count >= 64, let first = models.keys.first { models[first] = nil }
      models[key] = Entry(model:value)
      lock.unlock()
      return value
    }
  }
  private static let cache = Cache()

  static func estimate(_ samples:[Sample],through sample:Sample,pace:QuotaPace,
                       calendar:Calendar = .autoupdatingCurrent,revision:UInt64 = 0) -> Self? {
    guard let recent = pace.pointsPerHour, recent > 0, recent.isFinite,
          pace.minutes == sample.minutes, pace.asOf == sample.time, pace.reset == sample.reset,
          pace.usedPct == sample.used, QuotaPolicy.valid(sample), sample.time <= maximumTime,
          sample.reset <= maximumTime, sample.reset-sample.time <= sample.minutes*60+90,
          sample.beginsPaceInterval != true, samples.count >= minimumDays else { return nil }
    let key = Cache.Key(revision:revision,provider:sample.provider,minutes:sample.minutes,source:sample.origin,
                        plan:sample.weeklyOnlyPlan,day:stamp(calendar.startOfDay(for:dateAt(sample.time))),
                        zone:calendar.timeZone.identifier)
    guard let model = cache.model(for:key,build:{ train(samples,through:sample,calendar:calendar) }) else { return nil }
    // Near-term usage mostly follows the current session. As the horizon
    // lengthens, repeated observations at each local hour carry more weight.
    // An unsupported hour retains the measured recent rate in full.
    let decay = sample.minutes == 300 ? 1800.0 : 5400.0
    var left = QuotaPolicy.points(from:sample.used,to:100)
    var t = sample.time, matchedSeconds = 0, matches = Int.max, gap = 0
    var eta:Int?
    while t < sample.reset && left > 0 {
      let start = t, hour = Slot(t,calendar)
      let cell = model.cells[hour.index]
      let limit = min(sample.reset,hour.end)
      let span = limit-t
      // Integrate the continuously decaying recent weight over this
      // constant calendar cell. A midpoint approximation understates the
      // weight, which can turn a near-limit forecast into "lasts to reset".
      let initial = cell == nil ? 0 : 0.9*exp(-Double(t-sample.time)/decay)
      func spent(_ seconds:Double) -> Double {
        guard let cell, cell.rate != recent else { return recent*seconds/3600 }
        let recentSeconds = -initial*decay*expm1(-seconds/decay)
        return (recent*recentSeconds + cell.rate*(seconds-recentSeconds))/3600
      }
      let change = spent(Double(span))
      if change >= left {
        // Spend is nondecreasing. Compare at half seconds to round the
        // first crossing once, ties upward. At most 12 comparisons.
        // Only the entire forecast has a one-second minimum. A crossing
        // just after an hour boundary can round to that boundary.
        var low = t == sample.time ? 1:0, high = span
        while low < high {
          let middle = (low+high)/2
          if spent(Double(middle)+0.5) > left { high = middle }
          else { low = middle+1 }
        }
        t += low
        left = 0
        if t < sample.reset { eta = t-sample.time }
      } else {
        left -= change
        t = limit
      }
      if let cell {
        matchedSeconds += t-start
        matches = min(matches,cell.dates)
      }
      // Many daytime observations cannot fill an unobserved night. Only
      // name a personal depletion time inside a supported hour. The reset
      // itself can end a forecast even if it falls in a short unknown gap.
      gap = cell == nil ? gap + t - start : 0
      guard gap <= 3*3600, cell != nil || eta == nil else { return nil }
    }
    guard matches >= repetitions, matches <= 12, matchedSeconds >= 900 else { return nil }
    let value = Self(from:model.from,asOf:sample.time,days:model.days,matchingDays:matches,
                     observedSeconds:model.seconds,usedPoints:model.points,
                     remainingAtResetPct:max(0,left),remainingSeconds:eta,matchedSeconds:matchedSeconds)
    return checked(value.json,for:pace)
  }
}
