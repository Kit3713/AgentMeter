import Foundation
import AgentMeterCore

/// Timer IDs are random public handles already bound to the selected
/// installation by the Fleet envelope. Names are local, including in errors.
enum FleetToolTimers {
  typealias Row = ObjectMap
  static let limited = "Countdown and check-in timers only. Watch rules require both timers and insights access."
  static let complete = "Countdown timers, check-in timers and watch rules. Names stay on the selected machine."

  static func read(_ query:FleetToolQuery,at now:Int) throws -> Row {
    guard query.name == .timers, query.valid(at:now) else { throw FleetTools.invalid }
    let selected = query.selections?["--timer"]
    let offset = query.selections?["--offset"].flatMap(Int.init) ?? 0
    let items = try TimerStore.rows(now:now,includeConditions:query.timerDetails,persist:false,only:selected)
    return ["asOf":now,"matches":items.count,"summary":TimerSummary(items,now:now).json,
            "rows":items.dropFirst(offset).prefix(query.limit).map { $0.json(at:now,includeName:false) }]
  }

  static func project(_ input:Row,query:FleetToolQuery,at now:Int) throws -> Row {
    let selected = query.selections?["--timer"]
    let offset = query.selections?["--offset"].flatMap(Int.init) ?? 0
    guard query.name == .timers, query.valid(at:now),
          let stamp = input["asOf"] as? NSNumber, !isBoolean(stamp), stamp as? Int == now,
          let count = input["matches"] as? NSNumber, !isBoolean(count), let total = count as? Int,
          (0...(selected == nil ? TimerStore.limit : 1)).contains(total),
          let entries = input["rows"] as? [Row],
          entries.count == min(query.limit,max(0,total-offset)),
          let data = input["summary"] as? Row, data.count <= 5,
          JSONSerialization.isValidJSONObject(data),
          let summary = try? JSONDecoder().decode(TimerSummary.self,from:JSONSerialization.data(withJSONObject:data)),
          summary.asOf == now, summary.valid(at:now), summary.active + summary.expired <= total,
          query.timerDetails || summary.active == 0 || summary.nextDeadline != nil else { throw FleetTools.corrupt }
    var seen = Set<String>()
    let rows = try entries.map { raw -> WatchdogTimer in
      guard let timer = WatchdogTimer.checked(raw,at:now), seen.insert(timer.id).inserted,
            selected == nil || timer.id == selected,
            query.timerDetails || timer.mode != "condition" else { throw FleetTools.corrupt }
      return timer
    }
    let page = TimerSummary(rows,now:now)
    let unseen = total-rows.count
    guard WatchdogTimer.ordered(rows) == rows,
          summary.active >= page.active, summary.expired >= page.expired,
          page.expired == min(rows.count,max(0,summary.expired-offset)),
          offset > 0 || summary.earliestExpired == page.earliestExpired,
          summary.active-page.active + summary.expired-page.expired <= unseen,
          (summary.nextDeadline ?? Int.max) <= (page.nextDeadline ?? Int.max),
          (summary.earliestExpired ?? Int.max) <= (page.earliestExpired ?? Int.max),
          summary.active != page.active || summary.nextDeadline == page.nextDeadline,
          summary.expired != page.expired || summary.earliestExpired == page.earliestExpired else {
      throw FleetTools.corrupt
    }
    var output:Row = ["asOf":now,"matches":total,"summary":summary.json,"rows":rows.map { $0.json(at:now) }]
    output["selections"] = query.selections
    if offset > 0 { output["offset"] = offset }
    if offset+rows.count < total { output["truncated"] = true }
    return output
  }

  static func cutoff(_ report:Row,until expiry:Int) -> Int {
    let summary = report["summary"] as? Row
    var end = min(expiry,summary?["nextDeadline"] as? Int ?? expiry)
    for row in report["rows"] as? [Row] ?? [] where row["state"] as? String == "active" {
      guard let evidence = row["observation"] as? Row, let stamp = evidence["through"] as? Int,
            let state = evidence["state"] as? String, ["observing","clear"].contains(state) else { continue }
      if let reset = evidence["reset"] as? Int { end = min(end,reset) }
      // A fresh inspection can have only a few seconds left on its most
      // recent collector observation. Do not extend the producer's lifetime.
      if evidence["source"] as? String == "quota" {
        let provider = (row["watch"] as? Row)?["provider"] as? String
        let kind:Int32 = provider == "CX" || provider == "CC" ? 0 : 2
        end = min(end,stamp+Int(am_quota_lifetime(kind)))
      } else { end = min(end,stamp+91) }
    }
    return end
  }

  /// Never manufacture an expiration or a notification after the reporter's
  /// last check. Keep the captured state until a fresh observation arrives.
  static func present(_ report:inout Row,query:FleetToolQuery,at now:Int,stale:Bool,
                      version:String? = nil,platform:String = FleetInspection.platformName) {
    let capture = report["asOf"] as? Int ?? now
    let remaining = TimerWatch.supportsRemaining(version)
    report["includesConditions"] = query.timerDetails
    report["scopeNote"] = query.timerDetails ? complete + (remaining ? "" : " " + TimerWatch.remainingRequirement) : limited
    report["metrics"] = TimerCommand.catalog(on:platform,includeRemaining:remaining)
    report["rows"] = (report["rows"] as? [Row] ?? []).map { row -> Row in
      var item = row
      if stale {
        item["remainingSeconds"] = nil
        item["alert"] = false
      } else if let deadline = item["deadline"] as? Int, item["state"] as? String == "active" {
        item["remainingSeconds"] = max(0,deadline-max(now,capture))
      }
      return item
    }
  }
}
