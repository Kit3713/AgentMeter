import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// One account and one allowance. The wire carries local calendar boundaries
/// and measurements. Controllers need neither the reporter's location nor
/// its formatted dates. A missing day is distinct from an observed flat day.
enum QuotaDays {
  static let limit = QuotaPatternHistory.days
  static let tokenLimit = 60_000

  /// One local clock hour across completed dates. The per-date contributions
  /// never leave the reporter. A measured zero and a missing hour differ.
  struct Hour:Codable,Equatable {
    var days = 0
    var coveredSeconds = 0
    var points:Double?
  }

  struct Series:Codable {
    var minutes:Int, asOf:Int, reset:Int?, validUntil:Int?
    var historical:Bool
    var lastObservation:Int?
    var firstDay:Int
    var starts:[Int]
    var pairs:[Int], coveredSeconds:[Int], points:[Double?]
    var tokens:[Int?]?
    var tokensPartial:Bool?
    var hours:[Hour]?
    var limited:Bool
    var count:Int { pairs.count }

    init?(minutes:Int,through end:Int,pace:QuotaPace?,calendar:Calendar) {
      guard (1...253_402_300_799).contains(end), QuotaPolicy.windows.contains(minutes) else { return nil }
      self.minutes = minutes
      asOf = end
      reset = pace?.reset
      validUntil = pace?.validUntil
      historical = pace == nil
      let anchor = calendar.startOfDay(for:Date(timeIntervalSince1970:Double(end)))
      let days = (1-limit...1).compactMap { calendar.date(byAdding:.day,value:$0,to:anchor) }
      guard days.count == limit+1, let first = days.first else { return nil }
      starts = days.map { Int(calendar.startOfDay(for:$0).timeIntervalSince1970) }
      firstDay = (starts[0]+calendar.timeZone.secondsFromGMT(for:first))/86400
      pairs = Array(repeating:0,count:limit)
      coveredSeconds = pairs
      points = Array(repeating:nil,count:limit)
      limited = false
    }

    mutating func observe(_ samples:[Sample],through sample:Sample,calendar:Calendar) {
      guard sample.minutes == minutes, sample.time <= asOf, sample.time >= starts[0],
            QuotaPolicy.valid(sample) else { return }
      lastObservation = sample.time
      let intervals = QuotaPattern.intervals(samples,through:sample,calendar:calendar,splitHours:false)
      var index = 0
      var completed = [Range<Int>]()
      for interval in intervals {
        while index < count && interval.from >= starts[index+1] { index += 1 }
        // Do not divide an unknown cross-midnight change between dates.
        guard index < count, interval.from >= starts[index], interval.until < starts[index+1] else { continue }
        coveredSeconds[index] += interval.until-interval.from
        pairs[index] += 1
        points[index] = (points[index] ?? 0) + interval.points
        if index < count-1 { completed.append(interval.from..<interval.until) }
      }
      hours = Self.hours(samples,through:sample,calendar:calendar,completed:completed)
    }

    private static func hours(_ samples:[Sample],through sample:Sample,calendar:Calendar,
                              completed:[Range<Int>]) -> [Hour] {
      var result = Array(repeating:Hour(),count:24)
      guard !completed.isEmpty else { return result }
      var index = 0
      var day:Int?
      var cells = Array(repeating:Hour(),count:24)
      // As in the personal pattern, repeated local hours count as a single
      // date. Require a quarter-hour of elapsed evidence on that date.
      func flush() {
        for h in cells.indices where cells[h].coveredSeconds >= 900 {
          result[h].days += 1
          result[h].coveredSeconds += cells[h].coveredSeconds
          result[h].points = (result[h].points ?? 0) + (cells[h].points ?? 0)
        }
      }
      for part in QuotaPattern.intervals(samples,through:sample,calendar:calendar,splitHours:true) {
        // Split only a whole measured pair accepted for a completed day
        // above. Exclude both halves of any cross-midnight change.
        while index < completed.count && completed[index].upperBound <= part.from { index += 1 }
        guard index < completed.count else { break }
        guard completed[index].lowerBound <= part.from, part.until <= completed[index].upperBound,
              cells.indices.contains(part.hour) else { continue }
        if day != part.day {
          if day != nil { flush(); cells = Array(repeating:Hour(),count:24) }
          day = part.day
        }
        cells[part.hour].coveredSeconds += part.seconds
        cells[part.hour].points = (cells[part.hour].points ?? 0) + part.points
      }
      flush()
      return result
    }

