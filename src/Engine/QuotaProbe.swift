import Foundation
import AgentMeterCore
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

/// Optional provider checks are separate from cached queries. Only fixed
/// provider arguments are allowed. No interactive input is ever accepted.
enum PlanProbe {
  enum Tool: String { case claude, codex, agy }
  static let limit = 262_144

  /// The Unix default stores project logs under ~/.claude/projects but
  /// trusted directories in ~/.claude.json. Exporting CLAUDE_CONFIG_DIR
  /// changes which file the provider and our trust lookup use.
  static func claudeOverride(_ source:Source,root:URL,
                             environment:[String:String] = ProcessInfo.processInfo.environment) -> URL? {
    #if os(macOS) || os(Linux)
    let primary = Source.defaults[1]
    if source.kind == primary.kind, source.key == primary.key,
       source.url.standardizedFileURL.path == primary.url.standardizedFileURL.path,
       root.standardizedFileURL.path == primary.configRoot?.standardizedFileURL.path {
      if let explicit = environment["CLAUDE_CONFIG_DIR"], (explicit as NSString).isAbsolutePath,
         URL(fileURLWithPath:explicit,isDirectory:true).standardizedFileURL.path == root.standardizedFileURL.path {
        return root
      }
      return nil
    }
    #endif
    return root
  }

  static let codexRequest = """
    {"id":1,"method":"initialize","params":{"clientInfo":{"name":"agentmeter","title":"AgentMeter","version":"\(AM_VERSION)"}}}
    {"method":"initialized","params":{}}
    {"id":2,"method":"account/rateLimits/read","params":{}}

    """

  static func parse(_ tool: Tool, bytes: Data, now: Int) -> ([Sample], String?) {
    guard bytes.count <= limit else { return ([], "Quota output exceeds the local check limit.") }
    switch tool {
    case .codex:
      for line in bytes.split(separator: 10) {
        let readings = PlanParser.codex(Data(line), now:now)
        if !readings.isEmpty { return (readings,nil) }
      }
      return ([], "Codex quota check failed")
    case .agy:
      let readings = PlanParser.antigravity(String(decoding:bytes,as:UTF8.self), now:now)
      return (readings, readings.isEmpty ? "AG quota unavailable" : nil)
    case .claude:
      var screen = PlanScreen()
      let value = screen.render(bytes)
      let lower = value.lowercased()
      if lower.contains("not logged in") || lower.contains("api usage billing") || lower.contains("login method") {
        return ([],"Claude quota · Check that Claude Code is signed in with a subscription.")
      }
      if lower.contains("trust this folder") || lower.contains("trust the files") {
        return ([],"Claude quota · Claude Code requires a workspace confirmation")
      }
      let readings = PlanParser.claude(value, printed:screen.printed, now:now)
      return (readings, readings.isEmpty ? "Claude quota · /usage returned no readable plan windows" : nil)
    }
  }

  #if os(macOS) || os(Linux)
  private static var paths: [String] {
    var list = [home.path+"/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
                home.path+"/.npm-global/bin", "/Applications/Codex.app/Contents/Resources"]
    let inherited = ProcessInfo.processInfo.environment["PATH"] ?? ""
    list += inherited.split(separator:":").map(String.init).filter { $0.hasPrefix("/") }
    return list + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
  }

  static func executable(_ name:String) -> String? {
    guard Tool(rawValue:name) != nil else { return nil }
    return paths.map { $0 + "/" + name }.first(where:fm.isExecutableFile(atPath:))
  }

