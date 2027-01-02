import Foundation
import AgentMeterCore

extension FleetToolQuery {
  /// A wait must depend exclusively on a measured reading. Finance only
  /// requests pace with its existing, separately authorized plan windows.
  var supportsQuotaPace:Bool { (name == .quotas && quotaWait == nil) || name == .accounts || planWindows }
  var explainQuota:Bool { name == .quotas && selections?["--explain"] != nil }
  var supportsQuotaHours:Bool { explainQuota && selections?["--account"].map(FleetID.valid) == true }
}

/// The reporter computes pace once. The controller accepts only that bounded
/// measurement, then supplies the text and time at which it is being viewed.
enum FleetQuotaPace {
  static let sources:Set<String> = [
    "Claude status line","Claude /usage","Codex account","Codex session","Mac collector","agy usage"
  ]

  static func sharedLabel(_ provider:String,row:ObjectMap) -> String {
    if let ordinal = row["accountOrdinal"] as? Int, (1...96).contains(ordinal) {
      return provider + " " + String(ordinal)
    }
    if provider == "Antigravity", let values = row["values"] as? ObjectMap {
      switch QuotaPolicy.number(values["sourceIndex"]) as? Int {
      case 2: return "AG Gemini"
      case 3: return "AG Claude/GPT"
      default: break
      }
    }
    return provider
  }

  static func project(_ raw:Any?,window:ObjectMap,at now:Int) throws -> ObjectMap? {
    guard let raw, !(raw is NSNull) else { return nil }
    guard let input = raw as? ObjectMap, input.count <= 12,
          window["state"] as? String == "fresh",
          let value = QuotaPace.checked(input,window:window,at:now) else { throw FleetTools.corrupt }
    if let end = QuotaPolicy.number(window["validUntil"]) as? Int, value.validUntil > end {
      throw FleetTools.corrupt
    }
    if window["source"] as? String == "agy usage" || window["provider"] as? String == "Antigravity" {
      guard value.validUntil <= value.asOf + Int(am_quota_lifetime(2)) else { throw FleetTools.corrupt }
    }
    return value.json
  }

  /// Daily observations and aggregate hours require one selected account.
  /// The reporter's formatted forecast is never a wire field. Rebuild it
  /// below only after checking the receipt and its selected window.
  static func days(_ raw:ObjectMap,query:FleetToolQuery,windows:[ObjectMap],at now:Int) throws -> ObjectMap? {
    guard query.explainQuota, let account = query.selections?["--account"], FleetID.valid(account),
          let days = QuotaDays.project(raw,at:now),
          let minutes = QuotaPolicy.number(days["minutes"]) as? Int, QuotaPolicy.windows.contains(minutes),
          query.by == "all" || query.by == (minutes == 300 ? "5h" : "7d"),
          let asOf = QuotaPolicy.number(days["asOf"]) as? Int else { throw FleetTools.corrupt }
    guard let selected = windows.first(where:{
      $0["account"] as? String == account && $0["minutes"] as? Int == minutes
    }), selected["superseded"] as? Bool != true else { return nil }
    if days["historical"] as? Bool == true {
      guard asOf <= now, days["validUntil"] == nil, days["reset"] == nil else { throw FleetTools.corrupt }
    } else {
      guard let pace = selected["pace"] as? ObjectMap, let reading = QuotaPace.checked(pace,window:selected,at:now),
            asOf == reading.asOf, QuotaPolicy.number(days["reset"]) as? Int == reading.reset,
            QuotaPolicy.number(days["validUntil"]) as? Int == reading.validUntil else { throw FleetTools.corrupt }
    }
    return days
  }

  static func presentDays(_ report:inout ObjectMap,query:FleetToolQuery,at now:Int,stale:Bool,freshUntil:Int) {
    guard var raw = report.removeValue(forKey:"days") as? ObjectMap,
          let windows = report["windows"] as? [ObjectMap] else { return }
    // The receipt was already checked against its own observation time.
    // While the grant remains valid, preserve the measured history without
    // extending an expired allowance or retaining a reset countdown.
    if let deadline = raw["validUntil"] as? Int, stale || now >= min(deadline,freshUntil) {
      raw["historical"] = true
      raw["validUntil"] = nil
      raw["reset"] = nil
    }
    guard let checked = try? days(raw,query:query,windows:windows,at:now),
          var display = QuotaDays.display(checked) else { return }
    if checked["historical"] as? Bool != true {
      guard !stale, let deadline = checked["validUntil"] as? Int, now < min(deadline,freshUntil) else { return }
      display["validUntil"] = min(deadline,freshUntil)
    }
    report["days"] = display
  }

  /// Both estimates expire with the same visible report. The pattern only
  /// contains summary evidence. The underlying days and hours stay local.
  static func display(_ value:QuotaPace,at now:Int,until cutoff:Int) -> ObjectMap? {
    let end = min(cutoff,value.validUntil)
    guard now < end, var display = value.display(at:now) else { return nil }
    display["validUntil"] = end
    if var pattern = display["pattern"] as? ObjectMap {
      pattern["validUntil"] = min(end,QuotaPolicy.number(pattern["validUntil"]) as? Int ?? end)
      display["pattern"] = pattern
    }
    return display
  }

