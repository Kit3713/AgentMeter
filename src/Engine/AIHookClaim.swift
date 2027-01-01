import Foundation

/// Unauthenticated client observations. A pre-hook may be blocked, and
/// Codex can send a post-hook even for a nonzero exit. Neither proves OS I/O.
/// https://developers.openai.com/codex/hooks/
/// https://code.claude.com/docs/en/hooks
struct AIHookClaim: Equatable, Sendable {
  static let maximumBytes = 64 * 1024

  enum Provider: String, Sendable { case codex, claude }
  enum Phase: String, Sendable {
    case sessionStart = "SessionStart", sessionEnd = "SessionEnd"
    case subagentStart = "SubagentStart", subagentStop = "SubagentStop"
    case preToolUse = "PreToolUse", postToolUse = "PostToolUse"
    case postToolUseFailure = "PostToolUseFailure"
  }
  enum ToolClass: String, Sendable { case shell, edit, read, search, web, agent, mcp, other }

  let provider: Provider
  let phase: Phase
  let toolClass: ToolClass?

  var json: [String:String] {
    var row = ["provider":provider.rawValue, "phase":phase.rawValue]
    row["toolClass"] = toolClass?.rawValue
    return row
  }

  // The caller supplies the provider. Validate the entire bounded document,
  // including skipped values that a keyed decoder may leave unchecked.
  // Retain only enum cases. Never forward parser errors or the input object.
  static func parse(_ data:Data, provider:String) -> Self? {
    guard let client = Provider(rawValue:provider), data.count <= maximumBytes,
          boundedObject(data), let input = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
          let event = input["hook_event_name"] as? String, let phase = Phase(rawValue:event) else { return nil }
    switch phase {
    case .sessionStart, .sessionEnd, .subagentStart, .subagentStop:
      guard input["tool_name"] == nil else { return nil }
      return Self(provider:client,phase:phase,toolClass:nil)
    case .preToolUse, .postToolUse, .postToolUseFailure:
      guard phase != .postToolUseFailure || client == .claude,
            let name = input["tool_name"] as? String, !name.isEmpty, name.utf8.count <= 256,
            name.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
      return Self(provider:client,phase:phase,toolClass:classify(name,client))
    }
  }

  private static func classify(_ name:String,_ client:Provider) -> ToolClass {
    if name == "Bash" { return .shell }
    if name.hasPrefix("mcp__") {
      let parts = name.dropFirst(5).components(separatedBy:"__")
      return parts.count >= 2 && !parts[0].isEmpty && !parts[1].isEmpty ? .mcp : .other
    }
    switch (client,name) {
    case (.claude,"PowerShell"): return .shell
    case (.codex,"apply_patch"), (.claude,"Edit"), (.claude,"Write"), (.claude,"NotebookEdit"): return .edit
    case (.claude,"Read"): return .read
    case (.claude,"Glob"), (.claude,"Grep"): return .search
    case (.claude,"WebFetch"), (.claude,"WebSearch"): return .web
    case (.codex,"spawn_agent"), (.claude,"Agent"), (.claude,"Task"): return .agent
    default: return .other
    }
  }

  /// Limit nesting before Foundation parses the document. Reject ambiguous
  /// top-level keys (including escaped duplicates) and trailing commas.
  private static func boundedObject(_ data:Data) -> Bool {
    let bytes = [UInt8](data)
    func space(_ b:UInt8) -> Bool { b == 32 || b == 9 || b == 10 || b == 13 }
    guard bytes.first(where:{ !space($0) }) == 123 else { return false }
    var keys = Set<String>(), depth = 0, index = 0, previous:UInt8 = 0
    let decoder = JSONDecoder()
    while index < bytes.count {
      let byte = bytes[index]
      index += 1
      if space(byte) { continue }
      switch byte {
      case 123,91:
        depth += 1
        guard depth <= 32 else { return false }
      case 125,93:
        guard depth > 0, previous != 44 else { return false }
        depth -= 1
        if depth == 0 { return bytes[index...].allSatisfy(space) }
      case 34:
        let start = index-1
        while index < bytes.count, bytes[index] != 34 {
          guard bytes[index] >= 32 else { return false }
          index += bytes[index] == 92 ? 2 : 1
        }
        guard index < bytes.count else { return false }
        index += 1
        if depth == 1, previous == 123 || previous == 44 {
          guard keys.count < 64, index-start <= 128,
                let key = try? decoder.decode(String.self,from:Data(bytes[start..<index])),
                keys.insert(key).inserted else { return false }
        }
      default: break
      }
      previous = byte
    }
    return false
  }
}
