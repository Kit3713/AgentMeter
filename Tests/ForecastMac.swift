import Foundation

@MainActor enum ForecastMacTests {
  // Calendar-aligned synthetic data only. Exercise the real display model
  // and the same deadline checks as a selected computer's day history.
  static let now = 1_798_804_800
  static func series(_ pace:QuotaPace?) -> QuotaDays.Series {
    var calendar = Calendar(identifier:.gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT:0)!
    var data = QuotaDays.Series(minutes:300,through:now,pace:pace,calendar:calendar)!
    data.lastObservation = now
    let pattern = [41,64,87,35,128,19,3]
    for offset in 1...min(35,data.count-1) where offset != 10 {
      let index = data.count-1-offset
      data.pairs[index] = 5
      data.coveredSeconds[index] = 12_600
      data.points[index] = Double(pattern[offset%7] + offset%5)
    }
    var hours = Array(repeating:QuotaDays.Hour(),count:24)
    hours[8] = QuotaDays.Hour(days:2,coveredSeconds:3600,points:0)
    for h in 9...17 {
      hours[h] = QuotaDays.Hour(days:3,coveredSeconds:7200,points:Double(pattern[h%7]))
    }
    data.hours = hours
    return data
  }

  static func reading() -> QuotaPace {
    let samples = [Sample(provider:0,minutes:300,used:28,reset:now+5400,time:now-1800),
                   Sample(provider:0,minutes:300,used:51,reset:now+5400,time:now)]
    return QuotaPace.estimate(samples,through:samples[1],at:now)!
  }

  static func run() {
    let live = reading()
    let source = series(live)
    precondition(source.valid(at:now))
    let raw = QuotaDays.display(source.wire)!
    let table = PlanDayTable(raw,minutes:300,reading:live,at:now)!
    let panel = table.forecast!
    precondition(!panel.historical && panel.asOf == now && panel.days.rows.count == 7)
    precondition(panel.days.rows.allSatisfy { $0.low != nil && $0.high != nil })
    precondition(panel.checks.rows.count == 14 && panel.checks.rows.contains { ($0.actual ?? 0) > 100 })
    precondition(panel.hours.rows.count == 24 && panel.hours.rows[7].points == nil && panel.hours.rows[8].points == 0)
    precondition(panel.hours.fraction(nil) == nil && panel.hours.fraction(0) == 0)
    precondition(PlanDayTable(raw,minutes:300,reading:nil,at:now) == nil)
    precondition(PlanDayTable(raw,minutes:300,reading:live,at:live.validUntil) == nil)
    let historical = QuotaDays.display(series(nil).wire)!
    precondition(PlanDayTable(historical,minutes:300,reading:nil,at:now)?.forecast?.historical == true)
    precondition(PlanDayTable(historical,minutes:10080,reading:nil,at:now) == nil)
    var legacy = historical
    legacy["forecast"] = nil
    let older = PlanDayTable(legacy,minutes:300,reading:nil,at:now)!
    precondition(!older.dates.isEmpty && older.forecast == nil)

    // Include the full range and both replay marks, even past a single reset.
    let row:ObjectMap = ["label":"One date","detail":"Synthetic","value":"150 pp","points":150]
    let interval = row.merging(["low":100,"high":210]) { _,new in new }
    let replay = row.merging(["actual":300]) { _,new in new }
    let forecast = PlanForecastPanel.Series(["days":[interval]],"days",limit:7)!
    let checks = PlanForecastPanel.Series(["checks":[replay]],"checks",limit:14)!
    precondition(forecast.peak == 210 && checks.fraction(150) == 0.5 && checks.fraction(300) == 1)
    for change in [["points":Double.nan],["points":Double.infinity],["points":true],
                   ["points":-1],["low":151,"high":160],["high":100],["actual":1]] as [ObjectMap] {
      let bad = row.merging(change) { _,new in new }
      precondition(PlanForecastPanel.Series(["days":[bad]],"days",limit:7) == nil)
    }
    precondition(PlanForecastPanel.Series(["days":Array(repeating:row,count:8)],"days",limit:7) == nil)
  }
}
