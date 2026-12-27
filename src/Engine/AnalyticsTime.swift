import Foundation

/// ISO weekday/hour cells combine matching clock hours. Chronological rows keep
/// their UTC offsets, including both occurrences of an autumn clock hour.
struct AnalyticsClock {
  struct Slot {
    let hour: Int
    let weekday: Int
    let interval: Range<Int>
    var cell: Int { (weekday - 1) * 24 + hour }
    var label: String { ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"][weekday - 1] }
  }

  private let calendar: Calendar
  private let formatter: DateFormatter
  private let firstDay: Date
  private let firstHour: Int
  private let period: Range<Int>
  private var cached: Slot?

  init(_ query: AnalyticsQuery, period: Range<Int>) {
    self.period = period
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = query.zone
    calendar = cal
    firstDay = cal.startOfDay(for: dateAt(period.lowerBound))
    firstHour = Self.hour(containing: period.lowerBound, in: query.zone).lowerBound
    let formatter = DateFormatter()
    formatter.calendar = cal
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = query.zone
    formatter.dateFormat = query.group == "day" ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm Z"
    self.formatter = formatter
  }

  // A half-hour DST change can split an hour. Clip to the actual transition
  // so a row's drill range selects exactly the same events as its total.
  private static func hour(containing time: Int, in zone: TimeZone) -> Range<Int> {
    func offset(_ t: Int) -> Int { zone.secondsFromGMT(for: dateAt(t)) }
    func transition(_ a: Int, _ b: Int) -> Int {
      var lo = a, hi = b
      let before = offset(a)
      while hi - lo > 1 {
        let mid = lo + (hi - lo) / 2
        if offset(mid) == before { lo = mid } else { hi = mid }
      }
      return hi
    }
    let utc = offset(time)
    let start = time - ((time + utc) % 3600 + 3600) % 3600
    let end = start + 3600
    let first = offset(start) == utc ? start : transition(start, time)
    let last = offset(end) == utc ? end : transition(time, end)
    return first..<last
  }

  mutating func slot(_ time: Int) -> Slot {
    if let cached, cached.interval.contains(time) { return cached }
    let date = dateAt(time)
    let slot = Slot(hour: calendar.component(.hour, from: date),
                    weekday: (calendar.component(.weekday, from: date) + 5) % 7 + 1,
                    interval: Self.hour(containing: time, in: calendar.timeZone))
    cached = slot
    return slot
  }

  // Sparse reports omit empty buckets. Derive the other period's actual
  // calendar boundary so a drill still compares like positions across DST.
  func matching(_ ordinal: Int, group: String) -> AnalyticsKey? {
    let start: Int
    if group == "day", let day = calendar.date(byAdding: .day, value: ordinal, to: firstDay) {
      start = stamp(day)
    } else if group == "hour" {
      start = firstHour + ordinal
    } else { return nil }
    let time = max(start, period.lowerBound)
    guard period.contains(time) else { return nil }
    var other = self
    let bucket = key(other.slot(time), group: group)
    guard bucket.order == ordinal, bucket.interval?.isEmpty == false else { return nil }
    return bucket
  }

  func key(_ slot: Slot, group: String) -> AnalyticsKey {
    switch group {
    case "weekday":
      return AnalyticsKey(id: String(slot.weekday), label: slot.label, drill: ["--weekday", String(slot.weekday)],
                          order: slot.weekday)
    case "heatmap":
      return AnalyticsKey(id: String(slot.cell), label: slot.label + String(format: " %02d:00", slot.hour),
                          drill: ["--weekday", String(slot.weekday), "--hour", String(slot.hour)], order: slot.cell)
    default:
      var interval = slot.interval
      var ordinal = interval.lowerBound - firstHour
      if group == "day", let day = calendar.dateInterval(of: .day, for: dateAt(interval.lowerBound)) {
        interval = stamp(day.start)..<stamp(day.end)
        ordinal = calendar.dateComponents([.day], from: firstDay, to: day.start).day ?? interval.lowerBound
      }
      let range = interval.clamped(to: period)
      return AnalyticsKey(id: String(ordinal), label: formatter.string(from: dateAt(interval.lowerBound)),
                          drill: ["--since", String(range.lowerBound), "--until", String(range.upperBound)],
                          order: ordinal, interval: range)
    }
  }
}
