import Foundation
import XCTest
@testable import AgentMeterEngine

/// Each app here is a synthetic Info.plist and an inert executable marker.
/// No test looks in the computer's actual Applications folders.
final class AppleToolInventoryTests:XCTestCase {
  private struct Fixture {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    var home:URL { base.appendingPathComponent("home",isDirectory:true) }
    var apps:URL { base.appendingPathComponent("Applications",isDirectory:true) }
    func versions(_ roots:[URL]? = nil) -> [String:String] {
      AppleToolInventory.versions(home:home,applications:roots ?? [apps])
    }

    @discardableResult
    func install(_ name:String,_ id:String,_ executable:String,_ version:String,
                 build:String? = nil,in root:URL? = nil,package:String = "APPL",
                 binary:Bool = true,marker:Bool = true) throws -> URL {
      let contents = (root ?? apps).appendingPathComponent(name+".app/Contents",isDirectory:true)
      let launchers = contents.appendingPathComponent("MacOS",isDirectory:true)
      try fm.createDirectory(at:launchers,withIntermediateDirectories:true)
      var info = ["CFBundleIdentifier":id,"CFBundleExecutable":executable,"CFBundleShortVersionString":version,
                  "CFBundlePackageType":package,"AdditionalPrivateField":"never-export-this"]
      info["CFBundleVersion"] = build
      let data = try PropertyListSerialization.data(fromPropertyList:info,format:binary ? .binary : .xml,options:0)
      try data.write(to:contents.appendingPathComponent("Info.plist"))
      if marker {
        let file = launchers.appendingPathComponent(executable)
        try Data("fixture".utf8).write(to:file)
        #if !os(Windows)
        try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:file.path)
        #endif
      }
      return contents
    }
  }

  private func isolated(_ body:(Fixture) throws -> Void) throws {
    let fixture = Fixture()
    try fm.createDirectory(at:fixture.home,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:fixture.base) }
    try body(fixture)
  }

  func testKnownDesktopProductsStaySeparateFromCommandLineTools() throws {
    try isolated { f in
      try f.install("Antigravity","com.google.antigravity","Antigravity","2.8.0")
      try f.install("Antigravity IDE","com.google.antigravity-ide","Electron","1.2.3",binary:false)
      try f.install("Gemini","com.google.GeminiMacOS","Gemini","3.2.1.4")
      try f.install("Claude","com.anthropic.claudefordesktop","Claude","1.3.4")
      try f.install("Codex","com.openai.codex","Codex","1.4.5")
      try f.install("ChatGPT","com.openai.codex","ChatGPT","2.5.6")
      try f.install("Cursor","com.todesktop.230313mzl4w4u92","Cursor","3.4.5")
      try f.install("Windsurf","com.exafunction.windsurf","Windsurf","1.8.0")
      try f.install("Zed","dev.zed.Zed","zed","0.21.3")
      try f.install("Visual Studio Code","com.microsoft.VSCode","Code","1.81.0")
      try f.install("Ollama","com.electron.ollama","Ollama","0.9.5")
      try f.install("LM Studio","ai.elementlabs.lmstudio","LM Studio","0.4.31+1")
      try f.install("gpt4all/bin/gpt4all","gpt4all","gpt4all","3.10",build:"3.10.2")
      XCTAssertEqual(f.versions(),["antigravity":"2.8.0","antigravity-ide":"1.2.3","gemini-desktop":"3.2.1.4",
        "claude-desktop":"1.3.4","codex-desktop":"1.4.5","chatgpt":"2.5.6","cursor":"3.4.5",
        "windsurf":"1.8.0","zed":"0.21.3","vscode":"1.81.0","ollama":"0.9.5","lmstudio":"0.4.31",
        "gpt4all":"3.10.2"])
    }
  }

  func testOnlyFixedRootsAndDirectoriesWithFirstVerifiedVersionWinning() throws {
    try isolated { f in
      let personal = f.home.appendingPathComponent("Applications",isDirectory:true)
      try f.install("ChatGPT","com.openai.chat","ChatGPT","2.4",in:personal)
      try f.install("Zed","dev.zed.Zed","zed","0.21",in:personal.appendingPathComponent("Utilities"))
      try f.install("Codex","com.openai.codex","Codex","3.1",in:f.apps.appendingPathComponent("Other"))
      try f.install("ChatGPT","com.openai.chat","ChatGPT","1.2",in:f.apps.appendingPathComponent("Utilities"))
      try f.install("GPT4All","com.nomic-ai.gpt4all","GPT4All","3.1",build:"4.0.9")
      XCTAssertEqual(f.versions(),["chatgpt":"1.2","zed":"0.21","gpt4all":"3.1"])
      let unused = f.base.appendingPathComponent("empty",isDirectory:true)
      XCTAssertEqual(f.versions([unused,unused,unused,unused,f.apps]),["chatgpt":"2.4","zed":"0.21"])
    }
  }

  func testInvalidMetadataDoesNotProduceVersions() throws {
    try isolated { f in
      try f.install("Codex","com.openai.chat","Codex","1.2")
      try f.install("ChatGPT","com.openai.codex","Codex","1.2")
      try f.install("Gemini","com.google.GeminiMacOS","Gemini","1.3",package:"BNDL")
      try f.install("Zed","dev.zed.Zed","zed","1.3",marker:false)
      try f.install("Claude","com.anthropic.claudefordesktop","../Claude","2.3",marker:false)
      try f.install("Cursor","com.todesktop.230313mzl4w4u92","Cursor","2.3+1")
      let empty = try f.install("Windsurf","com.exafunction.windsurf","Windsurf","1.3")
      try Data().write(to:empty.appendingPathComponent("MacOS/Windsurf"))
      let malformed = try f.install("Ollama","com.ollama.ollama","Ollama","0.1.2")
      try Data("invalid".utf8).write(to:malformed.appendingPathComponent("Info.plist"))
      let large = try f.install("Antigravity","com.google.antigravity","Antigravity","1.0",binary:false)
      let plist = large.appendingPathComponent("Info.plist")
      try (Data(contentsOf:plist) + Data(repeating:32,count:256*1024)).write(to:plist)
      for release in ["0.4.31+","0.4.31+private","0.4.31+1+2","0.4.31+1234567890","0.4.031+2"] {
        try f.install("LM Studio","ai.elementlabs.lmstudio","LM Studio",release)
        XCTAssertTrue(f.versions().isEmpty,release)
      }
    }
  }

  func testAbsentAndUnsupportedLaunchersDoNotOfferUpdates() throws {
    try isolated { f in
      XCTAssertTrue(AppleToolInventory.standalone(home:f.home).isEmpty)
      for id in ["agy","grok","claude","codex","other","../claude"] {
        XCTAssertNil(AppleToolInventory.verifiedUpdater(id,home:f.home,installed:"Unknown"))
      }
    }
  }

  #if os(macOS)
  func testNativeInstallLayoutsAloneCannotAuthorizeAnUpdate() throws {
    try isolated { f in
      func marker(_ name:String) throws {
        let file = f.home.appendingPathComponent(name)
        try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data("unsigned fixture".utf8).write(to:file)
        try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:file.path)
      }
      func launcher(_ name:String,_ relative:String) throws {
        let link = f.home.appendingPathComponent(name)
        try fm.createDirectory(at:link.deletingLastPathComponent(),withIntermediateDirectories:true)
        try fm.createSymbolicLink(atPath:link.path,withDestinationPath:relative)
      }
      try marker(".local/bin/agy")
      try marker(".local/share/claude/versions/2.1.3")
      try launcher(".local/bin/claude","../share/claude/versions/2.1.3")
      try marker(".grok/downloads/grok-1.0.4-macos-aarch64")
      try marker(".grok/downloads/grok-1.0.9-macos-aarch64")
      try launcher(".grok/bin/grok","../downloads/grok-1.0.4-macos-aarch64")
      for (id,release) in [("claude","2.1.3"),("agy","Unknown"),("grok","1.0.4")] {
        let candidate = try XCTUnwrap(AppleToolInventory.nativeCandidate(id,home:f.home))
        XCTAssertEqual(candidate.release,release)
        XCTAssertNil(AppleToolInventory.signedCandidate(id,home:f.home))
        XCTAssertNil(AppleToolInventory.verifiedUpdater(id,home:f.home,installed:release))
        XCTAssertNil(AppleToolInventory.verifiedUpdater(id,home:f.home,installed:"99.99.99"))
      }
      XCTAssertTrue(AppleToolInventory.standalone(home:f.home).isEmpty)
      try marker(".grok/downloads/grok-macos-aarch64")
      try fm.removeItem(at:f.home.appendingPathComponent(".grok/bin/grok"))
      try launcher(".grok/bin/grok","../downloads/grok-macos-aarch64")
      XCTAssertEqual(AppleToolInventory.nativeCandidate("grok",home:f.home)?.release,"Unknown")
      XCTAssertNil(AppleToolInventory.signedCandidate("grok",home:f.home))
      XCTAssertNil(AppleToolInventory.verifiedUpdater("grok",home:f.home,installed:"Unknown"))
      // Similar filenames outside the fixed installer layout are ignored.
      try marker("project/grok-1.0.4-macos-aarch64")
      try fm.removeItem(at:f.home.appendingPathComponent(".grok/bin/grok"))
      try launcher(".grok/bin/grok","../../project/grok-1.0.4-macos-aarch64")
      XCTAssertNil(AppleToolInventory.nativeCandidate("grok",home:f.home))
      try marker("project/2.1.3")
      try fm.removeItem(at:f.home.appendingPathComponent(".local/share/claude/versions/2.1.3"))
      try launcher(".local/share/claude/versions/2.1.3","../../../../project/2.1.3")
      XCTAssertNil(AppleToolInventory.nativeCandidate("claude",home:f.home))
    }
  }
  #endif

  #if !os(Windows)
  func testLinkedComponentsAndNonExecutableMarkerAreRejected() throws {
    try isolated { f in
      let redirected = f.base.appendingPathComponent("other",isDirectory:true)
      try f.install("Gemini","com.google.GeminiMacOS","Gemini","1.1",in:redirected)
      let app = try f.install("ChatGPT","com.openai.chat","ChatGPT","2.4")
      let zed = try f.install("Zed","dev.zed.Zed","zed","0.21")
      let editor = try f.install("Visual Studio Code","com.microsoft.VSCode","Code","1.8")
      let claude = try f.install("Claude","com.anthropic.claudefordesktop","Claude","1.4")
      try fm.setAttributes([.posixPermissions:0o644],ofItemAtPath:claude.appendingPathComponent("MacOS/Claude").path)
      for url in [app.appendingPathComponent("Info.plist"),zed.appendingPathComponent("MacOS/zed"),editor] {
        let moved = redirected.appendingPathComponent(url.lastPathComponent)
        try fm.moveItem(at:url,to:moved)
        try fm.createSymbolicLink(at:url,withDestinationURL:moved)
      }
      try fm.createSymbolicLink(at:f.apps.appendingPathComponent("Utilities"),withDestinationURL:redirected)
      #if os(macOS)
      let linked = try f.install("Ollama","com.ollama.ollama","Ollama","0.1.2")
      try fm.linkItem(at:linked.appendingPathComponent("Info.plist"),to:f.base.appendingPathComponent("second.plist"))
      #endif
      XCTAssertTrue(f.versions().isEmpty)
      XCTAssertTrue(f.versions([f.apps.appendingPathComponent("Utilities")]).isEmpty)
    }
  }
  #endif
}
