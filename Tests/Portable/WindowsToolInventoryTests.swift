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
}
