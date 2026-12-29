import Foundation
import XCTest
@testable import AgentMeterEngine

final class StateFileTests:XCTestCase {
  private let updated = Data(repeating:0x47,count:32_768)
  private let saved = Data("original".utf8)

  private func fixture(_ body:(URL,URL) throws -> Void) throws {
    let root = fm.temporaryDirectory.appendingPathComponent("State – " + UUID().uuidString)
    try fm.createDirectory(at:root,withIntermediateDirectories:false)
    defer { try? fm.removeItem(at:root) }
    let file = root.appendingPathComponent("drive settings.json")
    try saved.write(to:file,options:.withoutOverwriting)
    try body(root,file)
    XCTAssertEqual(try fm.contentsOfDirectory(atPath:root.path),[file.lastPathComponent])
  }

  func testBriefContentionStagesOnlyOnceAndPreservesCompleteContents() throws {
    try fixture { root,file in
      var names = Set<String>()
      var delays = [Double]()
      try StateFile.publish(updated,to:file,pause:{ delays.append($0) }) { stage,final in
        XCTAssertEqual(stage.deletingLastPathComponent().path,root.path)
        XCTAssertEqual(final.path,file.path)
        names.insert(stage.lastPathComponent)
        XCTAssertEqual(try? Data(contentsOf:stage),updated)
        XCTAssertEqual(try? Data(contentsOf:final),saved)
        if delays.count < 3 { return .busy }
        // The platform test verifies the OS move under a held read handle.
        // This fixture isolates publication, cleanup and backoff policy.
        do {
          try updated.write(to:final,options:.atomic)
          try fm.removeItem(at:stage)
          return .published
        } catch { return .failed }
      }
      XCTAssertEqual(names.count,1)
      XCTAssertEqual(delays,[0.005,0.01,0.02])
      XCTAssertEqual(try Data(contentsOf:file),updated)
    }
  }

  func testPersistentLockOrWriteFailureNeverDeletesOriginalOrLeavesStagedData() throws {
    for retry in [true,false] {
      try fixture { _,file in
        var moves = 0, waited = 0.0
        XCTAssertThrowsError(try StateFile.publish(updated,to:file,pause:{ waited += $0 }) { _,_ in
          moves += 1
          return retry ? .busy : .failed
        }) { e in
          XCTAssertEqual((e as? EngineFailure)?.code,2)
          XCTAssertFalse(String(describing:e).contains(file.path))
        }
        XCTAssertEqual(moves,retry ? 9:1)
        XCTAssertEqual(waited,retry ? 0.515:0,accuracy:0.00001)
        XCTAssertEqual(try Data(contentsOf:file),saved)
      }
    }
  }
}
