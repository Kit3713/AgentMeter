import Foundation
import XCTest
@testable import AgentMeterEngine

final class ProfileSettingsTests: IndexFixture {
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
