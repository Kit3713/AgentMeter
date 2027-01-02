import Foundation
import XCTest
@testable import AgentMeterEngine

/// No native key store is opened. All IO is confined to this disposable
/// directory, including on Windows where DPAPI belongs to the signed-in user.
final class AgentAccessProtectionTests:XCTestCase {
  private func isolated(_ body:(URL) throws -> Void) throws {
    let root = fm.temporaryDirectory.appendingPathComponent("audit-" + UUID().uuidString,isDirectory:true)
    let directory = root.appendingPathComponent("AgentAccess",isDirectory:true)
    try fm.createDirectory(at:root,withIntermediateDirectories:false)
    defer { try? fm.removeItem(at:root) }
    try AgentAccess.$testDirectory.withValue(directory) {
      XCTAssertTrue(AgentAccess.isFixture(directory))
      XCTAssertFalse(AgentAccess.isFixture(root))
      try AgentAccessFiles.ensure(directory)
      try body(directory)
    }
  }

  func testBoundedFixtureRoundTripsWithoutAuxiliaryFiles() throws {
    try isolated { dir in
      #if os(Windows)
      XCTAssertEqual(AgentAccessProtection.protection,"dpapi")
      #else
      XCTAssertEqual(AgentAccessProtection.protection,"owner")
      #endif
      for slot in [0,23] {
        for data in [Data([0]),Data(repeating:255,count:512)] {
          let stored = try AgentAccessProtection.seal(data,slot:slot,directory:dir)
          XCTAssertEqual(stored,data)
          XCTAssertEqual(try AgentAccessProtection.open(stored,slot:slot,directory:dir),data)
        }
      }
      for slot in [Int.min,-1,24,Int.max] {
        XCTAssertThrowsError(try AgentAccessProtection.seal(Data([1]),slot:slot,directory:dir))
        XCTAssertThrowsError(try AgentAccessProtection.open(Data([1]),slot:slot,directory:dir))
      }
      for size in [0,513,8192,8193] {
        let data = Data(repeating:42,count:size)
        XCTAssertThrowsError(try AgentAccessProtection.seal(data,slot:0,directory:dir))
        XCTAssertThrowsError(try AgentAccessProtection.open(data,slot:0,directory:dir))
      }
      let absent = dir.appendingPathComponent("missing",isDirectory:true)
      XCTAssertThrowsError(try AgentAccessProtection.seal(Data([1]),slot:0,directory:absent))
      XCTAssertTrue(try fm.contentsOfDirectory(atPath:dir.path).isEmpty)
    }
  }

  func testNewBucketsArePrivateAndKeepTheirSlotOnReplacement() throws {
    try isolated { dir in
      #if !os(Windows)
      func mode(_ url:URL) throws -> Int {
        let attrs = try fm.attributesOfItem(atPath:url.path)
        return try XCTUnwrap(attrs[.posixPermissions] as? NSNumber).intValue & 0o777
      }
      XCTAssertEqual(try mode(dir),0o700)
      #endif
      for slot in 0..<24 {
        var input = AgentAccessJournal.Bucket(hour:slot*3600)
        input.counts = Array(repeating:AgentAccessJournal.saturation,count:AgentAccessJournal.size)
        try AgentAccessJournal.write(input,in:dir)
        let stored = try XCTUnwrap(AgentAccessJournal.read(slot,in:dir))
        XCTAssertEqual(stored.hour,input.hour)
        XCTAssertEqual(stored.counts,input.counts)
        #if !os(Windows)
        XCTAssertEqual(try mode(AgentAccessJournal.path(slot,in:dir)),0o600)
        #endif
      }
      let next = AgentAccessJournal.Bucket(hour:24*3600)
      try AgentAccessJournal.write(next,in:dir)
      let path = AgentAccessJournal.path(0,in:dir)
      XCTAssertEqual(try AgentAccessJournal.read(0,in:dir)?.hour,next.hour)
      #if !os(Windows)
      XCTAssertEqual(try mode(path),0o600)
      #endif
      let wrong = AgentAccessJournal.path(1,in:dir)
      try AgentAccessFiles.replace(Data(contentsOf:path),at:wrong)
      XCTAssertThrowsError(try AgentAccessJournal.read(1,in:dir))
      XCTAssertEqual(try fm.contentsOfDirectory(atPath:dir.path).count,24)
    }
  }
}
