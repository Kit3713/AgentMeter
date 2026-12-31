import Foundation
import XCTest
@testable import AgentMeterEngine

final class ToolUpdateTests:XCTestCase {
  private typealias Action = ToolUpdateCommand
  let now = 1_800_000_000
  private func request(_ tool:String,_ key:String? = nil) throws -> Action.Options {
    var flags = ["--start",tool,"--json"]
    if let key { flags += ["--review",key,"--apply"] }
    return try Action.Options(flags)
  }

  func testNoActionWithoutExactOneUseReview() throws {
    try FleetFixtures.isolated {
      var startCount = 0
      var installation = "2.1.1"
      var method = "claude-update"
      let source:(String) throws -> (String,ToolUpdate.Launch) = { _ in (installation,ToolUpdate.Launch(method)) }
      let start:(Action.Receipt) throws -> Void = { _ in startCount += 1 }
      func perform(_ tool:String,_ review:String? = nil,_ dt:Int = 0) throws -> Action.Receipt {
        try Action.local(request(tool,review),now:now+dt,inspect:source,launch:start)
      }
      let first = try perform("claude")
      XCTAssertEqual(first.state,.preview)
      XCTAssertTrue(FleetID.valid(first.id))
      XCTAssertTrue(Action.recent(now:now).isEmpty)
      XCTAssertEqual(Action.render(first)["expiresAt"] as? Int,now+120)
      XCTAssertThrowsError(try perform("grok",first.id))
      XCTAssertThrowsError(try perform("claude",first.id,-1))
      XCTAssertThrowsError(try perform("claude",first.id,120))
      installation = "2.1.2"
      XCTAssertThrowsError(try perform("claude",first.id))
      installation = "2.1.1"
      method = "brew-cask"
      XCTAssertThrowsError(try perform("claude",first.id))
      method = "claude-update"
      let current = try perform("claude",nil,1)
      XCTAssertThrowsError(try perform("claude",first.id,2))
      XCTAssertEqual(startCount,0)
      let record = try perform("claude",current.id,2)
      XCTAssertEqual(record.state,.started)
      XCTAssertEqual(Action.recent(now:now+3),[record])
      XCTAssertEqual(record.id,current.id)
      XCTAssertThrowsError(try perform("claude",current.id,3))
      XCTAssertEqual(startCount,1)
      let preview = Action.render(current), receipt = Action.render(record)
      for key in ["tool","id","method","installed","confirm","host"] {
        XCTAssertEqual(preview[key] as? String,receipt[key] as? String)
      }
      XCTAssertNil(receipt["machineID"])
      XCTAssertTrue(Action.text(preview).contains("update --start claude --review "+record.id+" --apply"))
      XCTAssertFalse(Action.text(receipt).contains("--apply"))
      XCTAssertFalse(Action.text(receipt).contains("successfully installed"))
    }
  }

