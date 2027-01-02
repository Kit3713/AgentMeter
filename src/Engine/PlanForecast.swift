import Foundation

/// One vote per observed calendar date. Missing dates carry no weight.
/// Age is in local calendar days, independent of a day being 23 or 25 hours.
enum ForecastWeight {
  static func age(_ days:Int,halfLife:Double) -> Double {
    exp2(-Double(max(0,days))/halfLife)
  }
  static func average(_ points:[(day:Int,value:Double)],on day:Int,halfLife:Double) -> Double? {
    guard let first = points.first?.value else { return nil }
    // Constant observations have an exact mean. Even one extra ULP can
    // push a crossing into an unsupported hour or create a spurious miss.
    if points.allSatisfy({ $0.value == first }) { return first }
    var numerator = 0.0, denominator = 0.0
    for point in points {
      let w = age(day-point.day,halfLife:halfLife)
      numerator += point.value*w
      denominator += w
    }
    return denominator > 0 ? numerator/denominator : nil
  }

  /// A recent outlier gets a vote, but not enough to erase an otherwise
  /// consistent habit. A repeated shift moves both the center and the tails.
  static func robust(_ points:[(day:Int,value:Double)],on day:Int,halfLife:Double) -> Double? {
    guard let center = average(points,on:day,halfLife:halfLife) else { return nil }
    guard points.count >= 5 else { return center }
    let ranked = points.map(\.value).sorted(), trim = max(1,points.count/6)
    if ranked.first == ranked.last { return center }
    let lower = ranked[trim], upper = ranked[ranked.count-1-trim]
    let bounded = points.map { ($0.day,min(upper,max(lower,$0.value))) }
    return 0.25*center + 0.75*(average(bounded,on:day,halfLife:halfLife) ?? center)
  }
}

/// Forecast workload in percentage points observed per day. An active plan
/// balance and a daily total are different quantities. A series can span
/// multiple resets. No forecast can create a new balance or trigger a rule.
enum PlanForecast {
  private struct Day {
    let id:Int, points:Double, seconds:Int
  }
  private struct Estimate {
    let level:Double, weekly:Double, baseline:Double, matches:Int
    let prediction:Double, change:Double?
  }
  private struct Check {
    let day:Day, estimate:Estimate
    var error:Double { abs(estimate.prediction-day.points) }
    var baselineError:Double { abs(estimate.baseline-day.points) }
  }
  private static let dayNames = ["Mon","Tue","Wed","Thu","Fri","Sat","Sun"]
  private static func label(_ day:Int) -> String {
    let date = Date(timeIntervalSince1970:Double(day)*86400)
    var calendar = Calendar(identifier:.gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT:0)!
    let fields = calendar.dateComponents([.year,.month,.day],from:date)
    return dayNames[(day+3)%7]+" "+String(format:"%04d-%02d-%02d",fields.year ?? 0,fields.month ?? 0,fields.day ?? 0)
  }
  private static func points(_ value:Double) -> String {
    if value > 0 && value < 0.01 { return "<0.01 pp" }
    return value.formatted(.number.precision(.fractionLength(0...2)))+" pp"
  }

  /// Compare the same seven weekdays twice. A missing date, a short day of
  /// monitoring or a large change in coverage makes the trend unreliable.
  private static func weeklyChange(_ history:[Day],on origin:Int) -> Double? {
    let days = history.suffix(21)
    guard days.count == 21, days.first?.id == origin-21, days.last?.id == origin-1,
          let shortest = days.map(\.seconds).min(), shortest >= 3600,
          days.allSatisfy({ $0.seconds*2 <= shortest*3 }) else { return nil }
    func change(_ values:[Double],_ start:Int) -> Double {
      let differences = (start..<(start+7)).map { values[$0+7]-values[$0] }.sorted()
      // At least six weekday pairs must agree beyond summation noise.
      return differences[1] > 1e-9 || differences[5] < -1e-9 ? differences[3]:0
    }
    let values = days.map(\.points)
    let earlier = change(values,0), recent = change(values,7)
    guard earlier*recent > 0 else { return nil }
    // Longer observation alone can raise the measured total. Require
    // agreement on rates too, without scaling any date to a full day.
    let rates = days.map { $0.points*3600/Double($0.seconds) }
    guard change(rates,0)*earlier > 0, change(rates,7)*recent > 0 else { return nil }
    return abs(earlier) < abs(recent) ? earlier:recent
  }

