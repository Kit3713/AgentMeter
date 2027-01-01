import Foundation

/// Reading an inventory, consulting publishers, managing a display
/// preference and handling a downloaded package are separate operations.
struct DeveloperCheckOptions {
  let machine:String?
  let tool:String?
  let refresh:Bool
  let inspect:Bool
  let privacy:Bool
  let monitor:UUID?
  let change:Preference?
  // Only an explicit inventory recheck can request the signed Mac CLI's
  // version. Publisher checks, timer polls and privacy reports stay passive.
  var inspectAgy:Bool { inspect && !privacy && (tool == nil || tool == "agy") }
  struct Preference {
    let tool:String, version:String
    let restore:Bool, apply:Bool
  }

  init(_ args:[String],updatesOnly:Bool) throws {
    let invalid = EngineFailure(updatesOnly ? UpdateCenter.help : DeveloperDiagnostics.help)
    let switches:Set<String> = ["--refresh","--inspect","--privacy","--json","--apply","--all"]
    let values:Set<String> = ["--machine","--tool","--defer","--restore","--version","--monitor"]
    var it = args.makeIterator(), flags = [String:String]()
    while let key = it.next() {
      guard flags[key] == nil else { throw invalid }
      if switches.contains(key) { flags[key] = ""; continue }
      guard values.contains(key), let value = it.next(), !value.isEmpty,!value.hasPrefix("-") else { throw invalid }
      flags[key] = value
    }
    machine = flags["--machine"]?.lowercased()
    if let machine, !MachineReport.validName(machine) && !FleetID.valid(machine) { throw invalid }
    refresh = flags["--refresh"] != nil
    inspect = flags["--inspect"] != nil
    privacy = flags["--privacy"] != nil
    monitor = flags["--monitor"].flatMap(UUID.init(uuidString:))
    guard flags["--monitor"] == nil || (privacy && monitor != nil) else { throw invalid }
    tool = flags["--tool"]
    let all = flags["--all"] != nil
    guard !(all && (!updatesOnly || tool != nil)), !(inspect && refresh),
          !privacy || (!updatesOnly && tool == nil && !refresh),
          tool == nil || updatesOnly || refresh,
          tool.map({ UpdateCenter.sources.contains($0) }) != false else { throw invalid }

    if let id = flags["--defer"] ?? flags["--restore"] {
      guard !refresh,!privacy,!inspect,!all,tool == nil,
            (flags["--defer"] == nil) != (flags["--restore"] == nil),
            UpdateCenter.sources.contains(id),let version = flags["--version"],
            ReleaseVersion.components(version) != nil else { throw invalid }
      change = Preference(tool:id,version:version,restore:flags["--restore"] != nil,apply:flags["--apply"] != nil)
    } else {
      guard flags["--apply"] == nil,flags["--version"] == nil else { throw invalid }
      change = nil
    }
  }

  func preview(_ choice:Preference,context:UpdateCenter.Context,center:ObjectMap,at now:Int) throws -> ObjectMap {
    guard let target = context.target, !context.historical,
          let row = (center["items"] as? [ObjectMap])?.first(where:{ $0["id"] as? String == choice.tool }),
          let name = row["name"] as? String, row["latest"] as? String == choice.version,
          row["canDefer"] as? Bool == true, (row["deferredUntil"] != nil) == choice.restore else {
      throw EngineFailure("This update or its status changed. Recheck the selected computer.",2)
    }
    if choice.apply {
      try UpdateDeferral.change(target:target,tool:choice.tool,version:choice.version,restore:choice.restore,now:now)
    }
    let release = name + " " + choice.version
    let description = choice.restore ? "Show \(release) again" : "Set aside \(release) for 24 hours"
    return ["state":choice.apply ? "applied":"preview","id":choice.tool,"version":choice.version,
            "title":choice.apply ? (choice.restore ? "Restored \(release)" : "\(release) set aside for 24 hours") : description,
            "detail":"This changes only how the viewer lists this version on the selected computer."]
  }
}
