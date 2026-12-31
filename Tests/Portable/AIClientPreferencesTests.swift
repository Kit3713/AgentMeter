import Foundation
import XCTest
@testable import AgentMeterEngine

/// These tests always pass an isolated, temporary home. No client is started
/// and no production settings, credentials or session files are accessed.
final class AIClientPreferencesTests:XCTestCase {
  private typealias Reader = AIClientPreferences
  private typealias Fields = [String:String]

  private func write(_ name:String,_ payload:Data) throws {
    let folder = home.appendingPathComponent("."+name,isDirectory:true)
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    try payload.write(to:folder.appendingPathComponent(["codex","grok"].contains(name) ? "config.toml":"settings.json"))
  }

  private func read(_ name:String,_ payload:String) throws -> Fields {
    try write(name,Data(payload.utf8))
    return try XCTUnwrap(Reader.capture(home:home)[name])
  }

  private func verify(_ name:String,_ fields:Fields) throws -> [ObjectMap] {
    XCTAssertTrue(Reader.allowed(name,fields))
    let rows = Reader.rows(name,fields)
    XCTAssertEqual(rows.count,fields.count == 1 ? 1 : fields.count-1)
    for row in rows {
      XCTAssertEqual(Set(row.keys),["title","value","note","state"])
      XCTAssertTrue(["review","ask","limited","info","unknown"].contains(try XCTUnwrap(row["state"] as? String)))
    }
    let data = try JSONSerialization.data(withJSONObject:["facts":fields,"rows":rows] as ObjectMap)
    let text = String(decoding:data,as:UTF8.self)
    for forbidden in ["fixture-private","example.invalid","secret-header","https://","\\.gemini","/private/",home.path] {
      XCTAssertFalse(text.contains(forbidden),forbidden)
    }
    return rows
  }

