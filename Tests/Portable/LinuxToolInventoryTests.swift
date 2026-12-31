import Foundation
import XCTest
@testable import AgentMeterEngine

final class LinuxToolInventoryTests:XCTestCase {
  private struct Fixture {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    var home:URL { root.appendingPathComponent("home",isDirectory:true) }
    var usr:URL { root.appendingPathComponent("usr",isDirectory:true) }
    var roots:[URL] { [usr,root.appendingPathComponent("opt"),home.appendingPathComponent(".local")] }
    var versions:[String:String] { LinuxToolInventory.scan(home:home,roots:roots) }

    func write(_ path:String,_ text:String,executable:Bool = false) throws {
      try write(path,Data(text.utf8),executable:executable)
    }
    func write(_ path:String,_ bytes:Data,executable:Bool = false) throws {
      let target = root.appendingPathComponent(path)
      try fm.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
      try bytes.write(to:target)
      #if !os(Windows)
      if executable { try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:target.path) }
      #endif
    }
    func binary(_ path:String) throws { try write(path,"inert test marker",executable:true) }
    func elf(_ path:String,architecture:UInt8 = 62,build:String? = nil) throws {
      var blob = [UInt8](repeating:0,count:640)
      func little(_ offset:Int,_ n:Int) {
        for i in 0..<4 { blob[offset+i] = UInt8(truncatingIfNeeded:n>>(8*i)) }
      }
      blob.replaceSubrange(0..<7,with:[0x7f,69,76,70,2,1,1])
      blob[16] = 3
      blob[18] = architecture
      if let build {
        little(40,64)
        blob[58] = 64
        blob[60] = 3
        blob[62] = 1
        little(152,256)
        little(160,32)
        little(192,1)
        little(216,320)
        little(224,320)
        let label = Array(".go.buildinfo\u{0}".utf8)
        blob.replaceSubrange(257..<(257+label.count),with:label)
        let magic = [UInt8(255)]+Array(" Go buildinf:".utf8)
        blob.replaceSubrange(320..<(320+magic.count),with:magic)
        blob[335] = 2
        blob.replaceSubrange(352..<(352+build.utf8.count),with:build.utf8)
      }
      try write(path,Data(blob),executable:true)
    }
    func link(_ path:String,_ destination:String) throws {
      let file = root.appendingPathComponent(path)
      try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
      try fm.createSymbolicLink(atPath:file.path,withDestinationPath:destination)
    }
    func app(_ path:String,version:String = "1.2.3",name:String = "code") throws {
      try binary(path+"/code")
      try write(path+"/resources/app/product.json",
        #"{"applicationName":"\#(name)","quality":"stable","nameShort":"Visual Studio Code"}"#)
      try write(path+"/resources/app/package.json",#"{"version":"\#(version)"}"#)
    }
    func package(_ name:String,_ binary:String) throws {
      try self.binary(binary)
      try write("var/lib/dpkg/info/"+name+".list","/usr/share\n/"+binary+"\n")
    }
  }

  private func isolated(_ body:(Fixture)throws -> Void) throws {
    let fixture = Fixture()
    try fm.createDirectory(at:fixture.home,withIntermediateDirectories:true)
    try fm.createDirectory(at:fixture.usr,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:fixture.root) }
    try body(fixture)
  }

  func testOtherPlatformsNeverUseLinuxInventory() throws {
    try isolated { f in
      XCTAssertEqual(LinuxToolInventory.versions(home:f.home,roots:[]),[:])
      #if !os(Linux)
      XCTAssertTrue(LinuxToolInventory.versions(home:f.home,roots:f.roots).isEmpty)
      #endif
    }
  }

  #if !os(Windows)
  func testRequiresActiveGrokLauncherAndRejectsStateAlone() throws {
    try isolated { f in
      try f.elf("home/.grok/downloads/agent-host-1.2.3-linux-x86_64")
      try f.elf("home/.grok/downloads/agent-host-3.0.0-linux-x86_64")
      try f.write("home/.grok/config.toml","version = \"100.0.0\"")
      XCTAssertTrue(f.versions.isEmpty)
      try f.link("home/.grok/bin/grok","agent-host")
      XCTAssertTrue(f.versions.isEmpty)
      try f.link("home/.grok/bin/agent-host","../downloads/agent-host-1.2.3-linux-x86_64")
      XCTAssertEqual(f.versions,["grok":"1.2.3"])
      #if os(Linux)
      XCTAssertEqual(LinuxToolInventory.versions(home:f.home,roots:f.roots),f.versions)
      #endif
    }
    try isolated { f in
      try f.elf("home/downloads/agent-host-1.2.3-linux-aarch64",architecture:183)
      try f.link("home/.grok/bin/grok","agent-host")
      try f.link("home/.grok/bin/agent-host","../../downloads/agent-host-1.2.3-linux-aarch64")
      XCTAssertTrue(f.versions.isEmpty)
    }
    try isolated { f in
      try f.elf("home/.grok/downloads/grok-1.5.2-linux-aarch64",architecture:183)
      try f.link("home/.grok/bin/grok","../downloads/grok-1.5.2-linux-aarch64")
      XCTAssertEqual(f.versions,["grok":"1.5.2"])
    }
  }

