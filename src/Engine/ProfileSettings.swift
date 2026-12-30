import Foundation
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

/// A source key belongs to one configured profile for its entire lifetime.
/// Reusing a label never reattaches an old quota receipt. Keep existing Qt
/// and SwiftUI settings files readable by the releases that wrote them.
enum ProfileSettings {
  static let invalid = EngineFailure("Check the account settings and their source folders. No changes saved.",2)
  static let busy = EngineFailure("Account settings changed or are in use. Reopen the dashboard and try again.",2)

  static func validLabel(_ label:String, in list:[Source], kind:Int = 0) -> Bool {
    let reserved = kind == 6 ? ["claude","gemini","codex"] : ["claude","gemini","codex","local","local ai"]
    return label.range(of:#"\A[A-Za-z0-9][A-Za-z0-9 ._-]{0,31}\z"#,options:.regularExpression) != nil &&
    label.last != " " && !reserved.contains(label.lowercased()) &&
    !list.contains { $0.label.caseInsensitiveCompare(label) == .orderedSame || $0.key == label.uppercased() }
  }

  static func folderIdentity(_ url:URL) -> String {
    let path = url.standardizedFileURL.resolvingSymlinksInPath().path + "/"
    #if os(Linux)
    return path
    #elseif os(Windows)
    return path.replacingOccurrences(of:"\\",with:"/").lowercased()
    #else
    return path.lowercased()
    #endif
  }

  static var configured:[Source] { sources.filter { !$0.automaticFeed } }

  static func distinctFolder(_ folder:URL, from list:[Source]) -> Bool {
    let target = folderIdentity(folder)
    return !list.flatMap(\.folders).contains { folder in
      let root = folderIdentity(folder)
      return root.hasPrefix(target) || target.hasPrefix(root)
    }
  }

  static func newProfile(kind:Int, label:String, url:URL, list:[Source]) throws -> Source {
    guard [0,1,2,4,5,6].contains(kind), validLabel(label, in:list,kind:kind), list.count < 32 else {
      throw EngineFailure("Choose a unique label of 1–32 letters, numbers, spaces, dots, _ or -. Up to 32 sources.")
    }
    let root = kind == 6 ? try LocalCommand.folder(url,in:list) : url.standardizedFileURL.resolvingSymlinksInPath()
    guard root.pathComponents.count >= 3, root != home, !root.path.utf8.contains(0),
          (kind != 0 || root.lastPathComponent == "sessions"),
          (kind != 1 || root.lastPathComponent == "projects"),
          (try? root.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true,
          fm.isReadableFile(atPath:root.path), distinctFolder(root, from:list) else {
      throw EngineFailure("Choose a separate readable usage folder. Claude needs projects and Codex needs sessions.")
    }
    return Source(label:label,key:Source.newKey(),kind:kind,path:root.path,enabled:true)
  }

  private struct Legacy: Codable {
    let key: String
    let folder: String
    var link: String?
    var kind: Int?
    var label: String?
    init(_ source:Source) {
      key = source.key
      folder = source.url.path
      link = source.fleetID ?? ""
      if source.key.hasPrefix("P") { kind = source.kind; label = source.label }
    }
  }

  private static func checkedData(_ path:URL) throws -> Data? {
    guard fm.fileExists(atPath:path.path) else { return nil }
    let info = try path.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey])
    guard info.isRegularFile == true, info.isSymbolicLink == false,
          let size = info.fileSize, size <= 262144 else { throw invalid }
    let bytes = try Data(contentsOf:path)
    guard bytes.count <= 262144 else { throw invalid }
    return bytes
  }

