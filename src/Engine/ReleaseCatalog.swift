import Foundation
import AgentMeterCore

/// A receipt of numeric versions, checked time and official asset digests.
/// Installed versions, selected machine and any provider identity stay out
/// of the request and the shared release cache.
struct ReleaseCatalog:Codable,Equatable,Sendable {
  /// Latest attempt across sources. A version's age comes from checkedAt.
  let asOf:Int
  var versions = [String:String]()
  var assets = [String:String]()
  // Receipts written before per-source checks used one time for all successes.
  // Keep that representation when the batch contains only simultaneous hits.
  private var checked:[String:Int]?
  private var failed:[String:Int]?
  init(asOf:Int,versions:[String:String] = [:],assets:[String:String] = [:]) {
    self.asOf = asOf
    self.versions = versions
    self.assets = assets
  }
  static let lifetime = 24*3600
  private static let epochs = 1...4_102_444_800
  static var file:URL { support.appendingPathComponent("release-catalog.json") }
  static func digest(_ s:String) -> Bool {
    s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }
  func checkedAt(_ id:String) -> Int? {
    guard versions[id] != nil else { return nil }
    if let checked { return checked[id] }
    return asOf
  }

  func failedAt(_ id:String) -> Int? { failed?[id] }

  private var valid:Bool {
    guard Self.epochs.contains(asOf), !versions.isEmpty || failed?.isEmpty == false,
          versions.allSatisfy({ ReleaseHTTP.catalogs[$0.key] != nil && ReleaseVersion.components($0.value) != nil }),
          assets.allSatisfy({ ReleaseHTTP.allowed(version:versions["agentmeter"] ?? "",asset:$0.key) && Self.digest($0.value) })
    else { return false }
    if let checked {
      guard Set(checked.keys) == Set(versions.keys), checked.values.allSatisfy({ (1...asOf).contains($0) }),
            max(checked.values.max() ?? 0,failed?.values.max() ?? 0) == asOf else { return false }
    } else if failed != nil { return false }
    for (id,stamp) in failed ?? [:] {
      guard ReleaseHTTP.catalogs[id] != nil, stamp <= asOf, stamp > (checkedAt(id) ?? 0) else { return false }
    }
    return true
  }

  func recent(at now:Int) -> Bool {
    guard Self.epochs.contains(now), valid, asOf <= now+5, asOf > now-Self.lifetime else { return false }
    return (checked?.values.allSatisfy { $0 > now-Self.lifetime } ?? true) &&
      (failed?.values.allSatisfy { $0 > now-Self.lifetime } ?? true)
  }

  /// Keep independent evidence from the two receipts. A delayed callback
  /// can add a still-useful success but cannot clear a later failure.
  private static func merge(_ previous:Self?,_ incoming:Self?,at now:Int) -> Self? {
    guard epochs.contains(now) else { return nil }
    let records = [previous,incoming].compactMap { $0 }.filter(\.valid)
    let range = (now-lifetime+1)...(now+5)
    var success = [String:Int](), failure = [String:Int]()
    var versions = [String:String](), assets = [String:String]()
    for record in records {
      for (id,version) in record.versions {
        guard let stamp = record.checkedAt(id), range.contains(stamp), stamp >= (success[id] ?? 0) else { continue }
        success[id] = stamp
        versions[id] = version
        if id == "agentmeter" { assets = record.assets }
      }
      for (id,stamp) in record.failed ?? [:] where range.contains(stamp) {
        failure[id] = max(stamp,failure[id] ?? 0)
      }
    }
    // A verified response wins when simultaneous attempts have the same
    // timestamp. A new app version replaces the entire digest set.
    failure = failure.filter { $0.value > (success[$0.key] ?? 0) }
    let latest = max(success.values.max() ?? 0,failure.values.max() ?? 0)
    guard latest > 0 else { return nil }
    var result = Self(asOf:latest,versions:versions,assets:assets)
    if !failure.isEmpty || success.values.contains(where:{ $0 != latest }) { result.checked = success }
    if !failure.isEmpty { result.failed = failure }
    return result
  }

  /// Download previews require the app's own checked time and digest set.
  func appReceipt(at now:Int) -> Self? {
    guard let record = Self.merge(self,nil,at:now), let stamp = record.checkedAt("agentmeter"),
          let version = record.versions["agentmeter"] else { return nil }
    return Self(asOf:stamp,versions:["agentmeter":version],assets:record.assets)
  }

  func includingApp(_ app:Self,at now:Int) -> Self {
    Self.merge(self,app.appReceipt(at:now),at:now) ?? Self(asOf:now)
  }

  private static func stored() -> Self? {
    guard let bytes = HubRole.limited(file,16_384), let record = try? JSONDecoder().decode(Self.self,from:bytes),
          record.valid else { return nil }
    return record
  }

  static func saved(now:Int) -> Self? {
    merge(stored(),nil,at:now)
  }

