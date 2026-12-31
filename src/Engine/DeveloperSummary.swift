import Foundation

extension DeveloperDiagnostics {
  private static func advice(for title:String,state:String,section:String) -> (String?,String?) {
    if section == "AI tools" || section == "AgentMeter" { return ("updates","Review the version and its source in Update Center.") }
    switch title {
    case "Available memory","Free swap","Swap","Swap in use":
      return ("performance","Compare memory and swap with the active processes.")
    case "Free space": return ("storage","Review retained files and recent folder growth.")
    case "Resource sample" where state == "unknown":
      return ("settings","Check the collector and look for a recent sample.")
    case "Resource sample": return ("performance","Inspect the latest CPU and memory readings.")
    case "System restart","Cached updates","OS updates": return ("system","Review the operating system’s update settings.")
    default: return (section == "Drivers" ? "system":nil,nil)
    }
  }

  /// Only controlled labels and counts enter the support summary. A
  /// machine name, path, version history, software list or session value is
  /// never copied from a reporter string.
  static func decorate(_ panel:inout ObjectMap,center:inout ObjectMap,raw:ObjectMap,
                       scope:String,historical:Bool,at now:Int) {
    let entries = panel["rows"] as? [ObjectMap] ?? []
    var ids = [String:Int]()
    var checked = 0, warnings = 0, unknown = 0
    var names = [String]()
    panel["rows"] = entries.map { item -> ObjectMap in
      guard let section = item["section"] as? String,let title = item["title"] as? String else { return item }
      let state = item["state"] as? String ?? "unknown"
      var row = item
      let key = (section+" "+title).lowercased().split(separator:" ").joined(separator:"-")
      let index = ids[key,default:0]
      ids[key] = index+1
      row["id"] = index == 0 ? key : key+"-"+String(index)
      let action = advice(for:title,state:state,section:section)
      row["target"] = action.0
      row["next"] = action.1
      if section != "AI tools" && section != "AgentMeter" {
        checked += 1
        if state == "unknown" { unknown += 1 }
        if state == "warning" { warnings += 1; names.append(title) }
      }
      return row
    }
    let health:(String,String,String)
    if historical { health = ("historical","Last known status","Reconnect to check for current issues.") }
    else if warnings > 0 {
      let remaining = warnings > 1 ? " and \(warnings-1) more" : ""
      health = ("warning",warnings == 1 ? "1 item to review":"\(warnings) items to review",(names.first ?? "System check")+remaining)
    } else if checked == 0 || checked == unknown {
      health = ("unknown","Waiting for evidence","Recheck after the collector has recent readings.")
    } else if scope == "shared" {
      health = ("info","Limited checks","This report has basic readings. Detailed checks require Insights access.")
    } else {
      health = ("ok","No warnings in measured data",unknown == 0 ? "System checks completed." :
        "\(unknown) " + (unknown == 1 ? "check is":"checks are") + " unverified.")
    }
    panel["health"] = ["state":health.0,"title":health.1,"detail":health.2,
                       "checks":checked,"measured":checked-unknown,"warnings":warnings,"unknown":unknown] as ObjectMap
    let platform = raw["platform"] as? String ?? "Unknown platform"
    let version = raw["version"] as? String ?? "unknown"
    let age = max(0,now-((raw["asOf"] as? Int) ?? now))
    let origin = ["cached":"cached Insights report","live":"Insights report","shared":"shared report","local":"local check"]
    var lines = ["AgentMeter \(version) · \(platform)",(origin[scope] ?? "Report")+" · \(age) s old" + (historical ? " · Historical":""),
                 "System checks \(checked) · Measured \(checked-unknown) · Warnings \(warnings) · Unverified \(unknown)"]
    if warnings != 0 { lines.append("Review " + names.prefix(6).joined(separator:", ")) }
    if let summary = center["summary"] as? String { lines.append("Updates · "+summary) }
    center["support"] = lines.joined(separator:"\n")
  }
}
