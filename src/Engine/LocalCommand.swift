import Foundation

/// Keep the older Qt --folder contract and the original native sources file.
/// Folder selection has one validation rule. The operating system adapter
/// commits its own settings only after the plan has been checked.
enum LocalCommand {
  static let help = """
    agentmeter local --status [--json]
    agentmeter local --folder DIR [--json]
    agentmeter local --disconnect [--json]
    Select a dedicated directory containing only local usage records. Reopen the dashboard after changes.
    Disconnection leaves source logs and archived events intact. If there are multiple native folders, use Sources to select one.
    """

  private enum Change {
    case status, disconnect, folder(URL)
    init(_ args:[String]) throws {
      var values = args
      if let i = values.firstIndex(of:"--json") { values.remove(at:i) }
      if values == ["--status"] { self = .status }
      else if values == ["--disconnect"] { self = .disconnect }
      else if values.count == 2, values[0] == "--folder", !values[1].isEmpty,
              !values[1].hasPrefix("--"), !values[1].utf8.contains(0) {
        self = .folder(URL(fileURLWithPath:values[1],isDirectory:true))
      } else { throw EngineFailure(help) }
    }
  }

  static func folder(_ url:URL, in list:[Source]) throws -> URL {
    let target = url.standardizedFileURL.resolvingSymlinksInPath()
    let root = home.standardizedFileURL.resolvingSymlinksInPath()
    let relative = root.path + "/"
    guard target.pathComponents.count >= 3, !target.path.utf8.contains(0),
          target != root, !relative.hasPrefix(target.path + "/"),
          (try? target.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true,
          fm.isReadableFile(atPath:target.path), ProfileSettings.distinctFolder(target,from:list)
    else { throw EngineFailure("Choose a readable, dedicated folder that does not overlap other usage sources.") }
    let appFiles = [support, home.appendingPathComponent(".agentmeter/feeds")]
    guard appFiles.allSatisfy({ location in
      let parent = location.standardizedFileURL.resolvingSymlinksInPath().path + "/"
      return !(target.path + "/").hasPrefix(parent) && !parent.hasPrefix(target.path + "/")
    }) else { throw EngineFailure("Choose a dedicated folder outside the history and cloud usage folders.") }
    return target
  }

  private static func status(_ list:[Source]) -> ObjectMap {
    let local = list.filter { $0.enabled && $0.kind == 6 }
    let readable = !local.isEmpty && local.allSatisfy {
      (try? $0.url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true && fm.isReadableFile(atPath:$0.url.path)
    }
    return ["configured":!local.isEmpty,"readable":readable]
  }

  static func run(_ args:[String], preview:Bool = false) throws -> ObjectMap {
    let change = try Change(args)
    if case .status = change { return preview ? ["status":status(sources)] : status(sources) }
    guard ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] == nil else {
      throw EngineFailure("Use an isolated local usage fixture without changing source settings.",2)
    }
    let matches = sources.indices.filter { sources[$0].kind == 6 }
    guard matches.count <= 1 else { throw EngineFailure("Multiple local sources configured. Select one in Sources.",2) }
    let next: URL?
    if case .folder(let requested) = change {
      next = try folder(requested,in:sources.filter { $0.kind != 6 })
    } else { next = nil }
    // Only the private Qt adapter receives the chosen path. A public query
    // cannot return a profile directory or pretend to save Qt preferences.
    if preview {
      guard EngineContext.active?.quotaStorage != nil else { throw EngineFailure(help) }
      return ["folder":next?.path ?? "",
              "status":["configured":next != nil,"readable":next != nil]]
    }
    guard EngineContext.active?.quotaStorage == nil else { throw EngineFailure(help) }
    if matches.isEmpty && next == nil { return status(sources) }
    return try ProfileSettings.update { list in
      if let i = matches.first {
        if let next {
          // Keep the key if the selected source is unchanged. A replacement
          // receives a distinct identity and cannot inherit cached readings.
          if list[i].url.standardizedFileURL.resolvingSymlinksInPath().path != next.path {
            list[i].key = Source.newKey()
            list[i].path = next.path
          }
          list[i].enabled = true
        } else { list.remove(at:i) }
      } else if let next {
        list.append(try ProfileSettings.newProfile(kind:6,label:"Local AI",url:next,list:list))
      }
      return status(list)
    }
  }
}