  /// Called before Qt's settings widgets are created. This is also the
  /// migration adapter for Qt's pre-engine accounts.json format.
  static func desktop(_ directory:URL) throws -> [Source] {
    let file = directory.appendingPathComponent("accounts.json")
    var list = Source.defaults
    for (i,name) in ["CODEX_HOME","CLAUDE_CONFIG_DIR"].enumerated() {
      guard let path = ProcessInfo.processInfo.environment[name], (path as NSString).isAbsolutePath else { continue }
      list[i].path = URL(fileURLWithPath:path, isDirectory:true).standardizedFileURL
        .appendingPathComponent(i == 0 ? "sessions" : "projects").path
    }
    guard let bytes = try checkedData(file) else { return list }
    guard let rows = try? JSONDecoder().decode([Legacy].self,from:bytes), rows.count <= 32 else { throw invalid }
    var identities = Set<String>()
    var links = Set<String>()
    for r in rows {
      guard identities.insert(r.key).inserted, (r.folder as NSString).isAbsolutePath,
            !r.folder.utf8.contains(0) else { throw invalid }
      let link = r.link.flatMap { $0.isEmpty ? nil : $0 }
      if let link, !Source.validLink(link) || !links.insert(link).inserted { throw invalid }
      let url = URL(fileURLWithPath:r.folder, isDirectory:true).standardizedFileURL
      if let i = ["CX","CC"].firstIndex(of:r.key) {
        list[i].path = url.path == Source.defaults[i].url.path ? Source.defaults[i].path : url.path
        list[i].fleetID = link
        guard list[i].configRoot != nil else { throw invalid }
      } else {
        guard let kind = r.kind, (0...1).contains(kind), let label = r.label,
              r.key.range(of:#"\AP[A-F0-9]{12}\z"#,options:.regularExpression) != nil,
              label.range(of:#"\A[A-Za-z0-9][A-Za-z0-9 ._-]{0,31}\z"#,options:.regularExpression) != nil,
              !["claude","gemini"].contains(label.lowercased()),
              !list.contains(where:{ $0.label.lowercased() == label.lowercased() || $0.key == label.uppercased() })
        else { throw invalid }
        let source = Source(label:label,key:r.key,kind:kind,path:url.path,enabled:true,fleetID:link)
        guard source.configRoot != nil else { throw invalid }
        list.append(source)
      }
    }
    for i in list.indices where list[i].kind <= 1 {
      guard distinctFolder(list[i].url,from:Array(list[..<i])) else { throw invalid }
    }
    return list
  }

  static func desktopRows(_ directory:URL) throws -> ObjectMap {
    // A marked fixture supplies its catalog through EngineContext.fixture().
    // Use that same list for the Qt callback and the Swift quota reader.
    let profiles:[Source]
    if ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] != nil {
      guard let context = EngineContext.active, context.quotaStorage == directory else { throw invalid }
      profiles = context.sources
    } else { profiles = try desktop(directory) }
    let rows = profiles.filter { $0.kind <= 3 }.map { profile -> ObjectMap in
      ["key":profile.key, "label":profile.label, "kind":profile.kind, "folder":profile.url.path,
       "link":profile.fleetID ?? ""]
    }
    return ["profiles":rows]
  }

  static func update(_ edit: (inout [Source]) throws -> ObjectMap) throws -> ObjectMap {
    if let directory = EngineContext.active?.quotaStorage {
      try IndexDatabase.ensureDirectory(directory)
      let destination = directory.appendingPathComponent("accounts.json")
      return try IndexLease.withLock(directory.appendingPathComponent("account-edits")) {
        guard !fm.fileExists(atPath:destination.path+".lock") else { throw busy }
        var list = try desktop(directory)
        let result = try edit(&list)
        let records = list.filter { $0.kind <= 1 }.map(Legacy.init)
        try StateFile.replace(JSONEncoder().encode(records),to:destination)
        return result
      }
    }
    // The native setup sheet and CLI coordinate with previous versions using
    // the original lock inode, independent of atomic settings replacement.
    #if os(macOS) || os(Linux)
      try ensureSupport()
      let fd = open(support.appendingPathComponent("sources.lock").path,O_CREAT|O_RDWR|O_NOFOLLOW,0o600)
      guard fd >= 0 else { throw busy }
      defer { _ = close(fd) }
      guard lockf(fd,F_TLOCK,0) == 0 else { throw busy }
      var list = configured
      if let bytes = try checkedData(Source.file) {
        guard let original = try? JSONDecoder().decode([Source].self, from:bytes), original == list else { throw busy }
      } else if list != Source.defaults { throw busy }
      let result = try edit(&list)
      try StateFile.replace(JSONEncoder().encode(list),to:Source.file)
      return result
    #else
      throw invalid
    #endif
  }

  static func resolve(_ text:String, in list:[Source]) -> Int? {
    let alias = ["claude":"CC","codex":"CX","gemini":"AGG"][text.lowercased()] ?? text
    if let i = list.firstIndex(where:{ $0.key == alias.uppercased() }) { return i }
    let hits = list.indices.filter { list[$0].label.caseInsensitiveCompare(text) == .orderedSame }
    return hits.count == 1 ? hits.first : nil
  }

  static func edit(_ args:[String]) throws -> ObjectMap {
    guard let action = args.first else { throw EngineFailure(AccountCommand.help) }
    return try update { list in
      var result: ObjectMap = ["reopen":true]
      if action == "add" {
        guard args.count == 4, let kind = ["codex":0,"claude":1][args[1].lowercased()],
              !args[3].isEmpty, !args[3].utf8.contains(0) else { throw EngineFailure(AccountCommand.help) }
        let new = try newProfile(kind:kind,label:args[2],url:URL(fileURLWithPath:args[3]),list:list)
        list.append(new)
        result["account"] = new.key
        if new.kind == 1 { result["statusLine"] = "agentmeter statusline --account " + new.key }
      } else {
        guard args.count == 2 || (args.count == 3 && action == "link"),
              let i = resolve(args[1],in:list), list[i].kind <= 1 else { throw EngineFailure(AccountCommand.help) }
        result["account"] = list[i].key
        switch action {
        case "remove":
          guard i >= Source.defaults.count else { throw EngineFailure("Built-in profiles cannot be removed.") }
          list.remove(at:i)
        case "unlink": list[i].fleetID = nil
        case "link":
          let code = args.count == 3 ? args[2].lowercased() : list[i].fleetID ?? Source.newLink()
          guard Source.validLink(code), !list.indices.contains(where:{ $0 != i && list[$0].fleetID == code })
          else { throw EngineFailure("Use one unique link code per subscription.") }
          list[i].fleetID = code
          result["link"] = code
        default: throw EngineFailure(AccountCommand.help)
        }
      }
      return result
    }
  }
}
