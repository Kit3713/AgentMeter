import Foundation
@testable import AgentMeterEngine

/// Test-only, chronological replay. Prediction takes an observation prefix.
/// Scoring takes a separate outcome, so a later reading cannot affect a fit.
enum QuotaForecastScore {
  struct ErrorSum {
    private(set) var count = 0
    private var sum = 0.0, absolute = 0.0, squared = 0.0
    mutating func record(_ prediction:Double,_ outcome:Double) {
      let error = prediction-outcome
      count += 1
      sum += error
      absolute += abs(error)
      squared += error*error
    }
    var bias:Double? { count > 0 ? sum/Double(count) : nil }
    var mae:Double? { count > 0 ? absolute/Double(count) : nil }
    var rmse:Double? { count > 0 ? sqrt(squared/Double(count)) : nil }
    var report:ObjectMap {
      var result:ObjectMap = ["n":count]
      result["bias"] = bias
      result["mae"] = mae
      result["rmse"] = rmse
      return result
    }
  }

  struct Estimate {
    let seconds:Double
    let left:Double
    let exhausts:Bool
  }

  struct Prediction {
    let recent:Estimate
    let personal:Estimate?
    let rate:Double
    var displayed:Estimate { personal ?? recent }
  }

  /// Both estimates use the same as-of time and the reset already supplied
  /// at that instant. No archive, snapshot, live client or provider call.
  static func issue(_ history:[Sample],at point:Sample,calendar:Calendar,
                    training:[Sample]? = nil,revision:UInt64 = 0) -> Prediction? {
    guard history.allSatisfy({ $0.time < point.time }),
          training?.allSatisfy({ $0.time < point.time && $0.reset <= point.time }) != false,
          let pace = QuotaPace.recent(Array(history.suffix(QuotaPace.sampleLimit-1)),
                                     through:point,at:point.time),
          let seconds = pace.remainingSeconds,let rate = pace.pointsPerHour else { return nil }
    let span = point.reset-point.time
    let recent = Estimate(seconds:Double(min(seconds,span)),
      left:max(0,100-point.used-rate*Double(span)/3600),exhausts:seconds < span)
    let personal = QuotaPattern.estimate(training ?? history,through:point,pace:pace,
                                         calendar:calendar,revision:revision).map {
      Estimate(seconds:Double($0.remainingSeconds ?? span),left:$0.remainingAtResetPct,
               exhausts:$0.remainingSeconds != nil)
    }
    return Prediction(recent:recent,personal:personal,rate:rate)
  }

  struct Outcome {
    let seconds:Double
    let exhausts:Bool
    // A real archive generally cannot establish the exact balance at reset.
    let left:Double?
    var censor:Double? = nil
  }

  /// In a recorded series the transition to 100% is interval-censored.
  /// A still-positive balance supplies a survival bound only through its
  /// own timestamp. Neither endpoint is an interpolated exhaustion time.
  struct Observation {
    let lower:Double
    let outcome:Outcome
    func minimumError(_ forecast:Double) -> Double {
      forecast-min(outcome.exhausts ? outcome.seconds:.infinity,max(lower,forecast))
    }
  }
  static func observation(_ future:[Sample],after issue:Sample) -> Observation? {
    guard QuotaPolicy.valid(issue),issue.used < 100 else { return nil }
    let short = issue.minutes == 300
    var previous = issue
    for point in future {
      if point.time >= issue.reset { break }
      guard QuotaPolicy.valid(point),point.provider == issue.provider,point.minutes == issue.minutes,
            point.time > previous.time,!QuotaPace.newInterval(point,after:previous) else { return nil }
      let gap = point.time-previous.time
      guard gap <= (short ? 3600:21600) else { return nil }
      if point.used == 100 {
        guard gap <= (short ? 900:3600) else { return nil }
        return Observation(lower:Double(previous.time-issue.time),
          outcome:Outcome(seconds:Double(point.time-issue.time),exhausts:true,left:nil))
      }
      previous = point
    }
    guard previous.time > issue.time, issue.reset-previous.time <= (short ? 300:1800) else { return nil }
    let span = Double(previous.time-issue.time)
    return Observation(lower:span,outcome:Outcome(seconds:span,exhausts:false,left:nil,censor:span))
  }

  struct Measured {
    private(set) var hours = ErrorSum(), points = ErrorSum()
    private(set) var hits = 0, missedLimits = 0, falseAlarms = 0
    mutating func record(_ estimate:Estimate,_ target:Outcome) {
      hours.record(estimate.seconds/3600,target.seconds/3600)
      if let balance = target.left { points.record(estimate.left,balance) }
      if estimate.exhausts == target.exhausts { hits += 1 }
      else if target.exhausts { missedLimits += 1 }
      else { falseAlarms += 1 }
    }
    var report:ObjectMap {
      ["hours":hours.report,"reservePoints":points.report,"hits":hits,
       "missedLimits":missedLimits,"falseAlarms":falseAlarms]
    }
  }

  struct Summary {
    private(set) var origins = 0, eligible = 0, personal = 0, confirmedLimits = 0
    private(set) var recent = Measured(), displayed = Measured(), onMatched = Measured(), matched = Measured()
    mutating func record(_ prediction:Prediction?,_ outcome:Outcome?) {
      origins += 1
      guard let prediction else { return }
      eligible += 1
      if prediction.personal != nil { personal += 1 }
      // Survival to a last observation cannot prove survival to reset.
      guard let outcome, outcome.censor == nil else { return }
      if outcome.exhausts { confirmedLimits += 1 }
      recent.record(prediction.recent,outcome)
      displayed.record(prediction.displayed,outcome)
      if let value = prediction.personal {
        onMatched.record(prediction.recent,outcome)
        matched.record(value,outcome)
      }
    }
    var report:ObjectMap {
      ["origins":origins,"issued":eligible,"abstained":origins-eligible,
       "personal":personal,"fallback":eligible-personal,"unscorable":eligible-recent.hours.count,
       "confirmedLimits":confirmedLimits,"recent":recent.report,"displayed":displayed.report,
       "recentOnMatched":onMatched.report,"patternOnMatched":matched.report]
    }
  }
}
