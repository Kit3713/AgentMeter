import Foundation
import XCTest
@testable import AgentMeterEngine

final class AppleAppPrivacyTests:XCTestCase {
  private typealias App = AppleAppPrivacy
  private let marker = "AM-QA-" + UUID().uuidString
  private let codex = "com.openai.codex"

  private func plist(_ identifier:String,_ descriptions:ObjectMap = [:],
                     format:PropertyListSerialization.PropertyListFormat = .binary) throws -> Data {
    var fields:ObjectMap = ["CFBundleIdentifier":identifier,"CFBundlePackageType":"APPL",
                            "CFBundleDisplayName":marker,"CFBundleVersion":"1"]
    fields.merge(descriptions) { _,new in new }
    return try PropertyListSerialization.data(fromPropertyList:fields,format:format,options:0)
  }

  func testDesktopIdentitiesAreSeparateFromTheCLI() throws {
    let apps = [
      ("codex-desktop",codex),("claude-desktop","com.anthropic.claudefordesktop"),
      ("chatgpt","com.openai.chat"),("chatgpt",codex),("cursor","com.todesktop.230313mzl4w4u92"),
      ("antigravity","com.google.antigravity"),("ollama","com.ollama.ollama"),
      ("ollama","com.electron.ollama"),("lmstudio","ai.elementlabs.lmstudio"),
      ("windsurf","com.exafunction.windsurf"),("gpt4all","gpt4all")
    ]
    for (id,identifier) in apps {
      for format in [PropertyListSerialization.PropertyListFormat.xml,.binary] {
        let data = try plist(identifier,["NSCameraUsageDescription":marker],format:format)
        let fields = try XCTUnwrap(App.project(id,data))
        XCTAssertEqual(fields,["manifest":"matched","camera":"declared"])
        XCTAssertTrue(App.allowed(id,fields))
        XCTAssertEqual(App.rows(id,fields).first?["control"] as? String,"camera")
        XCTAssertNil(App.project(id,try plist(identifier+".helper")))
        XCTAssertNil(App.project(id,try plist(identifier,["CFBundlePackageType":"XPC!"])))
      }
    }
    XCTAssertNil(App.project("codex",try plist(codex)))
    XCTAssertNil(App.project("claude",try plist("com.anthropic.claudefordesktop")))
    XCTAssertNil(App.project("codex-desktop",try plist("com.openai.chat")))
  }

  func testPurposeGroupsDoNotTransmitTheDescriptionOrClaimAccess() throws {
    let names = ["Camera","Microphone","AudioCapture","AppleEvents","AppBundles","LocalNetwork",
                 "DesktopFolder","DocumentsFolder","DownloadsFolder","NetworkVolumes","RemovableVolumes",
                 "FileProviderDomain","PhotoLibraryAdd","Contacts","CalendarsFullAccess","CalendarsWriteOnlyAccess",
                 "RemindersFullAccess","SpeechRecognition","Location","BluetoothAlways",
                 "ScreenCapture","Accessibility","FullDiskAccess"]
    let descriptions = Dictionary(uniqueKeysWithValues:names.map { ("NS"+$0+"UsageDescription",marker) })
    let fields = try XCTUnwrap(App.project("codex-desktop",try plist(codex,descriptions)))
    XCTAssertEqual(fields.count,20)
    XCTAssertTrue(fields.allSatisfy { $0.key == "manifest" || $0.value == "declared" })
    let rows = App.rows("codex-desktop",fields)
    XCTAssertEqual(rows.count,14)
    XCTAssertEqual(Set(rows.compactMap { $0["title"] as? String }).count,rows.count)
    XCTAssertEqual(rows.filter { $0["control"] as? String == "files" }.count,1)
    XCTAssertTrue((rows.first?["note"] as? String)?.contains("Downloads") == true)
    XCTAssertTrue(rows.allSatisfy { $0["state"] as? String == "info" && $0["value"] as? String == "Purpose declared" })
    let controls = Set(rows.compactMap { $0["control"] as? String })
    XCTAssertEqual(controls,["files","camera","microphone","screen","automation","local-network","applications","privacy"])
    let data = try JSONSerialization.data(withJSONObject:["rows":rows,"fields":fields])
    let text = String(decoding:data,as:UTF8.self)
    for value in [marker,codex,"UsageDescription","Granted","Denied","Full Disk Access"] {
      XCTAssertFalse(text.contains(value))
    }
  }

  func testUnknownAndConflictingDeclarationsStayUnknown() throws {
    let data = try plist(codex,["NSCameraUsageDescription":["unexpected":marker],
                               "NSMicrophoneUsageDescription":"  \n","NSAppleEventsUsageDescription":true,
                               "NSBluetoothTestUsageDescription":marker,"Purpose":marker])
    XCTAssertEqual(try XCTUnwrap(App.project("codex-desktop",data)),["manifest":"matched"])
    for value in ["matched","multiple"] {
      let fields = ["manifest":value]
      XCTAssertTrue(App.allowed("codex-desktop",fields))
      let rows = App.rows("codex-desktop",fields)
      XCTAssertEqual(rows.count,1)
      XCTAssertEqual(rows.first?["state"] as? String,"unknown")
    }
    XCTAssertNil(App.project("codex-desktop",Data()))
    XCTAssertNil(App.project("codex-desktop",Data("plist?".utf8)))
    XCTAssertNil(App.project("codex-desktop",try plist(codex,["blob":Data(count:262145)])))
  }

