import Foundation
import XCTest
@testable import AgentMeterEngine

final class WindowsToolInventoryTests:XCTestCase {
  private typealias Inventory = WindowsToolInventory

  func testProjectionAcceptsOnlyNumericReleaseAndBuildMetadata() {
    XCTAssertEqual(Inventory.release("v2.43.1+4643048328658944"),"2.43.1")
    XCTAssertEqual(Inventory.release("0.40.26+0123"),"0.40.26")
    XCTAssertEqual(Inventory.release("26.1102.1407.52"),"26.1102.1407.52")
    XCTAssertEqual(Inventory.release("b10293",build:true),"10293")
    XCTAssertNil(Inventory.release("1.2.3",build:true))
    for invalid in ["","0.0.0","1.02.3","1.2-beta","1.2.3+","1.2.3+4+5","1.2.3+private",
                    "1.2.3+１２","1.2.3+12345678901234567","file:///private","1.2.3\n","1.2.3\u{0}"] {
      XCTAssertNil(Inventory.release(invalid))
    }
  }

  func testCurrentAndOlderNPMCommandsRequireAnExactIdentityAndRealEntryFile() throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:root) }
    let cases = [("claude","@anthropic-ai/claude-code","bin/claude.exe"),
                 ("codex","@openai/codex","bin/codex.js"),
                 ("gemini","@google/gemini-cli","bundle/gemini.js"),
                 ("opencode","opencode-ai","bin/opencode.exe"),
                 ("copilot","@github/copilot","npm-loader.js")]
    var expected = [String:String]()
    for (id,name,entry) in cases {
      let package = root.appendingPathComponent("node_modules/"+name)
      let binary = package.appendingPathComponent(entry)
      try fm.createDirectory(at:binary.deletingLastPathComponent(),withIntermediateDirectories:true)
      func write(_ actual:String,_ command:String,_ version:String = "v1.2.3+400") throws {
        let fields:ObjectMap = ["name":actual,"version":version,"bin":[id:command],
                                "description":"Private details","scripts":["install":"never execute"]]
        try JSONSerialization.data(withJSONObject:fields).write(to:package.appendingPathComponent("package.json"))
      }
      try write(name,entry)
      XCTAssertEqual(Inventory.nodeTools(root),expected)
      try Data("Synthetic package entry".utf8).write(to:binary)
      try write("other",entry)
      XCTAssertEqual(Inventory.nodeTools(root),expected)
      try write(name,"../"+entry)
      XCTAssertEqual(Inventory.nodeTools(root),expected)
      try write(name,entry,"private")
      XCTAssertEqual(Inventory.nodeTools(root),expected)
      try write(name,"./"+entry)
      expected[id] = "1.2.3"
      XCTAssertEqual(Inventory.nodeTools(root),expected)
    }
    for (id,name,entry) in [("claude","@anthropic-ai/claude-code","cli.js"),
                            ("gemini","@google/gemini-cli","dist/index.js"),
                            ("opencode","opencode-ai","bin/opencode")] {
      let folder = root.appendingPathComponent("node_modules/"+name)
      let file = folder.appendingPathComponent(entry)
      try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
      try Data("Old synthetic command".utf8).write(to:file)
      let metadata:ObjectMap = ["name":name,"version":"1.1.0","bin":entry]
      try JSONSerialization.data(withJSONObject:metadata).write(to:folder.appendingPathComponent("package.json"))
      expected[id] = "1.1.0"
    }
    XCTAssertEqual(Inventory.nodeTools(root),expected)
    // Public capture with a fixture home must never query the current
    // user's actual app registrations, even on a native Windows test host.
    XCTAssertTrue(Inventory.versions(home:root,roots:[root]).isEmpty)
    XCTAssertNil(expected["codex-desktop"])
    XCTAssertNil(expected["claude-desktop"])
    XCTAssertNil(expected["gemini-desktop"])
  }

  func testOversizedAndRedirectedMetadataIsIgnored() throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    let package = root.appendingPathComponent("node_modules/@github/copilot")
    try fm.createDirectory(at:package,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:root) }
    let metadata = package.appendingPathComponent("package.json")
    let entry = package.appendingPathComponent("npm-loader.js")
    try Data("synthetic".utf8).write(to:entry)
    var bytes = Data(#"{"name":"@github/copilot","version":"1.2.3","bin":"npm-loader.js"}"#.utf8)
    bytes.append(Data(repeating:32,count:131072))
    try bytes.write(to:metadata)
    XCTAssertTrue(Inventory.nodeTools(root).isEmpty)
    #if !os(Windows)
    try fm.removeItem(at:metadata)
    let other = root.appendingPathComponent("redirect.json")
    try Data(#"{"name":"@github/copilot","version":"1.2.3","bin":"npm-loader.js"}"#.utf8).write(to:other)
    try fm.createSymbolicLink(at:metadata,withDestinationURL:other)
    XCTAssertTrue(Inventory.nodeTools(root).isEmpty)
    #endif
  }

  // No executable instructions. Only a synthetic console image header.
  private func header(arm:Bool = false) -> Data {
    var bytes = Data(count:4096)
    bytes[0] = 0x4d
    bytes[1] = 0x5a
    let pe = 128
    bytes[0x3c] = UInt8(pe)
    bytes[pe] = 0x50
    bytes[pe+1] = 0x45
    bytes[pe+4] = 0x64
    bytes[pe+5] = arm ? 0xaa : 0x86
    bytes[pe+6] = 1
    bytes[pe+20] = 240
    bytes[pe+22] = 2
    bytes[pe+24] = 0x0b
    bytes[pe+25] = 2
    bytes[pe+41] = 16
    bytes[pe+92] = 3
    return bytes
  }

  func testRecognizedLaunchersWithoutVersionsConferNoUpdateRights() throws {
    try FleetFixtures.isolated {
      let agy = home.appendingPathComponent("AppData/Local/agy/bin/agy.exe")
      let grok = home.appendingPathComponent(".grok/bin/grok.exe")
      for file in [agy,grok] {
        try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
      }
      for index in [0,0x3c,128,132,134,148,150,152,169,220] {
        var bad = header()
        bad[index] = 0
        try bad.write(to:agy)
        XCTAssertTrue(Inventory.standalone(home:home,registered:[:]).isEmpty)
      }
      var invalidHeader = header()
      invalidHeader[0x3f] = 255
      try invalidHeader.write(to:grok)
      XCTAssertTrue(Inventory.standalone(home:home,registered:[:]).isEmpty)
      try header(arm:true).write(to:agy)
      try header().write(to:grok)
      let found = Inventory.standalone(home:home,registered:[:])
      XCTAssertEqual(found,["agy":"Unknown","grok":"Unknown"])
      XCTAssertNil(FleetToolUpgrade.methods(found,platform:"Windows",resolve:{ _,_ in
        XCTFail("Unknown versions cannot reach update resolution")
        return "winget"
      }))
      let registered = ["agy":"1.6.4","grok":"1.0.121","antigravity":"2.43.1"]
      XCTAssertEqual(Inventory.standalone(home:home,registered:registered),registered)
      #if !os(Windows)
      try fm.removeItem(at:agy)
      try fm.createSymbolicLink(at:agy,withDestinationURL:grok)
      XCTAssertNil(Inventory.standalone(home:home,registered:[:])["agy"])
      #endif
    }
  }

  func testWindowsTimestampRetainsTheFinal100Nanoseconds() throws {
    let stamp = try XCTUnwrap(Inventory.Stamp.windows(length:7,ticks:134_444_736_009_999_999))
    XCTAssertEqual(stamp.modified.secs_since_epoch,1_800_000_000)
    XCTAssertEqual(stamp.modified.nanos_since_epoch,999_999_900)
    XCTAssertNil(Inventory.Stamp.windows(length:7,ticks:0))
    XCTAssertNil(Inventory.Stamp.windows(length:0,ticks:134_444_736_000_000_000))
  }

  func testUnifiedGrokRequiresTheActiveSwitchAndMatchingExecutableCopies() throws {
    try FleetFixtures.isolated {
      let folder = home.appendingPathComponent(".grok/bin")
      try fm.createDirectory(at:folder,withIntermediateDirectories:true)
      let source = folder.appendingPathComponent("agent-host.exe")
      let launcher = folder.appendingPathComponent("grok.exe")
      let version = folder.appendingPathComponent("agent-host.version")
      let record = home.appendingPathComponent(".grok/channel-switch.json")
      try header().write(to:source)
      try Data("2.1.35\n".utf8).write(to:version)
      func detected(_ registered:[String:String] = [:]) -> String? {
        Inventory.standalone(home:home,registered:registered)["grok"]
      }
      XCTAssertNil(detected())
      try header().write(to:launcher)
      XCTAssertEqual(detected(),"Unknown")
      func stamp(_ file:URL,adjust:UInt64 = 0) throws -> ObjectMap {
        let s = try XCTUnwrap(Inventory.Stamp.read(file,under:home))
        return ["len":s.len,"modified":["secs_since_epoch":s.modified.secs_since_epoch,
          "nanos_since_epoch":s.modified.nanos_since_epoch+adjust]]
      }
      func write(_ channel:String = "unified",sourceOffset:UInt64 = 0,copyOffset:UInt64 = 0) throws {
        let copies:ObjectMap = ["source":try stamp(source,adjust:sourceOffset),
          "grok":[try stamp(launcher,adjust:200),try stamp(launcher,adjust:copyOffset)]]
        let receipt:ObjectMap = ["binary":"agent-host","channel":channel,"copied":copies,
                                 "previous_target":"private never read","previous_channel":"private"]
        try JSONSerialization.data(withJSONObject:receipt).write(to:record)
      }
      try write()
      XCTAssertEqual(detected(),"2.1.35")
      XCTAssertEqual(detected(["grok":"1.0.120"]),"Unknown")
      XCTAssertEqual(detected(["grok":"2.1.35.0"]),"2.1.35")
      try write("unified-alpha")
      XCTAssertEqual(detected(),"Unknown")
      try write(sourceOffset:100)
      XCTAssertEqual(detected(),"Unknown")
      try write(copyOffset:100)
      XCTAssertEqual(detected(),"Unknown")
      try write()
      for raw in ["1.0.122","2.1.35+12","2.1.35-alpha","2.1.35\nextra","2.1.35.1",String(repeating:"1",count:33)] {
        try Data(raw.utf8).write(to:version)
        XCTAssertEqual(detected(),"Unknown")
      }
      try Data("2.1.35\n".utf8).write(to:version)
      try header(arm:true).write(to:launcher)
      try write()
      XCTAssertEqual(detected(),"Unknown")
      try fm.removeItem(at:source)
      XCTAssertEqual(detected(),"Unknown")
    }
  }
}
