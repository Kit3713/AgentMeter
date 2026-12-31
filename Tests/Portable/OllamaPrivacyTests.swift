import Foundation
import XCTest
@testable import AgentMeterEngine

/// Every fixture lives under a temporary home. No daemon, model or provider
/// is queried, and a saved preference cannot establish observed use.
final class OllamaPrivacyTests:XCTestCase {
  private var folder:URL { home.appendingPathComponent(".ollama",isDirectory:true) }
  private var file:URL { folder.appendingPathComponent("server.json") }
  private func capture(_ data:Data) throws -> [String:String] {
    try fm.createDirectory(at:folder,withIntermediateDirectories:true)
    try data.write(to:file)
    return try XCTUnwrap(OllamaPrivacy.capture(home:home))
  }

  func testOnlyAnExplicitUserCloudPreferenceIsReported() throws {
    try FleetFixtures.isolated {
      XCTAssertNil(OllamaPrivacy.capture(home:home))
      let sample = Data(#"{"disable_ollama_cloud":true}"#.utf8)
      try fm.createDirectory(at:folder,withIntermediateDirectories:true)
      try sample.write(to:folder.appendingPathComponent("settings.json"))
      try sample.write(to:home.appendingPathComponent("server.json"))
      XCTAssertNil(OllamaPrivacy.capture(home:home))

      for disabled in [true,false] {
        let input:ObjectMap = ["disable_ollama_cloud":disabled,"unknown":"fixture-private",
                               "host":"fixture-private","debug":true,"origins":["fixture-private"]]
        let result = try capture(JSONSerialization.data(withJSONObject:input))
        XCTAssertEqual(result,["status":"configured","cloud":disabled ? "disabled":"not-disabled"])
        XCTAssertTrue(OllamaPrivacy.allowed(result))
        let rows = OllamaPrivacy.rows(result)
        XCTAssertEqual(rows.count,1)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(Set(row.keys),["title","value","note","state"])
        XCTAssertEqual(row["state"] as? String,disabled ? "limited":"review")
        let output = try JSONSerialization.data(withJSONObject:["result":result,"rows":rows] as ObjectMap)
        let text = String(decoding:output,as:UTF8.self)
        for excluded in ["fixture-private","disable_ollama_cloud","server.json",home.path] {
          XCTAssertFalse(text.contains(excluded))
        }
      }
    }
  }

  func testUnsupportedFieldsAndMalformedSettingsCannotImplyACloudDecision() throws {
    try FleetFixtures.isolated {
      for raw in ["{}",#"{"OLLAMA_NO_CLOUD":true,"OLLAMA_DEBUG_LOG_REQUESTS":true}"#,
                  #"{"server":{"disable_ollama_cloud":true}}"#] {
        let fields = try capture(Data(raw.utf8))
        XCTAssertEqual(fields,["status":"empty"])
        XCTAssertTrue(OllamaPrivacy.allowed(fields))
        XCTAssertEqual(OllamaPrivacy.rows(fields).first?["state"] as? String,"unknown")
      }
      for raw in ["","false","[]","{",#"{"disable_ollama_cloud":null}"#,
                  #"{"disable_ollama_cloud":"true"}"#,#"{"disable_ollama_cloud":1}"#,
                  #"{"disable_ollama_cloud":true,}"#,
                  #"{"disable_ollama_cloud":true,"disable_ollama_cloud":false}"#,
                  #"{"disable_ollama_cloud":true,"DISABLE_OLLAMA_CLOUD":false}"#,
                  #"{"disable_ollama_cloud":true,"\u0064isable_ollama_cloud":false}"#] {
        let fields = try capture(Data(raw.utf8))
        XCTAssertEqual(fields,["status":"unavailable"])
        XCTAssertTrue(OllamaPrivacy.allowed(fields))
        XCTAssertEqual(OllamaPrivacy.rows(fields).first?["state"] as? String,"unknown")
      }
      XCTAssertEqual(try capture(Data(repeating:65,count:256*1024+1)),["status":"unavailable"])
    }
  }

  func testOnlyExactValidatedFactsReachTheController() {
    for fields in [[:],["cloud":"disabled"],["status":"configured"],["status":"missing"],
                   ["status":"configured","cloud":"enabled"],["status":"configured","cloud":"fixture-private"],
                   ["status":"configured","cloud":"disabled","host":"fixture-private"],
                   ["status":"empty","cloud":"disabled"],["status":"unavailable","note":"fixture-private"]] {
      XCTAssertFalse(OllamaPrivacy.allowed(fields))
      XCTAssertTrue(OllamaPrivacy.rows(fields).isEmpty)
    }
  }

  func testScopedEvidenceAndDisplayMatchForEveryReporterPlatform() throws {
    try FleetFixtures.isolated {
      let now = 1_800_000_000
      for disabled in [true,false] {
        let data = try JSONSerialization.data(withJSONObject:["disable_ollama_cloud":disabled])
        let fields = try capture(data)
        var evidence = AIPrivacyEvidence()
        evidence.settings = ["claude":["status":"missing"],"gemini":["status":"missing"],
                             "codex":["status":"missing"],"grok":["status":"empty"],"ollama":fields]
        let expected = try XCTUnwrap(OllamaPrivacy.rows(fields).first)
        for os in ["macOS","Linux","Windows"] {
          let verified = try XCTUnwrap(AIPrivacyEvidence.checked(evidence.json,platform:os,now:now))
          XCTAssertEqual(verified.settings["ollama"],fields)
          for scope in ["local","live","cached"] {
            let report = AIPrivacyReport(evidence:verified,platform:os,scope:scope,asOf:now,now:now,
                                         historical:false,detailed:true,tools:[:])
            let apps = try XCTUnwrap(report.json["apps"] as? [ObjectMap])
            let app = try XCTUnwrap(apps.first { $0["id"] as? String == "ollama" })
            XCTAssertNil(app["active"])
            XCTAssertNil(app["version"])
            let rows = try XCTUnwrap(report.settings("ollama")["rows"] as? [ObjectMap])
            let matches = rows.filter { $0["title"] as? String == expected["title"] as? String }
            XCTAssertEqual(matches.count,1)
            XCTAssertEqual(matches.first?["value"] as? String,expected["value"] as? String)
            XCTAssertEqual(matches.first?["state"] as? String,expected["state"] as? String)
            XCTAssertFalse(rows.contains { $0["title"] as? String == "Cloud features" })
          }
          var extra = verified
          extra.settings["ollama"]?["host"] = "fixture-private"
          XCTAssertNil(AIPrivacyEvidence.checked(extra.json,platform:os,now:now))
        }
      }
    }
  }

  func testOnlyExplicitPrivacyReviewReadsTheUserPreference() throws {
    let now = 1_800_000_000
    try StorageDevices.$offline.withValue(true) {
      try FleetFixtures.isolated {
        let data = Data(#"{"disable_ollama_cloud":true,"irrelevant":"fixture-private"}"#.utf8)
        _ = try capture(data)
        let summary = try EngineRouter.query(["doctor","--json"],now:now)
        let brief = try XCTUnwrap(summary["privacy"] as? ObjectMap)
        XCTAssertEqual(brief["detailed"] as? Bool,false)
        XCTAssertFalse(String(describing:brief).contains("Cloud models and web search"))
        let detail = try EngineRouter.query(["doctor","--privacy","--json"],now:now)
        let report = try XCTUnwrap(detail["privacy"] as? ObjectMap)
        let apps = try XCTUnwrap(report["apps"] as? [ObjectMap])
        let app = try XCTUnwrap(apps.first { $0["id"] as? String == "ollama" })
        XCTAssertNil(app["active"])
        XCTAssertNil(app["version"])
        let sections = try XCTUnwrap(app["sections"] as? [ObjectMap])
        let settings = try XCTUnwrap(sections.first { $0["id"] as? String == "settings" })
        let rows = try XCTUnwrap(settings["rows"] as? [ObjectMap])
        XCTAssertTrue(rows.contains { $0["title"] as? String == "Cloud models and web search" &&
                                       $0["state"] as? String == "limited" })
        let visible = String(decoding:try JSONSerialization.data(withJSONObject:detail),as:UTF8.self)
        XCTAssertFalse(visible.contains("fixture-private"))
        XCTAssertFalse(visible.contains(home.path))
        XCTAssertEqual(try Data(contentsOf:file),data)
      }
    }
  }

  #if !os(Windows)
  func testRedirectedSettingsOrProfileNeverSupplyFacts() throws {
    try FleetFixtures.isolated {
      let other = home.appendingPathComponent("fixture",isDirectory:true)
      try fm.createDirectory(at:other,withIntermediateDirectories:true)
      let source = other.appendingPathComponent("server.json")
      try Data(#"{"disable_ollama_cloud":true}"#.utf8).write(to:source)
      try fm.createSymbolicLink(at:folder,withDestinationURL:other)
      XCTAssertEqual(OllamaPrivacy.capture(home:home),["status":"unavailable"])
      try fm.removeItem(at:folder)
      try fm.createDirectory(at:folder,withIntermediateDirectories:true)
      try fm.createSymbolicLink(at:file,withDestinationURL:source)
      XCTAssertEqual(OllamaPrivacy.capture(home:home),["status":"unavailable"])
      try fm.removeItem(at:file)
      try fm.linkItem(at:source,to:file)
      XCTAssertEqual(OllamaPrivacy.capture(home:home),["status":"unavailable"])
    }
  }
  #endif
}
