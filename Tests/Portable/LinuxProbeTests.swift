#if os(Linux)
import XCTest
@testable import AgentMeterEngine

final class LinuxProbeTests: XCTestCase {
  func testProcCounters() throws {
    let raw = "42 (hello ) tool) S 12 0 0 0 0 0 0 0 0 0 150 25 9 7 0 0 3 0 3298 99999 4 0"
    let p = try XCTUnwrap(LinuxProbe.process(raw, pid: 42, ticks: 100, page: 4096))
    XCTAssertEqual(p.name, "hello ) tool")
    XCTAssertEqual(p.parent, 12)
    XCTAssertEqual(p.cpu, 1.75)
    XCTAssertEqual(p.born, 3298)
    XCTAssertEqual(p.memory, 16384)
    XCTAssertNil(LinuxProbe.process("42 (partial) S 1", pid: 42, ticks: 100, page: 4096))
    XCTAssertNil(LinuxProbe.process(raw, pid: 43, ticks: 100, page: 4096))
    let io = "read_bytes: 1024\nwrite_bytes: 256\ncancelled_write_bytes: 128\n"
    XCTAssertEqual(LinuxProbe.field("write_bytes", in: io), 256)
    XCTAssertNil(LinuxProbe.field("write_bytes", in: "cancelled_write_bytes: 128"))
    let host = try XCTUnwrap(LinuxProbe.hostTicks("cpu  21 3 15 50 5 1 2 3 4 2\ncpu0  1 2"))
    XCTAssertEqual(host.total, 100)
    XCTAssertEqual(host.busy, 45)
    XCTAssertNil(LinuxProbe.hostTicks("cpu 21 3 15 50 5 1 2 3wrong 4 2"))
    let mem = "MemTotal: 1000 kB\nMemAvailable: 400 kB\nSwapFree: 0 kB\n"
    XCTAssertEqual(LinuxProbe.memoryBytes("MemAvailable",in:mem),409600)
    XCTAssertEqual(LinuxProbe.memoryBytes("SwapFree",in:mem),0)
    for raw in ["400","400 B","400 MB","400 kB invalid","-1 kB","400 kB\u{0}"] {
      XCTAssertNil(LinuxProbe.memoryBytes("MemAvailable",in:"MemAvailable: "+raw))
    }
  }

  func testWholeDeviceSectors() throws {
    let sample = try XCTUnwrap(LinuxProbe.diskBytes("  10 2 3 400 5 6 7 80 9 0 0"))
    XCTAssertEqual(sample.read,1536)
    XCTAssertEqual(sample.write,3584)
    XCTAssertNil(LinuxProbe.diskBytes("1 2 3 4"))
    XCTAssertNil(LinuxProbe.diskBytes("1 2 -3 4 5 6 7"))
    XCTAssertNil(LinuxProbe.diskBytes("1 2 3 4 5 6 9223372036854775807"))
  }

  func testLinuxHost() {
    let snapshot = LinuxProbe().sample(1, children: true)
    XCTAssertGreaterThan(snapshot.load.cores, 0)
    XCTAssertGreaterThan(snapshot.load.physical, 0)
    XCTAssertGreaterThan(snapshot.load.visible, 0)
    XCTAssertNotNil(snapshot.load.monitorMemory)
    XCTAssertNil(snapshot.load.machineShare)
  }
}
#endif
