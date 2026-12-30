import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

final class DeveloperToolsTests:XCTestCase {
  private struct Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    var home:URL { root.appendingPathComponent("home",isDirectory:true) }
    var brew:URL { root.appendingPathComponent("opt/homebrew",isDirectory:true) }
    var apps:URL { root.appendingPathComponent("Applications",isDirectory:true) }
    var dpkg:URL { root.appendingPathComponent("var/lib/dpkg",isDirectory:true) }

    func write(_ path:String,_ data:Data,executable:Bool = false) throws {
      let file = root.appendingPathComponent(path)
      try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
      try data.write(to:file)
      #if !os(Windows)
      if executable { try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:file.path) }
      #endif
    }
    func binary(_ path:String) throws {
      try write(path,Data("synthetic executable marker".utf8),executable:true)
    }
    func link(_ path:String,_ target:String) throws {
      let link = root.appendingPathComponent(path)
      try fm.createDirectory(at:link.deletingLastPathComponent(),withIntermediateDirectories:true)
      try fm.createSymbolicLink(atPath:link.path,withDestinationPath:target)
    }
    func node(_ base:String,_ name:String,_ tool:String,_ script:String,_ version:String) throws {
      let fields:ObjectMap = ["name":name,"version":version,"bin":[tool:script],"private-note":"not exported"]
      try write(base+"/"+name+"/package.json",try JSONSerialization.data(withJSONObject:fields))
      try binary(base+"/"+name+"/"+script)
    }
    func versions() -> [String:String] {
      DeveloperTools.installed(home:home,prefixes:[brew],applications:[apps],debian:dpkg)
    }
  }
  private func isolated(_ block:(Fixture) throws -> Void) throws {
    let fixture = Fixture()
    try fm.createDirectory(at:fixture.home,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:fixture.root) }
    try block(fixture)
  }

  func testOnlyNumericVersionsCanEscape() {
    XCTAssertEqual(DeveloperTools.version("v2.3.4"),"2.3.4")
    XCTAssertEqual(DeveloperTools.version("0.99.0.1"),"0.99.0.1")
    XCTAssertEqual(DeveloperTools.version("b1234",build:true),"1234")
    for invalid in ["", "v", "b1234", "3..2", "0.0.0", "2.0.3 beta", "0.1.2/path",
                    "1.2.03","1.2.3\n","1.2.3+private","1.2.3-alpha","1.2.3.4.5","1.2.1234567"] {
      XCTAssertNil(DeveloperTools.version(invalid),invalid)
    }
  }

  #if !os(Windows)
  func testActiveNativeLauncherWinsOverUnusedNewerCopies() throws {
    try isolated { f in
      try f.binary("home/.local/share/claude/versions/2.1.6")
      try f.binary("home/.local/share/claude/versions/2.9.7")
      try f.binary("home/.codex/packages/standalone/releases/0.121.4-aarch64-apple-darwin/bin/codex")
      XCTAssertTrue(f.versions().isEmpty)
      try f.link("home/.local/bin/claude","../share/claude/versions/2.1.6")
      try f.link("home/.codex/packages/standalone/current","releases/0.121.4-aarch64-apple-darwin")
      try f.node("opt/homebrew/lib/node_modules","@openai/codex","codex","bin/codex.js","0.100.0")
      XCTAssertEqual(f.versions(),["claude":"2.1.6","codex":"0.121.4"])
    }
  }

  func testBrewCasksFormulaAndNpmSelectedLinksNeedNoShellEnvironment() throws {
    try isolated { f in
      try f.binary("opt/homebrew/Caskroom/claude-code/2.1.11/claude")
      try f.link("opt/homebrew/bin/claude","../Caskroom/claude-code/2.1.11/claude")
      try f.binary("opt/homebrew/Caskroom/codex/0.119.0/bin/codex")
      try f.link("opt/homebrew/bin/codex","../Caskroom/codex/0.119.0/bin/codex")
      try f.binary("opt/homebrew/Cellar/llama.cpp/b6480_1/bin/llama-server")
      try f.link("opt/homebrew/bin/llama-server","../Cellar/llama.cpp/b6480_1/bin/llama-server")
      try f.node("opt/homebrew/lib/node_modules","@google/gemini-cli","gemini","dist/index.js","0.24.0")
      try f.link("opt/homebrew/bin/gemini","../lib/node_modules/@google/gemini-cli/dist/index.js")
      XCTAssertEqual(f.versions(),["claude":"2.1.11","codex":"0.119.0","llama.cpp":"6480","gemini":"0.24.0"])
    }
    try isolated { f in
      try f.node("home/.nvm/versions/node/v22.4.0/lib/node_modules","@openai/codex","codex","bin/codex.js","0.125.0")
      try f.link("home/.local/bin/codex","../../.nvm/versions/node/v22.4.0/lib/node_modules/@openai/codex/bin/codex.js")
      XCTAssertEqual(f.versions(),["codex":"0.125.0"])
    }
  }

  func testBundleIdentityAndRegisteredDebianStatus() throws {
    try isolated { f in
      func app(_ name:String,_ identifier:String,_ version:String) throws {
        let path = "Applications/"+name+".app/Contents"
        let fields = ["CFBundleIdentifier":identifier,"CFBundlePackageType":"APPL",
                      "CFBundleShortVersionString":version,"CFBundleExecutable":name]
        try f.write(path+"/Info.plist",try PropertyListSerialization.data(fromPropertyList:fields,format:.binary,options:0))
        try f.binary(path+"/MacOS/"+name)
      }
      try app("LM Studio","ai.elementlabs.lmstudio","0.3.27")
      try app("Ollama","com.electron.ollama","0.12.1")
      XCTAssertEqual(f.versions(),["lmstudio":"0.3.27","ollama":"0.12.1"])
      try app("LM Studio","wrong.product","0.3.27")
      XCTAssertNil(f.versions()["lmstudio"])
      let status = """
        Package: ollama
        Status: install ok installed
        Version: 0.12.1-1

        Package: claude-code
        Status: deinstall ok config-files
        Version: 2.0.4
        """
      try f.write("var/lib/dpkg/status",Data(status.utf8))
      XCTAssertTrue(DeveloperTools.debianVersions(f.dpkg,roots:[f.brew]).isEmpty)
      try f.binary("opt/homebrew/bin/ollama")
      try f.binary("opt/homebrew/bin/claude")
      XCTAssertEqual(DeveloperTools.debianVersions(f.dpkg,roots:[f.brew]),["ollama":"0.12.1"])
    }
  }

  func testRedirectedMetadataAndProjectShimsAreIgnored() throws {
    try isolated { f in
      try f.binary("home/project/2.1.3")
      try f.link("home/.local/bin/claude","../../project/2.1.3")
      try f.node("home/project/node_modules","@openai/codex","codex","bin/codex.js","0.140.0")
      try f.link("home/.local/bin/codex","../../project/node_modules/@openai/codex/bin/codex.js")
      try f.binary("opt/homebrew/lib/node_modules/@openai/codex/bin/codex.js")
      try f.link("opt/homebrew/lib/node_modules/@openai/codex/package.json",
                 f.home.appendingPathComponent("project/node_modules/@openai/codex/package.json").path)
      XCTAssertTrue(f.versions().isEmpty)
    }
  }
  #endif

  func testWindowsNpmLayoutAndBoundedPythonMetadata() throws {
    try isolated { f in
      let base = "home/AppData/Roaming/npm/node_modules"
      try f.node(base,"@openai/codex","codex","bin/codex.js","0.90.3")
      try f.node(base,"@anthropic-ai/claude-code","claude","cli.js","2.1.3")
      let site = "opt/homebrew/lib/python3.12/site-packages/"
      for (folder,name,id) in [("vllm","vllm","0.9.1"),("mlx_lm","mlx-lm","0.20.6")] {
        try f.write(site+folder+"/__init__.py",Data("private-code".utf8))
        let separator = folder == "mlx_lm" ? "\r\n" : "\n"
        let fields = ["Metadata-Version: 2.4","Name: "+name,"Version: "+id,"","private text"]
        try f.write(site+folder+"-"+id+".dist-info/METADATA",Data(fields.joined(separator:separator).utf8))
      }
      XCTAssertEqual(f.versions(),["codex":"0.90.3","claude":"2.1.3","vllm":"0.9.1","mlx-lm":"0.20.6"])
      try f.write(base+"/@openai/codex/package.json",Data(repeating:32,count:131073))
      try f.write(site+"vllm-0.9.1.dist-info/METADATA",Data("Name: wrong\nVersion: 0.9.1".utf8))
      XCTAssertNil(f.versions()["codex"])
      XCTAssertNil(f.versions()["vllm"])
    }
  }

  func testGoVersionComesOnlyFromBoundedOllamaBuildMetadata() throws {
    try isolated { f in
      let path = "home/.local/bin/ollama"
      let url = f.root.appendingPathComponent(path)
      var blob = [UInt8](repeating:0,count:640)
      func little(_ offset:Int,_ n:Int) {
        for i in 0..<4 { blob[offset+i] = UInt8(truncatingIfNeeded:n>>(8*i)) }
      }
      blob.replaceSubrange(0..<7,with:[0x7f,69,76,70,2,1,1])
      little(40,64)
      blob[58] = 64
      blob[60] = 3
      blob[62] = 1
      little(64*2+24,256)
      little(64*2+32,32)
      little(64*3,1)
      little(64*3+24,320)
      little(64*3+32,320)
      let label = Array(".go.buildinfo\u{0}".utf8)
      blob.replaceSubrange(257..<(257+label.count),with:label)
      let magic = [UInt8(255)]+Array(" Go buildinf:".utf8)
      blob.replaceSubrange(320..<(320+magic.count),with:magic)
      blob[335] = 2
      let metadata = Array("path\tgithub.com/ollama/ollama\nbuild\t-ldflags=\"-X=github.com/ollama/ollama/version.Version=0.14.2\"".utf8)
      blob.replaceSubrange(352..<(352+metadata.count),with:metadata)
      try f.write(path,Data(blob))
      XCTAssertEqual(DeveloperTools.ollamaBuild(url),"0.14.2")
      blob[335] = 0
      try f.write(path,Data(blob))
      XCTAssertNil(DeveloperTools.ollamaBuild(url))
      blob[335] = 2
      little(64*3+32,999999)
      try f.write(path,Data(blob))
      XCTAssertNil(DeveloperTools.ollamaBuild(url))
      try f.write(path,Data(metadata))
      XCTAssertNil(DeveloperTools.ollamaBuild(url))
    }
  }
}
