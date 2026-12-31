import Foundation
#if os(Windows)
import AgentMeterCore
import Dispatch
import WinSDK
#endif

/// The reporter owns the product mapping. Fleet can supply a reviewed ID
/// and version, never a package reference, executable path or arguments.
enum WindowsToolUpgrade {
  private static let packages = [
    "agy":"Google.AntigravityCLI","grok":"xAI.GrokBuild","claude":"Anthropic.ClaudeCode",
    "codex":"OpenAI.Codex","copilot":"GitHub.Copilot"
  ]
  private static let source = "Microsoft.Winget.Source_8wekyb3d8bbwe"
  static func known(_ id:String) -> Bool { packages[id] != nil }

  // Construct only the paths needed by the Windows runtime and WinGet.
  // No shell variables, caller PATH, proxy settings or account secrets.
  static func environment(system:String,profile:String,programs:String) -> [String:String] {
    let local = profile+"\\AppData\\Local"
    return ["SystemRoot":system,"WINDIR":system,"PATH":system+"\\System32",
            "USERPROFILE":profile,"PROGRAMFILES":programs,"APPDATA":profile+"\\AppData\\Roaming",
            "LOCALAPPDATA":local,"TEMP":local+"\\Temp","TMP":local+"\\Temp"]
  }

  static func arguments(_ id:String) -> [String]? {
    guard let package = packages[id] else { return nil }
    return ["upgrade","--id",package,"--exact","--source","winget","--scope","user",
            "--installer-type","portable","--skip-dependencies","--silent",
            "--disable-interactivity","--authentication-mode","silent"]
  }

  // WinGet exports one JSON object per named source. An administrator can
  // replace the default source, so its name alone is insufficient.
  // https://github.com/microsoft/winget-cli/blob/master/src/AppInstallerRepositoryCore/SourceList.cpp
  static func officialSource(_ data:Data) -> Bool {
    guard (1...8192).contains(data.count),
          let row = try? JSONSerialization.jsonObject(with:data) as? ObjectMap,
          row["Name"] as? String == "winget",
          row["Type"] as? String == "Microsoft.PreIndexed.Package",
          row["Arg"] as? String == "https://cdn.winget.microsoft.com/cache",
          row["Identifier"] as? String == source,
          let trust = row["TrustLevel"] as? [String],trust.count == 2,
          Set(trust) == ["Trusted","StoreOrigin"],let info = row["Data"] as? String else { return false }
    if info == source { return true }
    // Newer Microsoft catalogs separate full, delta and baseline identities.
    guard let details = try? JSONSerialization.jsonObject(with:Data(info.utf8)) as? [String:String]
    else { return false }
    return details == ["fullIdentity":source,
      "deltaIdentity":"Microsoft.Winget.Source.Delta_8wekyb3d8bbwe",
      "baselineIdentity":"Microsoft.Winget.Source.Baseline_8wekyb3d8bbwe"]
  }

  struct Candidate:Equatable {
    let manager:URL
    let version:String
  }

  static func reviewed(_ id:String,installed:String,lookup:()->Candidate?,
                       inspect:(URL) throws -> Data) throws -> (URL,[String]) {
    guard let command = arguments(id), DeveloperTools.version(installed) == installed,
          let current = lookup(), current.version == installed else { throw ToolUpdate.changed }
    guard officialSource(try inspect(current.manager)) else { throw ToolUpdate.unavailable }
    guard lookup() == current else { throw ToolUpdate.changed }
    return (current.manager,command)
  }

  static func supports(_ id:String,installed:String) -> Bool {
    #if os(Windows)
    return known(id) && DeveloperTools.version(installed) == installed && candidate(id)?.version == installed
    #else
    return false
    #endif
  }

