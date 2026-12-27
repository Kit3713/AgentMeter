import Foundation
import XCTest
@testable import AgentMeterEngine

final class ProfileSettingsTests: IndexFixture {
  func testStatusLineSelectionByDirectoryWithMissingProjectsAndConflictingProfiles() throws {
    try isolated { root in
      let folder = root.appendingPathComponent("Second Profile")
      try fm.createDirectory(at:folder,withIntermediateDirectories:true)
      let account = Source(label:"Other", key:"P0123456789AB", kind:1,
                           path:folder.appendingPathComponent("projects").path,enabled:true)
      let context = EngineContext(home:root,support:support,sources:Source.defaults+[account])
      try EngineContext.$active.withValue(context) {
        XCTAssertEqual(try ClaudeFeed.profile([],config:nil),1)
        XCTAssertEqual(try ClaudeFeed.profile([],config:folder.path+"/."),5)
        let selected = try QuotaBridge.run(["select-profile"],now:now,payload:["config":folder.path])
        XCTAssertEqual(selected["key"] as? String,account.key)
        XCTAssertEqual(selected.count,1)
        XCTAssertEqual(try ClaudeFeed.profile(["--account","CC"],config:folder.path),1)
        for name in ["", "relative", root.appendingPathComponent("unknown").path] {
          XCTAssertThrowsError(try ClaudeFeed.profile([],config:name))
        }
        var duplicate = account
        duplicate.key = "PFFEEDDCCBBAA"
        let invalid = EngineContext(home:root,support:support,sources:sources+[duplicate])
        try EngineContext.$active.withValue(invalid) {
          XCTAssertThrowsError(try ClaudeFeed.profile([],config:folder.path))
        }
      }
    }
  }

  func testLegacyMigrationRoundTripAndIdentityChanges() throws {
    try isolated { root in
      let folder = root.appendingPathComponent("Second Account/projects")
      try fm.createDirectory(at:folder,withIntermediateDirectories:true)
      let directory = root.appendingPathComponent("qt")
      try fm.createDirectory(at:directory,withIntermediateDirectories:true)
      let file = directory.appendingPathComponent("accounts.json")
      let rows:[ObjectMap] = [
        ["key":"CC","folder":sources[1].url.path,"link":"1234567890abcdef"],
        ["key":"P123456789ABC","kind":1,"label":"Other","folder":folder.path,"link":""]
      ]
      try JSONSerialization.data(withJSONObject:rows).write(to:file)
      let profiles = try ProfileSettings.desktop(directory)
      XCTAssertEqual(profiles[1].fleetID,"1234567890abcdef")
      XCTAssertEqual(profiles.last?.label,"Other")
      let context = EngineContext(home:root,support:support,sources:profiles,quotaStorage:directory)
      try EngineContext.$active.withValue(context) {
        let data = try ProfileSettings.desktopRows(directory)
        XCTAssertEqual((data["profiles"] as? [ObjectMap])?.count,5)
        XCTAssertThrowsError(try ProfileSettings.edit(["link","Other","1234567890abcdef"]))
        let before = try Data(contentsOf:file)
        XCTAssertThrowsError(try ProfileSettings.edit(["add","claude","Collision",folder.path]))
        XCTAssertEqual(try Data(contentsOf:file),before)
        _ = try ProfileSettings.edit(["remove","Other"])
        let new = try ProfileSettings.edit(["add","claude","Other",folder.path])
        XCTAssertNotEqual(new["account"] as? String,"P123456789ABC")
        XCTAssertTrue((new["statusLine"] as? String)?.hasPrefix("agentmeter statusline --account P") == true)
        XCTAssertEqual(try ProfileSettings.desktop(directory).last?.key,new["account"] as? String)
        let lock = file.appendingPathExtension("lock")
        try Data().write(to:lock)
        XCTAssertThrowsError(try ProfileSettings.edit(["remove","Other"]))
      }
    }
  }

