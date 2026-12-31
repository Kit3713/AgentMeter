import Foundation
import XCTest
@testable import AgentMeterEngine

/// Invented settings only. No installed client, real user profile, history,
/// hooks, named overlays, linked projects or network operations are used.
final class CodexPrivacyTests:XCTestCase {
  typealias Fields = CodexPrivacy.Fields

  private func read(_ source:String) throws -> Fields {
    let fields = try CodexPrivacy.project(Data(source.utf8))
    XCTAssertTrue(CodexPrivacy.allowed(fields))
    let rows = CodexPrivacy.rows(fields)
    XCTAssertFalse(rows.isEmpty)
    for row in rows {
      XCTAssertEqual(Set(row.keys),["title","value","note","state"])
      XCTAssertTrue(["review","ask","limited","info","unknown"].contains(row["state"] as? String ?? ""))
      XCTAssertTrue(row.values.allSatisfy { ($0 as? String)?.isEmpty == false })
    }
    let data = try JSONSerialization.data(withJSONObject:["fields":fields,"rows":rows])
    let json = String(decoding:data,as:UTF8.self)
    for secret in ["private-example","sentinel","example.invalid","tool-name","profile-name","token-value","secret-header"] {
      XCTAssertFalse(json.contains(secret),secret)
    }
    return fields
  }

