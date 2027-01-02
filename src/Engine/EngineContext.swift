import Foundation

/// One immutable source catalog per operation. A second dashboard window,
/// concurrent CLI read, or isolated fixture cannot change an in-flight query.
struct EngineContext: Sendable {
  @TaskLocal static var active: EngineContext?

  // Keep SQLite's WAL index mapped between the profile lookup and this
  // operation's archive access. No prepared statement or read transaction is
  // held. The actor owns the connection without exposing it to other tasks.
  private actor FeedCatalog {
    private let connection: IndexDatabase
    nonisolated let names: [String]
    init(database:URL, feeds:URL) throws {
      let db = try IndexDatabase(url:database)
      let prefix = "5|" + Self.path(feeds.path) + "/"
      let relative = "5|~/.agentmeter/feeds/"
      var found = [String]()
      try db.rows("SELECT identity FROM profiles WHERE identity LIKE '5|%' LIMIT 512") { stmt in
        let id = Self.path(db.string(stmt,0))
        for start in [prefix,relative] where id.hasPrefix(start) {
          found.append(String(id.dropFirst(start.count)))
        }
      }
      names = found
      connection = db
    }
    private static func path(_ text:String) -> String {
      #if os(Windows)
      return text.replacingOccurrences(of:"\\",with:"/")
      #else
      return text
      #endif
    }
  }
  private var catalog: FeedCatalog?
  let fleetFolder: URL?
  let quotaStorage: URL?
  let home: URL
  let support: URL
  let sources: [Source]
  private let prices: PriceBook.Snapshot?
  var pricing: PriceBook.Snapshot { prices ?? PriceBook.Snapshot(home: home) }
  let labels: [String]
  let keys: [String]
  let readable: [Int]

  init(home: URL, support: URL, sources: [Source], fleetFolder: URL? = nil, quotaStorage: URL? = nil,
       quotasOnly: Bool = false) {
    self.fleetFolder = fleetFolder
    self.quotaStorage = quotaStorage
    prices = quotasOnly ? nil : PriceBook.Snapshot(home: home)
    self.home = home
    self.support = support
    self.sources = sources
    labels = sources.map(\.label)
    keys = sources.map(\.key)
    readable = quotasOnly ? [] : sources.indices.filter { index in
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
  init(desktop spec: [String: Any], quotasOnly: Bool = false, skipUsageArchive: Bool = false,
       keepFleetFolder: Bool = false) throws {
    func directory(_ raw: Any?) throws -> URL {
      guard let path = raw as? String, path.utf8.count <= 32768, !path.utf8.contains(0),
            (path as NSString).isAbsolutePath else { throw EngineFailure("Invalid profile directory.") }
      return URL(fileURLWithPath:path, isDirectory:true).standardizedFileURL
    }
    guard spec["invalidAccounts"] as? Bool != true else { throw ProfileSettings.invalid }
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
    // Rendering a plan window must not enumerate usage folders or open SQLite.
    if quotasOnly {
      self.init(home:root, support:location, sources:list,
                fleetFolder:keepFleetFolder ? try spec["fleetFolder"].map(directory) : nil,
                quotaStorage:try spec["quotaStorage"].map(directory),
                quotasOnly:true)
      return
    }
    guard Set(list.map(\.key)).count == list.count else { throw EngineFailure("Duplicate source keys.") }
    self.init(discoveringFeedsIn:root, support:location, configured:list, skipUsageArchive:skipUsageArchive,
              fleetFolder:try spec["fleetFolder"].map(directory), quotaStorage:try spec["quotaStorage"].map(directory))
  }

  /// Both hosts accept the dedicated .agentmeter/feeds directory. Manually
  /// configured sources, even those switched off, take precedence. Do not
  /// persist discovered feeds in the settings file when an account is edited.
  init(discoveringFeedsIn root:URL, support location:URL, configured:[Source],
       skipUsageArchive:Bool = false, fleetFolder:URL? = nil, quotaStorage:URL? = nil) {
    var list = configured
    let feeds = root.appendingPathComponent(".agentmeter/feeds")
    let redirected = [feeds.deletingLastPathComponent(), feeds].contains {
      (try? $0.resourceValues(forKeys:[.isSymbolicLinkKey]))?.isSymbolicLink == true
    }
    var names = Set<String>()
    if !redirected, let folders = try? fm.contentsOfDirectory(at:feeds, includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],
                                                options:[.skipsHiddenFiles]) {
      for folder in folders {
        guard let info = try? folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),
              info.isDirectory == true, info.isSymbolicLink == false else { continue }
        names.insert(folder.lastPathComponent)
      }
    }
    let dbPath = location.appendingPathComponent("activity.sqlite")
    let retained = !skipUsageArchive && !redirected && fm.fileExists(atPath:dbPath.path)
      ? try? FeedCatalog(database:dbPath,feeds:feeds) : nil
    names.formUnion(retained?.names ?? [])
    let reserved = names.isEmpty ? [] : configured.flatMap { $0.folders(in:root) }.map(ProfileSettings.folderIdentity)
    var used = Set(configured.map(\.key))
    for name in names.sorted() {
      guard list.count - configured.count < 256 else { break }
      guard !name.isEmpty, name.count <= 48, !name.hasPrefix("."), !name.contains(" · "),
            name.rangeOfCharacter(from: .controlCharacters) == nil,
            !name.contains("/"), !name.contains("\\") else { continue }
      let path = feeds.appendingPathComponent(name)
      if (try? path.resourceValues(forKeys:[.isSymbolicLinkKey]))?.isSymbolicLink == true { continue }
      let target = ProfileSettings.folderIdentity(path)
      guard !reserved.contains(where:{ $0.hasPrefix(target) || target.hasPrefix($0) }) else { continue }
      let hash = UInt64(truncatingIfNeeded: LogReader.fingerprint(name.utf8))
      let key = "API" + String(hash, radix:16)
      guard used.insert(key).inserted else { continue }
      list.append(Source(label:"API / " + name, key:key, kind:5, path:path.path, enabled:true))
    }
    self.init(home:root, support:location, sources:list, fleetFolder:fleetFolder, quotaStorage:quotaStorage)
    // Do not retain a read handle across a native app migration or restore.
    if quotaStorage != nil { catalog = retained }
  }

  static let native = nativeCatalog()
  static func nativeCatalog(skipUsageArchive:Bool = false, metadataOnly:Bool = false) -> EngineContext {
    #if TESTING
      let profiles = Source.defaults + [
        Source(label:"Development", key:"P6", kind:0, path:"/fake/dev", enabled:true),
        Source(label:"Other", key:"P7", kind:5, path:"/fake/custom", enabled:true),
        Source(label:"Local test", key:"P8", kind:6, path:"/fake/runtime", enabled:true),
      ]
      return EngineContext(home:defaultHome, support:location(defaultHome), sources:profiles)
    #else
      if metadataOnly {
        return EngineContext(home:defaultHome, support:location(defaultHome), sources:Source.load(), quotasOnly:true)
      }
      return EngineContext(discoveringFeedsIn:defaultHome, support:location(defaultHome), configured:Source.load(),
                           skipUsageArchive:skipUsageArchive)
    #endif
  }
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
      "quotaStorage":root.appendingPathComponent("data/qt").path,
      "storage":root.appendingPathComponent("data").path,"local":root.appendingPathComponent("local").path])
  }
}
