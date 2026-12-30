import Foundation
import AgentMeterCore

/// A receipt of numeric versions, checked time and official asset digests.
/// Installed versions, selected machine and any provider identity stay out
/// of the request and the shared release cache.
struct ReleaseCatalog:Codable,Equatable,Sendable {
  let asOf:Int
  var versions = [String:String]()
  var assets = [String:String]()
  static let lifetime = 24*3600
  static var file:URL { support.appendingPathComponent("release-catalog.json") }
  static func digest(_ s:String) -> Bool {
    s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }
  func recent(at now:Int) -> Bool {
    (1...4_102_444_800).contains(now) && asOf <= now+5 && asOf > now-Self.lifetime &&
      versions.allSatisfy { ReleaseHTTP.catalogs[$0.key] != nil && ReleaseVersion.components($0.value) != nil } &&
      assets.allSatisfy { ReleaseHTTP.allowed(version:versions["agentmeter"] ?? "",asset:$0.key) && Self.digest($0.value) }
  }
  static func saved(now:Int) -> Self? {
    guard let bytes = HubRole.limited(file,16_384), let record = try? JSONDecoder().decode(Self.self,from:bytes),
          record.recent(at:now) else { return nil }
    return record
  }

  static let packages = ["codex":"@openai/codex","claude":"@anthropic-ai/claude-code","gemini":"@google/gemini-cli"]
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
    guard let json = try? JSONSerialization.jsonObject(with:data) as? ObjectMap else { return }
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
      var accepted = [String:String]()
      for item in items {
        guard let name = item["name"] as? String, ReleaseHTTP.allowed(version:v,asset:name) else { continue }
        guard accepted[name] == nil, let size = QuotaPolicy.number(item["size"]) as? Int,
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

  static func refresh(now:Int,agentMeterOnly:Bool = false) throws -> Self {
    guard !StorageDevices.isolated else { throw ReleaseHTTP.unavailable }
    let answers = Replies(now)
    let group = DispatchGroup()
    for id in ReleaseHTTP.catalogs.keys where !agentMeterOnly || id == "agentmeter" {
      DispatchQueue.global(qos:.utility).async(group:group) {
        if let data = try? ReleaseHTTP.catalog(id) { answers.append(data,id) }
      }
    }
    _ = group.wait(timeout:.now()+10)
    let record = answers.value()
    guard !record.versions.isEmpty, record.recent(at:now) else { throw ReleaseHTTP.unavailable }
    if !agentMeterOnly {
      try ensureSupport()
      try StateFile.replace(JSONEncoder().encode(record),to:file)
    }
    return record
  }
}
