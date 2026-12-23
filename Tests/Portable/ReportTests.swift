import Foundation
import XCTest
@testable import MeterCLI

final class ReportTests: XCTestCase {
  func testRoundTripAndFreshness() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
    defer { try? FileManager.default.removeItem(at:url) }
    let load = Load(t: 300, seconds: 5, cores: 8, physical: 1234, systemCPU: 40,
      swap:nil, thermal:"Unknown", diskRead:nil,diskWrite:nil,cpu:200,memory:400,
      written:150,direct:nil,children:nil,other:nil,visible:23,sampled:22)
    let row = ImpactRow(id:189,parent:5,root:21,name:"private-child",provider:"Ollama",
                        child:true,cpu:200,memory:400,read:nil,written:150)
    let sample = Impact(load:load,rows:[row],notes:["private-note"])
    let report = MachineReport(name:"worker",platform:"Linux",sample:sample)
    let data = try JSONEncoder().encode(report)
    XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("private"))
    XCTAssertEqual(report.runtimeCPUPercent,25)
    XCTAssertEqual(report.writeBytesPerSecond,30)
    XCTAssertTrue(report.fresh(450))
    XCTAssertFalse(report.fresh(451))
    XCTAssertFalse(report.fresh(289))
    XCTAssertFalse(MachineReport.validName("../invalid"))
    try data.write(to:url.appendingPathComponent("worker.agentmeter.json"))
    try data.write(to:url.appendingPathComponent("wrong.agentmeter.json"))
    try Data(count:18000).write(to:url.appendingPathComponent("big.agentmeter.json"))
    let result = MachineReport.scan(url)
    XCTAssertEqual(result.items.count,1)
    XCTAssertEqual(result.ignored,2)
    XCTAssertEqual(result.items.first?.runtimes,["Ollama"])
  }
}
