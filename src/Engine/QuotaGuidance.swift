import Foundation

extension QuotaPace {
  /// A provisional rate is eligible only on the same comparable segment
  /// used by recent(). Never let it trigger alerts or become training data.
  var earlySeconds:Int? {
    guard state == "insufficient", samples >= 2, asOf-from >= 60, startUsedPct < usedPct else { return nil }
    let amount = QuotaPolicy.amounts(from:startUsedPct,to:usedPct)
    guard amount.spent/amount.scale >= 0.1, amount.left > 0,
          let seconds = Int(exactly:(amount.left*Double(asOf-from)/amount.spent).rounded()) else { return nil }
    return max(1,seconds)
  }
  /// Positive separation between the projected limit and this same
  /// window's reset. Both instants are fixed at the time of observation.
  static func secondsBeforeReset(asOf:Int,reset:Int,remaining:Int) -> Int? {
    guard asOf > 0,reset > asOf,reset <= QuotaPolicy.lastTimestamp,
          remaining > 0,remaining < reset-asOf else { return nil }
    return reset-asOf-remaining
  }
  var secondsBeforeReset:Int? {
    guard state == "projected",let remainingSeconds else { return nil }
    return Self.secondsBeforeReset(asOf:asOf,reset:reset,remaining:remainingSeconds)
  }

  /// The average allowance left per hour from the exact measurement onward.
  /// Leave this anchored to the reading even while displaying a countdown.
  var sustainablePointsPerHour:Double {
    guard reset > asOf, asOf > 0, (0...100).contains(usedPct) else { return 0 }
    return QuotaPolicy.points(from:usedPct,to:100)*3600/Double(reset-asOf)
  }

  static func budget(_ rate:Double) -> String {
    let speed = rate.formatted(.number.precision(.fractionLength(0...2)))
    let amount = rate > 0 && rate < 0.01 ? "<0.01" : speed
    return amount + (amount == 1.formatted() ? " point/h" : " points/h") + " to reach reset"
  }
  var budget:String { Self.budget(sustainablePointsPerHour) }
}

/// A plan is a comparison of one account's overlapping windows. Never add
/// balances, rates, or time from one window to the other.
enum QuotaGuidance {
  private struct Window {
    let minutes:Int
    let asOf:Int
    let reset:Int
    let validUntil:Int
    let pace:QuotaPace?
    let used:Double
    var state:String {
      if used == 100 { return "exhausted" }
      if let personal = pace?.pattern { return personal.remainingSeconds == nil ? "reset-first" : "projected" }
      return pace?.state ?? "insufficient"
    }
    var expiry:Int? {
      guard state == "projected", let duration = pace?.pattern?.remainingSeconds ?? pace?.remainingSeconds else { return nil }
      return asOf+duration
    }
    var measured:Bool { state == "exhausted" || state == "projected" || state == "reset-first" }
  }

  private static func integer(_ row:ObjectMap,_ key:String) -> Int? { QuotaPolicy.number(row[key]) as? Int }

  private static func reading(_ input:ObjectMap, at now:Int) -> Window? {
    let state = input["state"] as? String ?? "fresh"
    guard state == "fresh" || state == "reported",
          let minutes = integer(input,"minutes"), QuotaPolicy.windows.contains(minutes),
          let used = QuotaPolicy.number(input["usedPct"])?.doubleValue, (0...100).contains(used),
          let time = integer(input,"observed"), time > 0, time <= now+5,
          let reset = integer(input,"reset"), reset > max(time,now), reset <= 253_402_300_799 else { return nil }
    var pace:QuotaPace?
    if let raw = input["pace"] {
      var row = input
      row["state"] = "fresh"
      guard let data = raw as? ObjectMap, let measured = QuotaPace.checked(data,window:row,at:now) else { return nil }
      pace = measured
    }
    var end = min(reset,pace?.validUntil ?? integer(input,"validUntil") ?? time+600)
    for key in ["validUntil","paceValidUntil"] where input[key] != nil {
      guard let deadline = integer(input,key) else { return nil }
      end = min(end,deadline)
    }
    guard now < end, end <= time+1800 else { return nil }
    return Window(minutes:minutes,asOf:time,reset:reset,validUntil:end,pace:pace,used:used)
  }