    func valid(at now:Int) -> Bool {
      guard (1...253_402_300_799).contains(now), QuotaPolicy.windows.contains(minutes),
            (1...now+5).contains(asOf),
            (1...limit).contains(count), (0...2_932_896).contains(firstDay),
            starts.count == count+1, points.count == count, coveredSeconds.count == count,
            (tokens == nil) == (tokensPartial == nil), tokens == nil || tokens?.count == count,
            starts[count-1] <= asOf, asOf < starts[count] else { return false }
      if historical {
        guard asOf <= now, validUntil == nil, reset == nil else { return false }
      } else {
        guard let validUntil, let reset, now < validUntil, asOf < validUntil, validUntil <= asOf+1800,
              validUntil <= reset, reset <= 253_402_300_799, lastObservation == asOf else { return false }
      }
      if let lastObservation, lastObservation < starts[0] || lastObservation > asOf { return false }
      for (i,start) in starts.enumerated() {
        let expected = (firstDay+i)*86400
        guard start > 0, (expected-14*3600...expected+14*3600).contains(start),
              i == 0 || (21*3600...27*3600).contains(start-starts[i-1]) else { return false }
      }
      var total = 0
      for i in 0..<count {
        let n = pairs[i], seconds = coveredSeconds[i]
        guard (0...QuotaPatternHistory.pointLimit).contains(n), (n...n*QuotaPatternHistory.maxGap).contains(seconds),
              seconds <= max(0,min(lastObservation ?? 0,starts[i+1])-starts[i]),
              (points[i] == nil) == (n == 0),
              (0...Double(n)*100).contains(points[i] ?? 0),
              (0...QuotaExplanation.maxTokens).contains(tokens?[i] ?? 0) else { return false }
        total += n
      }
      guard total <= QuotaPatternHistory.pointLimit else { return false }
      guard let hours else { return true } // Legacy reporter
      guard hours.count == 24 else { return false }
      let completed = (0..<(count-1)).filter { coveredSeconds[$0] >= 900 }
      // At a fall-back transition a repeated hour may exceed 3,600 seconds.
      // Bound it by both the day's measured coverage and actual extra time.
      let capacity = completed.map { i in
        min(coveredSeconds[i],3600+max(0,starts[i+1]-starts[i]-86400))
      }.sorted(by:>)
      let available = completed.reduce(0) { $0 + coveredSeconds[$1] }
      let allowance = completed.reduce(0.0) { $0 + (points[$1] ?? 0) }
      var elapsed = 0, spent = 0.0
      for hour in hours {
        if hour.days == 0 {
          guard hour.coveredSeconds == 0 && hour.points == nil else { return false }
          continue
        }
        guard hour.days > 0, hour.days <= completed.count,
              hour.coveredSeconds >= hour.days*900, hour.coveredSeconds <= capacity.prefix(hour.days).reduce(0,+),
              let value = hour.points, value.isFinite, value >= 0,
              value <= Double(hour.coveredSeconds)*100 else { return false }
        elapsed += hour.coveredSeconds
        spent += value
      }
      // Hour splitting and day aggregation sum the same nonnegative values
      // in different orders. No error budget is needed for an observed zero.
      let tolerance = allowance*Double.ulpOfOne*Double(total+24)*4
      return elapsed <= available && spent <= allowance+tolerance
    }

    var wire:ObjectMap {
      guard let bytes = try? JSONEncoder().encode(self),
            let map = try? JSONSerialization.jsonObject(with:bytes) as? ObjectMap else { return [:] }
      return map
    }

    static func decode(_ input:ObjectMap) -> Self? {
      let allowed:Set<String> = ["minutes","asOf","reset","validUntil","historical","lastObservation","firstDay","starts",
                                 "pairs","coveredSeconds","points","tokens","tokensPartial","limited","hours"]
      if let value = input["hours"] {
        guard let cells = value as? [ObjectMap], cells.count == 24, cells.allSatisfy({ cell in
          Set(cell.keys).isSubset(of:["days","coveredSeconds","points"]) &&
          QuotaPolicy.number(cell["days"]) as? Int != nil &&
          QuotaPolicy.number(cell["coveredSeconds"]) as? Int != nil &&
          (cell["points"] == nil || QuotaPolicy.number(cell["points"]) != nil)
        }) else { return nil }
      }
      let values = input.filter { allowed.contains($0.key) }
      guard JSONSerialization.isValidJSONObject(values), let bytes = try? JSONSerialization.data(withJSONObject:values),
            bytes.count <= 12_288 else { return nil }
      return try? JSONDecoder().decode(Self.self,from:bytes)
    }
  }

  static func project(_ raw:ObjectMap,at now:Int) -> ObjectMap? {
    guard let readings = Series.decode(raw), readings.valid(at:now) else { return nil }
    return readings.wire
  }

