import Foundation
#if os(Windows)
import AgentMeterCore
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
    return result
  }
  #endif
}