  static func plan(_ windows:[ObjectMap],at now:Int) -> ObjectMap? {
    guard (1...253_402_300_799).contains(now), (1...2).contains(windows.count) else { return nil }
    // Finance permits a plan to group unrelated accounts. Only a verified
    // single allowance is eligible for a joint forecast.
    for key in ["account","provider","accountOrdinal"] {
      let identities = windows.compactMap { $0[key].map { String(describing:$0) } }
      if !identities.isEmpty && (identities.count != windows.count || Set(identities).count != 1) { return nil }
    }
    var byWindow = [Int:ObjectMap]()
    for row in windows {
      guard let minutes = integer(row,"minutes"), QuotaPolicy.windows.contains(minutes),
            byWindow[minutes] == nil, row["paceIssue"] == nil, row["state"] as? String != "conflict" else { return nil }
      byWindow[minutes] = row
    }
    let active = QuotaPolicy.windows.compactMap { minutes in byWindow[minutes].flatMap { reading($0,at:now) } }
    guard !active.isEmpty else { return nil }
    let short = byWindow[300] ?? [:]
    let weeklyOnly = active.count == 1 && active.first?.minutes == 10080 &&
      (short["state"] as? String == "uncapped" || short["state"] as? String == "no 5h cap" ||
       short["uncapped"] as? Bool == true || integer(short,"uncapped") == 1) &&
      (short["observed"] == nil || integer(short,"observed") == active.first?.asOf)
    let hasAll = active.count == 2 || weeklyOnly
    let full = hasAll && active.allSatisfy(\.measured)
    let first:Window
    if let empty = active.filter({ $0.state == "exhausted" }).max(by:{ $0.reset < $1.reset }) {
      // With two exhausted allowances, work needs both to become usable.
      first = empty
    } else if let earliest = active.filter({ $0.expiry != nil }).min(by:{ ($0.expiry ?? .max) < ($1.expiry ?? .max) }) {
      first = earliest
    } else if let reset = active.filter({ $0.state == "reset-first" }).min(by:{ $0.reset < $1.reset }) {
      first = reset
    } else if let learning = active.first(where:{ $0.state == "insufficient" }) {
      first = learning
    } else {
      first = active[0]
    }
    var result:ObjectMap = ["state":first.state,"coverage":full ? "full":"partial","minutes":first.minutes,
                            "basis":first.pace?.pattern == nil ? "recent":"pattern",
                            "asOf":first.asOf,"reset":first.reset,"validUntil":active.map(\.validUntil).min() ?? first.validUntil,
                            "sustainablePointsPerHour":QuotaPolicy.points(from:first.used,to:100)*3600/Double(first.reset-first.asOf)]
    if let expiry = first.expiry { result["remainingSeconds"] = expiry-first.asOf }
    // A familiar quiet period may not happen during a deadline push. Compare
    // absolute times because the two windows can be sampled independently.
    // Keep the usual outlook, but surface the first earlier limit if work
    // continues at the observed rate, even when it is the other window.
    if first.state == "projected" || first.state == "reset-first" {
      let sooner = active.compactMap { item -> (deadline:Int, pace:QuotaPace)? in
        guard let pace = item.pace, pace.pattern != nil, pace.state == "projected",
              let seconds = pace.remainingSeconds else { return nil }
        let deadline = pace.asOf + seconds
        guard deadline < (first.expiry ?? Int.max) else { return nil }
        return (deadline,pace)
      }.min { $0.deadline < $1.deadline }
      if let sooner {
        result["recentLimit"] = ["minutes":sooner.pace.minutes,"asOf":sooner.pace.asOf,
                                 "reset":sooner.pace.reset,"remainingSeconds":sooner.deadline-sooner.pace.asOf]
      }
    }
    if let seconds = first.pace?.earlySeconds {
      result["earlySeconds"] = seconds
    }
    if weeklyOnly { result["weeklyOnly"] = true }
    if !hasAll { result["missingWindow"] = true }
    if let other = active.first(where:{ $0.minutes != first.minutes }) {
      if !other.measured { result["otherPaceUnknown"] = true }
      if other.state == "exhausted" { result["bothExhausted"] = true }
      if let expiry = first.expiry, other.reset < expiry { result["otherResetsFirst"] = true }
    }
    return current(result,at:now)
  }

