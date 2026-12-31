import Foundation
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

/// Fixed update channels. Fleet passes a tool ID, a numeric release and an
/// operation name. The reporter selects every path and argument locally.
enum ToolUpdate {
  static let unavailable = EngineFailure("No verified updater for this installation. Recheck the computer or use the publisher’s instructions.",2)
  static let changed = EngineFailure("The installation or review changed. Check this computer and review the update again.",2)
  static let retryInterval = 120
  private static var starts:URL { support.appendingPathComponent("tool-starts.json") }
  static let native:Set<String> = ["agy","grok","claude"]
  static let casks = ["codex":"codex","claude":"claude-code"]
  static let formulas = ["gemini":"gemini-cli","llama.cpp":"llama.cpp","ollama":"ollama"]

  static func validID(_ id:String) -> Bool {
    DeveloperDiagnostics.tools.contains(id)
  }
  static func validMethod(_ method:String,tool:String) -> Bool {
    guard validID(tool) else { return false }
    switch method {
    case "brew-cask": return casks[tool] != nil
    case "brew-formula": return formulas[tool] != nil
    case "winget": return WindowsToolUpgrade.known(tool)
    default: return native.contains(tool) && method == tool+"-update"
    }
  }
  static func canPush(_ method:String,tool:String) -> Bool {
    validMethod(method,tool:tool)
  }

  struct Launch:Equatable {
    let method:String
    let program:URL?
    let arguments:[String]
    let revision:String

    init(_ method:String,_ program:URL? = nil,_ arguments:[String] = [],target:URL? = nil) {
      self.method = method
      self.program = program
      self.arguments = arguments
      // Internal same-file check. Never return file identities or paths to
      // the viewer, or use a saved path to execute anything.
      revision = [program,target].compactMap { path in
        guard let path, let entry = IndexMetadata(path.path) else { return nil }
        return "\(entry.inode)/\(entry.length)/\(entry.mtime)"
      }.joined(separator:"|")
    }
  }

  static func action(_ id:String) throws -> (installed:String,method:String) {
    guard validID(id), !StorageDevices.isolated, let installed = DeveloperTools.installed()[id],
          let launch = resolve(id,installed:installed,verify:true) else { throw unavailable }
    let now = epoch()
    try requireReady(retries(at:now)[id],now:now)
    return (installed,launch.method)
  }

  /// Inexpensive inventory checks drive discoverability. Approval and
  /// dispatch both recheck the exact owner, version, layout and installer.
  static func resolve(_ id:String,installed:String,verify:Bool) -> Launch? {
    guard DeveloperDiagnostics.validInstallation(id,installed), !StorageDevices.isolated,
          home.standardizedFileURL == EngineContext.defaultHome.standardizedFileURL else { return nil }
    #if os(Windows)
    return WindowsToolUpgrade.supports(id,installed:installed) ? Launch("winget") : nil
    #elseif os(macOS) || os(Linux)
    guard geteuid() != 0, geteuid() == getuid() else { return nil }
    if native.contains(id) {
      #if os(macOS)
      if let candidate = AppleToolInventory.signedCandidate(id,home:home), candidate.release == installed {
        guard !verify || AppleToolInventory.verifiedUpdater(id,home:home,installed:installed) == candidate.executable,
              userExecutable(candidate.executable,under:home) else { return nil }
        return Launch(id+"-update",candidate.executable,["update"])
      }
      #else
      if id == "claude",DeveloperTools.nativeClaude(home) == installed {
        let binary = home.appendingPathComponent(".local/share/claude/versions/"+installed)
        guard userExecutable(binary,under:home),elf(binary,under:home) else { return nil }
        return Launch("claude-update",binary,["update"])
      }
      if let command = LinuxToolInventory.launcher(id,home:home) {
        let file = command.resolvingSymlinksInPath()
        guard userExecutable(file,under:home),elf(file,under:home) else { return nil }
        return Launch(id+"-update",command,["update"],target:file)
      }
      #endif
    }
    #if os(macOS)
    if id == "ollama",AppleToolInventory.versions(home:home,applications:[URL(fileURLWithPath:"/Applications",isDirectory:true)])[id] != nil { return nil }
    let roots = ["/opt/homebrew","/usr/local"]
    #else
    let roots = ["/home/linuxbrew/.linuxbrew"]
    #endif
    return brew(id,installed:installed,roots:roots.map { URL(fileURLWithPath:$0,isDirectory:true) })
    #else
    return nil
    #endif
  }

