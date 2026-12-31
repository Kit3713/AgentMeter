import Foundation
import XCTest
@testable import AgentMeterEngine

final class WindowsAppPrivacyTests:XCTestCase {
  private typealias App = WindowsAppPrivacy
  private let marker = "AM-QA-" + UUID().uuidString
  private let foundation = "http://schemas.microsoft.com/appx/manifest/foundation/windows10"

  private func manifest(_ name:String = "OpenAI.Codex",_ capabilities:String = "",
                        extra:String = "") -> Data {
    Data("""
      <?xml version="1.0" encoding="utf-8"?>
      <Package xmlns="\(foundation)"
          xmlns:r="\(foundation)/restrictedcapabilities"
          xmlns:app="http://schemas.microsoft.com/appx/manifest/uap/windows10"
          xmlns:u="http://schemas.microsoft.com/appx/manifest/uap/windows10/6"
          xmlns:c="http://schemas.microsoft.com/appx/manifest/uap/windows10/11"
          xmlns:other="https://example.invalid/foreign">
        <Identity Name="\(name)" Publisher="CN=Synthetic" Version="1.2.3.4" />
        <Properties><Description>\(marker)</Description></Properties>
        \(extra)
        <Capabilities>\(capabilities)</Capabilities>
      </Package>
      """.utf8)
  }

  func testDistinctPackageNamesAndFixedRequestVocabulary() throws {
    let declared = """
      <DeviceCapability Name="webcam" />
      <DeviceCapability Name="microphone" />
      <DeviceCapability Name="location" />
      <u:Capability Name="graphicsCapture" />
      <c:Capability Name="graphicsCaptureProgrammatic" />
      <c:Capability Name="graphicsCaptureWithoutBorder" />
      <r:Capability Name="broadFileSystemAccess" />
      <r:Capability Name="runFullTrust" />
      <app:Capability Name="documentsLibrary" />
      <app:Capability Name="picturesLibrary" />
      <app:Capability Name="videosLibrary" />
      <app:Capability Name="musicLibrary" />
      <app:Capability Name="removableStorage" />
      <app:Capability Name="contacts" />
      <app:Capability Name="appointments" />
      <app:Capability Name="userAccountInformation" />
      <Capability Name="internetClientServer" />
      <Capability Name="privateNetworkClientServer" />
      <Capability Name="internetClient" />
      <Capability Name="\(marker)" />
      """
    for (id,name) in [("codex-desktop","OpenAI.Codex"),("chatgpt","OpenAI.ChatGPT-Desktop"),
                      ("claude-desktop","Claude")] {
      let data = manifest(name,declared)
      let fields = try XCTUnwrap(App.project(id,data))
      var expected = ["metadata":"msix"]
      for key in ["camera","microphone","location","screen","screen-app","screen-border","files",
                  "documents","pictures","videos","music","removable","contacts","calendar","account",
                  "desktop","internet-server","private-network","internet"] { expected[key] = "declared" }
      XCTAssertEqual(fields,expected)
      XCTAssertTrue(App.allowed(id,fields))
      XCTAssertNil(App.project("codex",data))
      XCTAssertNil(App.project("claude",data))
      XCTAssertNil(App.project(id == "chatgpt" ? "codex-desktop":"chatgpt",data))
      let rows = App.rows(id,fields)
      XCTAssertEqual(rows.count,expected.count)
      XCTAssertEqual(rows.first { $0["control"] as? String == "files" }?["state"] as? String,"review")
      XCTAssertEqual(rows.first { $0["control"] as? String == "camera" }?["value"] as? String,"Declared")
      XCTAssertTrue(rows.allSatisfy { Set($0.keys) == ["title","value","state","control","note"] })
      let payload = try JSONSerialization.data(withJSONObject:[fields,rows] as [Any])
      let text = String(decoding:payload,as:UTF8.self)
      for sensitive in [marker,"CN=Synthetic","1.2.3.4","Granted","Denied"] {
        XCTAssertFalse(text.contains(sensitive))
      }
    }
  }

  func testDecoysAndForeignNamespacesAreIgnored() {
    let decoys = """
      <!-- <DeviceCapability Name="microphone" /> -->
      <other:Capability Name="internetClient" />
      <other:DeviceCapability Name="webcam" />
      <Capability Name="broadFileSystemAccess" />
      <Capability Name="documentsLibrary" />
      <DeviceCapability Name="graphicsCapture" />
      <Capability Name="microphone" />
      <DeviceCapability other:Name="microphone" />
      <Capability Name="other"><DeviceCapability Name="webcam" /></Capability>
      <r:Capability Name="example" />
      """
    let outside = "<Other><Capabilities><DeviceCapability Name=\"webcam\" /></Capabilities></Other>"
    let fields = App.project("codex-desktop",manifest("OpenAI.Codex",decoys,extra:outside))
    XCTAssertEqual(fields,["metadata":"msix"])
    let rows = App.rows("codex-desktop",fields ?? [:])
    XCTAssertEqual(rows.count,1)
    XCTAssertEqual(rows.first?["state"] as? String,"unknown")
  }