  /// Re-render only a controller- or locally-produced summary. The wire
  /// format carries independently verified windows, never prepared strings.
  static func current(_ guidance:ObjectMap,at now:Int) -> ObjectMap? {
    guard (1...253_402_300_799).contains(now),
          let minutes = integer(guidance,"minutes"), QuotaPolicy.windows.contains(minutes),
          let asOf = integer(guidance,"asOf"), asOf > 0, asOf <= now+5,
          let end = integer(guidance,"validUntil"), now < end, end <= asOf+1800,
          let reset = integer(guidance,"reset"), reset >= end, reset <= 253_402_300_799,
          let rate = QuotaPolicy.number(guidance["sustainablePointsPerHour"])?.doubleValue,
          (0...360_000).contains(rate), let state = guidance["state"] as? String else { return nil }
    let span = minutes == 300 ? "5h" : "7d", other = minutes == 300 ? "7d" : "5h"
    let title:String
    var notes = ["\(span) resets in " + duration(reset-now)]
    var output = guidance
    output["secondsBeforeReset"] = nil
    switch state {
    case "exhausted":
      title = guidance["bothExhausted"] as? Bool == true ? "Both allowances used" : "\(span) allowance used"
    case "projected":
      guard let remaining = integer(guidance,"remainingSeconds"), remaining > max(0,now-asOf),
            let gap = QuotaPace.secondsBeforeReset(asOf:asOf,reset:reset,remaining:remaining),
            end <= asOf+remaining else { return nil }
      title = "About " + duration(remaining-max(0,now-asOf)) + " left · \(span) limit"
      output["secondsBeforeReset"] = gap
      notes.insert("Could run out \(duration(gap)) before the \(span) reset",at:0)
      notes.append(guidance["basis"] as? String == "pattern" ? "Usual pattern" : "Recent pace")
    case "reset-first":
      title = guidance["coverage"] as? String == "full" ? "Lasts to reset · \(span) window" : "\(span) lasts to reset"
      notes.append(guidance["basis"] as? String == "pattern" ? "Usual pattern" : "Recent pace")
    case "idle": title = "No recent change"
    case "insufficient":
      title = "Learning pace"
      if let seconds = integer(guidance,"earlySeconds"),seconds > max(0,now-asOf),
         seconds <= 86_400_000 {
        let early = seconds < reset-asOf ?
          "Early estimate · About " + duration(seconds-max(0,now-asOf)) + " left" :
          "Early estimate · Reset first"
        notes.insert(early,at:0)
      }
    default: return nil
    }
    if rate > 0 { notes.append(QuotaPace.budget(rate)) }
    if guidance["weeklyOnly"] as? Bool == true { notes.append("No 5h cap") }
    if guidance["missingWindow"] as? Bool == true { notes.append("\(other) balance unknown") }
    if guidance["otherPaceUnknown"] as? Bool == true { notes.append("\(other) pace unknown") }
    if guidance["otherResetsFirst"] as? Bool == true { notes.append("\(other) resets sooner") }
    output["recentWarning"] = nil
    if var limit = guidance["recentLimit"] as? ObjectMap {
      guard state == "projected" || state == "reset-first",
            let window = integer(limit,"minutes"), QuotaPolicy.windows.contains(window),
            let start = integer(limit,"asOf"), start > 0, start <= now+5, end <= start+1800,
            let refill = integer(limit,"reset"),let seconds = integer(limit,"remainingSeconds"),
            let gap = QuotaPace.secondsBeforeReset(asOf:start,reset:refill,remaining:seconds),
            end <= start+seconds else { return nil }
      if window == minutes && (start != asOf || refill != reset) { return nil }
      let usual = state == "projected" ? integer(guidance,"remainingSeconds") : nil
      if let usual, start+seconds >= asOf+usual { return nil }
      limit["secondsBeforeReset"] = gap
      output["recentLimit"] = limit
      let left = duration(seconds-max(0,now-start))
      if window != minutes || usual.map({ duration($0-max(0,now-asOf)) }) != left {
        let short = window == 300 ? "5h" : "7d"
        let note = "At recent pace, \(short) could run out in \(left)"
        notes.insert(note+" (\(duration(gap)) before reset)",at:0)
        output["recentWarning"] = note
      }
    }
    output["title"] = title
    output["detail"] = notes.joined(separator:" · ")
    return output
  }
}

extension Meter {
  func planGuidance(_ provider:Int,at now:Int) -> ObjectMap? {
    guard matchesProfiles, QuotaPolicy.supported(provider), (1...253_402_300_799).contains(now),
          ExecutionSnapshot.state(updated,now:now) == "fresh" else { return nil }
    var windows = [ObjectMap]()
    for minutes in QuotaPolicy.windows {
      guard let sample = limit(provider,minutes), sample.valid(now), matchesQuotaBinding(sample) else { continue }
      var row:ObjectMap = ["minutes":minutes,"usedPct":sample.used,"observed":sample.time,"reset":sample.reset]
      row["validUntil"] = sample.quotaDeadline
      row["pace"] = pace(provider,minutes,at:now)?.json
      windows.append(row)
    }
    if !windows.contains(where:{ $0["minutes"] as? Int == 300 }), noFiveHourCap(provider,at:now) != nil {
      windows.append(["minutes":300,"uncapped":true])
    }
    return QuotaGuidance.plan(windows,at:now)
  }
}