  #if os(macOS) || os(Linux)
  private static func userExecutable(_ file:URL,under base:URL) -> Bool {
    guard DeveloperTools.executable(file,under:base) else { return false }
    var current = file
    while true {
      var info = stat()
      guard lstat(current.path,&info) == 0, (info.st_uid == getuid() || info.st_uid == 0),
            info.st_mode & 0o6002 == 0 else { return false }
      if current.path == base.path { break }
      guard current.pathComponents.count > base.pathComponents.count else { return false }
      current.deleteLastPathComponent()
    }
    return true
  }

  #if os(Linux)
  private static func elf(_ file:URL,under base:URL) -> Bool {
    guard let header = DeveloperTools.read(file,under:base,limit:64,whole:false),header.count == 64 else { return false }
    return header.starts(with:[0x7f,69,76,70,2,1,1]) && [2,3].contains(header[16]) && header[17] == 0
  }
  #endif

  private static func receipt(_ url:URL,root:URL,tap:String,version:String? = nil) -> Bool {
    guard let bytes = DeveloperTools.read(url,under:root,limit:262_144),
          let row = try? JSONSerialization.jsonObject(with:bytes) as? ObjectMap,
          let source = row["source"] as? ObjectMap, source["tap"] as? String == tap else { return false }
    if let version { return source["version"] as? String == version }
    return true
  }

  /// An installed GUI or an npm package in a Homebrew prefix is not a
  /// Homebrew receipt. Match both the linked tool and its own package.
  static func brew(_ id:String,installed:String,roots:[URL]) -> Launch? {
    guard casks[id] != nil || formulas[id] != nil else { return nil }
    var matches = [Launch]()
    for root in roots {
      let bin = root.appendingPathComponent("bin/brew")
      let brew = DeveloperTools.link(bin,under:root) ?? bin
      guard brew.path == bin.path || brew.path == root.appendingPathComponent("Homebrew/bin/brew").path,
            userExecutable(brew,under:root),
            DeveloperTools.file(brew.deletingLastPathComponent().deletingLastPathComponent()
              .appendingPathComponent("Library/Homebrew/brew.sh"),under:root) != nil else { continue }
      for command in id == "llama.cpp" ? ["llama-cli","llama-server","llama-completion"] : [id] {
        guard let target = DeveloperTools.link(root.appendingPathComponent("bin/"+command),under:root),
              DeveloperTools.brew(target,tool:id,binary:command,roots:[root]) == installed,
              userExecutable(target,under:root) else { continue }
        let parts = Array(target.pathComponents.dropFirst(root.pathComponents.count))
        guard parts.count >= 4 else { return nil }
        if let name = casks[id], parts[0] == "Caskroom", parts[1] == name,
           DeveloperTools.directory(root.appendingPathComponent("Caskroom/"+name+"/.metadata/"+parts[2]),under:root),
           receipt(root.appendingPathComponent("Caskroom/"+name+"/.metadata/INSTALL_RECEIPT.json"),
                   root:root,tap:"homebrew/cask",version:parts[2]) {
          matches.append(Launch("brew-cask",brew,["upgrade","--cask",name],target:target))
        } else if let name = formulas[id], parts[0] == "Cellar",parts[1] == name,
                  receipt(root.appendingPathComponent("Cellar/"+name+"/"+parts[2]+"/INSTALL_RECEIPT.json"),
                          root:root,tap:"homebrew/core") {
          matches.append(Launch("brew-formula",brew,["upgrade","--formula",name],target:target))
        }
        break
      }
    }
    return matches.count == 1 ? matches[0] : nil
  }
  #endif

