import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

/// Check paired task energy independent of the availability of a given OS.
final class TaskEnergyTests:XCTestCase {
  private let clock = 1_800_000_000
  private func host() -> Load {
    Load(t:clock,seconds:2,cores:8,physical:16*1_073_741_824,systemCPU:50,
         swap:nil,thermal:"Unknown",direct:nil,children:nil,other:nil,visible:3,sampled:0,
         processScopeComplete:true)
  }
  private func snapshot(root:UInt64 = 11, worker:UInt64 = 12, delta:UInt64, powered:Bool = true) -> [Int:Counter] {
    let base = UInt64(1)<<55
    return [11:Counter(pid:11,parent:1,born:root,name:"codex",cpu:1+Double(delta)/1e9*0.05,
                       memory:120,read:10,written:20,taskEnergyNJ:base+delta),
            12:Counter(pid:12,parent:11,born:worker,name:"clang",cpu:1+Double(delta)/1e9*0.05,
                       memory:61,read:15,written:500,taskEnergyNJ:powered ? base+3*delta:nil)]
  }
  private func pair(_ after:[Int:Counter]) -> Impact {
    var tracker = ProcessTracker()
    let first = tracker.update(snapshot(delta:0),load:host(),monitor:900,children:true)
    XCTAssertTrue(first.rows.allSatisfy { $0.taskEnergyNJ == nil })
    return tracker.update(after,load:host(),monitor:900,children:true)
  }
  func testDeltaBeforeFloatingPointAndProcessOwnership() throws {
    let high = UInt64(1)<<55
    XCTAssertEqual(Double(high),Double(high+1))
    XCTAssertEqual(am_mac_energy_delta(high,high+1,1),1)
    XCTAssertEqual(am_mac_energy_delta(high,high-1,1),-1)
    XCTAssertEqual(am_mac_energy_delta(0,0,1),-1)
    XCTAssertEqual(am_mac_energy_delta(high,high,5),0)
    XCTAssertEqual(am_mac_energy_delta(1,UInt64.max,5),-1)
    XCTAssertEqual(am_mac_energy_delta(high,high+1,96),-1)
    XCTAssertEqual(am_mac_energy_delta(high,high+1,.nan),-1)
    XCTAssertTrue(pair(snapshot(root:42,delta:10)).rows.allSatisfy { $0.taskEnergyNJ == nil })
    let replaced = pair(snapshot(worker:43,delta:100))
    XCTAssertEqual(replaced.rows.first(where:{ $0.id == 11 })?.taskEnergyNJ,100)
    XCTAssertNil(replaced.rows.first(where:{ $0.id == 12 })?.taskEnergyNJ)
  }

  func testAccountedComponentSurvivesArchiveAndNeverAddsToTotal() throws {
    let input = pair(snapshot(delta:4_000_000_000))
    XCTAssertEqual(input.rows.compactMap(\.taskEnergyNJ).sorted(),[4_000_000_000,12_000_000_000])
    for battery in [false,true] {
      let p = try XCTUnwrap(PowerEstimator.estimate(input,discharge:battery ? 45:nil,
        measured:battery ? .init() : .init(45,sensor:.appleSMC)))
      XCTAssertEqual(p.clientW,2)
      XCTAssertEqual(p.clientChildW,6)
      XCTAssertEqual(p.taskCPUW,8)
      XCTAssertEqual(p.aiW,8)
      XCTAssertEqual(p.otherW,37)
      XCTAssertEqual(p.systemW,45)
      var sum = PowerEnergy(from:clock-1,until:clock+1)
      sum.add(p,at:clock,seconds:2)
      XCTAssertEqual(try XCTUnwrap(sum.taskCPUWh),16.0/3600,accuracy:1e-12)
      XCTAssertEqual(sum.aiWh,sum.taskCPUWh)
      XCTAssertEqual(PowerEnergy.checked(sum.json,from:clock-1,until:clock+1),sum)
      var fake = p
      fake.taskCPUW = 8.01
      XCTAssertNil(PowerSample.checked(fake.json))
      var incompatible = MachineReport(name:"pc",platform:"Windows",sample:input)
      incompatible.power = p
      XCTAssertFalse(incompatible.valid)
    }
    let missing = try XCTUnwrap(PowerEstimator.estimate(input,measured:.init(5,sensor:.appleSMC)))
    XCTAssertNil(missing.aiW)
    XCTAssertTrue(missing.partial)
    XCTAssertEqual(missing.systemW,5)
    let noMeter = try XCTUnwrap(PowerEstimator.estimate(input))
    XCTAssertNil(noMeter.taskCPUW)
  }

  func testOnlyUnaccountedCPUCarriesModelWeight() throws {
    let input = pair(snapshot(delta:4_000_000_000,powered:false))
    let p = try XCTUnwrap(PowerEstimator.estimate(input,measured:.init(50,sensor:.appleSMC)))
    // 4 J / 2 s for Codex. The compiler ran 0.2 CPU seconds in 2 s.
    // Generic active CPU estimate 16 W x 10 / 400 = 0.4 W.
    XCTAssertTrue(p.partial)
    XCTAssertEqual(p.clientW,2)
    XCTAssertEqual(try XCTUnwrap(p.clientChildW),0.4,accuracy:1e-10)
    XCTAssertEqual(p.taskCPUW,2)
    XCTAssertEqual(try XCTUnwrap(p.aiW),2.4,accuracy:1e-10)
    var stale = input
    stale.load.sampleSkew = true
    XCTAssertNil(PowerEstimator.estimate(stale,measured:.init(50,sensor:.appleSMC))?.aiW)
  }

  func testQtNanojoulesStayWithinOneValidCounterInterval() {
    func reading(_ nj:Any,seconds:Double = 2) -> Int? {
      let row:ObjectMap = ["pid":11,"name":"codex","provider":"Codex","taskEnergyNJ":nj]
      return Impact.desktop(["sampleSeconds":seconds,"processes":[row]],at:clock,cores:8).rows.first?.taskEnergyNJ
    }
    #if os(macOS)
    XCTAssertEqual(reading(5_123_456_789),5_123_456_789)
    #else
    XCTAssertNil(reading(5_123_456_789))
    #endif
    XCTAssertNil(reading(1,seconds:0))
    XCTAssertNil(reading(-1))
    XCTAssertNil(reading(true))
    XCTAssertNil(reading(2_000_000_000_001))
    XCTAssertNil(reading(0.05))
  }
}
