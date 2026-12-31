import Foundation
import Dispatch
import XCTest
@testable import AgentMeterEngine

final class LinuxSystemPowerTests:XCTestCase {
  private typealias Sensor = LinuxSystemPower
  private final class Fixture {
    let device:String, acpi:String, channel:String, root:String
    var folders = [String:[String]](), values = [String:String](), reads = [String]()
    var afterReading:(() -> Void)?

    init(platform:Bool = false,legacy:Bool = false) {
      root = platform ? "/sys/bus/platform/drivers/acpi-power-meter" : "/sys/bus/acpi/drivers/power_meter"
      device = root+"/ACPI000D:00"
      acpi = platform ? device+"/firmware_node" : device
      channel = legacy ? device : device+"/hwmon/hwmon13"
      folders[root] = ["bind","module","ACPI000D:00"]
      folders[device+"/hwmon"] = ["hwmon13"]
      folders[acpi+"/measures"] = ["LNXSYBUS:00"]
      values[acpi+"/hid"] = "ACPI000D"
      values[acpi+"/measures/LNXSYBUS:00/path"] = "\\_SB_"
      values[channel+"/name"] = "power_meter"
      values[channel+"/power1_is_battery"] = "0"
      values[channel+"/power1_average_interval"] = "2500"
      values[channel+"/power1_average"] = "42123000"
    }

    func read() -> LinuxSystemPower {
      let files = PowerHardware.LinuxReader(entries:{ self.folders[$0] ?? [] },text:{ path in
        self.reads.append(path)
        if path == self.channel+"/power1_average" { self.afterReading?() }
        return self.values[path]
      })
      return LinuxSystemPower.read(files)
    }
  }

  func testDriverLayoutsAndMilliwattResolution() {
    for sample in [Fixture(),Fixture(legacy:true),Fixture(platform:true)] {
      XCTAssertEqual(sample.read(),Sensor(systemW:42.123,averagingMilliseconds:2_500))
      XCTAssertFalse(sample.reads.contains { $0.contains("serial") || $0.contains("model") || $0.contains("oem") })
      sample.values[sample.acpi+"/measures/LNXSYBUS:00/path"] = "\\_SB"
      sample.values[sample.channel+"/power1_average_interval"] = nil
      sample.values[sample.channel+"/power1_average"] = "1000"
      XCTAssertEqual(sample.read(),Sensor(systemW:0.001))
      sample.values[sample.channel+"/power1_average"] = "250000000000"
      sample.values[sample.channel+"/power1_average_interval"] = "95000"
      XCTAssertEqual(sample.read(),Sensor(systemW:250_000,averagingMilliseconds:95_000))
    }
  }

  func testRequiresTheSystemDomainAndRejectsHotplug() {
    let fixture = Fixture()
    for names in [[],["LNXSYBUS:00","ACPI0007:01"],["LNXSYBUS:00/other"],["ACPI0007:00"]] {
      fixture.folders[fixture.acpi+"/measures"] = names
      XCTAssertEqual(fixture.read(),Sensor())
    }
    fixture.folders[fixture.acpi+"/measures"] = ["LNXSYBUS:00"]
    let path = fixture.acpi+"/measures/LNXSYBUS:00/path"
    for value:String? in [nil,"","\\_TZ","\\_SB_.PCI0","_SB","\\_SB__"] {
      fixture.values[path] = value
      XCTAssertEqual(fixture.read(),Sensor())
    }
    fixture.values[path] = "\\_SB_"
    for value:String? in [nil,"1","false","-1"] {
      fixture.values[fixture.channel+"/power1_is_battery"] = value
      XCTAssertEqual(fixture.read(),Sensor())
    }
    XCTAssertFalse(fixture.reads.contains { $0.hasSuffix("power1_average") })
    fixture.values[fixture.channel+"/power1_is_battery"] = "0"
    fixture.afterReading = { [weak fixture] in fixture?.values[path] = nil }
    XCTAssertEqual(fixture.read(),Sensor())
  }