  func testStandaloneCLIRequiresELFAndOwnVersionEvidence() throws {
    try isolated { f in
      let launch = "home/.local/bin/agy"
      try f.binary(launch)
      try f.write("home/.gemini/antigravity-cli/updater/last_check.timestamp","9999")
      XCTAssertTrue(f.versions.isEmpty)
      try f.elf(launch)
      XCTAssertEqual(f.versions,["agy":"Unknown"])
      let module = "github.com/google-antigravity/antigravity-cli"
      let own = "path\t"+module+"/cmd/agy\nmod\t"+module+"\tv1.6.4\ndep\tprivate-fixture\tv2.0.0\n"
      try f.elf(launch,build:own)
      XCTAssertEqual(f.versions,["agy":"1.6.4"])
      try f.elf(launch,build:own.replacingOccurrences(of:"/cmd/agy",with:"/cmd/other"))
      XCTAssertEqual(f.versions,["agy":"Unknown"])
      let old = "home/.grok/downloads/grok-linux-aarch64"
      try f.elf(old)
      try f.link("home/.grok/bin/grok","../downloads/grok-linux-aarch64")
      XCTAssertNil(f.versions["grok"])
      try f.elf(old,architecture:183)
      XCTAssertEqual(f.versions,["agy":"Unknown","grok":"Unknown"])
      #if os(Linux)
      XCTAssertEqual(LinuxToolInventory.launcher("grok",home:f.home)?.path,f.home.appendingPathComponent(".grok/bin/grok").path)
      XCTAssertEqual(LinuxToolInventory.launcher("agy",home:f.home)?.path,f.home.appendingPathComponent(".local/bin/agy").path)
      XCTAssertNil(LinuxToolInventory.launcher("other",home:f.home))
      #endif
    }
  }

