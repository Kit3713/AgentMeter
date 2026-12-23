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

  func testTokenTotals() throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let nested = root.appendingPathComponent("private-project/session/subagents")
    try fm.createDirectory(at:nested,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:root) }
    let now = epoch(), start = midnight(now)
    func line(_ id:String,_ time:Int,_ output:Int) -> String {
      let ts = ISO8601DateFormatter().string(from:dateAt(time))
      return #"{"type":"assistant","timestamp":"\#(ts)","message":{"id":"\#(id)","model":"private-model","usage":{"input_tokens":3,"cache_creation_input_tokens":4,"cache_read_input_tokens":50,"output_tokens":\#(output)}}}"# + "\n"
    }
    let main = root.appendingPathComponent("private-project/session.jsonl")
    try Data((line("a",start,10) + line("a",start,10) + line("old",start-60,900)).utf8).write(to:main)
    try Data(line("b",now,20).utf8).write(to:nested.appendingPathComponent("agent-1.jsonl"))
    let counter = TokenCounter([1:root])
    XCTAssertEqual(counter.update(now),[TokenTotal(provider:"Claude Code",input:14,cached:100,output:30)])
    XCTAssertFalse(counter.partial)
    XCTAssertEqual(TokenCounter([0:root,1:root]).update(now),[])
    XCTAssertEqual(TokenCounter([1:root,4:root]).update(now).count,1)
    let handle = try FileHandle(forWritingTo:main)
    _ = try handle.seekToEnd()
    try handle.write(contentsOf:Data(line("c",now,5).utf8))
    try handle.close()
    let totals = counter.update(now)
    XCTAssertEqual(totals,[TokenTotal(provider:"Claude Code",input:21,cached:150,output:35)])

    let load = Load(t:now,seconds:5,cores:8,physical:1234,systemCPU:40,swap:nil,thermal:"Unknown",
      diskRead:nil,diskWrite:nil,direct:nil,children:nil,other:nil,visible:1,sampled:0)
    var report = MachineReport(name:"worker",platform:"Linux",sample:Impact(load:load,rows:[],notes:[]))
    XCTAssertTrue(report.valid)
    XCTAssertNil(report.tokenSummary)
    let plain = try JSONEncoder().encode(report)
    XCTAssertFalse(String(decoding:plain,as:UTF8.self).contains("tokens"))
    report.tokens = totals
    XCTAssertFalse(report.valid)
    report.tokensSince = counter.since
    XCTAssertTrue(report.valid)
    let data = try JSONEncoder().encode(report)
    XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("private"))
    XCTAssertEqual(try JSONDecoder().decode(MachineReport.self,from:data).tokens,totals)
    report.tokens = [TokenTotal(provider:"private-label",input:1,cached:0,output:0)]
    XCTAssertFalse(report.valid)
    report.tokens = [TokenTotal(provider:"Codex",input:-1,cached:0,output:0)]
    XCTAssertFalse(report.valid)
  }
}