  private static var userFolder: URL { home }
  /// Claude Code scans its working folder at startup. In a synced Documents
  /// folder that can make iCloud download large packages on every check, so
  /// prefer a folder the user has already trusted elsewhere. Read only.
  static func trustedFolder(root: URL? = nil, userHome: URL? = nil) -> URL? {
    let home = userHome ?? Self.userFolder
    let config = (root ?? home).appendingPathComponent(".claude.json")
    guard let data = try? Data(contentsOf:config),
          let json = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
          let projects = json["projects"] as? [String:Any] else { return nil }
    let base = home.resolvingSymlinksInPath().path
    let synced = ["Documents","Desktop","Library"].map { base+"/"+$0 }
    return projects.compactMap { path, value -> String? in
      guard path.hasPrefix("/"), (value as? [String:Any])?["hasTrustDialogAccepted"] as? Bool == true
      else { return nil }
      let real = URL(fileURLWithPath:path).resolvingSymlinksInPath().path
      var directory: ObjCBool = false
      guard real != base, !synced.contains(where:{ real == $0 || real.hasPrefix($0+"/") }),
            fm.fileExists(atPath:path,isDirectory:&directory), directory.boolValue,
            fm.isExecutableFile(atPath:path) else { return nil }
      return path
    }.min { ($0.count,$0) < ($1.count,$1) }.map { URL(fileURLWithPath:$0) }
  }

  static func run(_ claude: Bool, root: URL? = nil) -> ([Sample],String?) {
    read(claude ? .claude : .codex, root:root)
  }

  static func read(_ tool: Tool, root: URL? = nil) -> ([Sample],String?) {
    guard ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] == nil else {
      return ([], "Provider checks are disabled in test profiles.")
    }
    guard let path = executable(tool.rawValue) else {
      return ([], tool == .claude ? "Claude quota · CLI not installed" : "Quota CLI unavailable")
    }
    if let root, !fm.isReadableFile(atPath:root.path) { return ([], "Provider profile unavailable") }
    let p = Process()
    p.executableURL = URL(fileURLWithPath:path)
    let documents = home.appendingPathComponent("Documents")
    let fallback = fm.isExecutableFile(atPath:support.path) ? support : home
    p.currentDirectoryURL = tool != .claude ? fallback : trustedFolder(root:root) ??
      (fm.isExecutableFile(atPath:documents.path) ? documents : fallback)
    var env = ProcessInfo.processInfo.environment
    if tool != .agy {
      let name = tool == .claude ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME"
      env[name] = root?.path
    }
    env["TERM"] = "xterm-256color"
    env["PATH"] = paths.joined(separator:":")
    env["DISABLE_AUTOUPDATER"] = "1"
    env["DISABLE_TELEMETRY"] = "1"
    p.environment = env
    let failure = tool == .claude ? "Claude quota · /usage is unavailable" : "Quota check failed"
    let input = Pipe(), output = Pipe()
    var fd: Int32 = -1, slave: Int32 = -1
    var terminal: FileHandle?
    if tool == .claude {
      guard am_quota_terminal(&fd,&slave) == 0 else { return ([],failure) }
      terminal = FileHandle(fileDescriptor:slave,closeOnDealloc:true)
      p.standardInput = terminal
      p.standardOutput = terminal
      p.standardError = terminal
      p.arguments = ["--safe-mode","--strict-mcp-config","--no-chrome","--tools","","--","/usage"]
    } else {
      fd = output.fileHandleForReading.fileDescriptor
      p.standardInput = tool == .codex ? input as Any : FileHandle.nullDevice
      p.standardOutput = output
      p.standardError = FileHandle.nullDevice
      p.arguments = tool == .codex ? ["app-server"] : ["usage"]
    }
    defer { if tool == .claude { close(fd) } }
    do { try p.run() } catch { return ([],failure) }
    try? terminal?.close()
    defer {
      if p.isRunning {
        p.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now()+2) {
          if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
      }
    }
    if tool == .codex {
      do { try input.fileHandleForWriting.write(contentsOf:Data(codexRequest.utf8)) }
      catch { return ([],failure) }
    }
    var buffer = Data(), bytes = [UInt8](repeating:0,count:8192)
    let deadline = ProcessInfo.processInfo.systemUptime + (tool == .claude ? 30 : 12)
    var last = 0.0, parsedSize = 0, received = 0
    var check = pollfd(fd:fd,events:Int16(POLLIN),revents:0)
    while ProcessInfo.processInfo.systemUptime < deadline {
      #if os(macOS)
      let ready = Darwin.poll(&check,1,250)
      #else
      let ready = Glibc.poll(&check,1,250)
      #endif
      if ready > 0 {
        #if os(macOS)
        let n = Darwin.read(fd,&bytes,bytes.count)
        #else
        let n = Glibc.read(fd,&bytes,bytes.count)
        #endif
        if n <= 0 { break }
        received += n
        guard received <= limit else { return ([],failure) }
        buffer.append(contentsOf:bytes.prefix(n))
        last = ProcessInfo.processInfo.systemUptime
        if tool == .codex {
          while let end = buffer.firstIndex(of:10) {
            let line = Data(buffer[..<end])
            buffer.removeSubrange(...end)
            let limits = PlanParser.codex(line,now:epoch())
            if !limits.isEmpty { return (limits,nil) }
            if let object = try? JSONSerialization.jsonObject(with:line) as? ObjectMap,
               QuotaPolicy.number(object["id"]) as? Int == 2 { return ([],failure) }
          }
        }
      } else if ready < 0 || !p.isRunning { break }
      else if tool == .claude && buffer.count > parsedSize && ProcessInfo.processInfo.systemUptime-last > 0.6 {
        parsedSize = buffer.count
        let result = parse(.claude,bytes:buffer,now:epoch())
        if !result.0.isEmpty { return result }
      }
    }
    if tool == .agy {
      // Pipe EOF can precede Foundation's child exit notification.
      let grace = min(deadline, ProcessInfo.processInfo.systemUptime + 0.5)
      while p.isRunning && ProcessInfo.processInfo.systemUptime < grace {
        Thread.sleep(forTimeInterval:0.01)
      }
      guard !p.isRunning, p.terminationStatus == 0 else { return ([],failure) }
    }
    return parse(tool,bytes:buffer,now:epoch())
  }
  #endif
}