  /// The caller supplies one selected profile. Never issue one 84-day read
  /// per account when drawing an ordinary dashboard or listing allowances.
  static func history(for provider:Int,minutes:Int,at now:Int) -> ObjectMap? {
    history(for:provider,windows:[minutes],at:now,reading:nil,pace:nil)
  }

  static func history(for provider:Int,pace:QuotaPace,at now:Int,readings:QuotaReadings? = nil) -> ObjectMap? {
    guard QuotaPolicy.supported(provider), now < pace.validUntil else { return nil }
    let read = readings ?? QuotaReadings([provider],now:now,latest:false,explaining:true)
    guard let sample = read.values[QuotaBridge.key(provider,pace.minutes)],
          sample.valid(now), sample.time == pace.asOf, sample.reset == pace.reset,
          sample.used == pace.usedPct else { return nil }
    return history(for:provider,windows:[pace.minutes],at:now,reading:sample,pace:pace)
  }

  static func selected(_ provider:Int,windows:[ObjectMap],preferred:Int?,at now:Int,readings:QuotaReadings) -> ObjectMap? {
    guard QuotaPolicy.supported(provider), (1...2).contains(windows.count),
          windows.allSatisfy({ $0["account"] as? String == keys[provider] }) else { return nil }
    let ordered = windows.filter { $0["minutes"] as? Int == preferred } +
                  windows.filter { $0["minutes"] as? Int != preferred }
    for row in ordered {
      if let raw = row["pace"] as? ObjectMap, let pace = QuotaPace.checked(raw,window:row,at:now) {
        return history(for:provider,pace:pace,at:now,readings:readings)
      }
    }
    return history(for:provider,windows:ordered.compactMap { $0["minutes"] as? Int },at:now,reading:nil,pace:nil)
  }

  private static func history(for provider:Int,windows:[Int],at now:Int,reading:Sample?,pace:QuotaPace?) -> ObjectMap? {
    guard QuotaPolicy.supported(provider), let minutes = windows.first else { return nil }
    let through = reading?.time ?? now
    var calendar = Calendar(identifier:.gregorian)
    calendar.timeZone = .current
    guard var result = Series(minutes:minutes,through:through,pace:pace,calendar:calendar) else { return nil }
    var samples = [Sample]()
    if let archive = try? Archive(resolveSessions:false), archive.profileID(provider) != nil {
      do {
        try archive.withSnapshot {
          for window in windows {
            let rows = try archive.patternReadings(provider:provider,minutes:window,through:through,from:result.starts[0]) {
              result.limited = true
            }
            if !rows.isEmpty {
              samples = rows
              result.minutes = window
              break
            }
          }
          if let activity = try? archive.dayTokens(provider:provider,starts:result.starts,through:through) {
            result.tokens = activity.values
            result.tokensPartial = activity.partial
          }
        }
      } catch { result.limited = true }
    }
    if let sample = reading ?? samples.last { result.observe(samples,through:sample,calendar:calendar) }
    guard result.valid(at:now) else { return nil }
    return display(result.wire)
  }