  func testClaudeReadsOnlyExplicitUserPolicyAndKeepsRulesDistinct() throws {
    try FleetFixtures.isolated {
      let fields = try read("claude",#"""
        {
          "permissions": {
            "defaultMode": "acceptEdits", "disableBypassPermissionsMode": "disable", "disableAutoMode": "disable",
            "allow": ["Read(/private/fixture-private)","Edit","Bash(fixture-private *)","WebFetch(domain:example.invalid)","mcp__fixture-private__tool","custom-fixture-private"],
            "ask": ["Bash","PowerShell","Write","Read"], "deny": ["Bash(fixture-private)","Read(.fixture-private)"],
            "additionalDirectories": ["/private/fixture-private"], "denyInsteadOfPrompting": true,
            "blockReadsOutsideWorkingDirectories": true, "blockWritesOutsideWorkingDirectories": false
          },
          "sandbox": {
            "enabled": true, "failIfUnavailable": true, "autoAllowBashIfSandboxed": false,
            "allowUnsandboxedCommands": false, "excludedCommands": ["fixture-private"],
            "network":{"allowedDomains":["fixture-private.example.invalid"]},
            "filesystem":{"allowWrite":["/private/fixture-private"]}
          },
          "hooks":{"PreToolUse":[{"matcher":"fixture-private","hooks":[
            {"type":"command","command":"fixture-private"},
            {"type":"http","url":"https://example.invalid","headers":{"secret-header":"fixture-private"}}
          ]}]},
          "enableAllProjectMcpServers": true, "disableAllHooks": true,
          "cleanupPeriodDays": 45, "autoMemoryEnabled": false,
          "env": {
            "IGNORED_TOKEN": "fixture-private", "DISABLE_TELEMETRY":"0", "CLAUDE_CODE_ENABLE_TELEMETRY":"1",
            "OTEL_LOG_USER_PROMPTS":"1","OTEL_LOG_ASSISTANT_RESPONSES":"0","OTEL_LOG_TOOL_CONTENT":"1",
            "OTEL_LOG_RAW_API_BODIES":"1","OTEL_EXPORTER_OTLP_ENDPOINT":"https://example.invalid"
          }
        }
        """#)
      XCTAssertEqual(fields["status"],"configured")
      XCTAssertEqual(fields["mode"],"edits")
      XCTAssertEqual(fields["shell"],"allow+ask+deny")
      XCTAssertEqual(fields["read"],"allow+ask+deny")
      XCTAssertEqual(fields["edit"],"allow+ask")
      XCTAssertEqual(fields["outsideReads"],"on")
      XCTAssertEqual(fields["outsideWrites"],"off")
      XCTAssertEqual(fields["sandboxFallback"],"off")
      XCTAssertEqual(fields["sandboxNetwork"],"listed")
      XCTAssertEqual(fields["integrations"],"auto")
      XCTAssertEqual(fields["hooks"],"connected")
      XCTAssertEqual(fields["hookSwitch"],"off")
      XCTAssertEqual(fields["retention"],"quarter")
      XCTAssertEqual(fields["memory"],"off")
      XCTAssertEqual(fields["usageStats"],"off")
      XCTAssertEqual(fields["telemetry"],"on")
      XCTAssertEqual(fields["promptLogging"],"on")
      XCTAssertEqual(fields["replyLogging"],"off")
      XCTAssertEqual(fields["toolLogging"],"on")
      XCTAssertEqual(fields["bodyLogging"],"on")
      let rows = try verify("claude",fields)
      XCTAssertTrue(rows.contains { $0["title"] as? String == "Configured hooks" && $0["state"] as? String == "info" })
      XCTAssertTrue(rows.contains { $0["title"] as? String == "Shell commands" && $0["state"] as? String == "review" })
      XCTAssertEqual(fields.count,32)
    }
  }

  func testGeminiUserToolRulesAndPrivacySignalsExcludeNamesAndContent() throws {
    try FleetFixtures.isolated {
      let fields = try read("gemini",#"""
        {
          "general":{"defaultApprovalMode":"auto_edit","sessionRetention":{"enabled":false,"maxAge":"2w"}},
          "tools":{
            "core":["read_file","write_file"],"allowed":["run_shell_command(fixture-private)","replace"],
            "confirmationRequired":["run_shell_command","web_fetch"],"exclude":["read_file","write_file"],
            "sandbox":"/private/fixture-private","sandboxAllowedPaths":["/private/fixture-private"],"sandboxNetworkAccess":true
          },
          "security":{"disableYoloMode":true,"toolSandboxing":true,"disableAlwaysAllow":true,
                      "folderTrust":{"enabled":false},"auth":{"ignored":"fixture-private"}},
          "context":{"includeDirectories":["/private/fixture-private"]},
          "mcpServers":{"fixture-private":{"trust":true,"command":"fixture-private","headers":{"secret-header":"fixture-private"}}},
          "hooks":{"BeforeTool":[{"hooks":[{"type":"command","command":"fixture-private"}]}]},"hooksConfig":{"enabled":true},
          "privacy":{"usageStatisticsEnabled":false},
          "telemetry":{"enabled":false,"logPrompts":true,"traces":true,"target":"gcp","useCollector":true,
                       "otlpHeaders":{"secret-header":"fixture-private"},"otlpEndpoint":"https://example.invalid"}
        }
        """#)
      XCTAssertEqual(fields["mode"],"edits")
      XCTAssertEqual(fields["read"],"deny")
      XCTAssertEqual(fields["edit"],"allow+deny")
      XCTAssertEqual(fields["shell"],"allow+ask")
      XCTAssertEqual(fields["web"],"ask")
      XCTAssertEqual(fields["toolFilter"],"listed")
      XCTAssertEqual(fields["bypass"],"on")
      XCTAssertEqual(fields["toolSandbox"],"on")
      XCTAssertEqual(fields["folderTrust"],"off")
      XCTAssertEqual(fields["sandbox"],"custom")
      XCTAssertEqual(fields["sandboxNetwork"],"on")
      XCTAssertEqual(fields["integrations"],"trusted")
      XCTAssertEqual(fields["hooks"],"command")
      XCTAssertEqual(fields["hookSwitch"],"on")
      XCTAssertEqual(fields["usageStats"],"off")
      XCTAssertEqual(fields["telemetry"],"off")
      XCTAssertEqual(fields["collector"],"on")
      XCTAssertEqual(fields["target"],"gcp")
      XCTAssertEqual(fields["cleanup"],"off")
      XCTAssertEqual(fields["retention"],"month")
      let rows = try verify("gemini",fields)
      XCTAssertTrue(rows.contains { $0["title"] as? String == "Web tools" && $0["state"] as? String == "ask" })
      XCTAssertTrue(rows.contains { $0["title"] as? String == "Prompt text in logs" && $0["state"] as? String == "info" })
    }
  }

  func testMissingUnsupportedAndInvalidEvidenceNeverReportAccess() throws {
    try FleetFixtures.isolated {
      let missing = Reader.capture(home:home)
      XCTAssertEqual(missing,["claude":["status":"missing"],"gemini":["status":"missing"]])
      for (id,row) in missing { XCTAssertEqual(try verify(id,row).first?["state"] as? String,"unknown") }
      let irrelevant = #"{"env":{"PRIVATE":"fixture-private"},"unrecognized":{"defaultMode":"bypassPermissions"}}"#
      let empty = try read("claude",irrelevant)
      XCTAssertEqual(empty,["status":"empty"])
      XCTAssertEqual(try verify("claude",empty).first?["state"] as? String,"unknown")
      let unknown = try read("gemini",#"{"general":{"defaultApprovalMode":"yolo"}}"#)
      XCTAssertNil(unknown["mode"])
      let mixed = try read("gemini",#"{"general":{"defaultApprovalMode":"future"},"telemetry":{"enabled":true}}"#)
      XCTAssertEqual(mixed,["status":"configured","telemetry":"on"])
      let blocked = try read("claude",#"{"disableAutoMode":"disable","permissions":{"defaultMode":"auto"}}"#)
      let blockedRows = try verify("claude",blocked)
      XCTAssertEqual(blockedRows.first?["state"] as? String,"limited")
      for raw in ["","[]","not JSON",#"{"permissions":{"allow":"Read"}}"#,
                  #"{"sandbox":{"enabled":1}}"#,#"{"permissions":{"additionalDirectories":[123]}}"#] {
        XCTAssertEqual(try read("claude",raw),["status":"unavailable"])
      }
      XCTAssertEqual(try read("gemini",#"{"tools":{"allowed":[false]}}"#),["status":"unavailable"])
      XCTAssertTrue(try read("gemini",#"{"tools":{"sandbox":false}}"#)["sandbox"] == "off")
      XCTAssertEqual(try read("claude",#"{"permissions":{"defaultMode":"dontAsk"}}"#)["mode"],"deny")
      XCTAssertEqual(try read("claude",#"{"permissions":{"defaultMode":"bypassPermissions"}}"#)["mode"],"bypass")
      XCTAssertEqual(try read("claude",#"{"env":{"OTEL_LOG_USER_PROMPTS":"fixture-private"}}"#),["status":"empty"])
      XCTAssertEqual(try read("gemini",#"{"telemetry":{"target":"fixture-private"}}"#),["status":"empty"])
    }
  }

  func testControllerRejectsForeignKeysUntrustedValuesAndContradictoryStatus() throws {
    for (id,facts) in [
      ("other",["status":"missing"]),("claude",[:]),("claude",["status":"configured"]),
      ("claude",["status":"missing","mode":"bypass"]),("gemini",["status":"configured","mode":"bypass"]),
      ("claude",["status":"configured","sandbox":"custom"]),("claude",["status":"configured","target":"gcp"]),
      ("gemini",["status":"configured","hooks":"connected"]),("claude",["status":"configured","unknown":"off"]),
      ("claude",["status":"configured","shell":"fixture-private"]),("gemini",["status":"configured","folderTrust":"true"]),
      ("gemini",["status":"configured","retention":"90"]),("claude",["status":"configured","usageStats":"on"])
    ] {
      XCTAssertFalse(Reader.allowed(id,facts))
      XCTAssertTrue(Reader.rows(id,facts).isEmpty)
    }
  }

  func testGrokIsOptionalAndUsesOnlyDocumentedUserFlags() throws {
    try FleetFixtures.isolated {
      XCTAssertNil(Reader.capture(home:home)["grok"])
      let fields = try read("grok",#"""
        default_auto_mode = false
        [ui]
        permission_mode = "always-approve"
        remember_tool_approvals = true
        [sandbox]
        profile = "read-only"
        auto_allow_bash = false
        [permission]
        allow = ["Bash(fixture-private)"]
        deny = ["Read(/private/fixture-private)"]
        rules = [
          { action = "ask", tool = "bash" },
          { action = "allow", tool = "edit", pattern = "fixture-private" },
          { action = "deny", tool = "bash", pattern = "fixture-private" }
        ]
        [mcp_servers.fixture-private]
        command = "fixture-private"
        [features]
        telemetry = "session_metrics"
        remember_mode = true
        [telemetry]
        otel_enabled = true
        otel_logs_exporter = "otlp"
        otel_metrics_exporter = "none"
        otel_log_user_prompts = false
        otel_log_assistant_responses = true
        otel_log_tool_details = true
        otel_log_tool_content = false
        otel_endpoint = "https://example.invalid"
        [compat.claude]
        hooks = true
        [hooks]
        PreToolUse = [{matcher="fixture-private",hooks=[{type="command",command="fixture-private"}]}]
        """#)
      XCTAssertEqual(fields["status"],"configured")
      XCTAssertEqual(fields["mode"],"bypass")
      XCTAssertEqual(fields["remember"],"on")
      XCTAssertEqual(fields["defaultAuto"],"off")
      XCTAssertEqual(fields["sandbox"],"read-only")
      XCTAssertEqual(fields["sandboxAuto"],"off")
      XCTAssertEqual(fields["compactRules"],"allow+deny")
      XCTAssertEqual(fields["shell"],"ask+deny")
      XCTAssertEqual(fields["edit"],"allow")
      XCTAssertEqual(fields["integrations"],"listed")
      XCTAssertEqual(fields["hooks"],"command")
      XCTAssertEqual(fields["hookDiscovery"],"on")
      XCTAssertEqual(fields["usageStats"],"session")
      XCTAssertEqual(fields["promptLogging"],"off")
      XCTAssertEqual(fields["toolContent"],"off")
      XCTAssertEqual(fields["logsExporter"],"otlp")
      XCTAssertEqual(fields["metricsExporter"],"none")
      _ = try verify("grok",fields)
      let separate = try read("grok","[[permission.rules]]\naction='deny'\ntool='read'\n")
      XCTAssertEqual(separate,["status":"configured","read":"deny"])
      let invalid = try read("grok","[ui]\npermission_mode='auto'\npermission_mode='ask'")
      XCTAssertEqual(invalid,["status":"unavailable"])
      let ignored = try read("grok","[project.ui]\npermission_mode='always-approve'\n")
      XCTAssertEqual(ignored,["status":"empty"])
      XCTAssertFalse(Reader.allowed("grok",["status":"configured","usageStats":"fixture-private"]))
      XCTAssertFalse(Reader.allowed("grok",["status":"configured","mode":"edits"]))
      XCTAssertFalse(Reader.allowed("grok",["status":"missing"]))
    }
  }

  func testAmbiguousOrExcessivelyNestedJSONCannotImplyPermission() throws {
    try FleetFixtures.isolated {
      for raw in [
        #"{"permissions":{"defaultMode":"plan","defaultMode":"acceptEdits"}}"#,
        #"{"permissions":{"defaultMode":"plan"},"\u0070ermissions":{"defaultMode":"acceptEdits"}}"#,
        #"{"sandbox":{"enabled":true,}}"#,
        #"{"permissions":{"allow":["Bash",]}}"#,
        #"{"sandbox":{"enabled":true},"unknown":"# + String(repeating:"[",count:50) +
          String(repeating:"]",count:50) + "}"
      ] {
        XCTAssertEqual(try read("claude",raw),["status":"unavailable"])
      }
      let valid = try read("claude",#"{"text":"\"{,]},\"","sandbox":{"enabled":true},"unrelated":{"enabled":false}}"#)
      XCTAssertEqual(valid,["status":"configured","sandbox":"on"])
    }
  }

  func testOnlyFixedFilesAndBoundedContentAreAccepted() throws {
    try FleetFixtures.isolated {
      XCTAssertThrowsError(try Reader.read("../private",home:home))
      XCTAssertThrowsError(try Reader.read("codex",home:URL(string:"https://example.invalid")!))
      XCTAssertNil(try Reader.read("codex",home:home))
      let toml = Data("approval_policy = 'on-request'".utf8)
      try write("codex",toml)
      XCTAssertEqual(try Reader.read("codex",home:home),toml)
      try write("claude",Data(repeating:65,count:256*1024+1))
      XCTAssertThrowsError(try Reader.read("claude",home:home))
      XCTAssertEqual(Reader.capture(home:home)["claude"],["status":"unavailable"])
      let root = home.appendingPathComponent(".gemini",isDirectory:true)
      try fm.createDirectory(at:root,withIntermediateDirectories:true)
      try Data(#"{"tools":{"sandbox":true}}"#.utf8).write(to:root.appendingPathComponent("settings.local.json"))
      XCTAssertEqual(Reader.capture(home:home)["gemini"],["status":"missing"])
      let wrong = root.appendingPathComponent("settings.json",isDirectory:true)
      try fm.createDirectory(at:wrong,withIntermediateDirectories:true)
      XCTAssertThrowsError(try Reader.read("gemini",home:home))
    }
  }

  #if !os(Windows)
  func testRejectsRedirectedHomeDirectoryAndFilesEvenInsideTheSameProfile() throws {
    try FleetFixtures.isolated {
      let other = home.appendingPathComponent("synthetic",isDirectory:true)
      try fm.createDirectory(at:other,withIntermediateDirectories:true)
      let file = other.appendingPathComponent("settings.json")
      try Data(#"{"permissions":{"defaultMode":"bypassPermissions"}}"#.utf8).write(to:file)
      try fm.createSymbolicLink(at:home.appendingPathComponent(".claude"),withDestinationURL:other)
      let gemini = home.appendingPathComponent(".gemini",isDirectory:true)
      try fm.createDirectory(at:gemini,withIntermediateDirectories:true)
      let linked = gemini.appendingPathComponent("settings.json")
      try fm.createSymbolicLink(at:linked,withDestinationURL:file)
      XCTAssertThrowsError(try Reader.read("claude",home:home))
      XCTAssertThrowsError(try Reader.read("gemini",home:home))
      try fm.removeItem(at:linked)
      try fm.linkItem(at:file,to:linked)
      XCTAssertThrowsError(try Reader.read("gemini",home:home))
      let alias = home.appendingPathComponent("redirect",isDirectory:true)
      try fm.createSymbolicLink(at:alias,withDestinationURL:home)
      XCTAssertThrowsError(try Reader.read("codex",home:alias))
      XCTAssertThrowsError(try Reader.read("codex",home:alias.appendingPathComponent("synthetic")))
    }
  }
  #endif
}
