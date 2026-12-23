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
}