  func testSeparateComponentMetersAndMultipleSystemMeters() {
    let fixture = Fixture()
    let second = fixture.root+"/ACPI000D:01"
    fixture.folders[fixture.root]?.append("ACPI000D:01")
    fixture.values[second+"/hid"] = "ACPI000D"
    fixture.folders[second+"/measures"] = ["ACPI0007:00"]
    XCTAssertEqual(fixture.read().systemW,42.123)
    XCTAssertFalse(fixture.reads.contains(second+"/power1_average"))
    fixture.folders[second+"/measures"] = ["LNXSYBUS:00"]
    fixture.values[second+"/measures/LNXSYBUS:00/path"] = "\\_SB"
    XCTAssertEqual(fixture.read(),Sensor())
    fixture.folders[fixture.root] = (0...8).map { "ACPI000D:0\($0)" }
    fixture.folders[second+"/measures"] = []
    for n in 2...8 { fixture.values[fixture.root+"/ACPI000D:0\(n)/hid"] = "ACPI000D" }
    XCTAssertEqual(fixture.read(),Sensor())
  }

  func testOnlyNamedDriverAndCanonicalValues() {
    let fixture = Fixture()
    fixture.values[fixture.channel+"/name"] = "amdgpu"
    XCTAssertEqual(fixture.read(),Sensor())
    fixture.values[fixture.channel+"/name"] = "power_meter"
    fixture.values[fixture.acpi+"/hid"] = "ACPI0007"
    XCTAssertEqual(fixture.read(),Sensor())
    fixture.values[fixture.acpi+"/hid"] = "ACPI000D"
    for channels in [["hwmon13","hwmon14"],["hwmon13/other"],["hwmon+1"],[]] {
      fixture.folders[fixture.device+"/hwmon"] = channels
      XCTAssertEqual(fixture.read(),Sensor())
    }
    fixture.folders[fixture.device+"/hwmon"] = ["hwmon13"]
    for raw:String? in [nil,"","0","1001","+1000","1000 ","-1000","1e3","4294967295000","250000001000",
                        "18446744073709551616","100000000000000000000"] {
      fixture.values[fixture.channel+"/power1_average"] = raw
      XCTAssertEqual(fixture.read(),Sensor())
    }
    fixture.values[fixture.channel+"/power1_average"] = "1000"
    for raw in ["","0","95001","-1","4294967295","1000ms"] {
      fixture.values[fixture.channel+"/power1_average_interval"] = raw
      XCTAssertEqual(fixture.read(),Sensor())
    }
  }

  func testOfflineAndNoUnrelatedSysfsProbes() {
    StorageDevices.$offline.withValue(true) { XCTAssertEqual(Sensor.sample(now:epoch()),Sensor()) }
    var roots = [String]()
    let files = PowerHardware.LinuxReader(entries:{ roots.append($0); return [] },text:{ _ in XCTFail(); return nil })
    XCTAssertEqual(Sensor.read(files),Sensor())
    XCTAssertEqual(roots,["/sys/bus/acpi/drivers/power_meter","/sys/bus/platform/drivers/acpi-power-meter"])
    XCTAssertEqual(Sensor.read(files,deadline:.now()),Sensor())
    XCTAssertEqual(roots.count,2)
  }

  func testSlowReadCannotQueueMoreWorkOrSupplyALaterPoll() {
    let hold = DispatchSemaphore(value:0), entered = DispatchSemaphore(value:0)
    let meter = Sensor.Meter { _ in
      entered.signal()
      _ = hold.wait(timeout:.now()+5)
      return Sensor(systemW:77)
    }
    defer { hold.signal() }
    XCTAssertEqual(meter.read(now:10,budget:.milliseconds(200)),Sensor())
    XCTAssertEqual(entered.wait(timeout:.now()),.success)
    XCTAssertEqual(meter.read(now:11,budget:.milliseconds(100)),Sensor())
    XCTAssertEqual(entered.wait(timeout:.now()),.timedOut)
    let fast = Sensor.Meter { _ in Sensor(systemW:15) }
    XCTAssertEqual(fast.read(now:100,budget:.seconds(2)),Sensor(systemW:15))
    XCTAssertEqual(fast.read(now:100,budget:.seconds(2)),Sensor())
    XCTAssertEqual(fast.read(now:101,budget:.seconds(2)),Sensor(systemW:15))
  }
}