  /// A verified cached page may still describe past usage after a reset,
  /// disconnection or expiry. Never keep a live estimate in that case.
  static func present(_ report:inout ObjectMap,at now:Int,stale:Bool,freshUntil:Int,
                      changed:Set<String> = []) {
    guard let windows = report["windows"] as? [ObjectMap] else { return }
    let parent = report["account"] as? String
    report["windows"] = windows.map { window -> ObjectMap in
      var result = window
      result["paceDisplay"] = nil
      result["paceValidUntil"] = nil
      result["sustainablePointsPerHour"] = nil
      result["planGuidance"] = nil
      result["explanationDisplay"] = nil
      let superseded = (window["account"] as? String ?? parent).map(changed.contains) == true
      if superseded { result["superseded"] = true }
      guard !stale, !superseded, freshUntil > now, let raw = window["pace"] as? ObjectMap,
            let value = QuotaPace.checked(raw,window:window,at:now) else {
        result["pace"] = nil
        result["explanation"] = nil
        return result
      }
      let cutoff = min(value.validUntil,freshUntil)
      result["paceDisplay"] = display(value,at:now,until:cutoff)
      result["paceValidUntil"] = cutoff
      result["sustainablePointsPerHour"] = value.sustainablePointsPerHour
      if let explanation = explanationDisplay(result,at:now,until:cutoff) {
        result["explanationDisplay"] = explanation
      } else { result["explanation"] = nil }
      return result
    }
  }

  /// Compare windows only within this checked report and the same verified
  /// account. A window whose pace expired cannot re-enter through an old
  /// percentage. A weekly-only marker still explains why the 5h cap is absent.
  static func guidance(_ windows:[ObjectMap],at now:Int) -> ObjectMap? {
    let eligible = windows.filter {
      $0["pace"] != nil || $0["state"] as? String == "no 5h cap" || $0["state"] as? String == "uncapped" ||
      QuotaPolicy.number($0["uncapped"]) == 1
    }
    guard eligible.contains(where:{ $0["pace"] != nil }) else { return nil }
    return QuotaGuidance.plan(eligible,at:now)
  }

  static func plans(_ report:inout ObjectMap,at now:Int) {
    guard var rows = report["windows"] as? [ObjectMap] else { return }
    let parent = report["account"] as? String
    var groups = [String:[Int]](), ordered = [String]()
    for index in rows.indices {
      guard let account = rows[index]["account"] as? String ?? parent, FleetID.valid(account) else { continue }
      if groups[account] == nil { ordered.append(account) }
      groups[account,default:[]].append(index)
    }
    var plans = [ObjectMap]()
    for id in ordered {
      guard let indices = groups[id], var plan = guidance(indices.map { rows[$0] },at:now) else { continue }
      for index in indices where rows[index]["pace"] != nil { rows[index]["planGuidance"] = plan }
      plan["account"] = id
      plan["provider"] = indices.first.flatMap { rows[$0]["provider"] } ?? report["provider"]
      plans.append(plan)
    }
    if parent == nil { report["plans"] = plans.isEmpty ? nil : plans }
    report["windows"] = rows
  }

  private static func explanationDisplay(_ window:ObjectMap,at now:Int,until cutoff:Int) -> ObjectMap? {
    guard now < cutoff, let raw = window["explanation"] as? ObjectMap,
          var output = QuotaExplanation.display(raw,window:window,at:now) else { return nil }
    output["validUntil"] = cutoff
    return output
  }

  /// Presentation rows follow the quota table in order. A blank entry keeps
  /// missing observations from moving another account's estimate up one row.
  static func displayRow(_ window:ObjectMap,label:String,at now:Int) -> ObjectMap? {
    guard let input = window["pace"] as? ObjectMap,
          let value = QuotaPace.checked(input,window:window,at:now) else { return nil }
    let cutoff = min(value.validUntil,QuotaPolicy.number(window["paceValidUntil"]) as? Int ?? value.validUntil)
    guard let display = display(value,at:now,until:cutoff) else { return nil }
    var row:ObjectMap = ["label":label,"minutes":value.minutes,"usedPct":value.usedPct,
                         "observed":value.asOf,"reset":value.reset,"validUntil":cutoff,
                         "pace":value.json,"paceDisplay":display]
    row["remainingPct"] = QuotaPolicy.number(window["remainingPct"])
    row["explanationDisplay"] = explanationDisplay(window,at:now,until:cutoff)
    if let id = window["account"] as? String, FleetID.valid(id) { row["account"] = id }
    if let plan = window["planGuidance"] as? ObjectMap,
       let deadline = QuotaPolicy.number(plan["validUntil"]) as? Int, deadline <= cutoff {
      row["planGuidance"] = QuotaGuidance.current(plan,at:now)
    }
    if let source = window["source"] as? String, sources.contains(source) || source == "Shared report" {
      row["source"] = source
    }
    return row
  }
}
