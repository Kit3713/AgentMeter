import Foundation
import XCTest
@testable import AgentMeterEngine

final class MCPPackagePrivacyTests:XCTestCase {
  typealias Row = ObjectMap
  let now = 1_800_000_000
  let key = MCPPackageReference.key

  func write(_ name:String,_ value:String) throws {
    let path = home.appendingPathComponent(name)
    try fm.createDirectory(at:path.deletingLastPathComponent(),withIntermediateDirectories:true)
    try Data(value.utf8).write(to:path)
  }

  func testCodexOnlyChecksSimpleEnabledRunnerPrefixes() throws {
    func project(_ row:String) throws -> String? {
      let data = Data(("[mcp_servers.fixture]\n"+row).utf8)
      return try CodexPrivacy.project(data)[key]
    }
    XCTAssertEqual(try project("args = ['-y','@demo/tool@latest','private-input']\ncommand='npx'"),"floating")
    XCTAssertEqual(try project("command='npx.cmd'\nargs=['--yes','demo@^2.0.0']"),"floating")
    XCTAssertEqual(try project("command='npx'\nargs=['demo']"),"floating")
    XCTAssertEqual(try project("command='npx'\nargs=['@demo/tool@1.2.3','other@latest']"),"exact")
    XCTAssertEqual(try project("command='uvx'\nargs=['--from','demo==2.1','other']"),"exact")
    XCTAssertEqual(try project("command='uvx.exe'\nargs=['demo@latest']"),"floating")
    XCTAssertEqual(try project("command='uvx'\nargs=['demo@2.1.4']"),"exact")
    XCTAssertEqual(try project("command='npx'\nargs=['https://example.invalid']"),"unknown")
    XCTAssertEqual(try project("command='npx'\nargs=['--arbitrary','demo@latest']"),"unknown")
    XCTAssertEqual(try project("command='npx'\nargs=['"+String(repeating:"a",count:257)+"']"),"unknown")
    XCTAssertEqual(try project("command='npx'"),"unknown")
    XCTAssertNil(try project("command='npx'\nargs=['demo']\nenabled=false"))
    XCTAssertNil(try project("command='npx'\nargs=['demo']\nurl='https://example.invalid'"))
    XCTAssertNil(try project("command='sh'\nargs=['-c','npx demo']"))
    XCTAssertNil(try project("env.command='npx'\nenv.args=['demo']"))
    XCTAssertNil(try project("command='custom'\nargs=['npx','demo']"))
    XCTAssertThrowsError(try CodexPrivacy.project(Data((0...128).map {
      "[mcp_servers.tool\($0)]\ncommand='npx'\nargs=['demo']"
    }.joined(separator:"\n").utf8)))
    XCTAssertEqual(try project("command='npx'\nargs=['demo@2.0.1']\n[mcp_servers.other]\ncommand='uvx'\nargs=['other']"),"floating")
    XCTAssertFalse(CodexPrivacy.allowed(["status":"configured","mcp":"disabled",key:"floating"]))
    XCTAssertFalse(CodexPrivacy.allowed(["status":"configured","mcp":"configured",key:"private"]))
    XCTAssertFalse(AIClientPreferences.allowed("claude",["status":"missing",key:"private-name"]))
    XCTAssertFalse(AIClientPreferences.allowed("claude",["status":"missing",key:"floating","mode":"bypass"]))
    XCTAssertFalse(AIClientPreferences.allowed("gemini",["status":"configured",key:"floating"]))
  }

