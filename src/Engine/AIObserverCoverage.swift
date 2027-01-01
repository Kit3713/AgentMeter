import Foundation

/// Only the closed sample enum crosses Fleet. The receiving computer
/// builds the labels and ages. Never derive public coverage from detected
/// applications, addresses, process identifiers or configuration values.
struct AIObserverCoverage {
  enum Sample:String,Codable {
    case dashboard, dashboardPartial, headless, headlessPartial, unavailable

    init(_ impact:Impact,source:String) {
      let full = impact.load.processScopeComplete == true && impact.load.visible > 0 &&
        impact.includeChildren == true
      switch source {
      case "history": self = full ? .headless : .headlessPartial
      case "cache": self = full ? .dashboard : .dashboardPartial
      default: self = .unavailable
      }
    }

    func matches(observedAt:Int?) -> Bool { (self == .unavailable) == (observedAt == nil) }
  }

  enum State:String { case available, partial, unavailable, off, unknown }
  enum Mode:String { case snapshot, continuous, off, unknown }
  struct Sensor {
    let key:String, title:String, state:State, mode:Mode, note:String
    let observedAt:Int?
  }

  let sample:Sample?
  let asOf:Int, now:Int, historical:Bool
  let sensors:[Sensor]

  /// Pass a review only after an explicit local privacy check or a verified
  /// privacy receipt. An ordinary Insights request cannot inherit it.
  init(sample:Sample?,observedAt:Int?,asOf:Int,now:Int,historical:Bool,
       review:AIPrivacyEvidence? = nil) {
    self.sample = sample
    self.asOf = asOf
    self.now = now
    self.historical = historical
    var rows = [Sensor]()
    func add(_ key:String,_ title:String,_ state:State,_ mode:Mode,_ note:String,_ at:Int? = nil) {
      rows.append(Sensor(key:key,title:title,state:state,mode:mode,note:note,observedAt:at))
    }
    let missing = "This report does not confirm coverage for this sensor."
    if let sample, sample != .unavailable, let observedAt {
      let headless = sample == .headless || sample == .headlessPartial
      let partial = sample == .headlessPartial || sample == .dashboardPartial
      let source = headless ? "Saved headless sample." : "Saved dashboard sample."
      add("process-tree","Process tree",partial ? .partial : .available,.snapshot,
          source + (partial ? " Process or child coverage is incomplete or unknown." :
                    "A short-lived process can end between samples."),observedAt)
    } else if let at = review?.observedAt {
      add("process-tree","Process tree",.partial,.snapshot,"This sample does not establish complete process coverage.",at)
    } else if sample == .unavailable {
      add("process-tree","Process tree",.unavailable,.snapshot,"No recent process sample. Check the dashboard or headless collector.")
    } else {
      add("process-tree","Process tree",.unknown,.unknown,missing)
    }

    if let review {
      if let at = review.networkAt {
        let partial = review.activity.values.contains { use in
          use.tcpPartial == true || (use.tcpChecked ?? 0) < (use.processes ?? 0)
        }
        add("tcp","TCP connections",partial ? .partial : .available,.snapshot,
            "A point-in-time check of eligible processes can miss brief connections.",at)
      } else {
        add("tcp","TCP connections",.unavailable,.snapshot,"No verified connection snapshot. Network activity remains unknown.")
      }
      let statuses = review.settings.values.compactMap { $0["status"] }
      let readable = statuses.contains("configured") || statuses.contains("empty")
      if readable {
        add("configuration","Saved configuration",statuses.contains("unavailable") ? .partial : .available,
            .snapshot,"Only supported saved preferences were checked. Runtime permissions can differ.",asOf)
      } else {
        add("configuration","Saved configuration",.unavailable,.snapshot,"No readable supported preferences were verified.")
      }
    } else {
      let check = "A detailed Privacy review is required to verify this snapshot."
      add("tcp","TCP connections",.unknown,.unknown,check)
      add("configuration","Saved configuration",.unknown,.unknown,check)
    }

    let known = sample != nil
    add("os-events","OS events",known ? .unavailable : .unknown,.unknown,
        known ? "This report has no attributed OS event stream. Private change notices use a separate desktop review." : missing)
    add("hooks","Agent hooks",known ? .off : .unknown,known ? .off : .unknown,
        known ? "AgentMeter has no active observer hooks. Other applications can have their own hooks." : missing)
    add("destination-flows","Destination flows",known ? .unavailable : .unknown,.unknown,
        known ? "This collector does not track traffic by destination." : missing)
    sensors = rows
  }

  var summary:String {
    if historical { return "Historical coverage only. Current monitoring is unknown." }
    if sample == nil { return "Continuous monitoring is unverified on this computer." }
    return "Checks are snapshots. Activity between checks can be missed."
  }

  var json:ObjectMap {
    let rows = sensors.map { sensor -> ObjectMap in
      let age = sensor.observedAt.map { max(0,now-$0) }
      let old = historical || (age ?? 0) > 90
      let label:String
      switch sensor.state {
      case .available: label = "Snapshot"
      case .partial: label = "Partial snapshot"
      case .unavailable: label = "Unavailable"
      case .off: label = "Off"
      case .unknown: label = "Unknown"
      }
      let value = label + (age.map { " · \($0) s old" } ?? "")
      var row:ObjectMap = ["sensor":sensor.key,"title":sensor.title,"value":value,
        "state":sensor.state.rawValue,"mode":sensor.mode.rawValue,"historical":old,"note":sensor.note]
      row["observedAt"] = sensor.observedAt
      row["ageSeconds"] = age
      return row
    }
    var result:ObjectMap = ["schema":1,"asOf":asOf,"ageSeconds":max(0,now-asOf),
        "historical":historical,"summary":summary,"rows":rows]
    result["sample"] = sample?.rawValue
    return result
  }

  /// Keep availability separate from system health and update counts.
  static func append(_ coverage:ObjectMap,to panel:inout ObjectMap) {
    panel["observerCoverage"] = coverage
    var rows = panel["rows"] as? [ObjectMap] ?? []
    for var row in coverage["rows"] as? [ObjectMap] ?? [] {
      guard let sensor = row["sensor"] as? String else { continue }
      row["id"] = "observer-" + sensor
      row["section"] = "Collector"
      row["state"] = row["state"] as? String == "available" && row["historical"] as? Bool != true ? "info":"unknown"
      rows.append(row)
    }
    panel["rows"] = rows
  }
}
