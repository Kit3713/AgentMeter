import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

/// Exercise the adapters' input contracts without sampling the test machine.
final class HostCoverageTests:XCTestCase {
  func testMacMemoryEstimateUsesHostPageSizeAndRejectsInconsistentCounts() {
    XCTAssertEqual(am_mac_available_memory(3,5,4096,32768),32768)
    XCTAssertEqual(am_mac_available_memory(3,5,16384,262144),131072)
    XCTAssertEqual(am_mac_available_memory(0,0,16384,262144),0)
    XCTAssertEqual(am_mac_available_memory(1,2,0,1024),-1)
    XCTAssertEqual(am_mac_available_memory(0,0,16384,-1),-1)
    XCTAssertEqual(am_mac_available_memory(4,5,4096,32768),-1)
    XCTAssertEqual(am_mac_available_memory(UInt64.max,1,4096,Int64.max),-1)
    XCTAssertEqual(am_mac_available_memory(1,UInt64.max,4096,Int64.max),-1)
  }

  #if os(macOS)
  func testMacProcessScopeRequiresCompleteEnumerationAndMonitorLifetime() {
    let size = MemoryLayout<Int32>.stride
    XCTAssertTrue(MacProbe.inventoryComplete(bytes:3*size,capacity:4,accepted:3,monitorBorn:100))
    XCTAssertFalse(MacProbe.inventoryComplete(bytes:0,capacity:4,accepted:0,monitorBorn:nil))
    XCTAssertFalse(MacProbe.inventoryComplete(bytes:3*size+1,capacity:4,accepted:3,monitorBorn:100))
    XCTAssertFalse(MacProbe.inventoryComplete(bytes:4*size,capacity:4,accepted:4,monitorBorn:100))
    XCTAssertFalse(MacProbe.inventoryComplete(bytes:3*size,capacity:4,accepted:2,monitorBorn:100))
    XCTAssertFalse(MacProbe.inventoryComplete(bytes:3*size,capacity:4,accepted:3,monitorBorn:nil))
    XCTAssertFalse(MacProbe.inventoryComplete(bytes:3*size,capacity:4,accepted:3,monitorBorn:0))
  }
  #endif

  func testVerifiedEmptyIsDistinctFromUnavailableInMachineReports() throws {
    try FleetFixtures.isolated {
      let at = 1_805_123_400
      var data:ObjectMap = ["sampleSeconds":3,"linkedProcesses":0,"cpuSamples":0,
                            "processes":[ObjectMap](),"physicalBytes":32768,"availableBytes":8192]
      for os in ["Windows","macOS"] {
        func report() -> MachineReport {
          MachineReport(name:"fixture",platform:os,sample:Impact.desktop(data,at:at,cores:4))
        }
        data["visibleProcesses"] = 1
        data["processScopeComplete"] = true
        data["availableBytes"] = 8192
        XCTAssertEqual(report().noAIDetected,true)
        XCTAssertEqual(report().availableBytes,8192)
        data["processScopeComplete"] = false
        XCTAssertNil(report().noAIDetected)
        XCTAssertEqual(report().availableBytes,8192)
        data["processScopeComplete"] = true
        data["visibleProcesses"] = 0
        data["availableBytes"] = 40000
        XCTAssertNil(report().noAIDetected)
        XCTAssertNil(report().availableBytes)
      }
    }
  }
}
