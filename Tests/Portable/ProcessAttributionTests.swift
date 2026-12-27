import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

final class ProcessAttributionTests: XCTestCase {
  private func load(_ seconds: Double = 2) -> Load {
    Load(t: 100, seconds: seconds, cores: 8, physical: 32_000_000_000,
         systemCPU: nil, swap: nil, thermal: "Unknown", direct: nil, children: nil, other: nil,
         visible: 100, sampled: 0)
  }

  private func process(_ id: Int, _ parent: Int, _ birth: UInt64, _ name: String) -> Counter {
    Counter(pid: id, parent: parent, born: birth, name: name, cpu: 1, memory: 500, read: 20, written: 30)
  }

  // The exact same inputs and expected assignments feed Desktop/resource_tests.cpp.
  func testCrossPlatformProcessFixture() throws {
    let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("process-attribution.tsv")
    let lines = try String(contentsOf: fixture, encoding: .utf8).split(whereSeparator: \.isNewline)
    var raw = [Int:Counter](), expected = [Int:(String,Int,String?)]()
    for line in lines.dropFirst() {
      let cols = line.split(separator:"\t").map(String.init)
      XCTAssertEqual(cols.count, 8)
      let id = try XCTUnwrap(Int(cols[0]))
      raw[id] = process(id, try XCTUnwrap(Int(cols[1])), try XCTUnwrap(UInt64(cols[2])), cols[3])
      guard cols[4] != "-" else { continue }
      expected[id] = (cols[4], try XCTUnwrap(Int(cols[5])), cols[7] == "-" ? nil : cols[7])
    }
    XCTAssertGreaterThan(raw.count, 35)
    for children in [true, false] {
      var tracker = ProcessTracker()
      let first = tracker.update(raw, load: load(), monitor: 900, children: children)
      let selection = expected.filter { children || $0.key == $0.value.1 }
      XCTAssertEqual(first.rows.map(\.id), selection.keys.sorted())
      for row in first.rows {
        let (provider, root, launch) = try XCTUnwrap(selection[row.id])
        XCTAssertEqual(row.provider, provider, row.name)
        XCTAssertEqual(row.root, root, row.name)
        XCTAssertEqual(row.child, row.id != root, row.name)
        XCTAssertEqual(row.launchedBy, launch, row.name)
        XCTAssertNil(row.cpu)
      }
      let repeated = tracker.update(raw, load: load(), monitor: 900, children: children)
      XCTAssertEqual(repeated.load.written, 0)
      XCTAssertEqual(repeated.load.monitorWrites, 0)
      let missingBirth = try XCTUnwrap(repeated.rows.first { $0.id == 33 })
      XCTAssertNil(missingBirth.born)
      XCTAssertNil(missingBirth.cpu)
      XCTAssertNil(missingBirth.written)
      XCTAssertEqual(missingBirth.memory, 500)
    }
  }

  func testOwnerLifetimeAndReparentingInvalidateInterval() throws {
    var rows = [1:process(1,0,10,"codex"), 2:process(2,0,12,"codex"), 3:process(3,1,30,"builder")]
    var tracker = ProcessTracker()
    func row() throws -> ImpactRow {
      let impact = tracker.update(rows, load: load(), monitor: 900, children: true)
      return try XCTUnwrap(impact.rows.first { $0.id == 3 })
    }
    XCTAssertNil(try row().written)
    rows[3]?.written = 40
    XCTAssertEqual(try row().written, 10)
    rows[1]?.born = 21
    rows[3]?.written = 45
    let changed = try row()
    XCTAssertNil(changed.written)
    XCTAssertNil(changed.cpu)
    XCTAssertNil(changed.read)
    XCTAssertEqual(changed.memory, 500)
    XCTAssertEqual(try row().written, 0)
    rows[3]?.parent = 2
    XCTAssertNil(try row().written)
    rows[2]?.name = "claude"
    let newOwner = try row()
    XCTAssertNil(newOwner.written)
    XCTAssertEqual(newOwner.provider,"Claude")
    rows[3]?.read = 0
    rows[3]?.cpu = 0.5
    rows[3]?.written = 55
    let reset = try row()
    XCTAssertNil(reset.read)
    XCTAssertNil(reset.cpu)
    XCTAssertEqual(reset.written, 10)
  }

  func testBoundedTraversalAndCustomRoot() {
    var rows = [1:process(1,0,1,"custom-runtime")]
    for id in 2...52 { rows[id] = process(id,id-1,UInt64(id),"tool") }
    var tracker = ProcessTracker()
    let current = tracker.update(rows,load:load(),monitor:900,children:true,extra:["custom-runtime"])
    XCTAssertEqual(current.rows.count, 49)
    XCTAssertEqual(current.rows.last?.root, 1)
    XCTAssertEqual(current.rows.last?.provider, "custom-runtime")
    XCTAssertTrue(tracker.update(rows,load:load(),monitor:900,children:true).rows.isEmpty)
    XCTAssertNil(ProcessTracker.brand("codex\u{0}discard"))
  }

  func testRawBirthAndIntervalContracts() {
    XCTAssertEqual(am_windows_started(116_444_736_010_000_001), 1)
    XCTAssertEqual(am_windows_started(0), 0)
    XCTAssertEqual(am_linux_started(100, 299, 100), 102)
    XCTAssertEqual(am_linux_started(100, 0, 100), 0)
    XCTAssertEqual(am_linux_started(100, 199, 0), 0)
    XCTAssertEqual(am_linux_started(Int64.max, 199, 100), 0)
    XCTAssertEqual(am_process_cpu(1,2,0.1), 1_000, accuracy: 0.001)
    XCTAssertEqual(am_process_cpu(1,1,95), 0)
    for dt in [0.0, 0.099, 95.001, .infinity, .nan] {
      XCTAssertEqual(am_process_cpu(1,2,dt), -1)
      XCTAssertFalse(am_process_pair(dt,1,1,true,0,0,0,0,true))
    }
    XCTAssertEqual(am_process_bytes(5,5),0)
    XCTAssertEqual(am_process_bytes(5,4),-1)
    XCTAssertEqual(am_process_bytes(-1,0),-1)
  }
}
