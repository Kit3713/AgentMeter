import Foundation
#if os(Windows)
import AgentMeterCore
import WinSDK
#endif

/// Project known product identities and numeric release versions only.
/// The caller decides whether to check publishers. Inventory never launches
/// the applications, executes installation commands or follows PATH.
enum WindowsToolInventory {
  static func versions(home:URL,roots:[URL]) -> [String:String] {
    #if os(Windows)
    guard !StorageDevices.isolated,home.standardizedFileURL == EngineContext.defaultHome.standardizedFileURL,
          ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] == nil else { return [:] }
    return collect(home:home,roots:Array(roots.prefix(4)))
    #else
    return [:]
    #endif
  }

  static func release(_ raw:String,build:Bool = false) -> String? {
    guard !raw.isEmpty,raw.utf8.count <= 48 else { return nil }
    let parts = raw.split(separator:"+",omittingEmptySubsequences:false)
    guard parts.count == 1 || (parts.count == 2 && !build &&
      (1...16).contains(parts[1].utf8.count) && parts[1].utf8.allSatisfy({ (48...57).contains($0) }))
    else { return nil }
    return DeveloperTools.version(String(parts[0]),build:build)
  }

  static func nodeTools(_ root:URL) -> [String:String] {
    var found = [String:Set<String>]()
    guard DeveloperTools.isRoot(root) else { return [:] }
    for (id,name,allowed) in DeveloperTools.npmPackages {
      let package = root.appendingPathComponent("node_modules/"+name)
      guard let bytes = DeveloperTools.read(package.appendingPathComponent("package.json"),under:root),
            let metadata = try? JSONSerialization.jsonObject(with:bytes) as? ObjectMap,
            metadata["name"] as? String == name,let raw = metadata["version"] as? String,
            let version = release(raw)
      else { continue }
      let bin = metadata["bin"]
      let command = bin as? String ?? (bin as? ObjectMap)?[id] as? String
      guard let entry = allowed.first(where:{ command == $0 || command == "./"+$0 }),
            DeveloperTools.file(package.appendingPathComponent(entry),under:root) != nil else { continue }
      found[id,default:[]].insert(version)
    }
    return found.compactMapValues { $0.count == 1 ? $0.first : nil }
  }

  // The Windows unified installer writes agent-host.version even when
  // another client still owns grok.exe. Its switch receipt identifies
  // both the source and the copies actually staged or landed on disk.
  // https://x.ai/cli/unified/install.ps1 (Get-Stamp and Install-Names)
  struct Stamp:Decodable,Equatable {
    struct Modified:Decodable,Equatable {
      let secs_since_epoch:UInt64, nanos_since_epoch:UInt64
    }
    let len:UInt64, modified:Modified

    static func windows(length:UInt64,ticks:UInt64) -> Self? {
      let epoch:UInt64 = 116_444_736_000_000_000
      guard ticks >= epoch,length > 0 else { return nil }
      let elapsed = ticks - epoch
      return Self(len:length,modified:Modified(secs_since_epoch:elapsed / 10_000_000,
                                              nanos_since_epoch:(elapsed % 10_000_000) * 100))
    }

    static func read(_ file:URL,under home:URL) -> Self? {
      guard let info = DeveloperTools.file(file,under:home) else { return nil }
      #if os(Windows)
      // Keep all 100 ns FILETIME ticks. A Date round trip loses precision.
      var path = file.path.replacingOccurrences(of:"/",with:"\\")
      if path.hasPrefix("\\"),path.dropFirst(2).first == ":" { path.removeFirst() }
      let handle = path.withCString(encodedAs:UTF16.self) {
        CreateFileW($0,0,DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),nil,
                    DWORD(OPEN_EXISTING),DWORD(FILE_FLAG_OPEN_REPARSE_POINT),nil)
      }
      guard let handle,handle != INVALID_HANDLE_VALUE else { return nil }
      defer { CloseHandle(handle) }
      var attributes = BY_HANDLE_FILE_INFORMATION()
      guard GetFileInformationByHandle(handle,&attributes),GetFileType(handle) == DWORD(FILE_TYPE_DISK),
            attributes.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_OFFLINE | FILE_ATTRIBUTE_DIRECTORY) == 0
      else { return nil }
      let size = (UInt64(attributes.nFileSizeHigh) << 32) | UInt64(attributes.nFileSizeLow)
      let time = attributes.ftLastWriteTime
      guard size == UInt64(info.length) else { return nil }
      return windows(length:size,ticks:(UInt64(time.dwHighDateTime) << 32) | UInt64(time.dwLowDateTime))
      #else
      // Synthetic filesystem fixtures use their native nanosecond timestamps.
      guard info.mtime > 0 else { return nil }
      return Self(len:UInt64(info.length),modified:Modified(secs_since_epoch:UInt64(info.mtime / 1_000_000_000),
        nanos_since_epoch:UInt64(info.mtime % 1_000_000_000)))
      #endif
    }
  }

  private struct Switch:Decodable {
    struct Copies:Decodable { let source:Stamp, grok:[Stamp] }
    let binary:String, channel:String, copied:Copies
  }

  // Only the two documented standalone launchers. A console image at a
  // fixed location can show presence, never authority to execute a file.
  // https://learn.microsoft.com/windows/win32/debug/pe-format
  private static func consoleHeader(_ file:URL,under home:URL) -> Data? {
    guard let data = DeveloperTools.read(file,under:home,limit:4096,whole:false),data.count == 4096,
          data.starts(with:[0x4d,0x5a]) else { return nil }
    func word(_ i:Int) -> Int { Int(data[i]) | (Int(data[i+1]) << 8) }
    func dword(_ i:Int) -> Int { word(i) | (word(i+2) << 16) }
    let pe = dword(0x3c)
    guard (64...(data.count-136)).contains(pe), dword(pe) == 0x4550,
          [0x8664,0xaa64].contains(word(pe+4)), (1...96).contains(word(pe+6)),
          word(pe+20) >= 112, pe+24+word(pe+20)+40*word(pe+6) <= data.count,
          word(pe+22) & 0x2002 == 2, word(pe+24) == 0x20b,
          dword(pe+40) > 0, word(pe+92) == 3 else { return nil }
    return data
  }

  private static func unified(_ home:URL,_ command:URL,header:Data) -> String? {
    let host = home.appendingPathComponent(".grok/bin/agent-host.exe")
    let version = home.appendingPathComponent(".grok/bin/agent-host.version")
    let record = home.appendingPathComponent(".grok/channel-switch.json")
    guard let bytes = DeveloperTools.read(record,under:home,limit:4096),
          let receipt = try? JSONDecoder().decode(Switch.self,from:bytes),
          receipt.binary == "agent-host", ["unified","unified-stable"].contains(receipt.channel),
          (1...2).contains(receipt.copied.grok.count),
          let active = Stamp.read(command,under:home), receipt.copied.grok.contains(active),
          active.len == receipt.copied.source.len, Stamp.read(host,under:home) == receipt.copied.source,
          consoleHeader(host,under:home) == header,
          let data = DeveloperTools.read(version,under:home,limit:32),
          let raw = String(data:data,encoding:.ascii) else { return nil }
    let value = raw.hasSuffix("\n") ? String(raw.dropLast()) : raw
    guard value.hasPrefix("2."), value.split(separator:".").count == 3,
          DeveloperTools.version(value) == value,
          DeveloperTools.read(record,under:home,limit:4096) == bytes,
          Stamp.read(host,under:home) == receipt.copied.source,
          Stamp.read(command,under:home) == active else { return nil }
    return value
  }

  static func standalone(home:URL,registered:[String:String]) -> [String:String] {
    var result = registered
    for (id,path) in [("agy","AppData/Local/agy/bin/agy.exe"),("grok",".grok/bin/grok.exe")] {
      if id == "agy", result[id] != nil { continue }
      let file = home.appendingPathComponent(path)
      guard let header = consoleHeader(file,under:home) else { continue }
      if id == "grok",let version = unified(home,file,header:header) {
        // Mixed standalone and package-manager installations can select
        // different channels. Do not offer to update an ambiguous target.
        if let other = result[id], other != version && other != version+".0" { result[id] = "Unknown" }
        else { result[id] = version }
      } else if result[id] == nil { result[id] = "Unknown" }
    }
    return result
  }

  #if os(Windows)
  private static func collect(home:URL,roots:[URL]) -> [String:String] {
    let inventory:[(String,Int32)] = [
      ("grok",Int32(AM_TOOL_GROK)),("agy",Int32(AM_TOOL_AGY)),
      ("antigravity",Int32(AM_APP_ANTIGRAVITY)),("antigravity-ide",Int32(AM_TOOL_ANTIGRAVITY_IDE)),
      ("claude-desktop",Int32(AM_APP_CLAUDE_DESKTOP)),("codex-desktop",Int32(AM_APP_CODEX_DESKTOP)),
      ("chatgpt",Int32(AM_APP_CHATGPT)),("gemini-desktop",Int32(AM_TOOL_GEMINI_DESKTOP)),
      ("cursor",Int32(AM_APP_CURSOR)),("windsurf",Int32(AM_APP_WINDSURF)),
      ("zed",Int32(AM_TOOL_ZED)),("vscode",Int32(AM_TOOL_VSCODE)),
      ("opencode",Int32(AM_TOOL_OPENCODE)),("copilot",Int32(AM_TOOL_COPILOT)),
      ("claude",Int32(AM_TOOL_CLAUDE)),("codex",Int32(AM_TOOL_CODEX)),
      ("gemini",Int32(AM_TOOL_GEMINI)),("ollama",Int32(AM_APP_OLLAMA)),
      ("lmstudio",Int32(AM_APP_LMSTUDIO)),("llama.cpp",Int32(AM_TOOL_LLAMA))
    ]
    var result = [String:String]()
    for (id,tool) in inventory {
      var output = [CChar](repeating:0,count:41)
      if output.withUnsafeMutableBufferPointer({ am_windows_tool_version(tool,$0.baseAddress,UInt32($0.count)) }) {
        result[id] = release(String(cString:output),build:id == "llama.cpp")
      }
    }
    for path in ["AppData/Roaming/npm","AppData/Local/Programs/nodejs",".npm-global"] {
      result.merge(nodeTools(home.appendingPathComponent(path))) { first,_ in first }
    }
    for root in roots where DeveloperTools.isRoot(root) {
      result.merge(nodeTools(root.appendingPathComponent("nodejs"))) { first,_ in first }
    }
    return standalone(home:home,registered:result)
  }
  #endif
}