  static let packages = ["codex":"@openai/codex","claude":"@anthropic-ai/claude-code","gemini":"@google/gemini-cli",
                         "opencode":"@opencode/cli"]
  static let macCasks:[String:(String,String)] = [
    "antigravity":("antigravity","antigravity.google"),
    "antigravity-ide":("antigravity-ide","antigravity.google"),
    "agy":("antigravity-cli","antigravity.google"),
    "grok":("grok-build","grok.com"),
    "claude-desktop":("claude","claude.com"),
    "chatgpt":("chatgpt","chatgpt.com"),
    "gemini-desktop":("google-gemini","gemini.google")
  ]
  static func comparable(_ id:String,platform:String?) -> Bool {
    guard ReleaseHTTP.catalogs[id] != nil else { return false }
    return (macCasks[id] == nil && id != "cursor") || platform == "macOS"
  }

  static func source(_ id:String) -> String {
    if macCasks[id] != nil { return "Homebrew cask · macOS" }
    if packages[id] != nil { return "npm · stable" }
    if id == "vllm" || id == "mlx-lm" { return "PyPI" }
    if id == "lmstudio" { return "LM Studio" }
    if id == "vscode" { return "Microsoft · stable" }
    if id == "cursor" { return "Cursor · macOS arm64" }
    return "GitHub Releases"
  }