  func testActiveNpmPackageAndSemanticBuildVersions() throws {
    try isolated { f in
      let root = "home/.local/lib/node_modules/"
      let copilot = root+"@github/copilot/"
      try f.write(copilot+"package.json",#"{"name":"@github/copilot","version":"1.2.3+build.55","bin":{"copilot":"./npm-loader.js"}}"#)
      XCTAssertTrue(f.versions.isEmpty)
      try f.binary(copilot+"npm-loader.js")
      try f.write(root+"@opencode/cli/package.json",#"{"name":"@opencode/cli","version":"v2.4.1","bin":{"opencode":"bin/opencode"}}"#)
      try f.binary(root+"@opencode/cli/bin/opencode")
      XCTAssertEqual(f.versions,["copilot":"1.2.3","opencode":"2.4.1"])
      try f.write(root+"opencode-ai/package.json",#"{"name":"opencode-ai","version":"1.8.0","bin":{"opencode":"bin/opencode"}}"#)
      try f.binary(root+"opencode-ai/bin/opencode")
      XCTAssertEqual(f.versions,["copilot":"1.2.3"])
      for raw in ["2.0.0-beta","2.0.0+","2.0.0+../path","1.2.3+build+more"] {
        try f.write(copilot+"package.json",#"{"name":"@github/copilot","version":"\#(raw)","bin":{"copilot":"npm-loader.js"}}"#)
        XCTAssertNil(f.versions["copilot"])
      }
      try f.write(copilot+"package.json",#"{"name":"@github/copilot","version":"2.0.0","bin":{"copilot":"../../opencode-ai/bin/opencode"}}"#)
      XCTAssertNil(f.versions["copilot"])
      try f.write(root+"@google/gemini-cli/package.json",#"{"name":"@google/gemini-cli","version":"0.66.0","bin":{"gemini":"bundle/gemini.js"}}"#)
      try f.binary(root+"@google/gemini-cli/bundle/gemini.js")
      try f.write(root+"@anthropic-ai/claude-code/package.json",#"{"name":"@anthropic-ai/claude-code","version":"2.3.0","bin":{"claude":"bin/claude.exe"}}"#)
      try f.binary(root+"@anthropic-ai/claude-code/bin/claude.exe")
      XCTAssertEqual(f.versions,["gemini":"0.66.0","claude":"2.3.0"])
    }
  }

  func testDebianRequiresInstalledStatusOwnershipVersionAndAppIdentity() throws {
    try isolated { f in
      let status = "var/lib/dpkg/status"
      func record(_ name:String,_ value:String,_ state:String = "install ok installed",maintainer:String = "Fixture") -> String {
        "Package: \(name)\nStatus: \(state)\nMaintainer: \(maintainer)\nVersion: \(value)\n\n"
      }
      let data = record("antigravity","1.2.3-42") + record("antigravity-app","2:2.1.1-1") +
        record("cursor","3.4.5-12","hold ok installed") + record("windsurf","4.1.0","deinstall ok config-files") +
        record("chatgpt","26.104.3-1",maintainer:"OpenAI <fixture@openai.com>") +
        record("claude-desktop","1.9.0-3",maintainer:"External wrapper") +
        record("llama.cpp","b7412-1") + record("zed-editor","2.3.1~rc1-1")
      try f.write(status,data)
      XCTAssertTrue(f.versions.isEmpty)
      for (package,executable) in [("antigravity","usr/share/antigravity/antigravity"),
                                  ("antigravity-app","usr/bin/antigravity-app"),("cursor","usr/share/cursor/cursor"),
                                  ("chatgpt","usr/bin/chatgpt"),("claude-desktop","usr/bin/claude-desktop"),
                                  ("windsurf","usr/share/windsurf/windsurf"),("llama.cpp","usr/bin/llama-cli"),
                                  ("zed-editor","usr/bin/zed-editor")] {
        try f.package(package,executable)
      }
      XCTAssertEqual(f.versions,["antigravity-ide":"1.2.3","antigravity":"2.1.1","cursor":"3.4.5",
                                 "chatgpt":"26.104.3","llama.cpp":"7412"])
      XCTAssertTrue(LinuxToolInventory.scan(home:f.home,roots:[]).isEmpty)
      try f.write("var/lib/dpkg/info/cursor.list","/usr/share/cursor/cursor.other\n")
      XCTAssertNil(f.versions["cursor"])
      try f.write(status,record("claude-desktop","2.1.0",maintainer:"Anthropic <fixture@anthropic.com>"))
      XCTAssertEqual(f.versions,["claude-desktop":"2.1.0"])
      try f.write(status,"Package: chatgpt\nStatus: install ok installed\nMaintainer: OpenAI\nVersion: 1.1.1\nVersion: 2.2.2\n")
      XCTAssertTrue(f.versions.isEmpty)
    }
  }

  func testFlatpakAndSnapRequireTheSelectedReleaseAndExecutable() throws {
    try isolated { f in
      let flatpak = "home/.local/share/flatpak/app/com.visualstudio.code/"
      let hash = String(repeating:"a",count:64), deployment = flatpak+"x86_64/stable/"+hash+"/"
      try f.app(deployment+"files/extra/vscode")
      try f.write(deployment+"metadata","[Application]\nname=com.visualstudio.code\n")
      XCTAssertTrue(f.versions.isEmpty)
      try f.link(flatpak+"current","x86_64/stable")
      try f.link(flatpak+"x86_64/stable/active",hash)
      XCTAssertEqual(f.versions,["vscode":"1.2.3"])
      try f.write(deployment+"metadata","[Application]\nname=other\n")
      XCTAssertTrue(f.versions.isEmpty)
      try f.app("snap/code/350/usr/share/code",version:"1.9.8")
      try f.write("snap/code/350/meta/snap.yaml","name: code\nversion: 'a7bc8d'\n")
      XCTAssertTrue(f.versions.isEmpty)
      try f.link("snap/code/current","350")
      XCTAssertEqual(f.versions,["vscode":"1.9.8"])
      try f.app("usr/share/code",version:"1.8.8")
      XCTAssertTrue(f.versions.isEmpty)
      try f.app("usr/share/code",version:"1.8.8",name:"unofficial-fork")
      XCTAssertEqual(f.versions,["vscode":"1.9.8"])
    }
  }

  func testRegisteredAppImageRequiresVersionedBinaryAndTypeMarker() throws {
    try isolated { f in
      let path = "home/Applications/LM-Studio-0.4.2-x64.AppImage"
      let file = "home/.local/share/applications/lm-studio.desktop"
      let entry = "[Desktop Entry]\nName=LM Studio\nType=Application\nX-AppImage-Version=0.4.2\nExec=\""+f.root.appendingPathComponent(path).path+"\" %U\n"
      try f.binary(path)
      try f.write(file,entry)
      XCTAssertTrue(f.versions.isEmpty)
      var bytes = Data(repeating:0,count:64)
      bytes.replaceSubrange(0...3,with:[0x7f,0x45,0x4c,0x46])
      bytes.replaceSubrange(8...10,with:[0x41,0x49,2])
      try f.write(path,bytes,executable:true)
      XCTAssertEqual(f.versions,["lmstudio":"0.4.2"])
      try f.write(file,entry.replacingOccurrences(of:"Version=0.4.2",with:"Version=0.4.3"))
      XCTAssertTrue(f.versions.isEmpty)
      try f.write(file,entry+"Hidden=true\n")
      XCTAssertTrue(f.versions.isEmpty)
      try f.write(file,entry+"X-AppImage-Version=8.8.8\n")
      XCTAssertTrue(f.versions.isEmpty)
    }
  }

  func testRedirectedRootsAndOversizedManifestsAreIgnored() throws {
    try isolated { f in
      try f.app("private/share/code")
      try f.link("usr/share","../private/share")
      try f.link("home/.local","../private")
      XCTAssertTrue(f.versions.isEmpty)
      try f.app("opt/code")
      try f.write("opt/code/resources/app/package.json",Data(repeating:32,count:524_289))
      XCTAssertTrue(f.versions.isEmpty)
    }
  }
  #endif
}
