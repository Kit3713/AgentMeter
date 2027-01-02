import Foundation

/// The external vocabulary is deliberately smaller than a dashboard. Neither
/// an arbitrary source label nor a server-supplied display string can enter it.
enum GlanceMetric:String,CaseIterable {
  case waiting = "agents.waiting", busy = "agents.busy"
  case expired = "timers.expired", active = "timers.active", next = "timers.next"
  case left = "quota.left", reset = "quota.reset"
  case cpu = "ai.cpu", memory = "ai.memory", writes = "ai.writes", transfers = "ai.transfers"
  case childWrites = "children.writes", childTransfers = "children.transfers"
  case systemPower = "system.power", aiPower = "ai.power", localPower = "local.power"
  case localCPU = "local.cpu", localMemory = "local.memory", runtimes = "local.runtimes"
  case localTokens = "local.tokens", reporting = "fleet.reporting", total = "fleet.total"

  var label:String {
    switch self {
    case .waiting: return "Waiting"
    case .busy: return "Busy"
    case .expired: return "Expired timers"
    case .active: return "Active timers"
    case .next: return "Next timer"
    case .left: return "Allowance left"
    case .reset: return "Plan reset"
    case .cpu: return "AI CPU"
    case .memory: return "AI memory"
    case .writes: return "AI writes"
    case .transfers: return "Windows process transfers"
    case .childWrites: return "Child writes"
    case .childTransfers: return "Windows child transfers"
    case .systemPower: return "System power"
    case .aiPower: return "Estimated AI power"
    case .localPower: return "Estimated local AI power"
    case .localCPU: return "Local AI CPU"
    case .localMemory: return "Local AI memory"
    case .runtimes: return "Local runtimes"
    case .localTokens: return "Local tokens"
    case .reporting: return "Reporting"
    case .total: return "Computers"
    }
  }
  var unit:String {
    switch self {
    case .cpu,.localCPU,.left: return "%"
    case .memory,.localMemory: return "bytes"
    case .writes,.transfers,.childWrites,.childTransfers: return "B/s"
    case .systemPower,.aiPower,.localPower: return "W"
    case .next,.reset: return "unix"
    case .localTokens: return "tokens"
    default: return "count"
    }
  }
  var catalog:ObjectMap { ["id":rawValue,"label":label,"unit":unit] }
  func text(_ n:Double,now:Int) -> String {
    func number(_ value:Double) -> String {
      let rounded = (value * 10).rounded() / 10
      if rounded == 0 && value > 0 { return "<0.1" }
      if let integer = Int(exactly:rounded) { return String(integer) }
      return String(rounded)
    }
    switch unit {
    case "%":
      if self == .left, n > 0, n < 1 { return "<1%" }
      if self == .left, n > 99, n < 100 { return ">99%" }
      return number(n) + "%"
    case "W": return number(n) + " W"
    case "unix": return "in " + duration(max(0,Int(n)-now))
    case "tokens": return compact(Int(n))
    case "bytes","B/s":
      let suffix = unit == "B/s" ? "/s" : ""
      for (scale,symbol) in [(1e12,"TB"),(1e9,"GB"),(1e6,"MB"),(1e3,"kB")] where n >= scale {
        return number(n/scale) + " " + symbol + suffix
      }
      return number(n) + " B" + suffix
    default: return String(Int(n))
    }
  }
}

extension GlanceCommand.Preset {
  var metrics:[GlanceMetric] {
    switch self {
    case .attention:
      return [.waiting,.expired,.busy,.next,.left,.cpu,.writes,.transfers,.active,.aiPower,.memory,.runtimes,.reporting]
    case .quota: return [.left,.reset,.waiting,.busy,.expired,.next,.active,.reporting]
    case .build:
      return [.cpu,.memory,.writes,.childWrites,.transfers,.childTransfers,.aiPower,.systemPower,.busy,.next,.waiting]
    case .local:
      return [.runtimes,.localCPU,.localMemory,.localPower,.localTokens,.systemPower,.waiting,.busy,.expired]
    case .fleet:
      return [.reporting,.total,.waiting,.busy,.expired,.left,.aiPower,.writes,.transfers,.cpu,.memory,.active]
    }
  }
}

