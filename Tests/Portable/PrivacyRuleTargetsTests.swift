import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

final class PrivacyRuleTargetsTests:XCTestCase {
  private let now = 1_800_000_000
  private let key = PrivacyRuleTargets.key
  private func codex(_ value:String) throws -> [String:String] {
    try CodexPrivacy.project(Data(value.utf8))
  }

  func testTargetClassificationRequiresRuleDirectionAndExactComponents() {
    let cases:[(String,PrivacyRuleTargets.Kind)] = [
      ("**/.ssh/*",.credentials), ("**/.aws/*",.credentials), ("**/.config/gcloud/*",.credentials),
      ("**/Cookies.sqlite",.browser), ("**/Keychains/*",.keychain), ("**/.env.local",.environment),
      (#"C:\Windows\System32\drivers\etc\hosts"#,.hosts), ("**/LaunchAgents/*",.startup),
      ("**/ca-certificates/*",.trust), ("**/.mcp.json",.agentSettings), ("**/AgentMeter.app/*",.monitor)]
    for (path,category) in cases {
      XCTAssertEqual(PrivacyRuleTargets.matches(path,write:true),[category])
      if [.startup,.trust,.agentSettings,.monitor,.hosts].contains(category) {
        XCTAssertEqual(PrivacyRuleTargets.matches(path,write:false),[])
      }
    }
    for name in [".env.example","example.ssh/other","docs/hosts","https://example.invalid/.env",
                 "my-agentmeter.txt","docs/launchagents.md","**/.env.sample"] {
      XCTAssertTrue(PrivacyRuleTargets.matches(name,write:true).isEmpty)
    }
    for code in ["","credentials,credentials","startup,credentials","wrong","credentials,"] {
      XCTAssertNil(PrivacyRuleTargets.decode(code))
    }
  }

  func testFirstUseChecksSavedScopeWithoutReadingTargetsOrClaims() throws {
    try FleetFixtures.isolated {
      let root = home.appendingPathComponent(".claude")
      try fm.createDirectory(at:root,withIntermediateDirectories:true)
      let settings = #"{"permissions":{"allow":["Read(never-share/.env)","Edit(never-share/etc/hosts)","Bash(never-share)"],"deny":["Read(**/.aws/*)"],"ask":["Edit(**/AgentMeter.app/*)"]}}"#
      try Data(settings.utf8).write(to:root.appendingPathComponent("settings.json"))
      let fields = try XCTUnwrap(AIClientPreferences.capture(home:home)["claude"])
      XCTAssertEqual(fields[key],"environment,hosts")
      var evidence = AIPrivacyEvidence()
      evidence.settings = ["claude":fields]
      for platform in ["macOS","Windows","Linux"] {
        XCTAssertTrue(evidence.valid(platform:platform,now:now))
        let report = AIPrivacyReport(evidence:evidence,platform:platform,scope:"cached",asOf:now,
                                     now:now,historical:false,detailed:true,tools:[:]).json
        let text = String(decoding:try JSONSerialization.data(withJSONObject:report),as:UTF8.self)
        XCTAssertFalse(text.contains("never-share"))
        XCTAssertFalse(text.contains(".env"))
        XCTAssertTrue(text.contains("Environment files"))
        XCTAssertTrue(text.contains("Hosts file"))
        XCTAssertEqual(report["reviewCount"] as? Int,1)
        XCTAssertFalse((report["support"] as? String ?? "").contains("Environment files"))
      }
      XCTAssertFalse(AIClientPreferences.allowed("claude",["status":"configured","read":"deny",key:"credentials"]))
      XCTAssertFalse(AIClientPreferences.allowed("claude",["status":"configured","read":"allow",key:"hosts"]))
      XCTAssertFalse(fm.fileExists(atPath:home.appendingPathComponent("never-share").path))
    }
  }

  func testSelectedProfileWritableRootsAndCompoundSettings() throws {
    let rules = try codex("""
      default_permissions='active'
      [permissions.active.filesystem]
      'example/.ssh/*'='read'
      'example/.env'='deny'
      'example/.claude/settings.json'='write'
      [permissions.other.filesystem]
      'example/AgentMeter.app/*'='write'
      """)
    XCTAssertEqual(rules[key],"agentSettings,credentials")
    let roots = try codex("sandbox_mode='workspace-write'\n[sandbox_workspace_write]\nwritable_roots=['example/.aws','example/AgentMeter']")
    XCTAssertEqual(roots[key],"credentials,monitor")
    let readonly = try codex("sandbox_mode='read-only'\n[sandbox_workspace_write]\nwritable_roots=['example/.aws']")
    XCTAssertNil(readonly[key])
    let risky = try codex("sandbox_mode='danger-full-access'\napproval_policy='never'")
    XCTAssertEqual(PrivacyRuleTargets.review("codex",fields:risky).first?["title"] as? String,"Command safeguards")
    XCTAssertTrue(PrivacyRuleTargets.review("codex",fields:readonly).isEmpty)
    XCTAssertEqual(PrivacyRuleTargets.review("gemini",fields:["promptLogging":"on","telemetry":"on"]).count,1)
    XCTAssertTrue(PrivacyRuleTargets.review("gemini",fields:["promptLogging":"on","telemetry":"off"]).isEmpty)
  }

  func testLocalRuntimeNonLoopbackIsReviewableOnlyWhileFresh() throws {
    var evidence = AIPrivacyEvidence()
    evidence.activity["ollama"] = .init(processes:1,children:0,tcp:Int(AM_AI_TCP_OTHER),tcpChecked:1)
    evidence.observedAt = now
    evidence.networkAt = now
    for age in [0,100] {
      let doc = AIPrivacyReport(evidence:evidence,platform:"Linux",scope:"local",asOf:now,now:now+age,
                                historical:false,detailed:true,tools:[:]).json
      let text = String(decoding:try JSONSerialization.data(withJSONObject:doc),as:UTF8.self)
      XCTAssertEqual(text.contains("Local runtime network"),age == 0)
    }
  }
}