  func testExplicitLegacyControlsKeepApprovalsNetworkAndSearchSeparate() throws {
    let selected = try read(#"""
      model = "private-example"
      approval_policy = "on-request"
      approvals_reviewer = "auto_review"
      sandbox_mode = 'workspace-write'
      web_search = "cached"
      [sandbox_workspace_write]
      network_access = true # the agent's search setting above is independent
      writable_roots = [
        "/private-example/folder#1",
        'C:\private-example\test',
      ]
      [projects."/private-example"]
      trust_level = "trusted"
      """#)
    XCTAssertEqual(selected,["status":"configured","approval":"on-request","reviewer":"auto_review",
                             "mode":"workspace-write","basis":"sandbox","web":"cached",
                             "sandboxNetwork":"enabled","extraDirectories":"configured"])
    XCTAssertEqual(try read("approval_policy = 'never'"),["status":"configured","approval":"never"])
    XCTAssertEqual(try read("approval_policy='untrusted'")["approval"],"legacy")
    XCTAssertEqual(try read("approval_policy='on-failure'")["approval"],"legacy")
    let ignored = try read("""
      sandbox_mode = "read-only"
      [sandbox_workspace_write]
      network_access = true
      writable_roots = ["/private-example"]
      """)
    XCTAssertEqual(ignored,["status":"configured","mode":"read-only","basis":"sandbox"])
    XCTAssertEqual(try read("sandbox_mode = 'danger-full-access'")["mode"],"danger-full-access")
    XCTAssertEqual(try read("web_search='private-example'")["web"],"unknown")
  }

  func testProfileSummaryExcludesUnselectedNamesDomainsAndPaths() throws {
    let saved = try read("""
      default_permissions = "profile-name"
      web_search = "indexed"
      [features]
      network_proxy = true
      [permissions.unselected.filesystem]
      ":root" = "write"
      [permissions.unselected.network]
      enabled = false
      [permissions.profile-name]
      extends = ":workspace"
      description = "private-example"
      [permissions.profile-name.workspace_roots]
      "~/private-example" = true
      [permissions.profile-name.filesystem]
      ":root" = "read"
      "/private-example" = "write"
      [permissions.profile-name.filesystem.":workspace_roots"]
      "." = "write"
      "**/*.sentinel" = "deny"
      [permissions.profile-name.network]
      enabled = true
      [permissions.profile-name.network.domains]
      "example.invalid" = "allow"
      """)
    XCTAssertEqual(saved,["status":"configured","mode":"custom","basis":"named","base":"workspace",
                          "web":"indexed","proxy":"enabled","root":"read","workspace":"write","pathRules":"mixed",
                          "denials":"present","pathWrites":"present","extraDirectories":"configured","sandboxNetwork":"enabled","domains":"configured"])
    let proxy = try XCTUnwrap(CodexPrivacy.rows(saved).first { $0["title"] as? String == "Command network proxy" })
    XCTAssertEqual(proxy["state"] as? String,"unknown")
    XCTAssertEqual(proxy["value"] as? String,"Domain rules saved · Proxy On")
    for (profile,mode) in [(":workspace","workspace-write"),(":read-only","read-only"),
                           (":danger-full-access","danger-full-access")] {
      let result = try read("default_permissions='\(profile)'")
      XCTAssertEqual(result,["status":"configured","basis":"builtin","mode":mode])
    }
    let unresolved = try read("default_permissions='profile-name'")
    XCTAssertEqual(unresolved,["status":"configured","mode":"unknown","basis":"unknown"])
    let mixed = try read("sandbox_mode='workspace-write'\ndefault_permissions=':read-only'")
    XCTAssertEqual(mixed,["status":"configured","mode":"mixed","basis":"mixed"])
    let older = try read("[profiles.profile-name]\nsandbox_mode='danger-full-access'")
    XCTAssertEqual(older,["status":"configured","legacyProfile":"present"])
  }

  func testHistoryTelemetryAndIntegrationsExposeOnlyCoarseFlags() throws {
    let fields = try read("""
      approval_policy = { granular = { sandbox_approval = true, rules = false, request_permissions = false } }
      history.persistence = "none"
      history.max_bytes = 1_048_576
      analytics.enabled = false
      feedback.enabled = true
      features.apps = true
      features.hooks = false
      [mcp_servers.tool-name]
      command = "/private-example/bin"
      args = ["token-value"]
      [mcp_servers.tool-name.env]
      SECRET = "token-value"
      [plugins."private-example@sentinel"]
      enabled = false
      [otel]
      exporter = { otlp-http = { endpoint = "https://example.invalid", headers = { "secret-header" = "token-value" } } }
      trace_exporter = "none"
      metrics_exporter = "statsig"
      log_user_prompt = true
      log_agent_responses = true
      log_guardian_assessments = false
      headers_helper = "private-example"
      """)
    XCTAssertEqual(fields,["status":"configured","approval":"granular","history":"none","historyLimit":"configured",
                           "analytics":"disabled","feedback":"enabled","apps":"enabled","hooks":"disabled",
                           "mcp":"configured","plugins":"disabled","events":"configured","traces":"none",
                           "metrics":"statsig","prompts":"enabled","responses":"enabled","reviews":"disabled"])
    let off = try read("""
      [mcp_servers.tool-name]
      url = "https://example.invalid"
      enabled = false
      [otel.metrics_exporter.otlp-grpc]
      endpoint = "https://example.invalid"
      """)
    XCTAssertEqual(off,["status":"configured","mcp":"disabled","metrics":"configured"])
    let analytics = try read("analytics.enabled=false")
    XCTAssertEqual(analytics,["status":"configured","analytics":"disabled"])
    XCTAssertNil(analytics["metrics"])
    XCTAssertEqual(try read("history.persistence = 'save-all'")["history"],"save-all")
  }

  func testUnrelatedTablesCommentsAndMultilineValuesCannotSupplyPolicy() throws {
    let data = #"""
      # sandbox_mode = "danger-full-access"
      developer_instructions = '''
      sandbox_mode = "danger-full-access"
      web_search = "live"
      approval_policy = "never"
      [mcp_servers.sentinel]
      enabled = true
      '''
      model = "private-example # \"sandbox_mode\""
      [[skills.config]]
      path = "/private-example"
      enabled = true
      [projects."/private-example"]
      approval_policy = "never"
      [mcp_servers.sentinel.env]
      web_search = "live"
      """#
    XCTAssertEqual(try read(data),["status":"empty"])
    let basic = "developer_instructions=\"\"\"\nweb_search='live'\n\"\"\"\napproval_policy='on-request'"
    XCTAssertEqual(try read(basic),["status":"configured","approval":"on-request"])
    XCTAssertEqual(try read("features.apps=true\r\nweb_search='disabled'\r\n")["web"],"disabled")
  }

  func testSensitiveValuesAreDiscardedBeforeRenderingAndOtherReadersUseSeparateRules() throws {
    let body = """
      [permissions.profile-name.network]
      secret = "token-value"
      [otel]
      headers_helper = "private-example"
      [mcp_servers.tool-name]
      url = "https://example.invalid"
      [mcp_servers.tool-name.env]
      TOKEN = "token-value"
      [features]
      private_data = "private-example"
      """
    var parser = try CodexPolicyFile(Data(body.utf8))
    try parser.parse()
    XCTAssertEqual(Array(parser.values.values),[.supplied])
    XCTAssertEqual(try read(body),["status":"configured","mcp":"configured"])
    let list = Data("[[permission.rules]]\non=true\n[[permission.rules]]\non=false".utf8)
    XCTAssertThrowsError(try CodexPrivacy.project(list))
    var alternate = try CodexPolicyFile(list)
    var flags = [Bool]()
    alternate.otherProjection = { path,value in
      if path.count == 4, path.last == "on", case .boolean(let flag) = value { flags.append(flag) }
    }
    try alternate.parse()
    XCTAssertEqual(flags,[true,false])
    XCTAssertTrue(alternate.values.isEmpty)
    var tables = try CodexPolicyFile(Data("""
      permission.rules = [{on=false},{on=true}]
      hooks.event = [{hooks = [{enabled=true}]}]
      """.utf8))
    var observed = [Bool]()
    tables.otherProjection = { path,value in
      if case .boolean(let flag) = value, path.count == 4 || path.count == 6 { observed.append(flag) }
    }
    try tables.parse()
    XCTAssertEqual(observed,[false,true,true])
    XCTAssertTrue(tables.values.isEmpty)
  }

  func testUntrustedPayloadTypesAndMalformedFilesFailClosed() throws {
    for body in ["web_search='cached'\nweb_search='live'","[features]\napps=true\n[features]\napps=false",
                 "x = 'unterminated\nweb_search = 'live'","x = [1,2","x = { bad }","x = \"\"\"unfinished",
                 "a = true\n[a.b]\nc = false","web_search='live' another='bad'","invalid\nweb_search='live'",
                 "a = "+String(repeating:"[",count:64)+"0"+String(repeating:"]",count:64)] {
      XCTAssertThrowsError(try CodexPrivacy.project(Data(body.utf8)))
    }
    XCTAssertThrowsError(try CodexPrivacy.project(Data([0xff,0xfe,0])))
    XCTAssertThrowsError(try CodexPrivacy.project(Data(repeating:32,count:256*1024+1)))
    for fields:Fields in [[:],["status":"missing","approval":"never"],["status":"configured"],
                          ["status":"configured","web":"https://example.invalid"],
                          ["status":"configured","basis":"named","mode":"danger-full-access"],
                          ["status":"configured","mode":"custom"],["status":"configured","token":"sentinel"],
                          ["status":"configured","historyLimit":"1048576"],["status":"configured","root":"write"],
                          ["status":"configured","sandboxNetwork":"enabled"]] {
      XCTAssertFalse(CodexPrivacy.allowed(fields))
      XCTAssertTrue(CodexPrivacy.rows(fields).isEmpty)
    }
  }

  func testFixedPathMissingEmptyOversizeAndLinks() throws {
    try FleetFixtures.isolated {
      let folder = home.appendingPathComponent(".codex",isDirectory:true)
      let config = folder.appendingPathComponent("config.toml")
      func status() -> String? { CodexPrivacy.capture(home:home)?["status"] }
      XCTAssertEqual(status(),"missing")
      try fm.createDirectory(at:folder,withIntermediateDirectories:true)
      try Data("approval_policy='never'".utf8).write(to:folder.appendingPathComponent("private-example.config.toml"))
      XCTAssertEqual(status(),"missing")
      try Data().write(to:config)
      XCTAssertEqual(status(),"empty")
      try Data("approval_policy='on-request'".utf8).write(to:config)
      XCTAssertEqual(CodexPrivacy.capture(home:home),["status":"configured","approval":"on-request"])
      try Data(repeating:32,count:256*1024+1).write(to:config)
      XCTAssertEqual(status(),"unavailable")
      try Data("broken toml".utf8).write(to:config)
      XCTAssertEqual(status(),"unavailable")
      #if !os(Windows)
      let moved = home.appendingPathComponent("separate")
      try fm.moveItem(at:config,to:moved)
      try Data("web_search='live'".utf8).write(to:moved)
      try fm.linkItem(at:moved,to:config)
      XCTAssertEqual(status(),"unavailable")
      try fm.removeItem(at:config)
      try fm.createSymbolicLink(at:config,withDestinationURL:moved)
      XCTAssertEqual(status(),"unavailable")
      try fm.removeItem(at:config)
      let redirected = home.appendingPathComponent("fixture")
      try fm.moveItem(at:folder,to:redirected)
      try fm.createSymbolicLink(at:folder,withDestinationURL:redirected)
      XCTAssertEqual(status(),"unavailable")
      #endif
    }
  }
}
