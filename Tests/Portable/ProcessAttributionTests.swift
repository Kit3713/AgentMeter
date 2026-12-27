import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

final class ProcessAttributionTests: XCTestCase {
  #if os(Windows)
  func testWorkerBirthRequiresAnOwnedLiveProcess() throws {
    let pid = try XCTUnwrap(UInt32(exactly: ProcessInfo.processInfo.processIdentifier))
    let birth = am_lab_process_start(pid)
    XCTAssertGreaterThan(birth, 0)
    XCTAssertEqual(am_lab_process_start(pid), birth)
    XCTAssertEqual(am_lab_process_start(0), 0)
    XCTAssertEqual(am_lab_process_start(UInt32.max), 0)
  }
  #endif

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
    var raw = [Int:Counter](), expected = [Int:(String,Int,Int,String?)]()
    for line in lines.dropFirst() {
      let cols = line.split(separator:"\t").map(String.init)
      XCTAssertEqual(cols.count, 8)
      let id = try XCTUnwrap(Int(cols[0]))
      raw[id] = process(id, try XCTUnwrap(Int(cols[1])), try XCTUnwrap(UInt64(cols[2])), cols[3])
      guard cols[4] != "-" else { continue }
      expected[id] = (cols[4], try XCTUnwrap(Int(cols[5])), try XCTUnwrap(Int(cols[6])),
                      cols[7] == "-" ? nil : cols[7])
    }
    XCTAssertGreaterThan(raw.count, 35)
    #if os(Linux)
    XCTAssertTrue(am_process_monitor("AgentMeterDesktop.exe"))
    XCTAssertFalse(am_process_monitor("AgentMeterDesktX"))
    raw[40] = process(40, 1, 80, "AgentMeterDeskt")
    #endif
    for children in [true, false] {
      var tracker = ProcessTracker()
      let first = tracker.update(raw, load: load(), monitor: 900, children: children)
      let selection = expected.filter { children || $0.key == $0.value.1 }
      XCTAssertEqual(first.rows.map(\.id), selection.keys.sorted())
      for row in first.rows {
        let (provider, root, ancestor, launch) = try XCTUnwrap(selection[row.id])
        XCTAssertEqual(row.provider, provider, row.name)
        XCTAssertEqual(row.root, root, row.name)
        XCTAssertEqual(row.parentAI ?? 0, ancestor, row.name)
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
    XCTAssertEqual(am_process_interval(0.1,0), 0.1)
    XCTAssertEqual(am_process_interval(95,97), 95)
    XCTAssertEqual(am_process_interval(5,3), 5)
    XCTAssertEqual(am_process_interval(5,2.999), 0)
    XCTAssertEqual(am_process_interval(5,7.001), 0)
    XCTAssertEqual(am_process_interval(5,.nan), 0)
    for dt in [0.0, 0.099, 95.001, .infinity, .nan] {
      XCTAssertEqual(am_process_interval(dt,dt), 0)
      XCTAssertEqual(am_process_cpu(1,2,dt), -1)
      XCTAssertFalse(am_process_pair(dt,1,1,true,0,0,0,0,true))
    }
    XCTAssertEqual(am_process_bytes(5,5),0)
    XCTAssertEqual(am_process_bytes(5,4),-1)
    XCTAssertEqual(am_process_bytes(-1,0),-1)
    XCTAssertEqual(perSecond(0,2),0)
    XCTAssertEqual(perSecond(19,2),9)
    XCTAssertNil(perSecond(nil,2))
    XCTAssertNil(perSecond(-1,2))
    XCTAssertNil(perSecond(1,.infinity))
    XCTAssertNil(perSecond(Int.max,0.1))
    XCTAssertNil(perSecond(100,.leastNonzeroMagnitude))
  }

  func testRawCPUAndSampleSkewSurviveBothAdaptersAndArchive() throws {
    // Nine measured CPU seconds across eight logical cores in one second.
    // Preserve the sample even though a display caps the chart at 100%.
    var tracker = ProcessTracker()
    var records = [2:process(2,0,10,"ollama")]
    _ = tracker.update(records,load:load(1),monitor:900,children:true)
    records[2]?.cpu = 10
    let native = tracker.update(records,load:load(1),monitor:900,children:true)
    let row: [String:Any] = ["pid":2, "name":"ollama", "provider":"Ollama", "cpuPct":100, "cpuPctRaw":112.5]
    var sample: [String:Any] = ["sampleSeconds":1, "cpuPct":100, "cpuPctRaw":112.5,
      "processes":[row], "systemCPUPercent":100]
    let desktop = Impact.desktop(sample,at:100,cores:8)
    for impact in [native,desktop] {
      XCTAssertEqual(impact.load.machineShare,112.5)
      XCTAssertEqual(impact.rows.first?.cpu,900)
      XCTAssertEqual(impact.load.runtimeCPU,900)
      XCTAssertEqual(impact.load.sampleSkew,true)
      XCTAssertTrue(impact.notes.contains { $0.contains("sampled at different instants") })
      let saved = try JSONDecoder().decode(Load.self,from:JSONEncoder().encode(impact.load))
      XCTAssertEqual(saved.sampleSkew,true)
      XCTAssertEqual(saved.peakCPUPercent,112.5)
    }
    sample["cpuPctRaw"] = nil
    sample["cpuPct"] = 43
    sample["systemCPUPercent"] = 40
    let legacy = Impact.desktop(sample,at:100,cores:8)
    XCTAssertEqual(legacy.load.machineShare,43)
    XCTAssertEqual(legacy.load.sampleSkew,false)
    sample["cpuPct"] = 43.01
    XCTAssertEqual(Impact.desktop(sample,at:100,cores:8).load.sampleSkew,true)
    sample["cpuPctRaw"] = 95
    XCTAssertNil(Impact.desktop(sample,at:100,cores:8).load.machineShare)
    sample["sampleSeconds"] = 0.099
    XCTAssertNil(Impact.desktop(sample,at:100,cores:8).load.sampleSkew)
    XCTAssertNil(Impact.desktop(sample,at:100,cores:8).rows.first?.cpu)
  }
}