extension GlanceReading {
  typealias Metric = GlanceMetric
  func presentation(_ options:GlanceCommand.Options,now:Int,blocked:Bool = false) -> ObjectMap {
    let live = !blocked && until.map { now < $0 } == true && (!values.isEmpty || !windows.isEmpty)
    let state:String
    if blocked { state = "denied" }
    else if !live { state = staleAt != nil ? "stale" : "unavailable" }
    else { state = partial || windows.count > 32 ? "partial" : "fresh" }
    let stamp = blocked ? nil : live ? observed : staleAt
    var result:ObjectMap = [
      "schema":1,"scope":options.target.scope,"host":host,"preset":options.preset.rawValue,
      "source":"cached","state":state,"observedAt":stamp as Any? ?? NSNull(),
      "ageSeconds":stamp.map { max(0,now-$0) } as Any? ?? NSNull(),
      "waiting":NSNull(),"waitingComplete":live && waitingComplete,
      "busy":NSNull(),"expired":NSNull(),"metrics":[ObjectMap](),"quotas":[ObjectMap]()
    ]
    guard live else {
      let title = blocked ? "Access denied" : state == "stale" ? "Reading expired" : "No current reading"
      result["title"] = title
      result["compact"] = title
      result["detail"] = blocked ? "Check Fleet access" : "Check the collector and report age"
      return result
    }
    result["validUntil"] = until
    if waitingComplete,let activityAt { result["activityAt"] = activityAt }
    let sorted = windows.sorted(by:GlanceWindow.tighter).prefix(32)
    let tight = sorted.first
    result["quotas"] = sorted.map { $0.row(fleet:options.target == .fleet) }
    var all = values
    all[.left] = tight?.left
    all[.reset] = tight.map { Double($0.reset) }
    for (key,id) in [("waiting",Metric.waiting),("busy",.busy),("expired",.expired)] {
      if let value = all[id], let n = Int(exactly:value) { result[key] = n }
    }
    let preset = options.preset
    let ids = preset.metrics.filter { all[$0] != nil }.prefix(8)
    func label(_ id:Metric) -> String {
      if id == .systemPower && estimatedSystem { return "Estimated system power" }
      return id.label
    }
    result["metrics"] = ids.compactMap { id -> ObjectMap? in
      guard let value = all[id] else { return nil }
      var row = id.catalog
      row["label"] = label(id)
      row["value"] = value
      row["text"] = id.text(value,now:now)
      return row
    }
    func summary(_ id:Metric) -> String? {
      guard let value = all[id] else { return nil }
      let text = id.text(value,now:now)
      switch id {
      case .waiting:
        return waitingComplete ? text + " waiting" : text + (value == 1 ? " verified wait" : " verified waits")
      case .busy: return text + " busy"
      case .expired: return text + " expired"
      case .left:
        guard let q = tight else { return nil }
        return q.label + (q.minutes == 300 ? " 5h " : " 7d ") + text + " left"
      case .next: return "Timer " + text
      case .reset: return "Reset " + text
      case .reporting:
        guard let total = all[.total] else { return nil }
        return "\(text)/\(Int(total)) reporting"
      case .total: return nil
      default: return text + " " + label(id)
      }
    }
    var order = Array(ids)
    if preset == .attention {
      let urgent = [Metric.expired,.waiting,.busy].filter { (all[$0] ?? 0) > 0 }
      order = urgent + order.filter { !urgent.contains($0) }
    }
    var lines = order.compactMap(summary)
    if preset == .quota && tight == nil { lines.insert("No current quota",at:0) }
    if noAI && (preset == .build || preset == .attention && (all[.busy] ?? 0) == 0 &&
        (all[.waiting] ?? 0) == 0 && (all[.expired] ?? 0) == 0) { lines.insert("No AI detected",at:0) }
    let title = lines.first ?? "Reading incomplete"
    var details = Array(lines.dropFirst().prefix(4))
    if state == "partial" { details.append("Partial coverage") }
    result["title"] = title
    result["detail"] = details.joined(separator:" · ")
    result["compact"] = ([title] + details.prefix(1)).joined(separator:" · ")
    return result
  }
}