  func testMalformedOversizeAndExternalDeclarationsStayUnknown() {
    let valid = String(decoding:manifest(),as:UTF8.self)
    let doctype = "<!DOCTYPE Package [<!ENTITY ext SYSTEM \"https://example.invalid/never\">]>"
    for data in [Data(),Data(repeating:32,count:256*1024+1),Data([0xff]),
                 manifest("Other"),manifest("OpenAI.Codex","",extra:"<Identity Name=\"OpenAI.Codex\" Publisher=\"CN=Other\"/>"),
                 manifest("OpenAI.Codex","",extra:"<Capabilities/>"),
                 manifest("OpenAI.Codex",String(repeating:"<x/>",count:4097)),
                 manifest("OpenAI.Codex",String(repeating:"<x>",count:33) + String(repeating:"</x>",count:33)),
                 Data(valid.dropLast(1).utf8),
                 Data(valid.replacingOccurrences(of:"<Package ",with:doctype+"<Package ").utf8),
                 Data(valid.replacingOccurrences(of:"CN=Synthetic",with:" ").utf8),
                 Data(valid.replacingOccurrences(of:foundation,with:"urn:other").utf8)] {
      XCTAssertNil(App.project("codex-desktop",data))
    }
  }

  func testRegistrationAndClassicAppsNeverImplyGrant() {
    for id in ["claude-desktop","cursor","antigravity","ollama","lmstudio","windsurf","gpt4all"] {
      XCTAssertTrue(App.allowed(id,["metadata":"win32"]))
      let rows = App.rows(id,["metadata":"win32"])
      XCTAssertEqual(rows.count,1)
      XCTAssertEqual(rows.first?["state"] as? String,"limited")
      XCTAssertFalse(App.allowed(id,["metadata":"win32","microphone":"declared"]))
    }
    XCTAssertFalse(App.allowed("codex-desktop",["metadata":"win32"]))
    XCTAssertTrue(App.allowed("chatgpt",["metadata":"registered"]))
    XCTAssertEqual(App.rows("chatgpt",["metadata":"registered"]).first?["state"] as? String,"unknown")
    XCTAssertFalse(App.allowed("cursor",["metadata":"registered"]))
    for fields in [[:],["camera":"declared"],["metadata":"msix","camera":"allowed"],
                   ["metadata":"registered","camera":"declared"],["metadata":"msix","control":"camera"],
                   ["metadata":"msix","files":marker],["metadata":"msix",marker:"declared"]] {
      XCTAssertFalse(App.allowed("chatgpt",fields))
      XCTAssertTrue(App.rows("chatgpt",fields).isEmpty)
    }
    XCTAssertTrue(App.rows("unknown",["metadata":"msix"]).isEmpty)
    XCTAssertTrue(App.capture(home:URL(fileURLWithPath:"/fixture/windows-app-privacy/non-profile")).isEmpty)
  }

  func testFleetEvidenceRoundTripsWithoutWindowsSettingsActions() throws {
    let now = 1_800_000_000
    let data = manifest("OpenAI.Codex","<DeviceCapability Name=\"microphone\" />")
    var sample = AIPrivacyEvidence()
    sample.apps["codex-desktop"] = try XCTUnwrap(App.project("codex-desktop",data))
    sample.apps["cursor"] = ["metadata":"win32"]
    let accepted = try XCTUnwrap(AIPrivacyEvidence.checked(sample.json,platform:"Windows",now:now))
    XCTAssertEqual(accepted,sample)
    XCTAssertNil(AIPrivacyEvidence.checked(sample.json,platform:"Linux",now:now))
    XCTAssertNil(AIPrivacyEvidence.checked(sample.json,platform:"macOS",now:now))
    for (scope,old) in [("live",false),("cached",false),("cached",true),("local",true)] {
      let viewer = AIPrivacyReport(evidence:accepted,platform:"Windows",scope:scope,
        asOf:now,now:old ? now+3600:now,historical:old,detailed:true,tools:[:])
      let rows = try XCTUnwrap(viewer.permissions("codex")["rows"] as? [ObjectMap])
      XCTAssertTrue(rows.contains { $0["title"] as? String == "Microphone" && $0["value"] as? String == "Declared" })
      XCTAssertTrue(rows.allSatisfy { $0["control"] == nil && $0["action"] == nil })
    }
    sample.apps["codex-desktop"]?["microphone"] = "granted"
    XCTAssertNil(AIPrivacyEvidence.checked(sample.json,platform:"Windows",now:now))
  }
}
