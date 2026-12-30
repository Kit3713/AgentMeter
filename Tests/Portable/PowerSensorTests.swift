import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

final class PowerSensorTests:XCTestCase {
  func testWindowsNetRateMustBeSignedDischargeWithMatchingState() {
    let raw = UInt32(bitPattern:-17895)
    XCTAssertEqual(am_power_windows_watts(raw,true,false,false,true),17.895,accuracy:0.000001)
    for invalid:UInt32 in [0,5000,UInt32.max,0x80000000,UInt32(bitPattern:-1000001)] {
      XCTAssertLessThan(am_power_windows_watts(invalid,true,false,false,true),0)
    }
    XCTAssertLessThan(am_power_windows_watts(raw,false,false,false,true),0)
    XCTAssertLessThan(am_power_windows_watts(raw,true,true,false,true),0)
    XCTAssertLessThan(am_power_windows_watts(raw,true,false,true,true),0)
    XCTAssertLessThan(am_power_windows_watts(raw,true,false,false,false),0)
  }

  func testMacCurrentVoltageAndConnectionMustAgree() {
    XCTAssertEqual(am_power_mac_watts(12300,-2000,true,false,false),24.6,accuracy:0.000001)
    XCTAssertEqual(am_power_mac_watts(12300,Int64(UInt32(bitPattern:-2000)),true,false,false),24.6,accuracy:0.000001)
    for invalid:Int64 in [0,-1,2300,Int64.min,Int64.max] {
      XCTAssertLessThan(am_power_mac_watts(12000,invalid,true,false,false),0)
    }
    XCTAssertLessThan(am_power_mac_watts(0,-2000,true,false,false),0)
    XCTAssertLessThan(am_power_mac_watts(12000,-2000,false,false,false),0)
    XCTAssertLessThan(am_power_mac_watts(12000,-2000,true,true,false),0)
    XCTAssertLessThan(am_power_mac_watts(12000,-2000,true,false,true),0)
  }

  #if os(macOS) || os(Linux)
  private struct Supply {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    func set(_ name:String,_ values:[String:String]) throws {
      let folder = root.appendingPathComponent(name,isDirectory:true)
      try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
      for (key,value) in values {
        try Data((value+"\n").utf8).write(to:folder.appendingPathComponent(key))
      }
    }
    func watts() throws -> Double {
      let fd = root.path.withCString { open($0,O_RDONLY | O_DIRECTORY | O_CLOEXEC) }
      guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
      defer { _ = close(fd) }
      return am_power_supply_watts_at(fd)
    }
    func discard() { try? FileManager.default.removeItem(at:root) }
  }

  func testLinuxSelectsOneRateAndUsesMicroUnits() throws {
    let fixture = Supply()
    defer { fixture.discard() }
    try fixture.set("BAT0",["type":"Battery","status":"Discharging","present":"1",
                            "current_now":"-1000000","voltage_now":"12500000"])
    XCTAssertEqual(try fixture.watts(),12.5,accuracy:0.000001)
    try fixture.set("BAT0",["current_now":"1000000"])
    XCTAssertEqual(try fixture.watts(),12.5,accuracy:0.000001)
    try fixture.set("BAT0",["power_now":"18750000"])
    XCTAssertEqual(try fixture.watts(),18.75,accuracy:0.000001)
    for value in ["","0","-1","2000000000","10500000junk","20000000\u{0}9",String(repeating:"7",count:90)] {
      try fixture.set("BAT0",["power_now":value])
      XCTAssertLessThan(try fixture.watts(),0)
    }
  }

  func testLinuxSkipsPeripheralsDuplicatesAndAmbiguousPower() throws {
    let fixture = Supply()
    defer { fixture.discard() }
    try fixture.set("headset",["type":"Battery","scope":"Device","status":"Discharging","power_now":"2000000"])
    XCTAssertLessThan(try fixture.watts(),0)
    try fixture.set("BAT0",["type":"Battery","scope":"System","status":"Discharging","power_now":"16000000"])
    try fixture.set("BAT1",["type":"Battery","scope":"System","status":"Discharging","power_now":"4000000"])
    try fixture.set("BAT2",["type":"Battery","present":"0"])
    try fixture.set("AC",["type":"Mains","online":"0"])
    try FileManager.default.createSymbolicLink(at:fixture.root.appendingPathComponent("BAT3"),
                                                withDestinationURL:fixture.root.appendingPathComponent("BAT1"))
    XCTAssertEqual(try fixture.watts(),20,accuracy:0.000001)
    try fixture.set("AC",["online":"1"])
    XCTAssertLessThan(try fixture.watts(),0)
    try fixture.set("AC",["online":"0"])
    for state in ["Charging","Full","Not charging","Unknown","Discharging soon"] {
      try fixture.set("BAT0",["status":state])
      XCTAssertLessThan(try fixture.watts(),0)
    }
    try fixture.set("BAT0",["status":"Discharging","scope":"Unknown"])
    XCTAssertLessThan(try fixture.watts(),0)
    try fixture.set("BAT0",["scope":"System"])
    try fixture.set("combined",["type":"Battery","scope":"System","status":"Discharging","power_now":"20000000"])
    XCTAssertLessThan(try fixture.watts(),0)
  }

  func testLinuxRefusesMissingAndRedirectedReadings() throws {
    let fixture = Supply()
    defer { fixture.discard() }
    try fixture.set("BAT0",["type":"Battery","scope":"System","status":"Discharging","energy_now":"40000000"])
    XCTAssertLessThan(try fixture.watts(),0)
    try fixture.set("BAT0",["current_now":"2000000"])
    XCTAssertLessThan(try fixture.watts(),0)
    let pack = fixture.root.appendingPathComponent("BAT0")
    try FileManager.default.createSymbolicLink(at:pack.appendingPathComponent("power_now"),
                                               withDestinationURL:pack.appendingPathComponent("energy_now"))
    XCTAssertLessThan(try fixture.watts(),0)
    XCTAssertLessThan(am_power_supply_watts_at(-1),0)
  }
  #endif
}