  static func start(_ id:String,installed:String) throws {
    #if os(Windows)
    let (program,args) = try reviewed(id,installed:installed,lookup:{ candidate(id) },inspect:catalog)
    let task = try process(program,args)
    try ToolUpdate.request { completed in
      task.terminationHandler = { completed($0.terminationStatus) }
      try task.run()
    }
    #else
    throw ToolUpdate.unavailable
    #endif
  }

  #if os(Windows)
  private static func candidate(_ id:String) -> Candidate? {
    guard !StorageDevices.isolated,home.standardizedFileURL == EngineContext.defaultHome.standardizedFileURL,
          ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] == nil else { return nil }
    let tool:Int32
    switch id {
    case "grok": tool = Int32(AM_TOOL_GROK)
    case "agy": tool = Int32(AM_TOOL_AGY)
    case "claude": tool = Int32(AM_TOOL_CLAUDE)
    case "codex": tool = Int32(AM_TOOL_CODEX)
    case "copilot": tool = Int32(AM_TOOL_COPILOT)
    default: return nil
    }
    var bytes = [CChar](repeating:0,count:41)
    var path = [UInt16](repeating:0,count:4096)
    let valid = bytes.withUnsafeMutableBufferPointer { version in
      path.withUnsafeMutableBufferPointer { file in
        am_windows_winget_candidate(tool,version.baseAddress,UInt32(version.count),file.baseAddress,UInt32(file.count))
      }
    }
    guard valid,let version = WindowsToolInventory.release(String(cString:bytes)),
          let end = path.firstIndex(of:0),end > 0 else { return nil }
    return Candidate(manager:URL(fileURLWithPath:String(decoding:path.prefix(end),as:UTF16.self)),version:version)
  }

  private static func process(_ program:URL,_ args:[String]) throws -> Process {
    let task = Process()
    task.executableURL = program
    task.arguments = args
    task.currentDirectoryURL = program.deletingLastPathComponent()
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    var path = [WCHAR](repeating:0,count:4096)
    let count = Int(GetSystemWindowsDirectoryW(&path,4096))
    let programs = program.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let profile = EngineContext.defaultHome
    guard count > 0,count < path.count,DeveloperTools.isRoot(programs),DeveloperTools.isRoot(profile),
          DeveloperTools.directory(profile.appendingPathComponent("AppData/Local/Temp"),under:profile),
          DeveloperTools.directory(profile.appendingPathComponent("AppData/Roaming"),under:profile)
    else { throw ToolUpdate.unavailable }
    func native(_ url:URL) -> String {
      let value = url.path.replacingOccurrences(of:"/",with:"\\")
      return value.hasPrefix("\\") && value.dropFirst(2).first == ":" ? String(value.dropFirst()) : value
    }
    let system = String(decoding:path.prefix(count),as:UTF16.self)
    task.environment = environment(system:system,profile:native(profile),programs:native(programs))
    return task
  }

  private final class SourceResult:@unchecked Sendable {
    let done = DispatchSemaphore(value:0)
    var bytes:Data?
  }

  private static func catalog(_ program:URL) throws -> Data {
    let task = try process(program,["source","export","--name","winget","--disable-interactivity"])
    let output = Pipe()
    task.standardOutput = output
    let result = SourceResult()
    let deadline = DispatchTime.now()+5
    task.terminationHandler = { completed in
      defer {
        try? output.fileHandleForReading.close()
        result.done.signal()
      }
      if completed.terminationStatus == 0 {
        result.bytes = try? output.fileHandleForReading.read(upToCount:8193)
      }
    }
    do { try task.run() } catch { throw ToolUpdate.unavailable }
    try? output.fileHandleForWriting.close()
    guard result.done.wait(timeout:deadline) == .success, DispatchTime.now() <= deadline else {
      if task.isRunning { task.terminate() } // Only our read-only source export.
      throw ToolUpdate.unavailable
    }
    guard let data = result.bytes,!data.isEmpty,data.count <= 8192 else { throw ToolUpdate.unavailable }
    return data
  }
  #endif
}
