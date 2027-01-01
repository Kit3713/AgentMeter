import Foundation
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

/// Only explicit privacy checks call these readers. The caller supplies the
/// reporter's own home directory. No settings value can choose a file.
enum AIClientPreferences {
  private enum Invalid:Error { case settings }
  private static let limit = 256 * 1024

  /// Shared with the Codex policy parser. Missing is distinct from a file we
  /// could not verify. Neither says whether the client is installed.
  static func read(_ id:String,home:URL) throws -> Data? {
    switch id {
    case "claude": return try readFile(home,".claude","settings.json")
    case "gemini": return try readFile(home,".gemini","settings.json")
    case "codex": return try readFile(home,".codex","config.toml")
    case "grok": return try readFile(home,".grok","config.toml")
    case "ollama": return try readFile(home,".ollama","server.json")
    default: throw Invalid.settings
    }
  }

  // Keep the home-level Claude MCP file private to the projection below.
  // Every call site supplies a fixed filename and at most one fixed subfolder.
  private static func readFile(_ home:URL,_ directory:String?,_ name:String) throws -> Data? {
    let subfolders = directory.map { [$0] } ?? []
    guard home.isFileURL, home.host?.isEmpty != false, home.user == nil, home.password == nil,
          home.port == nil, home.query == nil, home.fragment == nil,
          home.path.utf8.count <= 4000, !home.path.utf8.contains(0) else { throw Invalid.settings }
    #if os(Windows)
    var base = home.path.replacingOccurrences(of:"/",with:"\\")
    if base.hasPrefix("\\"), base.dropFirst(2).first == ":" { base.removeFirst() }
    guard base.range(of:#"\A[A-Za-z]:\\[^:]+\z"#,options:.regularExpression) != nil else { throw Invalid.settings }
    var path = String(base.prefix(3))
    guard path.withCString(encodedAs:UTF16.self,{ GetDriveTypeW($0) }) == DWORD(DRIVE_FIXED) else { throw Invalid.settings }
    let parts = base.dropFirst(3).split(separator:"\\").map(String.init)
    guard (1...64).contains(parts.count),
          parts.allSatisfy({ !$0.hasSuffix(" ") && !$0.hasSuffix(".") }) else { throw Invalid.settings }
    // Retain each directory handle without delete sharing until the read
    // finishes. Opening the final object never follows a junction or link.
    var handles = [HANDLE]()
    defer { for handle in handles.reversed() { CloseHandle(handle) } }
    for (i,part) in (parts+subfolders+[name]).enumerated() {
      if i != 0 { path += "\\" }
      path += part
      let file = i == parts.count + subfolders.count
      var reason:DWORD = 0
      let opened = path.withCString(encodedAs:UTF16.self) { pointer -> HANDLE? in
        let handle = CreateFileW(pointer,file ? DWORD(GENERIC_READ) : 0,
          file ? DWORD(FILE_SHARE_READ) : DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE),nil,DWORD(OPEN_EXISTING),
          DWORD(FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS),nil)
        if handle == nil || handle == INVALID_HANDLE_VALUE { reason = GetLastError() }
        return handle
      }
      guard let handle = opened, handle != INVALID_HANDLE_VALUE else {
        if i >= parts.count, reason == DWORD(ERROR_FILE_NOT_FOUND) || reason == DWORD(ERROR_PATH_NOT_FOUND) { return nil }
        throw Invalid.settings
      }
      handles.append(handle)
      var info = BY_HANDLE_FILE_INFORMATION()
      guard GetFileInformationByHandle(handle,&info), GetFileType(handle) == DWORD(FILE_TYPE_DISK),
            info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_OFFLINE | FILE_ATTRIBUTE_DEVICE) == 0,
            (info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) == 0) == file else { throw Invalid.settings }
      if file {
        guard info.nNumberOfLinks == 1, info.nFileSizeHigh == 0, info.nFileSizeLow <= DWORD(limit) else {
          throw Invalid.settings
        }
        var data = Data(count:Int(info.nFileSizeLow)+1), count:DWORD = 0
        let ok = data.withUnsafeMutableBytes { buffer in
          ReadFile(handle,buffer.baseAddress,DWORD(buffer.count),&count,nil)
        }
        guard ok, count == info.nFileSizeLow else { throw Invalid.settings }
        data.count = Int(count)
        return data
      }
    }
    throw Invalid.settings
    #else
    guard home.path.hasPrefix("/") else { throw Invalid.settings }
    var parts = home.path.split(separator:"/").map(String.init)
    guard (1...64).contains(parts.count), !parts.contains("."), !parts.contains("..") else { throw Invalid.settings }
    #if os(macOS)
    // macOS supplies temporary roots under the standard /var and /tmp aliases.
    // Use their fixed physical locations without resolving any supplied link.
    if parts.first == "var" || parts.first == "tmp" { parts.insert("private",at:0) }
    #endif
    let flags = O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC
    var parent = open("/",flags | O_DIRECTORY)
    guard parent >= 0 else { throw Invalid.settings }
    defer { _ = close(parent) }
    for (i,part) in (parts+subfolders).enumerated() {
      let child = openat(parent,part,flags | O_DIRECTORY)
      guard child >= 0 else {
        if i == parts.count && errno == ENOENT { return nil }
        throw Invalid.settings
      }
      _ = close(parent)
      parent = child
      var info = stat()
      guard fstat(parent,&info) == 0, info.st_mode & S_IFMT == S_IFDIR,
            i < parts.count-1 || info.st_uid == geteuid() else { throw Invalid.settings }
    }
    var before = stat()
    guard fstatat(parent,name,&before,AT_SYMLINK_NOFOLLOW) == 0 else {
      if errno == ENOENT { return nil }
      throw Invalid.settings
    }
    guard before.st_mode & S_IFMT == S_IFREG, before.st_uid == geteuid(), before.st_nlink == 1,
          before.st_size >= 0, before.st_size <= limit else { throw Invalid.settings }
    let fd = openat(parent,name,flags)
    guard fd >= 0 else { throw Invalid.settings }
    defer { _ = close(fd) }
    func sameFile() -> Bool {
      var info = stat()
      guard fstat(fd,&info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
            info.st_nlink == 1, info.st_dev == before.st_dev, info.st_ino == before.st_ino,
            info.st_size == before.st_size else { return false }
      #if os(macOS)
      return info.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec && info.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec
      #else
      return info.st_mtim.tv_sec == before.st_mtim.tv_sec && info.st_mtim.tv_nsec == before.st_mtim.tv_nsec
      #endif
    }
    guard sameFile() else { throw Invalid.settings }
    let file = FileHandle(fileDescriptor:fd,closeOnDealloc:false)
    let bytes = Int(before.st_size)
    let data:Data
    do { data = try file.read(upToCount:bytes+1) ?? Data() }
    catch { throw Invalid.settings }
    guard data.count == bytes, sameFile() else { throw Invalid.settings }
    return data
    #endif
  }
}

