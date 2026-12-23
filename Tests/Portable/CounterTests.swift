import Foundation
import XCTest
@testable import MeterCLI

final class CounterTests: XCTestCase {
  func testCounterContract() throws {
    let input = Load(t: 100, seconds: 2, cores: 18, physical: 100000, systemCPU: 60, swap: nil,
      thermal: "Unknown", diskRead: nil, diskWrite: nil, direct: nil, children: nil, other: nil,
      visible: 6, sampled: 0)
    func sample(_ pid: Int, _ parent: Int, _ name: String) -> Counter {
      Counter(pid:pid,parent:parent,born:UInt64(pid),name:name,cpu:1,memory:100,read:nil,written:nil)
    }
    var rows = [1:sample(1,0,"codex"),2:sample(2,1,"clang"),3:sample(3,1,"claude"),
      4:sample(4,3,"test"),5:sample(5,0,"AgentMeter"),6:sample(6,5,"agy")]
    var tracker = ProcessTracker()
    let first = tracker.update(rows,load:input,monitor:5,children:true)
    XCTAssertNil(first.load.machineShare)
    rows[1]?.cpu = 2
    rows[2]?.cpu = 9
    rows[3]?.cpu = 2
    rows[4]?.cpu = 5
    rows[6]?.cpu = 12
    let impact = tracker.update(rows,load:input,monitor:5,children:true)
    XCTAssertEqual(impact.rows.map(\.id),[1,2,3,4])
    XCTAssertEqual(impact.load.machineShare ?? -1, 100 * 7.0 / 18, accuracy: 0.0001)
    XCTAssertEqual(impact.load.coreLabel(impact.load.cpu),"7.00")
    XCTAssertEqual(impact.load.directCPU,100)
    XCTAssertEqual(impact.load.childCPU,600)
    XCTAssertEqual(impact.clients("cpu").count,2)
    XCTAssertEqual(impact.rows.last?.root,3)
    XCTAssertNil(impact.load.written)
    let copy = try JSONDecoder().decode(Impact.self, from: JSONEncoder().encode(impact))
    XCTAssertEqual(copy.load.machineShare,impact.load.machineShare)
    rows[2]?.born = 500
    rows[2]?.cpu = 90
    let reused = tracker.update(rows,load:input,monitor:5,children:true)
    XCTAssertNil(reused.rows[1].cpu)
    let direct = tracker.update(rows,load:input,monitor:5,children:false)
    XCTAssertEqual(direct.rows.count,2)
    var gap = input
    gap.seconds = 120
    XCTAssertNil(tracker.update(rows,load:gap,monitor:5,children:true).load.machineShare)
  }
}