  func testTamperFileReplacementAndBlockedDispatch() throws {
    try FleetFixtures.isolated {
      let file = support.appendingPathComponent("synthetic-updater")
      try ensureSupport()
      try Data([0,1,2]).write(to:file)
      let source:(String) throws -> (String,ToolUpdate.Launch) = { _ in ("Unknown",ToolUpdate.Launch("agy-update",file,["update"])) }
      var calls = 0
      let launch:(Action.Receipt) throws -> Void = { _ in calls += 1; throw ToolUpdate.unavailable }
      let first = try Action.local(request("agy"),now:now,inspect:source,launch:launch)
      let data = try JSONSerialization.data(withJSONObject:Action.render(first))
      XCTAssertFalse(String(decoding:data,as:UTF8.self).contains(file.lastPathComponent))
      XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("revision"))
      try Data([3,4,5,6]).write(to:file,options:.atomic)
      XCTAssertThrowsError(try Action.local(request("agy",first.id),now:now+1,inspect:source,launch:launch))
      XCTAssertEqual(calls,0)
      let second = try Action.local(request("agy"),now:now+2,inspect:source,launch:launch)
      for _ in 0..<2 {
        XCTAssertThrowsError(try Action.local(request("agy",second.id),now:now+3,inspect:source,launch:launch))
      }
      XCTAssertEqual(calls,1)
      XCTAssertEqual(Action.recent(now:now+4).first?.state,.blocked)
      try HubRole.write(Data("[]!".utf8),Action.file)
      XCTAssertThrowsError(try Action.local(request("agy"),now:now+4,inspect:source,launch:launch))
      XCTAssertEqual(calls,1)
    }
  }

  func testReporterAndControllerDispatchShareOneCooldownPerTool() throws {
    try FleetFixtures.isolated {
      try ToolUpdate.reserve("grok",now:now)
      try ToolUpdate.reserve("agy",now:now)
      XCTAssertThrowsError(try ToolUpdate.reserve("grok",now:now+119))
      try ToolUpdate.reserve("grok",now:now+120)
      XCTAssertThrowsError(try ToolUpdate.reserve("unlisted",now:now+120))
    }
  }

  func testNoFreeFormExecutionAndNoFallThroughBetweenMachines() throws {
    try FleetFixtures.isolated {
      let key = FleetID.make()
      for args in [["--start"],["--start","agentmeter"],["--start","grok update"],
                   ["--start","claude","--apply"],["--start","claude","--review",key],
                   ["--start","claude","--review","bad","--apply"],
                   ["--start","agy","--refresh"],["--start","grok","--all"],
                   ["--start","grok","--machine","../self"],["--start","claude","--start","codex"],
                   ["--tool","grok","--apply"],["--review",key,"--apply"],
                   ["--start","claude","--machine","absent"],
                   ["--start","grok","--machine",key],["--start","claude","--json"]] {
        XCTAssertThrowsError(try EngineRouter.query(["update"] + args,now:now),args.joined(separator:" "))
      }
      XCTAssertNil(IndexMetadata(Action.file.path))
      XCTAssertFalse(ToolUpdate.canPush("download",tool:"grok"))
      XCTAssertFalse(ToolUpdate.canPush("grok-update",tool:"claude"))
      XCTAssertFalse(ToolUpdate.canPush("winget",tool:"lmstudio"))
      XCTAssertFalse(ToolUpdate.canPush("brew-cask",tool:"gemini"))
      XCTAssertFalse(ToolUpdate.canPush("brew-formula",tool:"codex"))
      XCTAssertNil(ToolUpdate.resolve("claude",installed:"1.9.0",verify:false))
    }
  }

  func testExpandedInventoryIncludesManualAppsAndUnknownLauncherWithoutFalseComparisons() throws {
    try FleetFixtures.isolated {
      let versions = ["agy":"Unknown","grok":"1.0.40","antigravity":"2.3.1","antigravity-ide":"2.7.0",
                      "gemini-desktop":"1.2.3.4","windsurf":"2.2.0","opencode":"1.9.6"]
      let catalog = ReleaseCatalog(asOf:now,versions:["agy":"2.0.0","antigravity":"2.3.2",
                                                     "opencode":"2.7.0","gemini-desktop":"1.2.3.4"])
      for (source,platform) in [("local","macOS"),("cached","Windows"),("cached","Linux"),("shared","macOS")] {
        let raw:ObjectMap = ["tools":versions,"platform":platform,"asOf":now,"version":"0.9.3"]
        let data:ObjectMap = ["doctor":raw,"source":source,"machineID":FleetFixtures.south,
                              "fresh":true,"expiresAt":now+20,"freshUntil":now+10]
        let view = UpdateCenter.Context(data,catalog:catalog,now:now).render(now:now)
        let rows = try XCTUnwrap(view["items"] as? [ObjectMap])
        XCTAssertTrue(rows.allSatisfy { $0["canStart"] as? Bool == false })
        if source == "shared" { XCTAssertEqual(rows.count,1); continue }
        XCTAssertEqual(rows.count,9+versions.count)
        func tool(_ id:String) -> ObjectMap { rows.first { $0["id"] as? String == id } ?? [:] }
        XCTAssertEqual(tool("agy")["state"] as? String,"unknown")
        XCTAssertEqual(tool("grok")["installed"] as? String,"1.0.40")
        XCTAssertEqual(tool("antigravity")["state"] as? String,platform == "macOS" ? "available":"manual")
        XCTAssertEqual(tool("antigravity")["latest"] as? String,platform == "macOS" ? "2.3.2":nil)
        XCTAssertEqual(tool("antigravity-ide")["installed"] as? String,"2.7.0")
        XCTAssertEqual(tool("opencode")["state"] as? String,"unknown")
        XCTAssertEqual(tool("windsurf")["canCheck"] as? Bool,false)
        XCTAssertTrue(rows.allSatisfy { ($0["guideURL"] as? String)?.hasPrefix("https://") == true })
      }
    }
  }

  #if os(macOS) || os(Linux)
  func testBrewRequiresAnExactActiveVersionAndTrustedSourceReceipt() throws {
    let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    defer { try? fm.removeItem(at:base) }
    let tool = "Caskroom/codex/2.1.0/bin/codex"
    let proof = "Caskroom/codex/.metadata/INSTALL_RECEIPT.json"
    func create(_ leaf:String,_ text:String) throws {
      let path = base.appendingPathComponent(leaf)
      try fm.createDirectory(at:path.deletingLastPathComponent(),withIntermediateDirectories:true)
      try Data(text.utf8).write(to:path)
      try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:path.path)
    }
    try create(tool,"fixture")
    try create("bin/brew","fixture")
    try create("Library/Homebrew/brew.sh","fixture")
    try fm.createSymbolicLink(atPath:base.appendingPathComponent("bin/codex").path,withDestinationPath:"../"+tool)
    try fm.createDirectory(at:base.appendingPathComponent("Caskroom/codex/.metadata/2.1.0"),withIntermediateDirectories:true)
    func match() -> ToolUpdate.Launch? { ToolUpdate.brew("codex",installed:"2.1.0",roots:[base]) }
    XCTAssertNil(match())
    try create(proof,#"{"source":{"tap":"unrelated","version":"2.1.0"}}"#)
    XCTAssertNil(match())
    try create(proof,#"{"source":{"tap":"homebrew/cask","version":"1.0.0"}}"#)
    XCTAssertNil(match())
    try create(proof,#"{"source":{"tap":"homebrew/cask","version":"2.1.0"}}"#)
    XCTAssertEqual(match()?.arguments,["upgrade","--cask","codex"])
    XCTAssertNil(ToolUpdate.brew("codex",installed:"2.1.1",roots:[base]))
    try fm.setAttributes([.posixPermissions:0o777],ofItemAtPath:base.appendingPathComponent("bin/brew").path)
    XCTAssertNil(match())
  }
  #endif

  func testPublisherReleaseIdentityAndSpectrum() throws {
    var record = ReleaseCatalog(asOf:now)
    for (key,(token,host)) in ReleaseCatalog.macCasks {
      let raw:ObjectMap = ["token":token,"tap":"homebrew/cask","homepage":"https://"+host+"/","version":"2.43.1,4567",
                           "deprecated":false,"disabled":false]
      for (field,value) in [("token","other" as Any),("tap","test"),("homepage","https://"+host+".invalid"),
                            ("disabled",true),("deprecated",true),("version","2.43.1-beta"),
                            ("version","2.43.1,path"),("version","2.43.1,4;command")] {
        var bad = raw
        bad[field] = value
        record.accept(key,data:try JSONSerialization.data(withJSONObject:bad))
        XCTAssertNil(record.versions[key])
      }
      record.accept(key,data:try JSONSerialization.data(withJSONObject:raw))
      XCTAssertEqual(record.versions[key],"2.43.1")
    }
    record.accept("vscode",data:Data(#"["1.0.1","2.0.1"]"#.utf8))
    XCTAssertNil(record.versions["vscode"])
    record.accept("vscode",data:Data(#"["2.0.1","1.0.1","0.10.6-release","0.8.0-preview"]"#.utf8))
    XCTAssertEqual(record.versions["vscode"],"2.0.1")
    var editor = ["version":"3.3.0","commitSha":String(repeating:"1",count:40),
                  "downloadUrl":"https://downloads.cursor.com.invalid/release"]
    record.accept("cursor",data:try JSONSerialization.data(withJSONObject:editor))
    XCTAssertNil(record.versions["cursor"])
    editor["downloadUrl"] = "https://downloads.cursor.com/release"
    record.accept("cursor",data:try JSONSerialization.data(withJSONObject:editor))
    XCTAssertEqual(record.versions["cursor"],"3.3.0")
    let internalKeys = Set(ReleaseCatalog.channelKeys("grok") + ReleaseCatalog.channelKeys("agy"))
    XCTAssertEqual(Set(ReleaseHTTP.catalogs.keys).subtracting(UpdateCenter.sources),internalKeys)
    XCTAssertTrue(UpdateCenter.sources.contains("grok"))
    XCTAssertEqual(Set(UpdateCenter.sources),Set(DeveloperDiagnostics.names.keys).union(["agentmeter"]))
  }
}