/// Fixed categories for an explicit local MCP package runner. Never invoke a
/// runner, parse a shell command, resolve a URL, or retain a package name.
enum MCPPackageReference:String {
  case exact, floating, unknown

  static let key = "mcpPackages"
  static let clients = ["codex","gemini","grok","claude"]

  enum Runner {
    case npm, uv
    init?(_ command:String?) {
      switch command {
      case "npx","npx.cmd": self = .npm
      case "uvx","uvx.exe": self = .uv
      default: return nil
      }
    }
  }

  /// Classify at most the first two positional tokens, even if the runner
  /// appears later in the TOML. Keep just the two possible interpretations.
  struct Prefix {
    let npm, uv:MCPPackageReference
    private static let npmSelector = try! NSRegularExpression(
      pattern:#"\A(?:@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*(?:@([A-Za-z0-9.*^~_-]+))?\z"#)
    private static let uvFrom = try! NSRegularExpression(
      pattern:#"\A[A-Za-z0-9][A-Za-z0-9._-]*(?:==([0-9.*]+))?\z"#)
    private static let uvSelector = try! NSRegularExpression(
      pattern:#"\A[A-Za-z0-9][A-Za-z0-9._-]*(?:@([0-9.]+|latest))?\z"#)
    init(_ first:String?,_ second:String?) {
      let arg = first == "-y" || first == "--yes" ? second:first
      npm = Self.classify(arg,Self.npmSelector)
      let from = first == "--from"
      uv = Self.classify(from ? second:first,from ? Self.uvFrom:Self.uvSelector)
    }
    private static func classify(_ arg:String?,_ regex:NSRegularExpression) -> MCPPackageReference {
      guard let arg,(1...256).contains(arg.utf8.count),
            let match = regex.firstMatch(in:arg,range:NSRange(arg.startIndex...,in:arg)) else { return .unknown }
      guard let selector = Range(match.range(at:1),in:arg) else { return .floating }
      let token = String(arg[selector])
      if regex !== npmSelector {
        if token == "latest" || token.hasSuffix(".*") { return .floating }
        return token.range(of:#"\A[0-9]+(?:\.[0-9]+)*\z"#,options:.regularExpression) == nil ? .unknown:.exact
      }
      if token.range(of:#"\A(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\z"#,
                     options:.regularExpression) != nil { return .exact }
      if ["latest","next","canary","beta","alpha","stable"].contains(token) ||
        token.range(of:#"\A[~^]?(?:0|[1-9][0-9]*|[xX*])(?:\.(?:0|[1-9][0-9]*|[xX*])){0,2}\z"#,options:.regularExpression) != nil {
        return .floating
      }
      return .unknown
    }
  }

  struct Launch {
    var runner:Runner?
    var prefix:Prefix?
    var disabled = false
    var remote = false
    var reference:MCPPackageReference? {
      guard !disabled,!remote,let runner else { return nil }
      guard let prefix else { return .unknown }
      return runner == .npm ? prefix.npm:prefix.uv
    }
  }

  static func summarize(_ refs:[MCPPackageReference]) -> String? {
    if refs.contains(.floating) { return floating.rawValue }
    if refs.contains(.unknown) { return unknown.rawValue }
    return refs.isEmpty ? nil:exact.rawValue
  }

  static func valid(_ id:String,_ fields:[String:String]) -> Bool {
    guard let code = fields[key] else { return true }
    guard clients.contains(id), Self(rawValue:code) != nil else { return false }
    // Claude's project approval switch and its global server file are independent.
    if id == "claude" { return true }
    return id == "codex" ? fields["mcp"] == "configured" : fields["integrations"] != nil
  }

  var row:ObjectMap {
    let value:String,note:String,state:String
    switch self {
    case .floating:
      value = "Unpinned reference"
      note = "A saved package runner may select a different version on a later launch. Review the source and consider choosing an exact version."
      state = "review"
    case .exact:
      value = "Exact versions observed"
      note = "Recognized package references specify a version. Dependencies, install contents and actual execution are unverified."
      state = "info"
    case .unknown:
      value = "Version unclear"
      note = "A saved package runner uses an unsupported argument form. Check its version in the client."
      state = "unknown"
    }
    return ["title":"MCP package versions","value":value,"state":state,
            "note":note + " Only simple npx and uvx references in user settings are checked."]
  }
}

// Decode only the named policy switches. Authentication, arbitrary
// environment entries and hook bodies have no matching decoding keys.
extension AIClientPreferences {
  private typealias Fields = [String:String]

  /// Foundation accepts trailing commas and resolves duplicate keys using
  /// the first value, while some clients use the last. Reject ambiguity at
  /// every depth, including escaped spellings, before typed decoding.
  static func checkStructure(_ data:Data) throws {
    let bytes = [UInt8](data)
    func space(_ b:UInt8) -> Bool { b == 32 || b == 9 || b == 10 || b == 13 }
    guard bytes.first(where:{ !space($0) }) == 123 else { throw Invalid.settings }
    var keys = [Set<String>](), i = 0, previous:UInt8 = 0
    let decoder = JSONDecoder()
    while i < bytes.count {
      let token = bytes[i]
      i += 1
      if space(token) { continue }
      switch token {
      case 123,91:  // Object or array
        guard keys.count < 48 else { throw Invalid.settings }
        keys.append([])
      case 125,93:
        guard previous != 44, !keys.isEmpty else { throw Invalid.settings }
        keys.removeLast()
      case 34:  // A string. Only decode its text when it is an object key.
        let first = i-1
        while i < bytes.count, bytes[i] != 34 {
          guard bytes[i] >= 32 else { throw Invalid.settings }
          i += bytes[i] == 92 ? 2:1
        }
        guard i < bytes.count else { throw Invalid.settings }
        i += 1
        let end = i
        while i < bytes.count, space(bytes[i]) { i += 1 }
        if i < bytes.count, bytes[i] == 58 {
          guard !keys.isEmpty, end-first <= 4096, keys[keys.count-1].count < 4096,
                let key = try? decoder.decode(String.self,from:Data(bytes[first..<end])),
                keys[keys.count-1].insert(key).inserted else { throw Invalid.settings }
        }
      default: break
      }
      previous = token
    }
    guard keys.isEmpty else { throw Invalid.settings }
  }

  private struct HookGroup:Decodable {
    struct Handler:Decodable { let type:String }
    let hooks:[Handler]
  }

  // Restrict both JSON readers to local stdio definitions. Ignore the rest
  // of each object, including environment values and remote connection data.
  private struct LocalServer:Decodable {
    enum Keys:String,CodingKey { case type,command,args,url,httpUrl,enabled,disabled }
    var launch = MCPPackageReference.Launch()
    init(from decoder:Decoder) throws {
      let keys = try decoder.container(keyedBy:Keys.self)
      guard !keys.contains(.url), !keys.contains(.httpUrl),
            !keys.contains(.type) || (try? keys.decode(String.self,forKey:.type)) == "stdio",
            !keys.contains(.enabled) || (try? keys.decode(Bool.self,forKey:.enabled)) == true,
            !keys.contains(.disabled) || (try? keys.decode(Bool.self,forKey:.disabled)) == false,
            let runner = MCPPackageReference.Runner(try? keys.decode(String.self,forKey:.command)) else { return }
      launch.runner = runner
      guard var args = try? keys.nestedUnkeyedContainer(forKey:.args),
            let first = try? args.decode(String.self) else { return }
      let second = ["-y","--yes","--from"].contains(first) ? try? args.decode(String.self):nil
      launch.prefix = .init(first,second)
    }
  }

  // https://code.claude.com/docs/en/mcp#user-scope
  // Only the root mcpServers object participates. No per-project entries,
  // alternate profiles, plugin discovery, environment expansion or user policy.
  private struct ClaudeMCP:Decodable {
    let mcpServers:[String:LocalServer]?
  }
  private static func claudePackages(home:URL) throws -> String? {
    guard let data = try readFile(home,nil,".claude.json") else { return nil }
    try checkStructure(data)
    guard let servers = try JSONDecoder().decode(ClaudeMCP.self,from:data).mcpServers else { return nil }
    guard servers.count <= 128 else { throw Invalid.settings }
    return MCPPackageReference.summarize(servers.values.compactMap { $0.launch.reference })
  }

  // https://code.claude.com/docs/en/settings-reference
  private struct Claude:Decodable {
    struct Permissions:Decodable {
      var defaultMode:String?
      var allow,ask,deny,additionalDirectories:[String]?
      var blockReadsOutsideWorkingDirectories,blockWritesOutsideWorkingDirectories:Bool?
      var disableBypassPermissionsMode,disableAutoMode:String?
      var denyInsteadOfPrompting:Bool?
    }
    struct Sandbox:Decodable {
      struct Network:Decodable { var allowedDomains:[String]? }
      struct Files:Decodable { var allowWrite:[String]? }
      var enabled,failIfUnavailable,autoAllowBashIfSandboxed,allowUnsandboxedCommands:Bool?
      var excludedCommands:[String]?
      var network:Network?
      var filesystem:Files?
    }
    // https://code.claude.com/docs/en/monitoring-usage
    // The opt-out for product analytics is separate from OpenTelemetry.
    struct Signals:Decodable {
      var DISABLE_TELEMETRY,DO_NOT_TRACK,CLAUDE_CODE_ENABLE_TELEMETRY:String?
      var OTEL_LOG_USER_PROMPTS,OTEL_LOG_ASSISTANT_RESPONSES,OTEL_LOG_TOOL_CONTENT:String?
      var OTEL_LOG_TOOL_DETAILS,OTEL_LOG_RAW_API_BODIES:String?
    }
    var permissions:Permissions?
    var sandbox:Sandbox?
    var disableAutoMode:String?
    var enableAllProjectMcpServers:Bool?
    var hooks:[String:[HookGroup]]?
    var disableAllHooks,autoMemoryEnabled:Bool?
    var cleanupPeriodDays:Int?
    var env:Signals?
  }

  // https://geminicli.com/docs/reference/configuration/
  private struct Gemini:Decodable {
    struct General:Decodable {
      struct Retention:Decodable { var enabled:Bool?; var maxAge:String? }
      var defaultApprovalMode:String?
      var sessionRetention:Retention?
    }
    struct Context:Decodable { var includeDirectories:[String]? }
    struct Tools:Decodable {
      struct Sandbox:Decodable {
        let code:String
        init(from decoder:Decoder) throws {
          let input = try decoder.singleValueContainer()
          if let flag = try? input.decode(Bool.self) { code = flag ? "on":"off"; return }
          let setting = try input.decode(String.self)
          guard !setting.isEmpty, setting.utf8.count <= 4096 else { throw Invalid.settings }
          code = "custom"
        }
      }
      var sandbox:Sandbox?
      var sandboxNetworkAccess:Bool?
      var allowed,confirmationRequired,exclude,core,sandboxAllowedPaths:[String]?
    }
    struct Security:Decodable {
      struct FolderTrust:Decodable { var enabled:Bool? }
      var folderTrust:FolderTrust?
      var toolSandboxing,disableYoloMode,disableAlwaysAllow:Bool?
    }
    struct Server:Decodable {
      enum Keys:String,CodingKey { case trust }
      let trust:Bool?
      let launch:MCPPackageReference.Launch
      init(from decoder:Decoder) throws {
        let keys = try decoder.container(keyedBy:Keys.self)
        trust = try keys.decodeIfPresent(Bool.self,forKey:.trust)
        launch = try LocalServer(from:decoder).launch
      }
    }
    struct HooksConfig:Decodable { var enabled:Bool? }
    struct Privacy:Decodable { var usageStatisticsEnabled:Bool? }
    struct Telemetry:Decodable { var enabled,traces,logPrompts,useCollector:Bool?; var target:String? }
    var general:General?
    var context:Context?
    var tools:Tools?
    var security:Security?
    var mcpServers:[String:Server]?
    var hooks:[String:[HookGroup]]?
    var hooksConfig:HooksConfig?
    var privacy:Privacy?
    var telemetry:Telemetry?
  }

  private static func list(_ values:[String]?) throws -> [String] {
    guard let values else { return [] }
    guard values.count <= 1024, values.allSatisfy({
      !$0.isEmpty && $0.utf8.count <= 4096 && !$0.utf8.contains(0)
    }) else { throw Invalid.settings }
    return values
  }

  /// Report the kinds of rules saved for a tool family. A rule can match a
  /// single argument or file. Never infer a blanket grant or resolve paths.
  private static func rules(_ id:String,allow:[String]?,ask:[String]?,deny:[String]?) throws -> Fields {
    let claude = ["Read":"read","Glob":"read","Grep":"read","LSP":"read","Edit":"edit",
                  "Write":"edit","NotebookEdit":"edit","Bash":"shell","PowerShell":"shell",
                  "WebSearch":"web","WebFetch":"web"]
    let gemini = ["read_file":"read","read_many_files":"read","list_directory":"read",
                  "grep_search":"read","search_file_content":"read","glob":"read",
                  "replace":"edit","write_file":"edit","run_shell_command":"shell",
                  "google_web_search":"web","web_fetch":"web"]
    let categories = id == "claude" ? claude : gemini
    var result = Fields()
    for (code,values) in [("allow",allow),("ask",ask),("deny",deny)] {
      var seen = Set<String>()
      for raw in try list(values) {
        let token = raw.prefix { $0 != "(" }
        guard !token.isEmpty, token.count == raw.count || raw.last == ")" else { throw Invalid.settings }
        let category = categories[String(token)] ??
          (token.hasPrefix(id == "claude" ? "mcp__":"mcp_") ? "integrationRules":"otherRules")
        if code == "allow",category == "read" || category == "edit",token.count < raw.count {
          let selector = String(raw.dropFirst(token.count+1).dropLast())
          PrivacyRuleTargets.merge(PrivacyRuleTargets.matches(selector,write:category == "edit"),into:&result)
        }
        if seen.insert(category).inserted {
          result[category] = result[category].map { $0 + "+" + code } ?? code
        }
      }
    }
    return result
  }

  private static func toggle(_ raw:Bool?) -> String? { raw.map { $0 ? "on":"off" } }

  private static func hooks(_ input:[String:[HookGroup]]?,claude:Bool) throws -> String? {
    guard let input else { return nil }
    guard input.count <= 128 else { throw Invalid.settings }
    var count = 0, types = Set<String>()
    for groups in input.values {
      guard groups.count <= 128 else { throw Invalid.settings }
      for group in groups {
        count += group.hooks.count
        guard count <= 512 else { throw Invalid.settings }
        for handler in group.hooks {
          if handler.type == "command" { types.insert("command") }
          else if claude, ["http","mcp_tool"].contains(handler.type) { types.insert("connected") }
          else if claude, ["agent","prompt"].contains(handler.type) { types.insert("model") }
        }
      }
    }
    if types.contains("connected") { return "connected" }
    return types.count > 1 ? "mixed" : types.first
  }

  // Keep only broad bands. Never transmit the user's custom duration.
  private static func age(_ hours:Int) -> String {
    if hours <= 7*24 { return "week" }
    if hours <= 30*24 { return "month" }
    return hours <= 90*24 ? "quarter" : "long"
  }

  private static func signal(_ value:String?) -> String? {
    switch value { case "1": return "on"; case "0": return "off"; default: return nil }
  }

  private static func readClaude(_ data:Data) throws -> Fields {
    let input = try JSONDecoder().decode(Claude.self,from:data)
    let p = input.permissions, s = input.sandbox
    var fields = try rules("claude",allow:p?.allow,ask:p?.ask,deny:p?.deny)
    if let mode = p?.defaultMode {
      let modes = ["default":"standard","manual":"standard","acceptEdits":"edits","plan":"plan",
                   "auto":"auto","dontAsk":"deny","bypassPermissions":"bypass"]
      fields["mode"] = modes[mode]
    }
    for (key,value) in [("bypass",p?.disableBypassPermissionsMode),("autoMode",p?.disableAutoMode),
                        ("autoMode",input.disableAutoMode)] {
      if let value {
        guard value == "disable" else { throw Invalid.settings }
        fields[key] = "blocked"
      }
    }
    fields["denyPrompts"] = toggle(p?.denyInsteadOfPrompting)
    fields["outsideReads"] = toggle(p?.blockReadsOutsideWorkingDirectories)
    fields["outsideWrites"] = toggle(p?.blockWritesOutsideWorkingDirectories)
    if try !list(p?.additionalDirectories).isEmpty { fields["extraDirectories"] = "listed" }
    fields["sandbox"] = toggle(s?.enabled)
    fields["sandboxAuto"] = toggle(s?.autoAllowBashIfSandboxed)
    fields["sandboxFallback"] = toggle(s?.allowUnsandboxedCommands)
    fields["sandboxRequired"] = toggle(s?.failIfUnavailable)
    if try !list(s?.excludedCommands).isEmpty { fields["sandboxExclusions"] = "listed" }
    if try !list(s?.network?.allowedDomains).isEmpty { fields["sandboxNetwork"] = "listed" }
    let allowedWrites = try list(s?.filesystem?.allowWrite)
    if !allowedWrites.isEmpty { fields["sandboxPaths"] = "listed" }
    for path in allowedWrites {
      PrivacyRuleTargets.merge(PrivacyRuleTargets.matches(path,write:true),into:&fields)
    }
    fields["integrations"] = input.enableAllProjectMcpServers.map { $0 ? "auto":"ask" }
    fields["hooks"] = try hooks(input.hooks,claude:true)
    fields["hookSwitch"] = toggle(input.disableAllHooks.map { !$0 })
    fields["memory"] = toggle(input.autoMemoryEnabled)
    if let days = input.cleanupPeriodDays, days > 0 { fields["retention"] = age(min(days,91)*24) }
    if let flags = input.env {
      // DISABLE_TELEMETRY opts out for *any* nonempty string, including "0".
      if flags.DISABLE_TELEMETRY?.isEmpty == false || flags.DO_NOT_TRACK == "1" { fields["usageStats"] = "off" }
      fields["telemetry"] = signal(flags.CLAUDE_CODE_ENABLE_TELEMETRY)
      fields["promptLogging"] = signal(flags.OTEL_LOG_USER_PROMPTS)
      fields["replyLogging"] = signal(flags.OTEL_LOG_ASSISTANT_RESPONSES)
      fields["bodyLogging"] = signal(flags.OTEL_LOG_RAW_API_BODIES)
      if flags.OTEL_LOG_TOOL_CONTENT == "1" || flags.OTEL_LOG_TOOL_DETAILS == "1" {
        fields["toolLogging"] = "on"
      } else if flags.OTEL_LOG_TOOL_CONTENT == "0" && flags.OTEL_LOG_TOOL_DETAILS == "0" {
        fields["toolLogging"] = "off"
      }
    }
    return fields
  }

  private static func readGemini(_ data:Data) throws -> Fields {
    let input = try JSONDecoder().decode(Gemini.self,from:data)
    let t = input.tools, s = input.security
    var fields = try rules("gemini",allow:t?.allowed,ask:t?.confirmationRequired,deny:t?.exclude)
    if let mode = input.general?.defaultApprovalMode {
      let modes = ["default":"standard","auto_edit":"edits","plan":"plan"]
      fields["mode"] = modes[mode]
    }
    if try !list(t?.core).isEmpty { fields["toolFilter"] = "listed" }
    if try !list(input.context?.includeDirectories).isEmpty { fields["extraDirectories"] = "listed" }
    fields["sandbox"] = t?.sandbox?.code
    fields["sandboxNetwork"] = toggle(t?.sandboxNetworkAccess)
    fields["toolSandbox"] = toggle(s?.toolSandboxing)
    fields["folderTrust"] = toggle(s?.folderTrust?.enabled)
    fields["denyAlways"] = toggle(s?.disableAlwaysAllow)
    fields["bypass"] = toggle(s?.disableYoloMode)
    if try !list(t?.sandboxAllowedPaths).isEmpty { fields["sandboxPaths"] = "listed" }
    if let servers = input.mcpServers, !servers.isEmpty {
      guard servers.count <= 128 else { throw Invalid.settings }
      fields["integrations"] = servers.values.contains { $0.trust == true } ? "trusted":"listed"
      fields[MCPPackageReference.key] = MCPPackageReference.summarize(servers.values.compactMap { $0.launch.reference })
    }
    fields["hooks"] = try hooks(input.hooks,claude:false)
    fields["hookSwitch"] = toggle(input.hooksConfig?.enabled)
    fields["usageStats"] = toggle(input.privacy?.usageStatisticsEnabled)
    fields["telemetry"] = toggle(input.telemetry?.enabled)
    fields["promptLogging"] = toggle(input.telemetry?.logPrompts)
    fields["traces"] = toggle(input.telemetry?.traces)
    fields["collector"] = toggle(input.telemetry?.useCollector)
    if let target = input.telemetry?.target, ["gcp","local"].contains(target) {
      fields["target"] = target
    }
    fields["cleanup"] = toggle(input.general?.sessionRetention?.enabled)
    if let value = input.general?.sessionRetention?.maxAge, (2...8).contains(value.utf8.count),
       let scale = ["h":1,"d":24,"w":168][String(value.suffix(1))],
       let amount = Int(value.dropLast()), amount > 0, String(amount) == value.dropLast() {
      fields["retention"] = age(amount*scale)
    }
    return fields
  }

  /// xai-org/grok-build, user guide 22 (permissions) and 26 (config).
  /// Only fixed paths in the user TOML participate. Ignore Claude-compatible
  /// overlays, managed policy, project rules and remembered session grants.
  private static func readGrok(_ data:Data) throws -> Fields {
    var parser = try CodexPolicyFile(data)
    let flags:[[String]:String] = [
      ["default_auto_mode"]:"defaultAuto",["auto_mode","enabled"]:"autoMode",
      ["ui","remember_tool_approvals"]:"remember",["features","remember_mode"]:"rememberMode",
      ["sandbox","auto_allow_bash"]:"sandboxAuto",["telemetry","otel_enabled"]:"telemetry",
      ["telemetry","otel_log_user_prompts"]:"promptLogging",["telemetry","otel_log_assistant_responses"]:"replyLogging",
      ["telemetry","otel_log_tool_details"]:"toolLogging",["telemetry","otel_log_tool_content"]:"toolContent"
    ]
    let tools = ["bash":"shell","read":"read","grep":"read","edit":"edit",
                 "webfetch":"web","websearch":"web","mcp":"integrationRules"]
    let choices = ["allow","ask","deny"]
    var fields = Fields(), actions = Fields(), types = Fields(), compact = Set<String>()
    parser.otherProjection = { path,value in
      if let key = flags[path], case let .boolean(flag) = value { fields[key] = toggle(flag) }
      else if path == ["ui","permission_mode"], let mode = value.text {
        fields["mode"] = ["default":"standard","ask":"standard","auto":"auto","always-approve":"bypass"][mode]
      } else if path == ["sandbox","profile"], let profile = value.text, !profile.isEmpty {
        fields["sandbox"] = ["off","workspace","read-only","strict"].contains(profile) ? profile : "custom"
      } else if path == ["features","telemetry"] {
        if case let .boolean(flag) = value { fields["usageStats"] = toggle(flag) }
        else if value.text == "session_metrics" { fields["usageStats"] = "session" }
        else if value.text == "off" { fields["usageStats"] = "off" }
      } else if path.count == 2, path[0] == "telemetry",
                ["otel_metrics_exporter","otel_logs_exporter"].contains(path[1]),
                let exporter = value.text, ["otlp","console","none"].contains(exporter) {
        fields[path[1] == "otel_metrics_exporter" ? "metricsExporter":"logsExporter"] = exporter
      } else if path.count == 2, path[0] == "permission", choices.contains(path[1]), value == .roots(true) {
        compact.insert(path[1])
      } else if path.count == 4, path[0] == "permission", path[1] == "rules", path[2].hasPrefix("\0") {
        if path[3] == "action", let code = value.text, choices.contains(code) { actions[path[2]] = code }
        if path[3] == "tool", let name = value.text { types[path[2]] = tools[name] }
      } else if path.count == 3, path[0] == "compat", ["claude","codex","cursor"].contains(path[1]),
                path[2] == "hooks", value == .boolean(true) {
        fields["hookDiscovery"] = "on"
      } else if path.count == 3, path[0] == "mcp_servers",
                ["type","enabled","command","url"].contains(path[2]) {
        fields["integrations"] = "listed"
      } else if path.count >= 5, path.first == "hooks", path.suffix(3).first == "hooks",
                path.last == "type", value.text == "command" {
        fields["hooks"] = "command"
      }
    }
    try parser.parse()
    fields[MCPPackageReference.key] = parser.packageReview
    var rules = [String:Set<String>]()
    if !compact.isEmpty { rules["compactRules"] = compact }
    for (index,action) in actions {
      if let tool = types[index] { rules[tool,default:[]].insert(action) }
    }
    for (tool,codes) in rules { fields[tool] = choices.filter(codes.contains).joined(separator:"+") }
    return fields
  }

  static func capture(home:URL,includeUserMCP:Bool = true) -> [String:[String:String]] {
    var result = [String:Fields]()
    for id in ["claude","gemini","grok"] {
      do {
        guard let data = try read(id,home:home) else {
          if id != "grok" { result[id] = ["status":"missing"] }
          continue
        }
        var fields:Fields
        if id == "grok" { fields = try readGrok(data) }
        else {
          try checkStructure(data)
          fields = try id == "claude" ? readClaude(data) : readGemini(data)
        }
        fields["status"] = fields.isEmpty ? "empty" : "configured"
        guard allowed(id,fields) else { throw Invalid.settings }
        result[id] = fields
      } catch { result[id] = ["status":"unavailable"] }
    }
    // Missing or unreadable MCP evidence cannot invalidate the independent
    // settings assessment. An absent package signal says nothing about safety.
    if includeUserMCP,let reference = try? claudePackages(home:home) {
      result["claude"]?[MCPPackageReference.key] = reference
    }
    return result
  }
}

// The same vocabulary validates Fleet evidence and builds trusted labels.
// A saved rule is not evidence that a request ran or a log was exported.
extension AIClientPreferences {
  private typealias Choices = [String:(value:String,state:String)]

  private struct Field {
    let key:String, title:String, note:String
    let choices:Choices
    init(_ key:String,_ title:String,_ choices:Choices,_ note:String) {
      self.key = key
      self.title = title
      self.choices = choices
      self.note = note
    }
  }

  private static let schemas = ["claude":schema("claude"),"gemini":schema("gemini"),"grok":schema("grok")]
  private static func schema(_ id:String) -> [Field] {
    let claude = id == "claude", grok = id == "grok"
    let enabled:Choices = ["on":("On","review"),"off":("Off","info")]
    let limited:Choices = ["on":("On","limited"),"off":("Off","info")]
    let isolation:Choices = ["on":("Requested","limited"),"off":("Off","review")]
    let extra:Choices = ["listed":("Entries saved","review")]
    let blocked:Choices = ["blocked":("Disabled","limited")]
    let approval:Choices = [
      "allow":("Approval rules","review"),"ask":("Confirmation rules","ask"),
      "deny":(claude || grok ? "Deny rules" : "Exclusions","limited"),
      "allow+ask":("Approval and confirmation rules","review"),
      "allow+deny":("Approvals and restrictions","review"),
      "ask+deny":("Confirmations and restrictions","ask"),
      "allow+ask+deny":("Approvals, confirmations and restrictions","review")
    ]
    var modes:Choices = ["standard":("Standard prompts","ask"),"edits":("Automatic edits","review"),
                         "plan":("Plan mode","limited")]
    if claude {
      modes["auto"] = ("Automatic review","review")
      modes["bypass"] = ("Skip most prompts","review")
      modes["deny"] = ("Deny requests that need a prompt","limited")
    } else if grok {
      modes = ["standard":("Standard prompts","ask"),"auto":("Automatic review","review"),
               "bypass":("Always approve","review")]
    }
    var fields = [Field("mode","Approval mode",modes,
      "Default for new sessions. Project rules, managed policies and session choices can change the result.")]
    if claude {
      fields += [
        Field("bypass","Skip permission prompts",blocked,"Blocks the permission bypass mode."),
        Field("autoMode","Automatic review mode",blocked,"Disables the classifier-based approval mode."),
        Field("denyPrompts","Deny instead of prompting",limited,"Applies to actions that would otherwise wait for approval.")
      ]
    } else if !grok {
      fields += [
        Field("bypass","Block YOLO mode",limited,"Controls whether the CLI can start with automatic approval of all actions."),
        Field("denyAlways","Disable always-allow choices",limited,"Controls the confirmation dialog options."),
        Field("folderTrust","Folder trust checks",isolation,"This setting cannot identify which folders are trusted."),
        Field("toolFilter","Built-in tool filter",["listed":("Allowlist saved","limited")],
              "Limits tool availability. Confirmation policies apply separately.")
      ]
    }
    for (key,title) in [("read","File reads and search"),("edit","File edits"),("shell","Shell commands"),
                        ("web","Web tools"),("integrationRules","MCP tool rules"),
                        grok ? ("compactRules","Compact tool rules") : ("otherRules","Other tool rules")] {
      fields.append(Field(key,title,approval,
        "Rules may match only some tools, files or arguments. Review the client’s rules to see their scope."))
    }
    if grok {
      let exporters:Choices = ["otlp":("OpenTelemetry protocol","review"),"console":("Console","info"),
                               "none":("None","limited")]
      fields += [
        Field("defaultAuto","Start in automatic mode",enabled,"Applies when no session override selects another mode."),
        Field("autoMode","Automatic review option",enabled,"Controls availability of automatic tool approval."),
        Field("remember","Remember approvals",enabled,"Offers persistent approval choices. No saved grants were read."),
        Field("rememberMode","Remember permission mode",enabled,"The client can reuse the last session’s mode."),
        Field("sandbox","Filesystem sandbox",["off":("Off","review"),"workspace":("Workspace","limited"),
              "strict":("Strict","limited"),"read-only":("Read only","limited"),"custom":("Custom profile","info")],
              "The selected profile may depend on OS support or be overridden at launch."),
        Field("sandboxAuto","Automatic shell approval",enabled,"Applies to Bash calls while a sandbox profile is active."),
        Field("integrations","MCP servers",["listed":("Definitions saved","info")],
              "Saved server definitions cannot confirm a connection."),
        Field("hooks","Configured hooks",["command":("Command handlers","review")],
              "Command handlers are listed. The file cannot show which ran."),
        Field("hookDiscovery","Other clients’ hooks",["on":("On","review")],
              "Hook discovery is enabled for another client’s settings."),
        Field("usageStats","Usage statistics",["on":("On","review"),"off":("Off","limited"),
              "session":("Session metrics","review")],"Product telemetry and external exports have separate controls."),
        Field("telemetry","OpenTelemetry",enabled,"A collection preference cannot confirm an export."),
        Field("metricsExporter","Metrics export",exporters,"Exporter selection applies when external telemetry is enabled."),
        Field("logsExporter","Log export",exporters,"Exporter selection applies when external telemetry is enabled."),
        Field("promptLogging","Prompt text in logs",enabled,"Can include user input when telemetry logging is active."),
        Field("replyLogging","Reply text in logs",enabled,"Can include reply text when telemetry logging is active."),
        Field("toolLogging","Tool details in logs",enabled,"Can include names, paths and argument previews."),
        Field("toolContent","Tool content in logs",enabled,"Can include inputs, results and complete commands.")
      ]
      return fields
    }
    fields.append(Field("extraDirectories","Additional directories",extra,claude ?
      "Additional working directories are listed." : "The saved workspace context includes additional directories."))
    if claude {
      fields += [
        Field("outsideReads","Block outside reads",limited,"Applies to file tools beyond the working directories. Shell rules differ."),
        Field("outsideWrites","Block outside edits",limited,"Applies to file editing tools with some client-file exceptions.")
      ]
    }
    var sandbox = isolation
    if !claude { sandbox["custom"] = ("Custom setting","info") }
    fields.append(Field("sandbox",claude ? "Shell sandbox" : "Process sandbox",sandbox,
      "Actual isolation depends on platform support, startup options and other policies."))
    if claude {
      fields += [
        Field("sandboxRequired","Require sandbox at startup",limited,"Requests a startup check when the sandbox is enabled."),
        Field("sandboxAuto","Automatic shell approval",enabled,"Applies to eligible Bash calls inside the sandbox."),
        Field("sandboxFallback","Retries outside sandbox",enabled,"Controls whether the client can retry a blocked command outside isolation."),
        Field("sandboxExclusions","Sandbox exceptions",extra,"Command exceptions are listed. Ordinary permission rules still apply."),
        Field("sandboxNetwork","Preapproved destinations",extra,"Domain rules are saved for sandboxed commands."),
        Field("sandboxPaths","Additional write paths",extra,"Sandbox settings list extra write locations."),
        Field("integrations","Project MCP approval",["auto":("Approve all","review"),"ask":("Ask interactively","ask")],
              "Applies to project server definitions. Other policies may block individual servers.")
      ]
    } else {
      fields += [
        Field("toolSandbox","Tool isolation",isolation,"Individual tool isolation is configured separately from process isolation."),
        Field("sandboxNetwork","Sandbox network access",enabled,"Applies when using a compatible sandbox."),
        Field("sandboxPaths","Additional sandbox paths",extra,"The sandbox configuration names additional locations."),
        Field("integrations","MCP servers",["listed":("Servers listed","info"),"trusted":("Trusted server listed","review")],
              "A trusted server can skip tool confirmations. This file cannot confirm a connection.")
      ]
    }
    var hooks:Choices = ["command":("Command handlers","review")]
    if claude {
      hooks["model"] = ("Model handlers","review")
      hooks["mixed"] = ("Command and model handlers","review")
      hooks["connected"] = ("Includes HTTP or MCP handlers","review")
    }
    fields += [
      Field("hooks","Configured hooks",hooks,"Handlers can process client events. Their configuration does not show whether they ran."),
      Field("hookSwitch","Hook execution",enabled,claude ?
            "The user switch also affects status line commands. Managed hooks can still apply." :
            "Individual hooks can also be disabled."),
      Field("usageStats","Usage statistics",claude ? ["off":("Opt-out saved","limited")] : enabled,
            "Product usage collection is separate from configured OpenTelemetry exports."),
      Field("telemetry","OpenTelemetry",enabled,"A saved collection preference cannot confirm an export."),
      Field("promptLogging","Prompt text in logs",enabled,"Can include user input when telemetry logging is active.")
    ]
    if claude {
      fields += [
        Field("replyLogging","Reply text in logs",enabled,"Controls reply events. Other tracing settings may also capture content."),
        Field("toolLogging","Tool details in logs",enabled,"Covers tool arguments or results when telemetry logging is active."),
        Field("bodyLogging","Full API logging",enabled,"Request and response logs can include conversation history."),
        Field("memory","Automatic memory",enabled,"Controls the client’s local memory preference.")
      ]
    } else {
      fields += [
        Field("traces","Detailed traces",enabled,"Can include file reads or tool results when telemetry is active."),
        Field("collector","External collector",enabled,"A collector preference does not establish where records were sent."),
        Field("target","Telemetry target",["local":("Local","info"),"gcp":("Google Cloud","review")],
              "The configured target alone cannot confirm the active destination."),
        Field("cleanup","Session cleanup",["on":("On","info"),"off":("Off","review")],
              "Age and count limits apply according to the client’s cleanup policy.")
      ]
    }
    fields.append(Field("retention","Session cleanup age",[
      "week":("Up to 7 days","info"),"month":("Over 7 to 30 days","info"),
      "quarter":("Over 30 to 90 days","info"),"long":("More than 90 days","info")],
      claude ? "Local CLI transcript setting. Desktop sessions can follow different rules." :
               "Saved maximum age. Cleanup must be enabled and other limits can apply."))
    return fields
  }

  static func allowed(_ id:String,_ fields:[String:String]) -> Bool {
    guard let schema = schemas[id], let status = fields["status"],
          fields.keys.filter({ $0 != PrivacyRuleTargets.key && $0 != MCPPackageReference.key }).count <= 32,
          PrivacyRuleTargets.valid(id,fields) else { return false }
    if status != "configured" {
      let packageOnly = id == "claude" && fields.count == 2 && fields[MCPPackageReference.key] != nil &&
        MCPPackageReference.valid(id,fields)
      return (fields.count == 1 || packageOnly) &&
        (status == "empty" || status == "unavailable" || (status == "missing" && id != "grok"))
    }
    return fields.count > 1 && MCPPackageReference.valid(id,fields) && fields.allSatisfy { key,value in
      key == "status" || key == MCPPackageReference.key || key == PrivacyRuleTargets.key ||
        schema.first(where:{ $0.key == key })?.choices[value] != nil
    }
  }

  static func rows(_ id:String,_ fields:[String:String]) -> [ObjectMap] {
    guard let schema = schemas[id], allowed(id,fields) else { return [] }
    if fields["status"] != "configured" {
      let values = ["missing":"No default settings file","empty":"No supported preferences","unavailable":"Could not verify settings"]
      var rows:[ObjectMap] = [["title":"Saved user settings","value":values[fields["status"] ?? ""] ?? "Unknown",
                               "note":"Installation and current access cannot be established from this check.","state":"unknown"]]
      if id == "claude", let code = fields[MCPPackageReference.key],let reference = MCPPackageReference(rawValue:code) {
        rows[0]["title"] = "Claude Code settings.json"
        rows.append(reference.row)
      }
      return rows
    }
    var rows = schema.compactMap { field -> ObjectMap? in
      guard let code = fields[field.key], let item = field.choices[code] else { return nil }
      if id == "claude", field.key == "mode",
         (code == "bypass" && fields["bypass"] == "blocked") || (code == "auto" && fields["autoMode"] == "blocked") {
        return ["title":field.title,"value":item.value + " requested","state":"limited",
                "note":"Another setting in this file disables the requested mode. Check the session’s actual mode."]
      }
      var state = item.state
      if field.key == "hooks" && fields["hookSwitch"] == "off" { state = "info" }
      if ["promptLogging","replyLogging","toolLogging","toolContent","bodyLogging","traces","collector","target",
          "metricsExporter","logsExporter"].contains(field.key),
         fields["telemetry"] == "off" { state = "info" }
      return ["title":field.title,"value":item.value,"note":field.note,"state":state]
    }
    if let code = fields[MCPPackageReference.key],let reference = MCPPackageReference(rawValue:code) {
      rows.append(reference.row)
    }
    return rows
  }
}
