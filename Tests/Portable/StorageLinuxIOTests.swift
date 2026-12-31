import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

final class StorageLinuxIOTests:XCTestCase {
  private func item(_ id:UInt64,_ birth:UInt64,_ writes:Int64, inode:UInt64 = 0,
                    at ticks:UInt64 = 0) -> AMLinuxIOCounter {
    AMLinuxIOCounter(id:id,generation:birth,inode:inode,read:0,written:writes,
                     capturedTicks:ticks,timeNamespace:ticks == 0 ? 0 : 1,ticksPerSecond:ticks == 0 ? 0 : 100)
  }

  func testPairedTaskLifetimesNeverInheritReapedChildWrites() throws {
    let input = Load(t:100,seconds:3,cores:8,physical:16_000_000,systemCPU:nil,swap:nil,
                     thermal:"Unknown",direct:nil,children:nil,other:nil,visible:4,sampled:0)
    var records = [
      1:Counter(pid:1,parent:0,born:40,name:"codex",read:0,written:0),
      2:Counter(pid:2,parent:1,born:41,name:"compiler",read:0,written:0),
      3:Counter(pid:3,parent:0,born:42,name:"unrelated",read:0,written:9),
      4:Counter(pid:4,parent:0,born:43,name:"AgentMeter",read:0,written:7)
    ]
    var tracker = ProcessTracker()
    var tasks = [1:LinuxIOCapture(counters:[item(1,40,0),item(10,44,0)]),
                 2:LinuxIOCapture(counters:[item(2,41,0)]),4:LinuxIOCapture(counters:[item(4,43,7)])]
    var prior = [Int:LinuxIOCapture]()
    var seen = [Int]()
    func poll() -> Impact {
      seen = []
      let reading = tracker.update(records,load:input,monitor:4,children:true) { counter,paired in
        seen.append(counter.pid)
        guard let current = tasks[counter.pid] else { return (nil,nil,true) }
        return current.delta(paired ? prior[counter.pid] : nil)
      }
      prior = tasks
      return reading
    }
    XCTAssertNil(poll().load.written)
    XCTAssertEqual(seen,[4,1,2])
    tasks[2] = LinuxIOCapture(counters:[item(2,41,65536)])
    records[2]?.written = 65536
    let active = poll()
    XCTAssertEqual(active.load.direct,0)
    XCTAssertEqual(active.load.children,65536)
    records[2] = nil
    tasks[2] = nil
    // Parent's process-wide I/O now includes the child it just waited for.
    records[1]?.written = 65536+4096
    tasks[1] = LinuxIOCapture(counters:[item(1,40,0),item(10,44,4096)])
    let finished = poll()
    XCTAssertEqual(finished.load.written,4096)
    XCTAssertEqual(Load.rollup([active.load,finished.load]).written,65536+4096)
    XCTAssertEqual(finished.load.monitorWrites,0)
    // A recycled TID contributes no delta while stable pairs remain usable.
    tasks[1] = LinuxIOCapture(counters:[item(1,40,512),item(10,77,99999)])
    let churn = poll()
    XCTAssertEqual(churn.load.written,512)
    XCTAssertEqual(churn.rows.first?.taskIOPartial,true)
    // A cleared or denied task list is unknown, without a process fallback.
    tasks[1] = nil
    records[1]?.written = 99999
    XCTAssertNil(poll().load.written)
    tasks[1] = LinuxIOCapture(counters:[item(1,40,600)])
    XCTAssertNil(poll().load.written)
    records[1]?.born = 42
    XCTAssertNil(poll().load.written)
  }

