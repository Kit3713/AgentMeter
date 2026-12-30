import Foundation
import AgentMeterCore
import XCTest
@testable import AgentMeterEngine

/// Never enumerate host devices. Each test supplies fixed kernel inputs or a
/// synthetic NVML result. Only the explicit offline guard calls sample(now:).
final class PowerHardwareTests:XCTestCase {
  private typealias Hardware = PowerHardware
  private let pkg = "/sys/class/powercap"
  private let amd = "/sys/bus/pci/drivers/amdgpu"
  private let nvidia = "/sys/bus/pci/drivers/nvidia"
  private let address = "0000:02:00.0"

  func testPackageUsesMonotonicTimeAndDropsDiscontinuities() {
    var history = Hardware.Package()
    func reading(_ n:UInt64,_ t:Int,_ stamp:Double,profile:String = "a",
                 zone:String = "package-0",maximum:UInt64 = 1_000_000_000) -> Double? {
      history.observe(.init(zone:zone,microjoules:n,maximum:maximum),now:t,uptime:stamp,profile:profile)
    }
    XCTAssertNil(reading(100,101,20))
    XCTAssertEqual(reading(50_000_100,104,22.5),20)
    XCTAssertNil(reading(60_000_100,105,23.5,profile:"b"))
    XCTAssertNil(reading(70_000_100,106,24.5))
    XCTAssertNil(reading(80_000_100,107,25.5,zone:"package-1"))
    XCTAssertNil(reading(90_000_100,108,26.5))
    XCTAssertNil(reading(100_000_100,109,27.5,maximum:2_000_000_000))
    XCTAssertNil(reading(120_000_100,110,28.5))
    XCTAssertNil(reading(3,111,29.5))
    XCTAssertNil(reading(70,112,200))
    XCTAssertNil(reading(400,113,211))
    XCTAssertNil(reading(500,112,212))
    XCTAssertNil(history.observe(nil,now:113,uptime:213,profile:"a"))
    XCTAssertNil(reading(600,114,214))
    XCTAssertNil(reading(700,280,380))
    XCTAssertNil(reading(701,281,.nan))
    XCTAssertNil(reading(900,282,382))
    XCTAssertNil(reading(1_000_000_001,283,383))
  }

  func testPackageRejectsPartialOrAmbiguousCounters() {
    let base = pkg+"/intel-rapl:0"
    var paths = ["intel-rapl","intel-rapl:0","intel-rapl:0:0","intel-rapl:0:1","intel-rapl-mmio:0"]
    var values = [base+"/name":"package-0",base+"/max_energy_range_uj":"1000000000",base+"/energy_uj":"223"]
    let reader = Hardware.LinuxReader(entries:{ $0 == self.pkg ? paths : [] },text:{ values[$0] })
    XCTAssertEqual(reader.package()?.microjoules,223)
    paths.append("intel-rapl:1")
    XCTAssertNil(reader.package())
    paths.removeLast()
    values[base+"/name"] = "core"
    XCTAssertNil(reader.package())
    values[base+"/name"] = "package-0"
    for value in ["-1","1.5","+2","2000000000","0\0","garbage",String(repeating:"9",count:22)] {
      values[base+"/energy_uj"] = value
      XCTAssertNil(reader.package())
    }
    values[base+"/energy_uj"] = nil
    XCTAssertNil(reader.package())
  }

  func testAMDRequiresAnActiveSingleDeviceAndAveragePower() {
    let board = amd+"/"+address, sensors = board+"/hwmon", sensor = sensors+"/hwmon1"
    var values = [board+"/power/runtime_status":"suspended",sensor+"/name":"amdgpu",
                  sensor+"/power1_average":"42500000",sensor+"/power1_input":"99000000",board+"/gpu_busy_percent":"76"]
    var folders = [amd:[address,"bind","not-an-address"],sensors:["hwmon0","hwmon1"]]
    var reads = [String]()
    let reader = Hardware.LinuxReader(entries:{ folders[$0] ?? [] },text:{ reads.append($0); return values[$0] })
    func capture() -> Hardware? { reader.device { XCTFail("Unexpected driver access"); return nil } }
    XCTAssertNil(capture())
    XCTAssertEqual(reads,[board+"/power/runtime_status"])
    values[board+"/power/runtime_status"] = "active"
    XCTAssertEqual(capture(),Hardware(deviceW:42.5,deviceBusy:76,deviceType:"AMD"))
    values[board+"/gpu_busy_percent"] = "101"
    XCTAssertEqual(capture(),Hardware(deviceW:42.5,deviceType:"AMD"))
    values[sensor+"/power1_average"] = nil
    XCTAssertNil(capture())
    values[sensor+"/power1_average"] = "0"
    XCTAssertEqual(capture()?.deviceW,0)
    folders[nvidia] = ["0000:03:00.0"]
    XCTAssertNil(capture())
    folders[nvidia] = nil
    values[sensors+"/hwmon0/name"] = "amdgpu"
    XCTAssertNil(capture())
  }