  func testClaudeUserScopeIsIndependentAndNeverIncludesProjectOrAccountData() throws {
    try StorageDevices.$offline.withValue(true) {
      try FleetFixtures.isolated {
        let profile = #"""
        {
          "oauthAccount":{"emailAddress":"private-user@example.invalid"},
          "customApiKeyResponses":{"approved":["private-value"]},
          "projects":{"/private-project":{"mcpServers":{"nested":{"command":"npx","args":["private-nested@latest"]}}}},
          "mcpServers":{
            "private-launch":{"type":"stdio","command":"npx","args":["-y","@private-scope/demo@latest","private-token"],
                              "env":{"PRIVATE":"private-secret"}},
            "other":{"type":"http","url":"https://private-host.invalid","headers":{"secret":"private-header"}}
          }
        }
        """#
        try write(".claude.json",profile)
        let fields = try XCTUnwrap(AIClientPreferences.capture(home:home)["claude"])
        XCTAssertEqual(fields,["status":"missing",key:"floating"])
        let report = try EngineRouter.query(["doctor","--privacy","--json"],now:now)
        let privacy = try XCTUnwrap(report["privacy"] as? Row)
        let apps = try XCTUnwrap(privacy["apps"] as? [Row])
        let claude = try XCTUnwrap(apps.first { $0["id"] as? String == "claude" })
        XCTAssertEqual(claude["state"] as? String,"review")
        let sections = try XCTUnwrap(claude["sections"] as? [Row])
        let settings = try XCTUnwrap(sections.first?["rows"] as? [Row])
        XCTAssertTrue(settings.contains { $0["value"] as? String == "Unpinned reference" && $0["state"] as? String == "review" })
        let text = String(decoding:try JSONSerialization.data(withJSONObject:[fields,report]),as:UTF8.self)
        for hidden in ["private-user","private-value","private-project","private-nested","private-launch",
                       "private-scope","private-token","private-secret","private-host","private-header",home.path] {
          XCTAssertFalse(text.contains(hidden),hidden)
        }
        try write(".claude/settings.json",#"{"enableAllProjectMcpServers":false}"#)
        try write(".claude.json",profile.replacingOccurrences(of:"demo@latest",with:"demo@1.2.3"))
        // The project entry remains unpinned, but it is outside user scope.
        XCTAssertEqual(AIClientPreferences.capture(home:home)["claude"],
                       ["status":"configured","integrations":"ask",key:"exact"])
      }
    }
  }

  func testClaudeMCPUnavailableScopesAndUnsafeFilesPreserveOtherChecks() throws {
    try FleetFixtures.isolated {
      let reference = #"{"mcpServers":{"demo":{"command":"uvx","args":["example@latest"]}}}"#
      let url = home.appendingPathComponent(".claude.json")
      try write(".claude/settings.json",#"{"permissions":{"defaultMode":"bypassPermissions"}}"#)
      func check(_ label:String) {
        XCTAssertEqual(AIClientPreferences.capture(home:home)["claude"],
                       ["status":"configured","mode":"bypass"],label)
      }
      check("Missing")
      for (label,content) in [
        ("Project only",#"{"projects":{"sample":{"mcpServers":{"a":{"command":"npx","args":["tool"]}}}}}"#),
        ("Other root",#"{"preferences":{"mcpServers":{"a":{"command":"npx","args":["tool"]}}}}"#),
        ("Disabled",#"{"mcpServers":{"a":{"command":"uvx","args":["tool"],"disabled":true}}}"#),
        ("Remote type",#"{"mcpServers":{"a":{"type":"http","command":"npx","args":["tool"]}}}"#),
        ("Remote URL",#"{"mcpServers":{"a":{"url":"https://example.invalid","command":"npx","args":["tool"]}}}"#),
        ("Unknown command",#"{"mcpServers":{"a":{"command":"sh","args":["-c","npx tool"]}}}"#),
        ("Duplicate keys",#"{"mcpServers":{},"mcp\u0053ervers":{"a":{"command":"npx","args":["tool"]}}}"#),
        ("Malformed",String(reference.dropLast())),
        ("Oversize",reference + String(repeating:" ",count:256*1024)),
        ("Too many",#"{"mcpServers":{"# + (0...128).map { #""s\#($0)":{"command":"npx","args":["tool"]}"# }.joined(separator:",") + "}}")
      ] {
        try write(".claude.json",content)
        check(label)
      }
      try fm.removeItem(at:url)
      try fm.createDirectory(at:url,withIntermediateDirectories:true)
      check("Non-regular file")
      try fm.removeItem(at:url)
      #if !os(Windows)
      let target = home.appendingPathComponent("isolated-fixture")
      try write("isolated-fixture",reference)
      try fm.createSymbolicLink(at:url,withDestinationURL:target)
      check("Symlink")
      try fm.removeItem(at:url)
      try fm.linkItem(at:target,to:url)
      check("Hard link")
      try fm.removeItem(at:url)
      if geteuid() != 0 {
        try write(".claude.json",reference)
        try fm.setAttributes([.posixPermissions:0],ofItemAtPath:url.path)
        check("Permission denied")
      }
      #endif
    }
  }

  func testLocalReviewAndRedactionAcrossPlatforms() throws {
    try FleetFixtures.isolated {
      try write(".gemini/settings.json",#"""
        {"mcpServers":{"private-name":{"command":"npx","args":["--yes","@private-scope/demo@next","private-token"],
          "headers":{"Authorization":"private-token"}},"other":{"command":"uvx","args":["demo@1.0.0"]}}}
        """#)
      try write(".grok/config.toml","[mcp_servers.private_id]\nargs=['--from','private-tool==1.2.3','private-run']\ncommand='uvx'")
      try write(".codex/config.toml","[mcp_servers.private_id]\ncommand='npx'\nargs=['@private-scope/demo@latest']")
      var evidence = AIPrivacyEvidence()
      evidence.settings = AIClientPreferences.capture(home:home)
      evidence.settings["codex"] = CodexPrivacy.capture(home:home)
      XCTAssertEqual(evidence.settings["gemini"]?[key],"floating")
      XCTAssertEqual(evidence.settings["grok"]?[key],"exact")
      XCTAssertEqual(evidence.settings["codex"]?[key],"floating")
      for platform in ["Linux","Windows","macOS"] {
        XCTAssertTrue(evidence.valid(platform:platform,now:now))
        let doc = AIPrivacyReport(evidence:evidence,platform:platform,scope:"local",asOf:now,
                                  now:now,historical:false,detailed:true,tools:[:]).json
        let apps = try XCTUnwrap(doc["apps"] as? [Row])
        for id in ["codex","gemini","grok"] {
          let app = try XCTUnwrap(apps.first { $0["id"] as? String == id })
          let sections = try XCTUnwrap(app["sections"] as? [Row])
          let rows = try XCTUnwrap(sections.first?["rows"] as? [Row])
          let package = try XCTUnwrap(rows.first { $0["title"] as? String == "MCP package versions" })
          XCTAssertEqual(package["state"] as? String,id == "grok" ? "info":"review")
        }
        let raw = String(decoding:try JSONSerialization.data(withJSONObject:[doc,evidence.json]),as:UTF8.self)
        for sentinel in ["private-name","private_id","private-token","private-scope","private-tool","private-run","1.2.3"] {
          XCTAssertFalse(raw.contains(sentinel),sentinel)
        }
      }
    }
  }

  func testPrivacyGrantUsesCompatibleEnvelopeAndExpires() throws {
    try StorageDevices.$offline.withValue(true) {
      try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
        try FleetDetailFixture.matchReporterPlatform(target,now:now)
        let live = try FleetControlCommand.Options(["inspect","studio","doctor","--source","live"])
        try EngineContext.$active.withValue(reporter) {
          try write(".codex/config.toml","sandbox_mode='workspace-write'\n[sandbox_workspace_write]\nwritable_roots=['private-path/.ssh']\n[mcp_servers.private_id]\ncommand='npx'\nargs=['private-tool@latest']")
          try write(".claude.json",#"{"mcpServers":{"private-id":{"command":"uvx","args":["private-name@latest"]}}}"#)
          _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights",
                                           "--hours","1","--apply"],now:now)
        }
        XCTAssertNil(try FleetTools.inspect(live,now:now+1,includePrivacy:true,transport:send)["aiPrivacy"])
        try EngineContext.$active.withValue(reporter) {
          _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights,ai-privacy",
                                           "--hours","1","--apply"],now:now+1)
        }
        let response = try FleetTools.inspect(live,now:now+2,includePrivacy:true,transport:send)
        let facts = try XCTUnwrap(AIPrivacyEvidence.checked(response["aiPrivacy"],platform:FleetInspection.platformName,now:now+2))
        XCTAssertEqual(facts.settings["codex"]?[key],"floating")
        XCTAssertEqual(facts.settings["claude"],["status":"missing",key:"floating"])
        let binding = try FleetTools.Binding("studio",expected:target)
        var receipt = try FleetToolCache.read(binding,query:FleetToolQuery(name:.doctor),now:now+3)
        XCTAssertEqual(receipt.mcpPackages,["codex":"floating","claude":"floating"])
        XCTAssertEqual(receipt.ruleTargets,["codex":"credentials"])
        XCTAssertEqual(facts.settings["codex"]?[PrivacyRuleTargets.key],"credentials")
        var legacyRequest = FleetRequest(kind:.inspect,id:FleetID.make(),actor:actor,target:target,
          at:now+2,tool:FleetToolQuery(name:.doctor),inspectionFormat:.expanded,aiPrivacy:true)
        XCTAssertTrue(legacyRequest.valid)
        XCTAssertFalse(receipt.matches(legacyRequest,at:now+2,now:now+2))
        legacyRequest.reviewCategories = true
        XCTAssertTrue(receipt.matches(legacyRequest,at:now+2,now:now+2))
        legacyRequest.aiPrivacy = nil
        XCTAssertFalse(legacyRequest.valid)
        var malformed = receipt
        malformed.ruleTargets = ["codex":"unexpected"]
        XCTAssertThrowsError(try malformed.result(binding:binding,source:"cached",now:now+3,includePrivacy:true))
        let raw = String(decoding:receipt.data,as:UTF8.self)
        XCTAssertFalse(raw.contains(PrivacyRuleTargets.key))
        XCTAssertFalse(raw.contains("private-path"))
        XCTAssertFalse(raw.contains(key))
        XCTAssertFalse(raw.contains("private-tool"))
        XCTAssertFalse(raw.contains("private_id"))
        XCTAssertFalse(raw.contains("private-name"))
        XCTAssertFalse(raw.contains("private-id"))
        let baseline = try receipt.result(binding:binding,source:"cached",now:now+3)
        XCTAssertNil(baseline["aiPrivacy"])
        XCTAssertNil(baseline[key])
        let stale = try receipt.result(binding:binding,source:"cached",now:now+180,includePrivacy:true)
        XCTAssertEqual((stale["fleet"] as? Row)?["stale"] as? Bool,true)
        XCTAssertThrowsError(try receipt.result(binding:binding,source:"cached",now:now+902,includePrivacy:true))
        receipt.mcpPackages = nil
        receipt.ruleTargets = nil
        let old = try receipt.result(binding:binding,source:"cached",now:now+4,includePrivacy:true)
        let legacy = try XCTUnwrap(AIPrivacyEvidence.checked(old["aiPrivacy"],platform:FleetInspection.platformName,now:now+2))
        XCTAssertNil(legacy.settings["codex"]?[key])
        XCTAssertEqual(legacy.settings["codex"]?["mcp"],"configured")
        XCTAssertEqual(legacy.settings["claude"],["status":"missing"])
        for bad in [["codex":"private-name"],["claude":"private-name"],["gemini":"floating"]] {
          receipt.mcpPackages = bad
          XCTAssertThrowsError(try receipt.result(binding:binding,source:"cached",now:now+4,includePrivacy:true))
        }
        try EngineContext.$active.withValue(reporter) {
          _ = try FleetControlCommand.run(["deny",actor,"--apply"],now:now+5)
        }
        XCTAssertThrowsError(try FleetTools.inspect(live,now:now+6,includePrivacy:true,transport:send))
        let cached = try FleetControlCommand.Options(["inspect","studio","doctor","--source","cached"])
        XCTAssertThrowsError(try FleetTools.inspect(cached,now:now+7,includePrivacy:true))
      }
    }
  }
}