  static func display(_ raw:ObjectMap) -> ObjectMap? {
    guard let data = Series.decode(raw), data.valid(at:data.asOf) else { return nil }
    let names = ["Monday","Tuesday","Wednesday","Thursday","Friday","Saturday","Sunday"]
    var calendar = Calendar(identifier:.gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT:0)!
    func weekday(_ index:Int) -> Int { (data.firstDay+index+3)%7 }
    func date(_ index:Int) -> String {
      let day = Date(timeIntervalSince1970:Double(data.firstDay+index)*86400)
      let parts = calendar.dateComponents([.year,.month,.day],from:day)
      let short = String(names[weekday(index)].prefix(3))
      return short+" "+String(format:"%04d-%02d-%02d",parts.year ?? 0,parts.month ?? 0,parts.day ?? 0)
    }
    func points(_ value:Double) -> String {
      if value > 0 && value < 0.01 { return "<0.01 pp" }
      return value.formatted(.number.precision(.fractionLength(0...2)))+" pp"
    }
    func row(_ label:String,_ indexes:[Int],average:Bool) -> ObjectMap {
      let observed = indexes.compactMap { data.points[$0] }
      let seconds = indexes.reduce(0) { $0 + data.coveredSeconds[$1] }
      let span = indexes.reduce(0) { $0 + min(data.asOf,data.starts[$1+1])-data.starts[$1] }
      let count = indexes.reduce(0) { $0 + data.pairs[$1] }
      let pct = span > 0 ? 100*Double(seconds)/Double(span) : 0
      let mean = observed.isEmpty ? nil : observed.reduce(0,+)/Double(observed.count)
      let value = mean.map { points($0) + (average ? " / day" : "") } ?? "Unobserved"
      var details = [String]()
      if average { details.append("\(observed.count)/\(indexes.count) days observed") }
      if count > 0 {
        let percent = pct < 0.1 ? "<0.1" : pct.formatted(.number.precision(.fractionLength(0...1)))
        details.append("\(percent)% time covered")
        if !average { details.append(count == 1 ? "1 interval" : "\(count) intervals") }
      } else if !average { details.append("No comparable quota readings") }
      var result:ObjectMap = ["label":label,"value":value,"coveredSeconds":seconds,
        "coveragePct":pct,"observedDays":observed.count,"days":indexes.count,"pairs":count]
      result[average ? "averagePoints" : "changePoints"] = mean
      if let i = indexes.first {
        result["weekday"] = weekday(i)+1
        if !average {
          result["from"] = data.starts[i]
          result["through"] = min(data.asOf,data.starts[i+1]-1)
        }
      }
      if !average, let i = indexes.first, let tokens = data.tokens?[i] {
        details.append(tokens.formatted()+" indexed tokens")
        result["tokens"] = tokens
      }
      result["detail"] = details.joined(separator:" · ")
      return result
    }
    let first = (0..<data.count).first {
      data.points[$0] != nil || data.tokens?[$0] != nil || (data.lastObservation ?? Int.max) < data.starts[$0+1]
    } ?? data.count-1
    let dates = Array(max(0,min(first,data.count-7))..<data.count)
    let window = data.minutes == 300 ? "5h" : "7d"
    let seen = dates.filter { data.pairs[$0] > 0 }.count
    var detail = "\(seen)/\(dates.count) dates observed. Weekday averages include measured zeroes and skip missing dates. Each pp is one percentage point of the allowance."
    if data.historical {
      let observed = data.lastObservation.flatMap { latest in dates.first { latest >= data.starts[$0] && latest < data.starts[$0+1] } }
      detail = (observed.map { "Last quota reading on " + date($0) + ". " } ?? "No recent quota readings. ") + detail
    }
    detail += " Gaps over an hour and changes across midnight or resets are excluded."
    if data.limited { detail += " Earlier readings may be missing." }
    if data.tokens != nil {
      detail += " Indexed tokens cover each date separately from quota readings."
      if data.tokensPartial == true { detail += " Token history is incomplete." }
    }
    var result = data.wire
    result["title"] = "\(window) allowance · " + (data.historical ? "Historical dates" : "Daily history") + " in the reporting computer’s time zone"
    result["detail"] = detail
    result["dates"] = dates.reversed().map { row(date($0),[$0],average:false) }
    result["weekdays"] = names.indices.map { index in
      row(names[index],dates.filter { weekday($0) == index },average:true)
    }
    result["forecast"] = PlanForecast.display(data)
    return result
  }
}

private extension Archive {
  /// Newest profile events first. The timestamp index bounds the read and
  /// each event supplies its three counters once, without any label lookup.
  func dayTokens(provider:Int,starts:[Int],through end:Int) throws -> (values:[Int?],partial:Bool) {
    guard version > 0, let profile = profileID(provider), starts.count >= 2 else { throw Failure.database }
    let info = try settings()
    let start = max(starts[0],info["retentionCutoff"] ?? 0)
    let statement = try prepare("""
      SELECT t,fresh,cached,output FROM events INDEXED BY profileTime
        WHERE src=?1 AND t>=?2 AND t<=?3 ORDER BY t DESC LIMIT ?4
      """)
    defer { sqlite3_finalize(statement) }
    try check(bind(statement,1,profile))
    try check(bind(statement,2,start))
    try check(bind(statement,3,end))
    try check(bind(statement,4,QuotaDays.tokenLimit+1))
    var counts = [Int?](repeating:nil,count:starts.count-1), index = starts.count-2, seen = 0
    try rows(statement) { row in
      seen += 1
      guard seen <= QuotaDays.tokenLimit else { return }
      guard sqlite3_column_type(row,0) == SQLITE_INTEGER else { throw Failure.database }
      let time = int(row,0)
      while index > 0 && time < starts[index] { index -= 1 }
      var total = counts[index] ?? 0
      for key:Int32 in [1,2,3] {
        let n = int(row,key)
        guard sqlite3_column_type(row,key) == SQLITE_INTEGER,
              n >= 0, n <= QuotaExplanation.maxTokens-total else { throw Failure.database }
        total += n
      }
      counts[index] = total
    }
    let indexed = max(info["lastIndexed"] ?? 0,info["lastSampledIndex"] ?? 0)
    return (counts,seen > QuotaDays.tokenLimit || info["partial"] != 0 || start > starts[0] || indexed < end)
  }
}