  func testInvalidFilesArePreservedAndReservedFoldersCannotOverlap() throws {
    try isolated { root in
      let directory = root.appendingPathComponent("qt")
      try fm.createDirectory(at:directory,withIntermediateDirectories:true)
      let file = directory.appendingPathComponent("accounts.json")
      let bad = Data("broken".utf8)
      try bad.write(to:file)
      let context = EngineContext(home:root,support:support,sources:Source.defaults,quotaStorage:directory)
      try EngineContext.$active.withValue(context) {
        XCTAssertThrowsError(try ProfileSettings.edit(["link","CC"]))
        XCTAssertEqual(try Data(contentsOf:file),bad)
        XCTAssertFalse(ProfileSettings.distinctFolder(root.appendingPathComponent(".claude"),from:sources))
        XCTAssertFalse(ProfileSettings.distinctFolder(root.appendingPathComponent(".gemini/antigravity/conversations/test"),from:sources))
        XCTAssertTrue(ProfileSettings.validLabel("Local AI",in:sources,kind:6))
        XCTAssertFalse(ProfileSettings.validLabel("Local AI",in:sources,kind:0))
        for name in ["", "CV\n", "CC", "codex", "Gemini", "Claude", "bad ", "Mixed/Path"] {
          XCTAssertFalse(ProfileSettings.validLabel(name,in:sources))
        }
      }
    }
  }
}

extension ProfileSettingsTests {
  func testDedicatedLocalSelectionAlsoProtectsExistingProviderPickers() throws {
    try isolated { root in
      let other = root.appendingPathComponent("archive/logs")
      let cloud = root.appendingPathComponent(".agentmeter/feeds/Cloud")
      for folder in [other,cloud] { try fm.createDirectory(at:folder,withIntermediateDirectories:true) }
      for kind in [0,1,2,4,5,6] {
        let leaf = kind == 1 ? "projects" : "sessions"
        let url = other.appendingPathComponent(leaf)
        try fm.createDirectory(at:url,withIntermediateDirectories:true)
        XCTAssertEqual(try ProfileSettings.newProfile(kind:kind,label:"Imported",url:url,list:Source.defaults).kind,kind)
      }
      for dir in [root, support, cloud, cloud.deletingLastPathComponent()] {
        XCTAssertThrowsError(try LocalCommand.folder(dir,in:Source.defaults))
      }
      let desktop = EngineContext(home:root,support:support,sources:Source.defaults,
                                  quotaStorage:root.appendingPathComponent("qt"))
      try EngineContext.$active.withValue(desktop) {
        let preview = try EngineRouter.query(["local-config","--folder",other.path])
        XCTAssertEqual(preview["folder"] as? String,other.resolvingSymlinksInPath().path)
        XCTAssertEqual((preview["status"] as? [String:Bool])?["readable"],true)
        XCTAssertThrowsError(try EngineRouter.query(["local","--folder",other.path]))
        XCTAssertFalse(fm.fileExists(atPath:Source.file.path))
      }
    }
  }

  #if os(macOS) || os(Linux)
  func testLocalConfigurationSwitchAndDisconnectPreserveOriginals() throws {
    try isolated { root in
      let first = root.appendingPathComponent("Library/test-models")
      let second = root.appendingPathComponent("Another Model")
      let marker = Data("retained".utf8)
      for dir in [first,second] {
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        try marker.write(to:dir.appendingPathComponent("original"))
      }
      func run(_ args:[String]) throws -> ObjectMap {
        let context = EngineContext(home:root,support:support,sources:Source.load())
        return try EngineContext.$active.withValue(context) { try EngineRouter.query(["local"]+args) }
      }
      XCTAssertEqual(try run(["--status"])["configured"] as? Bool,false)
      let set = try run(["--folder",first.path])
      XCTAssertEqual(set["readable"] as? Bool,true)
      XCTAssertNil(set["folder"])
      let profile = try XCTUnwrap(Source.load().last)
      XCTAssertEqual(profile.kind,6)
      _ = try run(["--folder",first.path,"--json"])
      XCTAssertEqual(Source.load().last?.key,profile.key)
      _ = try run(["--folder",second.path])
      XCTAssertNotEqual(Source.load().last?.key,profile.key)
      XCTAssertEqual(try run(["--disconnect"])["configured"] as? Bool,false)
      XCTAssertEqual(Source.load(),Source.defaults)
      for dir in [first,second] {
        XCTAssertEqual(try Data(contentsOf:dir.appendingPathComponent("original")),marker)
      }
    }
  }
  #endif
}
