import Foundation

/// A local display preference. It never modifies a reporter, skips a
/// verification step or authorizes a software action. A different version
/// or installation always appears again. No software inventory is stored.
struct UpdateDeferral {
  static let window = 86_400
  static let limit = 512
  private static var file:URL { support.appendingPathComponent("update-deferrals.json") }
  let saved:[String:Int]

  init(at now:Int) {
    guard let data = HubRole.limited(Self.file,32*1024),
          let records = try? JSONDecoder().decode([String:Int].self,from:data),
          records.count <= Self.limit else { saved = [:]; return }
    saved = records.filter { key,until in
      key.utf8.count <= 16 && !key.isEmpty && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } &&
        until > now && until <= now + Self.window
    }
  }

  /// This is a convenience identifier only. Access and version checks
  /// happen independently before a receipt can be changed.
  static func key(target:String,tool:String,version:String) -> String {
    String(UInt64(truncatingIfNeeded:LogReader.fingerprint("updates/\(target)/\(tool)/\(version)".utf8)),radix:16)
  }

  func until(target:String?,tool:String,version:String?) -> Int? {
    guard let target, let version else { return nil }
    return saved[Self.key(target:target,tool:tool,version:version)]
  }

  static func change(target:String,tool:String,version:String,restore:Bool,now:Int) throws {
    guard target == "local" || FleetID.valid(target), UpdateCenter.sources.contains(tool),
          ReleaseVersion.components(version) != nil, (1...4_102_444_800).contains(now) else {
      throw EngineFailure("Choose a specific release on the selected computer.",2)
    }
    let key = self.key(target:target,tool:tool,version:version)
    try ensureSupport()
    try IndexLease.withLock(file,waitMilliseconds:1500) {
      var valid = Self(at:now).saved
      if restore { valid[key] = nil }
      else if valid[key] == nil {
        guard valid.count < limit else { throw EngineFailure("Too many updates are set aside. Restore one or try again later.",2) }
        valid[key] = now + window
      } else { return }
      try HubRole.write(JSONEncoder().encode(valid),file)
    }
  }
}
