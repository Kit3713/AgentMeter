import Foundation
import XCTest
@testable import AgentMeterEngine

final class AIHookClaimTests: XCTestCase {
  private typealias Claim = AIHookClaim

  private func claim(_ event:String,_ provider:String = "codex",tool:String? = nil) throws -> Claim? {
    var raw:[String:Any] = [
      "hook_event_name":event,"session_id":"private-session","agent_id":"private-agent",
      "tool_use_id":"private-tool","turn_id":"private-turn","agent_type":"private-role",
      "cwd":"/fixture/private","transcript_path":"/fixture/private/session.jsonl",
      "provider":"ignored","pid":123,"source":"OS","bytes_written":456,
      "tool_input":["command":"fixture-private","token":"private-token","file_path":"/fixture/private"],
      "tool_response":["content":"private-content","exit_code":1],
      "last_assistant_message":"private-answer","error":"private-detail"
    ]
    raw["tool_name"] = tool
    return Claim.parse(try JSONSerialization.data(withJSONObject:raw),provider:provider)
  }

  func testLifecycleKeepsOnlyProviderAndPhase() throws {
    for provider in ["codex","claude"] {
      for phase:Claim.Phase in [.sessionStart,.sessionEnd,.subagentStart,.subagentStop] {
        let output = try XCTUnwrap(claim(phase.rawValue,provider))
        XCTAssertEqual(output.json,["provider":provider,"phase":phase.rawValue])
        XCTAssertNil(output.toolClass)
        XCTAssertFalse(String(reflecting:output).contains("private"))
      }
    }
  }

  func testToolClassComesOnlyFromTheCanonicalName() throws {
    let cases:[(String,String,Claim.ToolClass)] = [
      ("codex","Bash",.shell),("codex","apply_patch",.edit),("codex","spawn_agent",.agent),
      ("codex","update_plan",.other),("codex","mcp__private-server__private-tool",.mcp),
      ("claude","Bash",.shell),("claude","PowerShell",.shell),("claude","Read",.read),
      ("claude","Write",.edit),("claude","Edit",.edit),("claude","NotebookEdit",.edit),
      ("claude","WebFetch",.web),("claude","WebSearch",.web),("claude","Glob",.search),
      ("claude","Grep",.search),("claude","Agent",.agent),("claude","Task",.agent),
      ("claude","mcp__private__read",.mcp),("claude","private-Bash",.other)
    ]
    for (provider,name,expected) in cases {
      for phase in ["PreToolUse","PostToolUse"] {
        let output = try XCTUnwrap(claim(phase,provider,tool:name))
        XCTAssertEqual(output.json,["provider":provider,"phase":phase,"toolClass":expected.rawValue])
        XCTAssertFalse(String(reflecting:output).contains("private"))
      }
    }
    let failed = try XCTUnwrap(claim("PostToolUseFailure","claude",tool:"Bash"))
    XCTAssertEqual(failed.json,["provider":"claude","phase":"PostToolUseFailure","toolClass":"shell"])
    XCTAssertNil(try claim("PostToolUseFailure","codex",tool:"Bash"))
  }

  func testRejectsPromptEventsUnknownClientsAndMissingToolNames() throws {
    for provider in ["claude","codex"] {
      for event in ["UserPromptSubmit","UserPromptExpansion","PermissionRequest","Stop","Interrupt",
                    "PreModelRequest","PostModelRequest","Notification","sessionstart","SessionStart "] {
        XCTAssertNil(try claim(event,provider))
        XCTAssertNil(try claim(event,provider,tool:"Bash"))
      }
      XCTAssertNil(try claim("SessionStart",provider,tool:"Bash"))
      XCTAssertNil(try claim("PreToolUse",provider))
      for tool in ["","Bash\n"," ",String(repeating:"a",count:257)] {
        XCTAssertNil(try claim("PostToolUse",provider,tool:tool))
      }
    }
    for provider in ["claude-code","fixture","CODEX","", "claude "] {
      XCTAssertNil(try claim("SessionStart",provider))
    }
  }

  func testRejectsMalformedAndAmbiguousEnvelopes() {
    for input in [
      "", "null", "{}", "[]", "true", #"{"hook_event_name":true}"#,
      #"{"hook_event_name":"PreToolUse","tool_name":5}"#,
      #"{"hook_event_name":"PostToolUse","tool_name":null}"#,
      #"{"tool_input":{"hook_event_name":"PreToolUse","tool_name":"Bash"}}"#,
      #"{"hook_event_name":"SessionStart","hook_event_n\u0061me":"UserPromptSubmit"}"#,
      #"{"hook_event_name":"PostToolUse","tool_name":"Read","tool_name":"Bash"}"#,
      #"{"hook_event_name":"SessionStart",}"#, #"{"hook_event_name":"SessionStart"}{}"#,
      #"{"hook_event_name":"SessionStart","tool_input":[1,]}"#,
      #"{"hook_event_name":"SessionStart","ignored":"\q"}"#,
      #"{"hook_event_name":"SessionStart","ignored":"\uZZZZ"}"#,
      #"{"hook_event_name":"SessionStart","ignored":1.3.4}"#,
      #"{"hook_event_name":"SessionStart","ignored":-05}"#,
      #"{"hook_event_name":"SessionStart","missing":"unfinished\"#
    ] {
      XCTAssertNil(Claim.parse(Data(input.utf8),provider:"claude"))
    }
    let invalid = Data(#"{"hook_event_name":"SessionStart","ignored":""#.utf8) + Data([255,34,125])
    XCTAssertNil(Claim.parse(invalid,provider:"codex"))
  }

  func testByteDepthAndFieldLimitsAndEscapedContent() throws {
    let base = Data(#"{"hook_event_name":"SessionStart"}"#.utf8)
    var padded = base + Data(repeating:32,count:Claim.maximumBytes-base.count)
    XCTAssertNotNil(Claim.parse(padded,provider:"codex"))
    padded.append(10)
    XCTAssertNil(Claim.parse(padded,provider:"codex"))
    let deep = #"{"hook_event_name":"SessionStart","other":"# +
      String(repeating:"[",count:32)+"0"+String(repeating:"]",count:32)+"}"
    XCTAssertNil(Claim.parse(Data(deep.utf8),provider:"codex"))
    var many = ["hook_event_name":"SessionStart"]
    for i in 0..<64 { many["x\(i)"] = "private" }
    XCTAssertNil(Claim.parse(try JSONSerialization.data(withJSONObject:many),provider:"codex"))
    let valid = #"{"hook_event_name":"PreToolUse","tool_input":{"command":"\"}]], \"tool_name\":\"Read\""},"tool_name":"Bash"}"#
    XCTAssertEqual(Claim.parse(Data(valid.utf8),provider:"claude")?.toolClass,.shell)
  }
}