  func testTaskChurnDenialOverflowAndWholeDeviceResets() {
    let baseline = LinuxIOCapture(counters:[item(1,10,100),item(2,20,100)])
    let capped = LinuxIOCapture(counters:[item(1,10,120),item(2,20,110)],partial:true)
    XCTAssertEqual(capped.delta(baseline).written,30)
    XCTAssertTrue(capped.delta(baseline).partial)
    XCTAssertNil(capped.delta(baseline,disks:true).written)
    for changed in [[item(1,10,0),item(2,20,220)], [item(1,10,130),item(2,21,120)],
                    [item(1,10,130,inode:42),item(2,20,120)], [item(2,20,110)]] {
      let delta = LinuxIOCapture(counters:changed).delta(baseline,disks:true)
      XCTAssertTrue(delta.partial)
      XCTAssertNil(delta.written)
    }
    for malformed in [[],[item(1,10,0),item(1,10,1)],[item(1,0,1)],
                      [item(1,10,Int64.max),item(2,20,Int64.max)]] {
      XCTAssertNil(LinuxIOCapture(counters:malformed).delta(baseline).written)
    }
    let stable = LinuxIOCapture(counters:[item(1,10,100),item(2,20,110)])
    XCTAssertEqual(stable.delta(baseline,disks:true).written,10)
    XCTAssertFalse(stable.delta(baseline,disks:true).partial)
  }

  func testNewThreadWritesBelongToThePairedProcessAndNeverRepeat() {
    let load = Load(t:100,seconds:1,cores:8,physical:16_000_000,systemCPU:nil,swap:nil,
                    thermal:"Unknown",direct:nil,children:nil,other:nil,visible:2,sampled:0)
    var records = [1:Counter(pid:1,parent:0,born:40,name:"codex"),
                   2:Counter(pid:2,parent:1,born:41,name:"compiler")]
    var tracker = ProcessTracker()
    var last = [Int:LinuxIOCapture]()
    func poll(_ tick:UInt64,worker:Int64? = nil) -> Impact {
      var tasks = [item(2,41,5000,inode:22,at:tick)]
      if let worker { tasks.append(item(3,101,worker,inode:22,at:tick)) }
      let samples = [1:LinuxIOCapture(counters:[item(1,40,Int64(tick),inode:11,at:tick)]),
                     2:LinuxIOCapture(counters:tasks)]
      defer { last = samples }
      return tracker.update(records,load:load,monitor:9,children:true) { process,paired in
        samples[process.pid]!.delta(paired ? last[process.pid] : nil)
      }
    }
    XCTAssertNil(poll(100).load.written)
    let started = poll(200,worker:8192)
    XCTAssertEqual(started.load.direct,100)
    XCTAssertEqual(started.load.children,8192)
    XCTAssertEqual(started.load.written,8292)
    XCTAssertEqual(started.rows.first(where:{ $0.id == 2 })?.taskIOPartial,true)
    let writer = StorageEvidence(started).writers.first(where:{ $0.child })
    XCTAssertEqual(writer?.provider,"Codex")
    XCTAssertEqual(writer?.name,"compiler")
    XCTAssertEqual(writer?.write,8192)
    let continued = poll(300,worker:8448)
    XCTAssertEqual(continued.load.children,256)
    XCTAssertEqual(Load.rollup([started.load,continued.load]).children,8448)
    XCTAssertEqual(poll(400).load.children,0)
    // Losing the launching process's lifetime invalidates child pairing.
    records[1]?.born = 39
    XCTAssertNil(poll(500,worker:9999).load.children)
  }

  func testVerifiedThreadStartsRequireAConsistentBootClockAndStableAnchor() {
    let baseline = LinuxIOCapture(counters:[item(2,41,10,inode:8,at:100)])
    let stable = item(2,41,30,inode:8,at:200)
    let worker = item(3,101,4096,inode:8,at:200)
    let active = LinuxIOCapture(counters:[stable,worker])
    XCTAssertEqual(active.delta(baseline).written,4116)
    XCTAssertNil(active.delta(baseline,disks:true).written)
    XCTAssertNil(LinuxIOCapture(counters:[worker]).delta(baseline).written)
    for birth:UInt64 in [99,100,201] {
      var uncertain = active
      uncertain.counters[1].generation = birth
      XCTAssertEqual(uncertain.delta(baseline).written,20)
      XCTAssertTrue(uncertain.delta(baseline).partial)
    }
    for tick:UInt64 in [0,90,100,9601] {
      var uncertain = active
      uncertain.counters[0].capturedTicks = tick
      uncertain.counters[1].capturedTicks = tick
      XCTAssertEqual(uncertain.delta(baseline).written,20)
    }
    for hz:UInt32 in [0,60,250] {
      var earlier = baseline
      var later = active
      later.counters[0].ticksPerSecond = hz
      later.counters[1].ticksPerSecond = hz
      if hz != 250 { earlier.counters[0].ticksPerSecond = hz }
      XCTAssertEqual(later.delta(earlier).written,20)
    }
    var moved = active
    moved.counters[0].timeNamespace = 2
    moved.counters[1].timeNamespace = 2
    XCTAssertEqual(moved.delta(baseline).written,20)
    let reused = LinuxIOCapture(counters:[baseline.counters[0],item(3,50,1,inode:8,at:100)])
    // The old tail remains missing. A replacement born strictly after
    // poll one starts from the kernel's zero, independent of numeric TID.
    XCTAssertEqual(active.delta(reused).written,4116)
    XCTAssertTrue(active.delta(reused).partial)
    XCTAssertNil(active.delta(reused,disks:true).written)
    var uncertain = active
    uncertain.counters[1].generation = 100
    XCTAssertEqual(uncertain.delta(reused).written,20)
  }