  /// Parse only the fields needed for an update comparison. Publisher text,
  /// links and message bodies never enter the interface.
  mutating func accept(_ key:String,data:Data) {
    guard let address = ReleaseHTTP.catalogs[key], data.count <= ReleaseHTTP.maxCatalog else { return }
    if key == "lmstudio" {
      guard let text = String(data:data,encoding:.utf8),
            let range = text.range(of:#"href="/changelog/lmstudio-v[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}""#,options:.regularExpression)
      else { return }
      let result = String(text[range].dropFirst("href=\"/changelog/lmstudio-v".count).dropLast())
      if ReleaseVersion.components(result) != nil { versions[key] = result }
      return
    }
    if key == "vscode" {
      guard let list = try? JSONSerialization.jsonObject(with:data) as? [String], list.count <= 4096,
            let value = list.first,ReleaseVersion.components(value)?.count == 3,
            list.allSatisfy({ entry in
              if let order = ReleaseVersion.compare(entry,value) { return order <= 0 }
              // Legacy 0.x entries have suffixes even in the stable feed.
              // They cannot supply the first (current) publication.
              return entry.utf8.count <= 36 && entry.range(of:#"\A0\.[0-9]{1,6}\.[0-9]{1,6}-(?:preview|release)\z"#,options:.regularExpression) != nil
            }) else { return }
      versions[key] = value
      return
    }
    guard let json = try? JSONSerialization.jsonObject(with:data) as? ObjectMap else { return }
    if let (token,publisher) = Self.macCasks[key] {
      guard json["token"] as? String == token, json["tap"] as? String == "homebrew/cask",
            let disabled = json["disabled"] as? NSNumber,isBoolean(disabled),!disabled.boolValue,
            let retired = json["deprecated"] as? NSNumber,isBoolean(retired),!retired.boolValue,
            let site = json["homepage"] as? String,let url = URL(string:site),
            url.scheme == "https",url.host == publisher,url.user == nil,url.password == nil,url.port == nil,
            let raw = json["version"] as? String, raw.utf8.count <= 90,
            raw.range(of:#"\A[0-9]+(?:\.[0-9]+){1,3}(?:,[0-9a-f]{1,64})?\z"#,options:.regularExpression) != nil,
            let value = raw.split(separator:",").first, let version = DeveloperTools.version(String(value)) else { return }
      versions[key] = version
      return
    }
    if key == "cursor" {
      guard let text = json["downloadUrl"] as? String, let url = URL(string:text),
            url.scheme == "https",url.host == "downloads.cursor.com",url.user == nil,url.password == nil,url.port == nil,
            let hash = json["commitSha"] as? String, hash.utf8.count == 40,
            hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
            let raw = json["version"] as? String,ReleaseVersion.components(raw)?.count == 3 else { return }
      versions[key] = raw
      return
    }
    if let expected = Self.packages[key] {
      guard json["name"] as? String == expected, let v = json["version"] as? String,
            ReleaseVersion.components(v)?.count == 3 else { return }
      versions[key] = v
    } else if key == "vllm" || key == "mlx-lm" {
      guard let info = json["info"] as? ObjectMap, let name = info["name"] as? String,
            name.lowercased().replacingOccurrences(of:"_",with:"-") == key,
            let v = info["version"] as? String, ReleaseVersion.components(v) != nil,
            info["yanked"] as? Bool != true else { return }
      versions[key] = v
    } else {
      guard let tag = json["tag_name"] as? String,
            let draft = json["draft"] as? NSNumber, isBoolean(draft), !draft.boolValue,
            let pre = json["prerelease"] as? NSNumber, isBoolean(pre), !pre.boolValue,
            let url = json["html_url"] as? String,
            url == address.replacingOccurrences(of:"https://api.github.com/repos/",with:"https://github.com/")
              .replacingOccurrences(of:"/releases/latest",with:"/releases/tag/") + tag else { return }
      let v = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
      guard let parts = ReleaseVersion.components(v) else { return }
      if key != "agentmeter" { versions[key] = v; return }
      guard parts.count == 3, tag == "v" + parts.map(String.init).joined(separator:"."),
            let items = json["assets"] as? [ObjectMap], items.count <= 100 else { return }
      var accepted = [String:String](), seen = Set<String>()
      for item in items {
        guard let name = item["name"] as? String, ReleaseHTTP.allowed(version:v,asset:name) else { continue }
        guard seen.insert(name).inserted, let size = QuotaPolicy.number(item["size"]) as? Int,
              (1...201_326_592).contains(size), item["state"] as? String == "uploaded",
              item["browser_download_url"] as? String == "https://github.com/Kit3713/AgentMeter/releases/download/v\(v)/\(name)" else { return }
        if let value = item["digest"] as? String, value.hasPrefix("sha256:"),
           Self.digest(String(value.dropFirst(7))) { accepted[name] = String(value.dropFirst(7)) }
      }
      versions[key] = v
      assets = accepted
    }
  }

  private final class Replies:@unchecked Sendable {
    let lock = NSLock()
    private var receipt:ReleaseCatalog
    init(_ now:Int) { receipt = ReleaseCatalog(asOf:now) }
    func append(_ data:Data,_ id:String) {
      var value = ReleaseCatalog(asOf:0)
      value.accept(id,data:data)
      lock.lock()
      defer { lock.unlock() }
      receipt.versions[id] = value.versions[id]
      if id == "agentmeter" { receipt.assets = value.assets }
    }
    func value() -> ReleaseCatalog { lock.lock(); defer { lock.unlock() }; return receipt }
  }

  typealias Fetch = @Sendable (String) throws -> Data

  /// The only production reader accepts a fixed catalog ID. The test
  /// overload injects synthetic publisher responses without using a URL.
  private static func request(now:Int,only:String?,fetch:@escaping Fetch) throws -> Self {
    guard epochs.contains(now), only.map({ ReleaseHTTP.catalogs[$0] != nil }) != false else {
      throw ReleaseHTTP.unavailable
    }
    let ids = only.map { [$0] } ?? Array(ReleaseHTTP.catalogs.keys)
    let answers = Replies(now)
    let group = DispatchGroup()
    for id in ids {
      DispatchQueue.global(qos:.utility).async(group:group) {
        if let data = try? fetch(id) { answers.append(data,id) }
      }
    }
    _ = group.wait(timeout:.now()+10)
    var batch = answers.value()
    let missing = ids.filter { batch.versions[$0] == nil }
    if !missing.isEmpty {
      batch.checked = batch.versions.mapValues { _ in now }
      batch.failed = Dictionary(uniqueKeysWithValues:missing.map { ($0,now) })
    }
    guard batch.recent(at:now) else { throw ReleaseHTTP.unavailable }
    return batch
  }

  private static func publish(_ batch:Self,prior:Self?) throws -> Self {
    do {
      try ensureSupport()
      return try IndexLease.withLock(file,waitMilliseconds:1500) {
        // Never hold the lease while waiting for a publisher. A check that
        // began later might already have committed while this one ran.
        let current = stored()
        let stamp = current == prior ? batch.asOf : max(batch.asOf,current?.asOf ?? 0)
        guard let merged = merge(current,batch,at:stamp) else { throw ReleaseHTTP.unavailable }
        if current != merged { try HubRole.write(JSONEncoder().encode(merged),file) }
        return merged
      }
    } catch {
      throw EngineFailure("Could not save the release check. Check access and retry.",2)
    }
  }

  static func check(now:Int,only:String? = nil) throws -> Self {
    guard !StorageDevices.isolated else { throw ReleaseHTTP.unavailable }
    return try check(now:now,only:only) { try ReleaseHTTP.catalog($0) }
  }

  static func check(now:Int,only:String? = nil,fetch:@escaping Fetch) throws -> Self {
    let prior = stored()
    let batch = try request(now:now,only:only,fetch:fetch)
    return try publish(batch,prior:prior)
  }

  /// Strict mode returns only this request's verified replies. A previous
  /// digest is never eligible to approve an installer when GitHub failed.
  static func refresh(now:Int,agentMeterOnly:Bool = false) throws -> Self {
    guard !StorageDevices.isolated else { throw ReleaseHTTP.unavailable }
    return try refresh(now:now,agentMeterOnly:agentMeterOnly) { try ReleaseHTTP.catalog($0) }
  }

  static func refresh(now:Int,agentMeterOnly:Bool,fetch:@escaping Fetch) throws -> Self {
    let prior = agentMeterOnly ? nil : stored()
    let batch = try request(now:now,only:agentMeterOnly ? "agentmeter":nil,fetch:fetch)
    if !agentMeterOnly { _ = try publish(batch,prior:prior) }
    guard !batch.versions.isEmpty else { throw ReleaseHTTP.unavailable }
    return batch
  }
}
