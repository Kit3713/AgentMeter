import Foundation
import XCTest
@testable import AgentMeterEngine

final class ReportTests: XCTestCase {
  func testPlanNameAboveALongStartupMessage() throws {
    let now = 1_798_050_000
    func check(_ header: String, _ session: String = "") -> String? {
      let warnings = String(repeating: "A startup warning\r\n", count: 80)
      let week = "Current week (all models)\r\n75% used\r\nResets Dec 26 at 12am (America/Chicago)\r\n"
      var screen = PlanScreen()
      let text = screen.render(Data((header + "\r\n" + warnings + "\u{1B}[2J\u{1B}[H" + session + week).utf8))
      XCTAssertFalse(text.contains("Claude"))
      let found = PlanParser.claude(text, printed: screen.printed, now: now)
      XCTAssertEqual(found.first { $0.minutes == 10080 }?.used, 75)
      return found.first { $0.minutes == 10080 }?.weeklyOnlyPlan
    }
    XCTAssertEqual(check("Opus \u{B7}\u{1B}[1CClaude\u{1B}[1C\u{1B}[1mUltra"), "Ultra")
    XCTAssertNil(check("Opus \u{B7} Claude Max"))
    XCTAssertNil(check("Upgrade to Claude Ultra"))
    XCTAssertNil(check("Opus \u{B7} Claude Ultra", "Current session\r\n10% used\r\n"))
  }
  func testSpeedMonitor() throws {
    let data = Data(#"""
    {"hosts":[{"name":"a","model":"m","last_write":9.5,"live_write":0,"phase":"writing","seen_ago":1,"mem":{"gpu_temp":81},"hot":80},
    {"name":"b","last_write":0,"phase":"idle","seen_ago":2,"mem":null,"periods":{"week":[0,0,0]}},
    {"name":"c","last_write":20,"live_write":31,"phase":"writing","seen_ago":600}]}
    """#.utf8)
    let hosts = try XCTUnwrap(SpeedReport.parse(data)).hosts
    XCTAssertEqual(hosts.map(\.busy), [true, false, false])
    XCTAssertEqual(hosts.map(\.speed), [9.5, nil, 20])
    XCTAssertEqual(hosts.map(\.liveSpeed), [nil,nil,nil])
    XCTAssertTrue(hosts[0].rateLabel.hasPrefix("Last "))
    XCTAssertTrue(hosts[2].rateLabel.hasPrefix("Last "))
    XCTAssertEqual(hosts.map(\.hotNow), [true, false, false])
    XCTAssertEqual(hosts.map(\.idleAllWeek), [false, true, false])
    XCTAssertNil(SpeedReport.parse(Data("bad".utf8)))
    XCTAssertEqual(SpeedReport.address(" http://127.0.0.1:8099 ")?.absoluteString, "http://127.0.0.1:8099/api/state")
    XCTAssertEqual(SpeedReport.address("http://host:1/api/state")?.absoluteString, "http://host:1/api/state")
    for bad in [nil, "", "file:///etc/hosts", "host:80", "http://"] { XCTAssertNil(SpeedReport.address(bad)) }
  }
  func testSpeedMonitorAgesWhileWaitingAndKeepsOnlyNamedHistoricalEvidence() throws {
    let requested = Date(timeIntervalSince1970:1_800_000_000)
    let data = Data(#"""
    {"requestedAt":123,"hosts":[
      {"name":"live","seen_ago":57,"live_write":12,"last_write":7,"mem":{"gpu_temp":80}},
      {"name":"unknown","live_write":44,"phase":"writing","mem":{"gpu_temp":93}},
      {"name":"negative","seen_ago":-1,"live_write":18,"recent_n":4,"mem":{"gpu_temp":87}},
      {"name":"stale","seen_ago":60,"live_write":26,"phase":"writing","mem":{"gpu_temp":99}}
    ]}
    """#.utf8)
    let value = try XCTUnwrap(SpeedReport.parse(data,requestedAt:requested))
    let early = value.visible(at:requested.addingTimeInterval(2))
    XCTAssertEqual(early.map(\.fresh),[true,false,false,false])
    XCTAssertEqual(early.map(\.busy),[true,false,false,false])
    XCTAssertEqual(early.map(\.temperatureC),[80,nil,nil,nil])
    XCTAssertEqual(early.map(\.speed),[12,nil,nil,nil])
    XCTAssertTrue(early[0].hotNow)
    XCTAssertTrue(early[0].rateLabel.hasPrefix("Live "))
    XCTAssertEqual(early[3].rateLabel,"Stale")
    let late = try XCTUnwrap(value.visible(at:requested.addingTimeInterval(3)).first)
    XCTAssertFalse(late.busy)
    XCTAssertNil(late.liveSpeed)
    XCTAssertNil(late.temperatureC)
    XCTAssertFalse(late.hotNow)
    XCTAssertEqual(late.speed,7)
    XCTAssertTrue(late.rateLabel.hasPrefix("Last "))
    XCTAssertFalse(value.visible(at:requested.addingTimeInterval(-1)).contains(where:\.fresh))
  }

  func testIdleAndMissingSpeedEvidenceAreDifferent() throws {
    let now = Date(timeIntervalSince1970:1_800_000_000)
    let data = Data(#"""
    {"hosts":[
      {"name":"idle","phase":"idle","seen_ago":3,"live_write":888,"last_write":4,"periods":{"week":[]}},
      {"name":"quiet","phase":"idle","seen_ago":2,"periods":{"week":[0,0]}},
      {"name":"slow","seen_ago":0,"live_write":0.002,"mem":{"gpu_temp":351}},
      {"name":"cool","seen_ago":8,"recent_n":1,"mem":{"gpu_temp":81},"hot":82}
    ]}
    """#.utf8)
    let report = try XCTUnwrap(SpeedReport.parse(data,requestedAt:now))
    let shown = report.visible(at:now)
    XCTAssertEqual(shown.map(\.name),["idle","slow","cool"])
    XCTAssertEqual(shown.map(\.speed),[4,0.002,nil])
    XCTAssertEqual(shown.map(\.busy),[false,true,true])
    XCTAssertEqual(shown.map(\.temperatureC),[nil,nil,81])
    XCTAssertFalse(shown.contains(where:\.hotNow))
    XCTAssertEqual(shown[1].rateLabel,"Live <0.01")
  }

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
    var enriched = report
    enriched.enrich(sample,meter:History().snapshot().meter)
    XCTAssertTrue(enriched.valid)
    let fleet = FleetSummary([enriched,report],now:400)
    XCTAssertEqual(fleet.aiCPUPercent,25)
    XCTAssertEqual(fleet.leaders["cpuPercent"]?.host,"worker")
    XCTAssertEqual(fleet.reporting["cpuPercent"],2)
    XCTAssertEqual(fleet.leaders["writeBps"]?.value,30)
    XCTAssertTrue(FleetSummary([report],now:451).leaders.isEmpty)
    XCTAssertEqual(fleet.hosts,2)
    XCTAssertEqual(fleet.detailed,1)
    XCTAssertEqual(FleetSummary([enriched],now:451).hosts,0)
    XCTAssertFalse(String(decoding:try JSONEncoder().encode(enriched),as:UTF8.self).contains("private"))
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
    var rolling=report
    var samples=(0..<80).map { [now-4800+$0*60,0,0,-1,-1] }
    rolling.includeHistory(&samples)
    rolling.includeHistory(&samples)
    XCTAssertEqual(samples.count,60)
    XCTAssertTrue(rolling.valid)
    rolling.history=[[now,0,0,0,0],[now,0,0,0,0]]
    XCTAssertFalse(rolling.valid)
    rolling.history=[[now,1011,0,0,0]]
    XCTAssertFalse(rolling.valid)
    rolling.history=[[now-3600,0,0,0,0]]
    XCTAssertFalse(rolling.valid)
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