  func testDesktopBridgeRetainsPartialTaskCoverage() throws {
    let sample:ObjectMap = ["sampleSeconds":2,"writeBps":128,"directWriteBps":128,
      "ioSource":"Linux paired task storage counters",
      "processes":[["pid":45,"name":"codex","provider":"Codex","taskIOPartial":true,
                    "writeBps":128] as ObjectMap]]
    let impact = Impact.desktop(sample,at:500,cores:4)
    XCTAssertEqual(impact.rows.first?.taskIOPartial,true)
    XCTAssertEqual(impact.rows.first?.written,256)
    XCTAssertEqual(impact.ioSource,"Linux paired task storage counters")
    XCTAssertTrue(impact.notes.contains(LinuxIOCapture.partialNote))
  }

  func testLegacyAndPairedArchiveLabelsForIndividualAndMixedWindows() throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:root) }
    let context = EngineContext(home:root,support:root.appendingPathComponent("data"),
                                sources:Source.defaults,quotasOnly:true)
    try EngineContext.$active.withValue(context) {
      let now = 1_798_320_000
      try IndexDatabase.ensureDirectory(support)
      let old = Load(t:now-500,seconds:10,cores:4,physical:10_000,systemCPU:nil,swap:nil,
                     thermal:"Unknown",diskRead:0,diskWrite:4096,read:0,written:1000,
                     direct:1000,children:nil,other:nil,visible:2,sampled:1)
      var current = old
      current.t = now-20
      current.storage = StorageEvidence()
      current.storage?.linuxTaskIO = true
      var host = old
      host.t = now-45
      host.read = nil
      host.written = nil
      host.direct = nil
      try Archive(write:true).save([],changes:[:],samples:[old,host,current])
      let single = try EngineRouter.query(["impact","--at",String(old.t)],now:now)
      let mixed = try EngineRouter.query(["disk","--since","1h","--compact"],now:now)
      let latest = try EngineRouter.query(["impact","--at",String(current.t)],now:now)
      let minute = try EngineRouter.query(["disk","--since","1m"],now:now)
      XCTAssertEqual(mixed["written"] as? Int,2000)
      XCTAssertEqual(minute["written"] as? Int,1000)
      for report in [single,mixed] {
        #if os(Linux)
        XCTAssertEqual(report["legacyProcessIO"] as? Bool,true)
        XCTAssertEqual(report["ioSource"] as? String,"Linux process counters including legacy inclusive I/O")
        XCTAssertTrue(ProcessReport.text(report,topic:"disk").contains("child I/O again"))
        #else
        XCTAssertNil(report["legacyProcessIO"])
        XCTAssertEqual(report["ioSource"] as? String,ResourceSource.io)
        #endif
      }
      for report in [latest,minute] {
        XCTAssertEqual(report["ioSource"] as? String,ResourceSource.io)
        XCTAssertNil(report["legacyProcessIO"])
        XCTAssertFalse(ProcessReport.text(report,topic:"disk").contains("child I/O again"))
      }
    }
  }
}