  /// An origin is the still-open date. Every offset sees exactly the same
  /// earlier completed dates. Totals can span resets and exceed 100 points.
  private static func issue(_ history:[Day],on origin:Int,weight:Double) -> [Estimate] {
    guard let last = history.last, history.count >= 2, last.id < origin,
          origin-last.id <= 14 else { return [] }
    let pairs = history.map { (day:$0.id,value:$0.points) }
    // Advancing the target multiplies every level weight by the same
    // factor, which cancels in a weighted mean. Compute it once per origin.
    guard let level = ForecastWeight.robust(pairs,on:origin,halfLife:7) else { return [] }
    let baseline = pairs.allSatisfy { $0.value == last.points } ? last.points :
      pairs.reduce(0.0) { $0 + $1.value }/Double(pairs.count)
    let trend = weeklyChange(history,on:origin)
    return (1...7).map { offset in
      let target = origin+offset
      let same = pairs.filter { (target-$0.day)%7 == 0 }
      let local = ForecastWeight.robust(same,on:target,halfLife:21) ?? level
      let support = same.reduce(0.0) { $0 + ForecastWeight.age(target-$1.day,halfLife:42) }
      let weekly = local == level ? level : (support*local+level)/(1+support)
      let prediction:Double
      if let trend, same.count >= 3 {
        // At +7 the most recent same weekday is two weeks before the
        // target. Project the three weekdays separately and use their
        // median so a single spike cannot set next week's level.
        let candidates = same.suffix(3).map { $0.value+Double((target-$0.day)/7)*trend }
        prediction = max(0,candidates.sorted()[1])
      } else { prediction = level+weight*(weekly-level) }
      return Estimate(level:level,weekly:weekly,baseline:baseline,matches:same.count,
                      prediction:prediction,change:trend)
    }
  }

  /// Compare both candidates only on already observed out-of-sample dates.
  /// Recent misses matter more. A zero error for both keeps the neutral mix.
  private static func weeklyWeight(_ checks:[Check],at target:Int) -> Double {
    var weekly = 0.0, level = 0.0
    for item in checks.suffix(28) where item.estimate.matches > 0 {
      let weight = ForecastWeight.age(target-item.day.id,halfLife:14)
      level += abs(item.estimate.level-item.day.points)*weight
      weekly += abs(item.estimate.weekly-item.day.points)*weight
    }
    let total = weekly + level
    guard total > 1e-9 else { return 0.5 }
    return min(0.9,max(0.1,level/total))
  }