  static func start(_ id:String,installed:String,method:String,revision:String? = nil) throws {
    guard validMethod(method,tool:id),!StorageDevices.isolated,DeveloperTools.installed()[id] == installed,
          let expected = resolve(id,installed:installed,verify:false),expected.method == method,
          revision == nil || revision == expected.revision else { throw changed }
    try reserve(id,now:epoch())
    guard let launch = resolve(id,installed:installed,verify:true),expected == launch,
          resolve(id,installed:installed,verify:false) == launch else { throw changed }
    #if os(Windows)
    guard method == "winget" else { throw unavailable }
    try WindowsToolUpgrade.start(id,installed:installed)
    #elseif os(macOS) || os(Linux)
    guard let binary = launch.program else { throw unavailable }
    let worker = Process()
    worker.executableURL = binary
    worker.arguments = launch.arguments
    worker.currentDirectoryURL = URL(fileURLWithPath:"/",isDirectory:true)
    worker.standardInput = FileHandle.nullDevice
    worker.standardOutput = FileHandle.nullDevice
    worker.standardError = FileHandle.nullDevice
    var env = ["HOME":home.path,"PATH":"/usr/bin:/bin:/usr/sbin:/sbin","LANG":"en_US.UTF-8",
               "USER":NSUserName(),"LOGNAME":NSUserName(),"NONINTERACTIVE":"1"]
    if method.hasPrefix("brew-") {
      env["HOMEBREW_NO_ANALYTICS"] = "1"
      env["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
      env["HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK"] = "1"
    }
    worker.environment = env
    try request { done in
      worker.terminationHandler = { done($0.terminationStatus) }
      try worker.run()
    }
    #else
    throw unavailable
    #endif
  }

  // Reads use the last atomic snapshot. Only reserve() can change it.
  // A duplicate or a version recheck must never extend the waiting period.
  private static func reservations() throws -> [String:Int] {
    guard IndexMetadata(starts.path) != nil else { return [:] }
    guard let data = HubRole.limited(starts,8192),
          let rows = try? JSONDecoder().decode([String:Int].self,from:data),
          rows.allSatisfy({ validID($0.key) && (1...4_102_444_800).contains($0.value) })
    else { throw unavailable }
    return rows
  }

  static func retries(at now:Int) -> [String:Int] {
    guard (1...4_102_444_800).contains(now),let rows = try? reservations() else { return [:] }
    return rows.filter { $0.value <= now && $0.value > now-retryInterval }
      .mapValues { $0 + retryInterval }
  }

  static func requireReady(_ deadline:Int?,now:Int) throws {
    guard let deadline,deadline > now else { return }
    let seconds = deadline-now
    guard seconds <= retryInterval else {
      throw EngineFailure("The last update request has a future timestamp. Check the computer’s clock and recheck the installation.",2)
    }
    let wait = seconds == 1 ? "1 second" : "\(seconds) seconds"
    throw EngineFailure("An update was requested recently. Recheck the installed version. You can review another request in \(wait).",2)
  }

  /// Local and Fleet dispatches share a guard, including concurrent clients.
  static func reserve(_ id:String,now:Int) throws {
    guard validID(id),(1...4_102_444_800).contains(now) else { throw unavailable }
    let file = starts
    try ensureSupport()
    try IndexLease.withLock(file,waitMilliseconds:1500) {
      var recent = try reservations().filter { $0.value > now-retryInterval }
      try requireReady(recent[id].map { $0 + retryInterval },now:now)
      recent[id] = now
      try HubRole.write(JSONEncoder().encode(recent),file)
    }
  }
}