  func testClosedWireVocabulary() {
    let invalid:[[String:String]] = [
      [:],["manifest":"unknown"],["camera":"declared"],["manifest":"multiple","camera":"declared"],
      ["manifest":"matched","camera":"granted"],["manifest":"matched","camera":"denied"],
      ["manifest":"matched","camera":marker],["manifest":"matched","path":"declared"],
      ["manifest":"matched","control":"privacy"],["manifest":"matched","full-disk":"declared"],
      ["manifest":"matched","screen":"declared"],["manifest":"matched","microphone":"declared\n"]
    ]
    for fields in invalid {
      XCTAssertFalse(App.allowed("codex-desktop",fields))
      XCTAssertTrue(App.rows("codex-desktop",fields).isEmpty)
    }
    for id in ["codex","claude","fake",marker] {
      XCTAssertFalse(App.allowed(id,["manifest":"matched"]))
      XCTAssertTrue(App.rows(id,["manifest":"matched"]).isEmpty)
    }
  }

  #if os(macOS)
  private func folder(_ base:URL,_ relative:String) throws -> URL {
    let folder = base.appendingPathComponent(relative,isDirectory:true)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
    return folder
  }

  func testOnlyFixedApplicationLocationsAndDistinctCopies() throws {
    let fm = FileManager.default
    let root = try folder(fm.temporaryDirectory,UUID().uuidString)
    defer { try? fm.removeItem(at:root) }
    let home = try folder(root,"home"), system = try folder(root,"system")
    let manifest = try plist(codex,["NSMicrophoneUsageDescription":marker])
    for path in ["Applications/Codex.app","Applications/Unknown.app","Applications/Claude.app",
                 "Desktop/Codex.app","Applications/Ollama.app/Contents/Resources/Codex.app"] {
      try manifest.write(to:folder(home,path+"/Contents").appendingPathComponent("Info.plist"))
    }
    let local = App.capture(home:home)
    XCTAssertEqual(local,["codex-desktop":["manifest":"matched","microphone":"declared"]])
    let copy = try folder(system,"Applications/Codex.app/Contents").appendingPathComponent("Info.plist")
    try manifest.write(to:copy)
    XCTAssertEqual(App.capture(home:home,system:system),local)
    try plist(codex,["NSCameraUsageDescription":marker]).write(to:copy)
    XCTAssertEqual(App.capture(home:home,system:system),["codex-desktop":["manifest":"multiple"]])
    let nested = try folder(home,"Applications/gpt4all/bin/gpt4all.app/Contents")
    try plist("gpt4all").write(to:nested.appendingPathComponent("Info.plist"))
    XCTAssertEqual(App.capture(home:home)["gpt4all"],["manifest":"matched"])
  }

  func testRedirectedOrOversizeManifestsAreSkipped() throws {
    let fm = FileManager.default
    let root = try folder(fm.temporaryDirectory,UUID().uuidString)
    defer { try? fm.removeItem(at:root) }
    let dirs = ["Applications","Codex.app","Contents"]
    let data = try plist(codex,["NSMicrophoneUsageDescription":marker])
    let source = try folder(root,"source")
    let contents = try folder(source,dirs.joined(separator:"/"))
    let file = contents.appendingPathComponent("Info.plist")
    try data.write(to:file)
    for i in 0...dirs.count {
      let home = try folder(root,"test-\(i)")
      let parent = try folder(home,dirs.prefix(i).joined(separator:"/"))
      let path = (dirs+["Info.plist"])[i]
      let destination = source.appendingPathComponent((dirs+["Info.plist"]).prefix(i+1).joined(separator:"/"))
      try fm.createSymbolicLink(at:parent.appendingPathComponent(path),withDestinationURL:destination)
      XCTAssertTrue(App.capture(home:home).isEmpty)
    }
    let linked = try folder(root,"links/Applications/Codex.app/Contents")
    try fm.linkItem(at:file,to:linked.appendingPathComponent("Info.plist"))
    XCTAssertTrue(App.capture(home:source).isEmpty)
    let large = try folder(root,"large")
    let dir = try folder(large,dirs.joined(separator:"/"))
    try plist(codex,["blob":Data(count:262145)]).write(to:dir.appendingPathComponent("Info.plist"))
    XCTAssertTrue(App.capture(home:large).isEmpty)
  }
  #else
  func testControllerOnlyOutsideMacOS() {
    XCTAssertTrue(App.capture(home:FileManager.default.temporaryDirectory).isEmpty)
  }
  #endif
}
