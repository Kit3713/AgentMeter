import Foundation

/// One immutable source catalog per operation. A second dashboard window,
/// concurrent CLI read, or isolated fixture cannot change an in-flight query.
struct EngineContext: Sendable {
  @TaskLocal static var active: EngineContext?

  let fleetFolder: URL?
  let home: URL
  let support: URL
  let sources: [Source]
  let pricing: PriceBook.Snapshot
  let labels: [String]
  let keys: [String]
  let readable: [Int]

  init(home: URL, support: URL, sources: [Source], fleetFolder: URL? = nil) {
    self.fleetFolder = fleetFolder
    pricing = PriceBook.Snapshot(home: home)
    self.home = home
    self.support = support
    self.sources = sources
    labels = sources.map(\.label)
    keys = sources.map(\.key)
    readable = sources.indices.filter { index in
      let s = sources[index]
      return s.enabled && s.folders(in: home).contains { fm.isReadableFile(atPath: $0.path) }
    }
  }

  static let defaultHome = FileManager.default.homeDirectoryForCurrentUser
  static func location(_ root: URL) -> URL {
    #if os(macOS)
      return root.appendingPathComponent("Library/Application Support/AgentMeter")
    #elseif os(Windows)
      return root.appendingPathComponent("AppData/Local/AgentMeter/AgentMeterDesktop")
    #else
      return root.appendingPathComponent(".local/share/AgentMeter")
    #endif
  }

  /// Qt keeps its existing settings file. Map profile labels and immutable keys
  /// here before the same LogReader and Archive used on the Mac touch a file.
  init(desktop spec: [String: Any]) throws {
    func directory(_ raw: Any?) throws -> URL {
      guard let path = raw as? String, path.utf8.count <= 32768, !path.utf8.contains(0),
            (path as NSString).isAbsolutePath else { throw EngineFailure("Invalid profile directory.") }
      return URL(fileURLWithPath:path, isDirectory:true).standardizedFileURL
    }
    let root = try directory(spec["home"])
    let location = try spec["storage"].map(directory) ?? Self.location(root)
    var list = Source.defaults
    guard let rows = spec["accounts"] as? [[String:Any]], rows.count <= 32 else {
      throw EngineFailure("Invalid account configuration.")
    }
    var accountIDs = Set<String>()
    for row in rows {
      guard let key = row["key"] as? String, accountIDs.insert(key).inserted,
            let kind = row["kind"] as? Int, (0...1).contains(kind),
            let label = row["label"] as? String, !label.isEmpty, label.utf8.count <= 128 else {
        throw EngineFailure("Invalid account profile.")
      }
      let folder = try directory(row["folder"])
      let link = (row["link"] as? String).flatMap { Source.validLink($0) ? $0 : nil }
      if key == list[kind].key {
        if list[kind].folders(in:root).first?.standardizedFileURL.path != folder.path { list[kind].path = folder.path }
        list[kind].fleetID = link
      } else {
        guard key.range(of: #"\AP[A-F0-9]{1,16}\z"#, options:.regularExpression) != nil else {
          throw EngineFailure("Invalid profile key.")
        }
        list.append(Source(label:label, key:key, kind:kind, path:folder.path, enabled:true, fleetID:link))
      }
    }
    if spec["local"] != nil {
      let folder = try directory(spec["local"])
      list.append(Source(label:"Local AI", key:"LOCAL", kind:6, path:folder.path, enabled:true))
    }
    // Keep an archived feed available after its folder has gone offline.
    let feeds = root.appendingPathComponent(".agentmeter/feeds")
    var names = Set<String>()
    if let folders = try? fm.contentsOfDirectory(at:feeds, includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],
                                                options:[.skipsHiddenFiles]) {
      for folder in folders {
        guard let info = try? folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),
              info.isDirectory == true, info.isSymbolicLink == false else { continue }
        names.insert(folder.lastPathComponent)
      }
    }
    let dbPath = location.appendingPathComponent("activity.sqlite")
    if fm.fileExists(atPath:dbPath.path), let db = try? IndexDatabase(url:dbPath) {
      let prefix = "5|" + feeds.path + "/"
      try? db.rows("SELECT identity FROM profiles WHERE identity LIKE '5|%' LIMIT 512") { stmt in
        let id = db.string(stmt,0)
        if id.hasPrefix(prefix) { names.insert(String(id.dropFirst(prefix.count))) }
      }
    }
    for name in names.sorted().prefix(256) {
      guard !name.isEmpty, name.count <= 48, name != ".", name != "..", !name.contains(" · "),
            name.rangeOfCharacter(from: .controlCharacters) == nil,
            !name.contains("/"), !name.contains("\\") else { continue }
      let path = feeds.appendingPathComponent(name)
      if (try? path.resourceValues(forKeys:[.isSymbolicLinkKey]))?.isSymbolicLink == true { continue }
      let hash = UInt64(truncatingIfNeeded: LogReader.fingerprint(name.utf8))
      list.append(Source(label:"API / " + name, key:"API" + String(hash, radix:16), kind:5,
                         path:path.path, enabled:true))
    }
    guard Set(list.map(\.key)).count == list.count else { throw EngineFailure("Duplicate source keys.") }
    self.init(home:root, support:location, sources:list, fleetFolder:try spec["fleetFolder"].map(directory))
  }

  static let native: EngineContext = {
    #if TESTING
      let profiles = Source.defaults + [
        Source(label:"Development", key:"P6", kind:0, path:"/fake/dev", enabled:true),
        Source(label:"Other", key:"P7", kind:5, path:"/fake/custom", enabled:true),
        Source(label:"Local test", key:"P8", kind:6, path:"/fake/runtime", enabled:true),
      ]
    #else
      let profiles = Source.load()
    #endif
    return EngineContext(home:defaultHome, support:location(defaultHome), sources:profiles)
  }()
}

extension EngineContext {
  /// A disposable cross-OS test profile. In particular, changing HOME alone on
  /// Windows would still leave QSettings and Known Folders on the real profile.
  /// An invalid override must fail closed, even when there is a working user DB.
  static func fixture() throws -> EngineContext? {
    guard let raw = ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] else { return nil }
    let root = URL(fileURLWithPath:raw, isDirectory:true).standardizedFileURL
    let marker = root.appendingPathComponent(".agentmeter-test")
    guard (raw as NSString).isAbsolutePath, root.pathComponents.count > 1,
          let info = try? marker.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
          info.isRegularFile == true, info.isSymbolicLink == false, info.fileSize == 0 else {
      throw EngineFailure("Missing isolated test profile marker.",2)
    }
    var accounts = [[String:Any]]()
    for (kind,folder) in ["sessions","projects"].enumerated() {
      let secondary = root.appendingPathComponent("secondary/\(folder)")
      if fm.fileExists(atPath:secondary.path) {
        accounts.append(["key":"P0\(kind)","kind":kind,"label":"Profile \(kind)",
                         "folder":secondary.path])
      }
    }
    return try EngineContext(desktop:["home":root.path,"accounts":accounts,
      "storage":root.appendingPathComponent("data").path,"local":root.appendingPathComponent("local").path])
  }
}
