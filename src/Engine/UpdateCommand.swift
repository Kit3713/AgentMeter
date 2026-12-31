import Foundation
import AgentMeterCore

/// Always re-read the official catalog before a handoff. The selected asset
/// depends on this installation. No cached URL or remote path is accepted.
enum UpdateCommand {
  @TaskLocal static var cli = false
  static let help = """
    agentmeter update [--refresh] [--json]
    agentmeter update --version VERSION --sha256 DIGEST --apply [--json]
    agentmeter update --history [--json]
    agentmeter update --resume ID [--apply] [--json]
    agentmeter update --discard ID [--apply] [--json]
    Check the latest stable AgentMeter release on GitHub with --refresh.
    Without that flag the preview uses the most recent local check.
    Review the exact version and digest before downloading. Applying checks
    both again and hands off a verified package for this computer only.
    Use the ID from local download history. Resume and discard show a preview
    first. With --apply, resume checks GitHub and the saved files again.
    Discard removes only the matching saved download on this computer.
    An open app stays running. Managed Linux CLI slots use the separate Fleet
    approval and activation flow. An unsigned Windows download remains unsigned.
    """
  static var file:URL { support.appendingPathComponent("agentmeter-release.json") }
  static func latest(now:Int) -> ReleaseCatalog? {
    let all = ReleaseCatalog.saved(now:now)?.appReceipt(at:now)
    guard let data = HubRole.limited(file,16_384),
          let standalone = try? JSONDecoder().decode(ReleaseCatalog.self,from:data),
          let app = standalone.appReceipt(at:now), app.asOf >= (all?.asOf ?? 0) else { return all }
    return app
  }
  private static func downloads(asCLI:Bool) -> AppUpdateActivity? {
    AppUpdate.target(cli:asCLI).map { AppUpdateActivity(root:support,target:$0) }
  }
  static func activity(now:Int,asCLI:Bool) -> [ObjectMap] {
    guard let store = downloads(asCLI:asCLI), IndexMetadata(store.file.path) != nil else { return [] }
    return (try? store.list(now:now,catalog:latest(now:now))) ?? []
  }
  static func review(_ receipt:ReleaseCatalog,asCLI:Bool,now:Int = epoch()) throws -> ObjectMap? {
    guard let version = receipt.versions["agentmeter"], ReleaseVersion.compare(version,AM_VERSION) == 1,
          let asset = AppUpdate.asset(version:version,cli:asCLI),
          let digest = receipt.assets[asset], ReleaseCatalog.digest(digest) else { return nil }
    let plan = try AppUpdate.selected(version,asset,digest,asCLI:asCLI)
    var result = plan.review
    result["sha256"] = digest
    if let existing = try? downloads(asCLI:asCLI)?.match(plan,now:now) {
      result["resumeID"] = existing.id
      result["action"] = plan.target.resumeButton
      result["detail"] = "A verified download is already saved. Check GitHub and verify it again before continuing. " + plan.target.instruction
    }
    return result
  }
  private static func refreshApp(now:Int) throws -> ReleaseCatalog {
    let fresh = try ReleaseCatalog.refresh(now:now,agentMeterOnly:true)
    try ensureSupport()
    try HubRole.write(JSONEncoder().encode(fresh),file)
    return fresh
  }
  static func requireCurrent(_ plan:AppUpdate.Plan,catalog:ReleaseCatalog,now:Int) throws {
    guard let fresh = catalog.appReceipt(at:now), fresh.asOf == now,
          fresh.versions["agentmeter"] == plan.version, fresh.assets[plan.asset] == plan.sha256 else {
      throw EngineFailure("The release changed. Check again and review the new download.",2)
    }
  }
  static func run(_ args:[String],now:Int) throws -> ObjectMap {
    var it = args.makeIterator(), flags = [String:String]()
    while let key = it.next() {
      guard flags[key] == nil else { throw EngineFailure(help) }
      if ["--refresh","--apply","--json","--history"].contains(key) { flags[key] = ""; continue }
      guard ["--version","--sha256","--resume","--discard"].contains(key), let value = it.next() else { throw EngineFailure(help) }
      flags[key] = value
    }
    let apply = flags["--apply"] != nil, refresh = flags["--refresh"] != nil
    if flags["--history"] != nil {
      guard Set(flags.keys).isSubset(of:["--history","--json"]) else { throw EngineFailure(help) }
      let rows = try downloads(asCLI:cli)?.list(now:now,catalog:latest(now:now)) ?? []
      return ["schema":1,"state":"history","history":rows,"installed":AM_VERSION]
    }
    if let raw = flags["--resume"] ?? flags["--discard"] {
      let discard = flags["--discard"] != nil
      guard Set(flags.keys).isSubset(of:[discard ? "--discard":"--resume","--apply","--json"]),
            raw.utf8.count == 36, let id = UUID(uuidString:raw)?.uuidString, id == raw.uppercased() else {
        throw EngineFailure(help)
      }
      guard let store = downloads(asCLI:cli) else { throw AppUpdate.invalid }
      let preview = try store.preview(id,discard:discard,now:now,catalog:latest(now:now))
      guard apply else { return preview }
      if discard { return try store.discard(id,now:now) }
      guard !StorageDevices.isolated, let version = preview["version"] as? String,
            let asset = preview["asset"] as? String, let digest = preview["sha256"] as? String else {
        throw AppUpdate.invalid
      }
      let plan = try AppUpdate.selected(version,asset,digest,asCLI:cli)
      try requireCurrent(plan,catalog:refreshApp(now:now),now:now)
      return try store.resume(id,plan:plan,now:now,verify:AppUpdate.verifySaved,present:AppUpdate.present)
    }
    if apply {
      guard !refresh, let version = flags["--version"], let digest = flags["--sha256"],
            ReleaseCatalog.digest(digest), let asset = AppUpdate.asset(version:version,cli:cli),
            ReleaseVersion.compare(version,AM_VERSION) == 1 else { throw EngineFailure(help) }
      let plan = try AppUpdate.selected(version,asset,digest,asCLI:cli)
      try requireCurrent(plan,catalog:refreshApp(now:now),now:now)
      return try AppUpdate.handoff(version:version,asset:asset,sha256:digest,now:now)
    }
    guard flags["--version"] == nil, flags["--sha256"] == nil else { throw EngineFailure(help) }
    let catalog:ReleaseCatalog?
    if refresh { catalog = try refreshApp(now:now) } else { catalog = latest(now:now) }
    var result:ObjectMap = ["schema":1,"installed":AM_VERSION,"source":"GitHub","state":"unchecked",
      "title":"AgentMeter \(AM_VERSION)","detail":"Run agentmeter update --refresh to check for a stable release."]
    guard let catalog, let version = catalog.versions["agentmeter"],
          let order = ReleaseVersion.compare(version,AM_VERSION) else { return result }
    result["checkedAt"] = catalog.asOf
    result["version"] = version
    if let plan = try review(catalog,asCLI:cli,now:now) {
      result.merge(plan) { _,new in new }
      result["state"] = "available"
    } else if order > 0 {
      result["state"] = "unsupported"
      result["detail"] = "Version \(version) is available. No verified package matches this installation."
    } else {
      result["state"] = order == 0 ? "current" : "ahead"
      result["detail"] = order == 0 ? "You have the latest stable release." : "The latest public stable version is \(version)."
    }
    return result
  }