#if os(Windows)
extension PlanProbe {
  /// ConPTY requires a native Windows executable, never a shell wrapper. Pass
  /// a per-child environment without changing a running terminal or profile.
  static func read(_ tool: Tool, root: URL?) -> ([Sample],String?) {
    let failure = "Claude quota · No readable plan windows. Use the status line if unavailable."
    guard tool == .claude, let root, fm.isReadableFile(atPath:root.path),
          ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] == nil else { return ([],failure) }
    let inherited = ProcessInfo.processInfo.environment
    let path = inherited.first { $0.key.uppercased() == "PATH" }?.value ?? ""
    let directories = [home.appendingPathComponent(".local/bin").path] +
      path.split(separator:";").map { String($0).trimmingCharacters(in:CharacterSet(charactersIn:"\" ")) }
    let candidates = directories.filter { ($0 as NSString).isAbsolutePath }.map {
      URL(fileURLWithPath:$0, isDirectory:true).appendingPathComponent("claude.exe").path
    }
    guard let binary = candidates.first(where:fm.isExecutableFile(atPath:)) else { return ([],failure) }
    let changed = ["CLAUDE_CONFIG_DIR":root.path, "DISABLE_AUTOUPDATER":"1",
                   "DISABLE_TELEMETRY":"1", "TERM":"xterm-256color"]
    var entries = inherited.filter { changed[$0.key.uppercased()] == nil }
    entries.merge(changed) { _, replacement in replacement }
    let list = entries.map { $0.key + "=" + $0.value }.sorted {
      $0.caseInsensitiveCompare($1) == .orderedAscending
    }
    var env = Array((list.joined(separator:"\0") + "\0\0").utf16)
    let exe = Array((binary + "\0").utf16)
    let cwd = Array(((fm.isReadableFile(atPath:support.path) ? support : home).path + "\0").utf16)
    var bytes = [UInt8](repeating:0,count:limit)
    let count = am_quota_claude_windows(exe, cwd, &env, &bytes, Int32(limit), 30_000) { output, count in
      guard let output, count > 0 else { return 0 }
      let reading = PlanProbe.parse(.claude, bytes:Data(bytes:output,count:Int(count)), now:epoch())
      return reading.0.isEmpty ? 0 : 1
    }
    guard count > 0 && count <= limit else { return ([],failure) }
    return parse(.claude,bytes:Data(bytes.prefix(Int(count))),now:epoch())
  }
}
#endif
