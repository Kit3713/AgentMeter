import Foundation
import AgentMeterCore

/// Always re-read the official catalog before a handoff. The selected asset
/// depends on this installation. No cached URL or remote path is accepted.
enum UpdateCommand {
  @TaskLocal static var cli = false
  static let help = """
    agentmeter update [--refresh] [--json]
    agentmeter update --version VERSION --sha256 DIGEST --apply [--json]
    Check the latest stable AgentMeter release on GitHub with --refresh.
    Without that flag the preview uses the most recent local check.
    Review the exact version and digest before downloading. Applying checks
    both again and hands off a verified package for this computer only.
    An open app stays running. Managed Linux CLI slots use the separate Fleet
    approval and activation flow. An unsigned Windows download remains unsigned.
    """
  static var file:URL { support.appendingPathComponent("agentmeter-release.json") }
  static func latest(now:Int) -> ReleaseCatalog? {
    let all = ReleaseCatalog.saved(now:now)
    guard let data = HubRole.limited(file,16_384),
          let app = try? JSONDecoder().decode(ReleaseCatalog.self,from:data),
          app.recent(at:now), app.asOf > (all?.asOf ?? 0) else { return all }
    return app
  }
  static func review(_ receipt:ReleaseCatalog,asCLI:Bool) throws -> ObjectMap? {
    guard let version = receipt.versions["agentmeter"], ReleaseVersion.compare(version,AM_VERSION) == 1,
          let asset = AppUpdate.asset(version:version,cli:asCLI),
          let digest = receipt.assets[asset], ReleaseCatalog.digest(digest) else { return nil }
    var result = try AppUpdate.review(version:version,asset:asset,sha256:digest)
    result["sha256"] = digest
    return result
  }
  static func run(_ args:[String],now:Int) throws -> ObjectMap {
    var it = args.makeIterator(), flags = [String:String]()
    while let key = it.next() {
      guard flags[key] == nil else { throw EngineFailure(help) }
      if ["--refresh","--apply","--json"].contains(key) { flags[key] = ""; continue }
      guard ["--version","--sha256"].contains(key), let value = it.next() else { throw EngineFailure(help) }
      flags[key] = value
    }
    let apply = flags["--apply"] != nil, refresh = flags["--refresh"] != nil
    if apply {
      guard !refresh, let version = flags["--version"], let digest = flags["--sha256"],
            ReleaseCatalog.digest(digest), let asset = AppUpdate.asset(version:version,cli:cli),
            ReleaseVersion.compare(version,AM_VERSION) == 1 else { throw EngineFailure(help) }
      let current = try ReleaseCatalog.refresh(now:now,agentMeterOnly:true)
      guard current.versions["agentmeter"] == version, current.assets[asset] == digest else {
        throw EngineFailure("The release changed. Check again and review the new download.",2)
      }
      var result = try AppUpdate.handoff(version:version,asset:asset,sha256:digest)
      result["schema"] = 1
      result["state"] = "verified"
      return result
    }
    guard flags["--version"] == nil, flags["--sha256"] == nil else { throw EngineFailure(help) }
    let catalog:ReleaseCatalog?
    if refresh {
      let fresh = try ReleaseCatalog.refresh(now:now,agentMeterOnly:true)
      try ensureSupport()
      try StateFile.replace(JSONEncoder().encode(fresh),to:file)
      catalog = fresh
    } else { catalog = latest(now:now) }
    var result:ObjectMap = ["schema":1,"installed":AM_VERSION,"source":"GitHub","state":"unchecked",
      "title":"AgentMeter \(AM_VERSION)","detail":"Run agentmeter update --refresh to check for a stable release."]
    guard let catalog, let version = catalog.versions["agentmeter"],
          let order = ReleaseVersion.compare(version,AM_VERSION) else { return result }
    result["checkedAt"] = catalog.asOf
    result["version"] = version
    if let plan = try review(catalog,asCLI:cli) {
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
    var lines = ["title","detail","asset","path"].compactMap { result[$0] as? String }
    if result["state"] as? String == "available", let version = result["version"] as? String,
       let digest = result["sha256"] as? String {
      lines.append("After review, download with agentmeter update --version \(version) --sha256 \(digest) --apply")
    }
    return lines.joined(separator:"\n")
  }
}