  static func display(_ data:QuotaDays.Series) -> ObjectMap {
    let today = data.firstDay + data.count - 1
    var history = [Day](), checks = Array(repeating:[Check](),count:7)
    var issued = [[Estimate]]()
    // Replay the exact issue dates, including dates without measurements.
    // Score an outcome only after issuing that day's forecasts. In
    // particular the weekday mix cannot see the still-open day's error.
    for i in 0..<max(0,data.count-1) {
      let day = data.firstDay+i
      issued.append(issue(history,on:day,weight:weeklyWeight(checks[0],at:day)))
      guard let p = data.points[i],p.isFinite,p >= 0,data.coveredSeconds[i] >= 900 else { continue }
      let actual = Day(id:day,points:p,seconds:data.coveredSeconds[i])
      for offset in 1...7 where i >= offset && !issued[i-offset].isEmpty {
        checks[offset-1].append(Check(day:actual,estimate:issued[i-offset][offset-1]))
      }
      history.append(actual)
    }
    let observed = history.count
    let hours = data.hours?.enumerated().map { i,cell -> ObjectMap in
      var row:ObjectMap = ["label":String(format:"%02d:00",i),"value":"—","detail":"No comparable observations"]
      if let amount = cell.points,cell.coveredSeconds > 0,cell.days > 0 {
        let rate = amount*3600/Double(cell.coveredSeconds)
        row["value"] = points(rate)+"/h"
        row["points"] = rate
        row["detail"] = "\(cell.days) observed days · \(duration(cell.coveredSeconds)) covered"
        row["coveredSeconds"] = cell.coveredSeconds
        row["observedDays"] = cell.days
      }
      return row
    } ?? []
    let recentChecks = Array(checks[0].suffix(28))
    var metrics:ObjectMap = ["observedDays":observed,"checkCount":recentChecks.count]
    let accuracy:String
    let bands:[Double?] = checks.map { past in
      let misses = past.suffix(28).map(\.error).sorted()
      guard misses.count >= 7 else { return nil }
      return misses[(3*misses.count+3)/4-1]
    }
    if !recentChecks.isEmpty {
      let errors = recentChecks.map(\.error)
      let mae = errors.reduce(0,+)/Double(errors.count)
      let baseline = recentChecks.map(\.baselineError).reduce(0,+)/Double(errors.count)
      metrics["maePoints"] = mae
      metrics["baselineMAE"] = baseline
      accuracy = "One day ahead · Mean absolute miss \(points(mae)) over \(errors.count) replayed dates. The earlier daily average missed by \(points(baseline))."
      metrics["historicalMiss75"] = bands[0]
    } else { accuracy = "Checks need two earlier measured dates and a measured outcome after the forecast day." }
    let replay:[ObjectMap] = recentChecks.suffix(14).reversed().map { check in
      ["label":label(check.day.id),"value":points(check.estimate.prediction),"points":check.estimate.prediction,
       "actual":check.day.points,"detail":"Observed \(points(check.day.points)) · miss \(points(check.error)) · \(duration(check.day.seconds)) covered"]
    }
    var daily = [ObjectMap]()
    let mix = weeklyWeight(checks[0],at:today)
    let recentDays = history.filter { today-$0.id <= 7 }
    let priorDays = history.filter { (8...14).contains(today-$0.id) }
    let trend:String
    if !recentDays.isEmpty, !priorDays.isEmpty {
      func mean(_ days:[Day]) -> Double { days.reduce(0.0) { $0+$1.points }/Double(days.count) }
      let earlier = mean(priorDays), recent = mean(recentDays)
      trend = "Last seven days averaged \(points(recent)) across \(recentDays.count) observed days. The preceding week averaged \(points(earlier)) across \(priorDays.count)."
      metrics["recentMean"] = recent
      metrics["priorMean"] = earlier
    } else {
      trend = observed == 0 ? "No comparable completed days yet." : "A week-to-week comparison needs observations in both weeks."
    }
    let outlook = data.limited ? [] : issue(history,on:today,weight:mix)
    if !outlook.isEmpty {
      if let change = outlook.first?.change { metrics["weeklyChangePoints"] = change }
      else { metrics["weekdayWeight"] = mix }
      for (index,fit) in outlook.enumerated() {
        let offset = index+1
        let target = today + offset
        let expected = fit.prediction
        var note = fit.matches == 0 ? "Recent days only" : "\(fit.matches) matching weekdays"
        if let change = fit.change {
          note = "Three-week trend · " + (change > 0 ? "up ":"down ") + points(abs(change)) + " per week"
        }
        var row:ObjectMap = ["label":label(target),"points":expected,"value":points(expected),
          "matchingDays":fit.matches,"offset":offset,"checkCount":min(28,checks[index].count),
          "basis":fit.change != nil ? "trend":"weighted"]
        if let band = bands[index] {
          let low = max(0,expected-band), high = expected+band
          row["historicalMiss75"] = band
          row["low"] = low
          row["high"] = high
          note += " · \(points(low)) to \(points(high)) with past misses"
        }
        row["detail"] = note
        daily.append(row)
      }
    }
    let explanation = daily.isEmpty ?
      (data.limited ? "History was truncated. More complete data is needed." :
        "Needs two completed dates with at least 15 minutes observed and a reading within 14 days.") :
      "Observed allowance use per day if coverage stays similar. One percentage point is 1 pp. Totals can cross resets."
    let scope = data.historical ? "Historical outlook" : "Next seven days"
    return ["schema":1,"title":scope+" · "+(data.minutes == 300 ? "5h":"7d")+" allowance",
      "detail":explanation,"accuracy":accuracy,"trend":trend,
      "method":"\(observed) completed dates with data. Prior misses adjust the balance between recent use and matching weekdays. A consistent three-week trend can take precedence. Ranges use the 75th percentile of absolute misses at the same number of days ahead. They do not guarantee future coverage. Missing hours stay unknown.",
      "days":daily,"hours":hours,"checks":replay,"metrics":metrics]
  }
}
