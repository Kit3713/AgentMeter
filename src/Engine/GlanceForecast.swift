import Foundation

/// A second percentage alongside the provider logo repeats the bar. Use
/// the same plan guidance as Usage. Preserve an earlier recent-pace warning
/// alongside the personalized estimate rather than hiding the usual pattern.
struct GlanceForecast {
  let text:String, evidence:String
  let validUntil:Int
  let window:Int
  let warning:Bool

  init?(_ guidance:ObjectMap?,at now:Int) {
    guard let guidance, let row = QuotaGuidance.current(guidance,at:now),
          let end = row["validUntil"] as? Int, end > now,
          let minutes = row["minutes"] as? Int, let observed = row["asOf"] as? Int,
          let detail = row["detail"] as? String else { return nil }
    evidence = detail
    window = minutes
    var cutoff = end
    switch row["state"] as? String {
    case "projected":
      guard let seconds = row["remainingSeconds"] as? Int, seconds > max(0,now-observed) else { return nil }
      text = "≈" + duration(seconds-max(0,now-observed)) + " left"
      warning = true
    case "reset-first":
      text = "Likely lasts to reset"
      warning = row["recentLimit"] != nil
    case "idle":
      text = "No recent use"
      warning = false
    case "insufficient":
      if let seconds = row["earlySeconds"] as? Int, seconds > max(0,now-observed),
         seconds <= 86_400_000, let reset = row["reset"] as? Int {
        text = seconds < reset-observed ?
          "Early ≈" + duration(seconds-max(0,now-observed)) + " left" : "Early · Reset first"
        cutoff = min(cutoff,observed+seconds)
      } else if let rate = row["sustainablePointsPerHour"] as? Double,rate > 0 {
        let amount = rate < 0.01 ? "<0.01" : rate.formatted(.number.precision(.fractionLength(0...2)))
        text = "Budget " + amount + " pp/h"
      } else { return nil }
      warning = false
    case "exhausted":
      text = "Limit reached"
      warning = true
    default: return nil
    }
    validUntil = cutoff
  }
  var label:String { (window == 300 ? "5h":"7d") + " · " + text }

  /// A Fleet window carries numbers only. Validate it with the same
  /// engine policy and construct all of the display text on the viewer.
  static func window(_ pace:QuotaPace?,at now:Int) -> Self? {
    guard let pace else { return nil }
    let window:ObjectMap = ["minutes":pace.minutes,"usedPct":pace.usedPct,
      "observed":pace.asOf,"reset":pace.reset,"validUntil":pace.validUntil,"pace":pace.json]
    return Self(QuotaGuidance.plan([window],at:now),at:now)
  }
}