  static func text(_ result:ObjectMap) -> String {
    if let history = result["history"] as? [ObjectMap] {
      if history.isEmpty { return "No recorded downloads for this installation." }
      return history.map { row in
        var text = ["title","state","asset","id"].compactMap { row[$0] as? String }.joined(separator:" · ")
        if let stamp = row["at"] as? Int { text += " · " + dateAt(stamp).formatted(date:.abbreviated,time:.shortened) }
        if let detail = row["detail"] as? String { text += "\n" + detail }
        if let id = row["id"] as? String {
          if row["canResume"] as? Bool == true { text += "\nReview with agentmeter update --resume \(id)" }
          if row["canDiscard"] as? Bool == true { text += "\nReview removal with agentmeter update --discard \(id)" }
        }
        return text
      }.joined(separator:"\n\n")
    }
    var lines = ["title","detail","asset","path"].compactMap { result[$0] as? String }
    if let digest = result["sha256"] as? String { lines.append("SHA-256 " + digest) }
    if result["state"] as? String == "preview", let op = result["operation"] as? String, let id = result["id"] as? String {
      lines.append("After review, run agentmeter update --\(op) \(id) --apply")
    } else if let id = result["resumeID"] as? String {
      lines.append("Review with agentmeter update --resume \(id)")
    } else if result["state"] as? String == "available", let version = result["version"] as? String,
       let digest = result["sha256"] as? String {
      lines.append("After review, download with agentmeter update --version \(version) --sha256 \(digest) --apply")
    } else if let id = result["id"] as? String {
      lines.append("Download ID " + id)
    }
    return lines.joined(separator:"\n")
  }
}
