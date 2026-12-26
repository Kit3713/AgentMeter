import Foundation
import XCTest
@testable import AgentMeterEngine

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
    let hierarchy=ProcessTree(impact.rows.reversed())
    XCTAssertEqual(hierarchy.rows.map(\.id),[1,3,4,2])
    XCTAssertEqual(hierarchy.depth[4],2)
    XCTAssertEqual(hierarchy.branch(3).map(\.id),[3,4])
    XCTAssertEqual(ProcessTree(impact.rows,root:3).rows.map(\.id),[3,4])
    XCTAssertTrue(ProcessTree(impact.rows,root:9999).rows.isEmpty)
    var cyclic = impact.rows
    cyclic[0].parent=2
    XCTAssertEqual(Set(ProcessTree(cyclic).rows.map(\.id)).count,4)
    cyclic[0].born=999
    XCTAssertEqual(ProcessTree(cyclic).depth[2],0)
    XCTAssertEqual(impact.rows.map(\.id),[1,2,3,4])
    XCTAssertEqual(impact.load.machineShare ?? -1, 100 * 7.0 / 18, accuracy: 0.0001)
    XCTAssertEqual(impact.load.coreLabel(impact.load.cpu),"7.00")
    XCTAssertEqual(impact.load.directCPU,100)
    XCTAssertEqual(impact.load.childCPU,600)
    XCTAssertEqual(impact.clients("cpu").count,2)
    XCTAssertEqual(impact.rows.last?.root,3)
    XCTAssertEqual(impact.rows[2].launchedBy,"Codex")
    var live = History().snapshot().meter
    live.attach(impact)
    XCTAssertEqual(live.estimatedByProvider["Claude"],1)
    live.recent=[Agent(id:"CC-a",provider:1,model:"test",last:live.updated,running:true)]
    XCTAssertEqual(live.estimatedAgents,1)
    live.recent[0].children=[ChildActivity(id:"sub",time:live.updated,model:"m")]
    XCTAssertEqual(live.estimatedAgents,2)
    let parentAndChild=live
    live.recent[0].running=false
    XCTAssertEqual(live.estimatedAgents,1)
    live.launches=nil
    live.recent=[Agent(id:"CX-a",provider:0,model:"test",last:live.updated,running:false)]
    live.recent[0].signal="Codex turn ended"
    XCTAssertEqual(live.estimatedAgents,0)
    live=parentAndChild
    // Sessions opened by the Claude app are not nested agents. One started from a session's shell is.
    var app = [11:sample(11,1,"Claude"),12:sample(12,11,"disclaimer"),13:sample(13,12,"claude")]
    var opened = ProcessTracker()
    live.launches=nil
    live.recent=[]
    live.attach(opened.update(app,load:input,monitor:99,children:true))
    XCTAssertEqual(live.estimatedAgents,0)
    app[14]=sample(14,13,"zsh")
    app[15]=sample(15,14,"claude")
    live.attach(opened.update(app,load:input,monitor:99,children:true))
    XCTAssertEqual(live.estimatedByProvider["Claude"],1)
    live=parentAndChild
    var chain=rows
    chain[7]=sample(7,3,"bash")
    chain[8]=sample(8,7,"agy")
    chain[9]=sample(9,8,"codex")
    live.attach(tracker.update(chain,load:input,monitor:5,children:false))
    XCTAssertEqual(live.launches?["Claude"]?["Antigravity"],1)
    XCTAssertEqual(live.launches?["Antigravity"]?["Codex"],1)
    XCTAssertEqual(live.estimatedAgents,4)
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
  func testLocalEngineAttribution() {
    for (name, label) in [("LM Studio", "LM Studio"), ("LLMSTER.EXE", "LM Studio"),
      ("ollama_llama_server", "Ollama"), ("llama-server", "llama.cpp"),
      ("mlx_lm.server", "MLX"), ("vllm", "vLLM"), ("local-ai", "LocalAI"),
      ("koboldcpp.exe", "KoboldCpp"), ("gpt4all-chat", "GPT4All")] {
      XCTAssertEqual(ProcessTracker.brand(name), label)
      XCTAssertTrue(LocalEngine.isLocal(label))
    }
    for name in ["server", "node", "mlx", "python", "lms", "python3", "not-ollama",
                 "llama-server-test", "ollama log", "llamafile-helper", "llama"] {
      XCTAssertNil(ProcessTracker.brand(name))
    }
    func counter(_ pid: Int, _ parent: Int, _ name: String) -> Counter {
      Counter(pid: pid, parent: parent, born: UInt64(pid), name: name,
        cpu: 0, memory: 100, read: nil, written: 0)
    }
    let load = Load(t: 20, seconds: 2, cores: 8, physical: 100000, systemCPU: 80, swap: nil,
      thermal: "Unknown", diskRead: nil, diskWrite: nil, direct: nil, children: nil, other: nil,
      visible: 7, sampled: 0)
    var p = ProcessTracker()
    var rows = [1: counter(1,0,"codex"), 2: counter(2,1,"ollama"), 3: counter(3,2,"python"),
      4: counter(4,2,"llama-server"), 5: counter(5,4,"claude"), 6: counter(6,0,"AgentMeter"),
      7: counter(7,6,"ollama")]
    let first = p.update(rows,load:load,monitor:6,children:true)
    XCTAssertNil(cpuSum(first.localRows))
    for id in 1...7 { rows[id]?.cpu = 1; rows[id]?.written = 200 }
    let impact = p.update(rows,load:load,monitor:6,children:true)
    XCTAssertEqual(impact.localRows.map(\.id), [2,3,4])
    XCTAssertEqual(impact.localClients("cpu").map(\.id), ["Ollama", "llama.cpp"])
    XCTAssertEqual(impact.load.share(cpuSum(impact.localRows)), 18.75)
    XCTAssertEqual(impact.load.machineShare, 31.25)
    XCTAssertEqual(measuredSum(impact.localRows.map(\.written)), 600)
    XCTAssertEqual(impact.load.written,1000)
    let direct = p.update(rows,load:load,monitor:6,children:false)
    XCTAssertEqual(direct.localRows.map(\.id), [2,4])
  }
  func testWorkerGPUExcludesAppsAndUnverifiedChildren() throws {
    func row(_ id:Int, _ name:String, _ gpu:Double?, _ parent:String? = nil) -> ImpactRow {
      ImpactRow(gpuMsPerSecond:gpu,id:id,parent:0,root:id,name:name,
                provider:parent ?? ProcessTracker.brand(name)!,child:parent != nil)
    }
    let input = Load(t:123, seconds:2, cores:8, physical:1024, systemCPU:nil, swap:nil, thermal:"Unknown", direct:nil, children:nil, other:nil, visible:8, sampled:8)
    var impact = Impact(load:input,rows:[
      row(1,"Codex (Aperitif)",33.5),row(2,"Claude Helper",0.5)
    ],notes:[])
    impact.load.systemGPUPercent = 23
    impact.load.runtimeGPUMsPerSecond = 999 // old app snapshot
    impact.aggregateGPU()
    XCTAssertNil(impact.load.runtimeGPUMsPerSecond)
    XCTAssertEqual(impact.load.workerProcesses,0)
    XCTAssertEqual(impact.load.aiGPUMsPerSecond,34)
    XCTAssertEqual(impact.load.systemGPUPercent,23)
    impact.rows += [row(3,"LM Studio Helper (GPU)",10),row(4,"python",20,"Ollama"),
                    row(5,"ollama",5)]
    impact.aggregateGPU()
    XCTAssertNil(impact.load.runtimeGPUMsPerSecond)
    XCTAssertEqual(impact.load.workerProcesses,0)
    XCTAssertEqual(impact.load.aiGPUMsPerSecond,69)
    impact.rows.append(row(6,"llama-server.EXE",nil))
    impact.aggregateGPU()
    XCTAssertEqual(impact.load.workerProcesses,1)
    XCTAssertNil(impact.load.runtimeGPUMsPerSecond)
    impact.rows.append(row(7,"ollama-runner",0))
    impact.aggregateGPU()
    XCTAssertEqual(impact.load.runtimeGPUProcesses,1)
    XCTAssertEqual(impact.load.runtimeGPUMsPerSecond,0)
    impact.rows.append(row(8,"mlx_lm.generate",15))
    impact.aggregateGPU()
    XCTAssertEqual(impact.load.workerProcesses,3)
    XCTAssertEqual(impact.load.runtimeGPUProcesses,2)
    XCTAssertEqual(impact.load.runtimeGPUMsPerSecond,15)
    XCTAssertEqual(impact.load.aiGPUMsPerSecond,84)
    impact.rows.removeAll()
    impact.aggregateGPU()
    XCTAssertNil(impact.load.runtimeGPUMsPerSecond)
    XCTAssertNil(impact.load.aiGPUMsPerSecond)
    XCTAssertEqual(impact.load.workerProcesses,0)
  }
  func testSavings() throws {
    let prices = Dictionary(uniqueKeysWithValues: ClaudePrice.list.map { ($0.name, $0) })
    let million = Counts(fresh: 1_000_000, cached: 1_000_000, output: 1_000_000)
    XCTAssertEqual(try XCTUnwrap(prices["Claude Opus 5.6"]).cost(million), 24.2, accuracy: 1e-9)
    XCTAssertEqual(try XCTUnwrap(prices["Claude Sonnet 5.6"]).cost(million), 12.1, accuracy: 1e-9)
    XCTAssertEqual(try XCTUnwrap(prices["Claude Haiku 5.5"]).cost(million), 0.61, accuracy: 1e-9)
    XCTAssertEqual(ClaudePrice.dollars(0), "$0.00")
    XCTAssertEqual(ClaudePrice.dollars(0.004), "<$0.01")
    XCTAssertEqual(ClaudePrice.dollars(12.345), "$12.35")

    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
    defer { for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + end) } }
    let now = 1_798_050_000
    let db = try Archive(write: true, url: url)
    XCTAssertNil(try Savings.load(db, now, [0]).first)
    func fact(_ source: Int, _ time: Int, _ n: Int) -> Fact {
      Fact(time: time, source: source, model: "m", session: "S-x", counts: Counts(fresh: n, cached: 2 * n, output: 3 * n))
    }
    try db.save([("a", fact(0, now, 1)), ("b", fact(0, now - 3 * 86400, 10)), ("c", fact(0, now - 30 * 86400, 100)),
      ("d", fact(1, now, 5000)), ("e", fact(0, now + 60, 9000))], changes: [:], samples: [])
    let saved = try Savings.load(db, now, [0])
    XCTAssertEqual(saved.periods.map(\.counts.fresh), [1, 11, 111])
    XCTAssertEqual(saved.periods.map(\.counts.output), [3, 33, 333])
    XCTAssertEqual(saved.first, now - 30 * 86400)
  }
  func testCalendarSavings() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
    defer { for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + end) } }
    let db = try Archive(write: true, url: url)
    // Wednesday 23 December 2026, then that week's Monday, the Sunday before and the month before.
    let now = 1_798_050_000
    let facts = [(0, 1), (2, 10), (3, 100), (30, 1000)].map { days, n in
      ("\(days)", Fact(time: now - days * 86400, source: 0, model: "m", session: "S-x", counts: Counts(fresh: n)))
    }
    try db.save(facts, changes: [:], samples: [])
    let s = try Savings.calendar(db, now, [0])
    XCTAssertEqual(s.periods.map(\.id), ["Today", "Week", "Month", "All"])
    XCTAssertEqual(s.periods.map(\.counts.fresh), [1, 11, 111, 1111])
  }
  func testLongPromptPricing() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
    defer { for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + end) } }
    let db = try Archive(write:true,url:url)
    let now = 1_798_050_000
    let start = try XCTUnwrap(Report.moment("7d",now))
    func record(_ t:Int,_ cached:Int) -> Fact {
      Fact(time:t,source:0,model:"m",session:"S-test",counts:Counts(fresh:90_000,cached:cached,output:100))
    }
    try db.save([("a",record(now,10_000)),("b",record(start,10_001)),("c",record(start-1,10_001))],
                changes:[:],samples:[])
    let value = try Savings.load(db,now,[0])
    XCTAssertEqual(value.periods.map(\.records),[1,2,3])
    XCTAssertEqual(value.periods.map(\.longRecords),[0,1,2])
    let week = value.periods[1]
    let haiku = try XCTUnwrap(ClaudePrice.list.first { $0.name.contains("Haiku") })
    XCTAssertEqual(haiku.estimate(week),0.00915 + 0.04575005,accuracy:1e-10)
    XCTAssertEqual(ClaudePrice.list[0].estimate(week),ClaudePrice.list[0].cost(week.counts))
  }
}