  func testNVMLNeverQueriesSuspendedOrMultipleAdapters() {
    var status = "suspended", probes = 0
    var slots = [address]
    let reader = Hardware.LinuxReader(entries:{ $0 == self.nvidia ? slots : [] },text:{ _ in status })
    var raw = AMLabDevice()
    raw.powerMilliwatts = 82_150
    raw.busyPercent = 61
    func capture() -> Hardware? {
      reader.device { probes += 1; return Hardware.nvidia(raw,count:1) }
    }
    for state in ["suspended","suspending","resuming","unsupported","error",""] {
      status = state
      XCTAssertNil(capture())
    }
    status = "active"
    slots.append("0000:03:00.0")
    XCTAssertNil(capture())
    XCTAssertEqual(probes,0)
    slots.removeLast()
    XCTAssertEqual(capture(),Hardware(deviceW:82.15,deviceBusy:61,deviceType:"NVIDIA"))
    XCTAssertEqual(probes,1)
    XCTAssertNil(Hardware.nvidia(raw,count:2))
    raw.denied = 1
    XCTAssertEqual(capture(),Hardware(deviceW:82.15,deviceType:"NVIDIA"))
    raw.denied = 8
    XCTAssertNil(capture())
    raw.denied = 0
    XCTAssertNil(reader.device { status = "suspended"; return Hardware.nvidia(raw,count:1) })
    raw.powerMilliwatts = -1
    XCTAssertNil(Hardware.nvidia(raw,count:1))
  }

  func testTimeoutNeverQueuesOrDeliversAnotherPollsDevice() {
    let started = DispatchSemaphore(value:0), release = DispatchSemaphore(value:0)
    let slow = Hardware.Meter(package:{ nil },device:{
      started.signal()
      _ = release.wait(timeout:.now()+2)
      return Hardware(deviceW:200,deviceType:"NVIDIA")
    })
    defer { release.signal() }
    XCTAssertEqual(slow.read(now:1,profile:"a",budget:.milliseconds(150)),Hardware())
    if started.wait(timeout:.now()) == .success {
      XCTAssertEqual(slow.read(now:2,profile:"b",budget:.seconds(1)),Hardware())
      XCTAssertNotEqual(started.wait(timeout:.now()),.success)
    }
    let fast = Hardware.Meter(package:{ nil },device:{ Hardware(deviceW:40,deviceType:"AMD") })
    XCTAssertEqual(fast.read(now:1,profile:"a",budget:.seconds(1)).deviceW,40)
    XCTAssertEqual(fast.read(now:1,profile:"a"),Hardware())
    StorageDevices.$offline.withValue(true) {
      XCTAssertEqual(Hardware.sample(now:epoch()),Hardware())
    }
  }

  #if os(Linux) || os(macOS)
  func testBoundedSysfsAdapterRejectsLinksAndLongFields() throws {
    try FleetFixtures.isolated {
      let root = home.appendingPathComponent("synthetic-kernel")
      try fm.createDirectory(at:root,withIntermediateDirectories:true)
      let file = root.appendingPathComponent("energy_uj")
      try Data("1000\n".utf8).write(to:file)
      XCTAssertEqual(Hardware.files.text(file.path),"1000")
      XCTAssertEqual(Hardware.files.entries(root.path),["energy_uj"])
      let alias = root.appendingPathComponent("ignored")
      try fm.createSymbolicLink(at:alias,withDestinationURL:file)
      XCTAssertNil(Hardware.files.text(alias.path))
      try Data((String(repeating:"2",count:70)+"\n").utf8).write(to:file)
      XCTAssertNil(Hardware.files.text(file.path))
      for i in 0..<97 { try Data().write(to:root.appendingPathComponent("item\(i)")) }
      XCTAssertNil(Hardware.files.entries(root.path))
    }
  }
  #endif
}
