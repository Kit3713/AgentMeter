import Foundation
import XCTest
@testable import AgentMeterEngine

final class StorageWriterTests:XCTestCase {
  let now = 1_805_123_200

  private func isolated(_ action:(URL)throws->Void) throws {
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    try fm.createDirectory(at:dir,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:dir) }
    let env = EngineContext(home:dir,support:dir,sources:Source.defaults,quotasOnly:true)
    try EngineContext.$active.withValue(env) {
      try StorageDevices.$offline.withValue(true) { try action(dir) }
    }
  }
  private func data(_ at:Int, tool:String = "rustc", number:Int = 0) -> Impact {
    let base = UInt64(500+number)
    let rows = [
      ImpactRow(born:100,id:11,parent:1,root:11,name:"claude",provider:"Claude",child:false,written:2),
      ImpactRow(born:200,id:12,parent:11,root:11,name:"zsh",provider:"Claude",child:true,written:0),
      ImpactRow(born:base,id:13,parent:12,root:11,name:"cargo",provider:"Claude",child:true,written:5),
      ImpactRow(born:base+100,id:14,parent:13,root:11,name:tool,provider:"Claude",child:true,read:2,written:80),
      ImpactRow(born:base+110,id:15,parent:14,root:11,name:"ld",provider:"Claude",child:true,written:13)
    ]
    let load = Load(t:at,seconds:10,cores:4,physical:16000,systemCPU:nil,swap:nil,thermal:"Unknown",
        diskWrite:120,written:100,direct:2,children:98,other:0,visible:6,sampled:5,linked:5)
    return Impact(load:load,rows:rows,notes:[],ioSource:ResourceSource.io,includeChildren:true)
  }

  private func provider(_ t:Int, ambiguous:Bool = false) -> Meter {
    var m = History().snapshot().meter
    let job = TerminalJob(id:"private-task",pid:12,start:t-45,tools:["unexportable"],processBorn:200)
    let source = Agent(jobs:[job],processBorn:100,processID:11,id:"CC-private",provider:1,model:"hidden",last:t,running:true)
    m.updated = t
    m.recent = [source]
    if ambiguous {
      var duplicate = source
      duplicate.id = "CC-other"
      m.recent.append(duplicate)
    }
    return m
  }

  private func ask(_ flags:[String] = []) throws -> ObjectMap {
    try StorageCommand.run(["writers","--since","1h"]+flags+["--json"],now:now)
  }

  private func rows(_ result:ObjectMap) throws -> [ObjectMap] {
    try XCTUnwrap(result["rows"] as? [ObjectMap])
  }

  private func write(_ events:[Load]) throws {
    try Archive(write:true,resolveSessions:false).save([],changes:[:],samples:events)
  }

  func testCompilerAndLinkerRollUpToOneLaunchWithSessionAndJob() throws {
    try isolated { root in
      var window = StorageWindow()
      var point = data(now-60)
      point.load.seconds = 0
      window.observe(point,profile:root,capacity:false,meter:provider(now-60))
      for i in 1...6 {
        let instant = now-60+10*i
        window.observe(data(instant),profile:root,capacity:false,meter:provider(instant))
      }
      let entry = try XCTUnwrap(window.pending.first)
      XCTAssertEqual(entry.written,600)
      let json = String(decoding:try JSONEncoder().encode(entry),as:UTF8.self)
      for field in ["CC-private","private-task","unexportable","processBorn","\"pid\":","\"born\":",root.path] {
        XCTAssertFalse(json.contains(field))
      }
      try write([entry])
      let all = try ask(["--labels"])
      let summary = try XCTUnwrap(all["summary"] as? ObjectMap)
      XCTAssertEqual(summary["directWriteBytes"] as? Int,12)
      XCTAssertEqual(summary["childWriteBytes"] as? Int,588)
      XCTAssertEqual(summary["indirectPct"] as? Double,98)
      XCTAssertEqual(summary["trackedWriteBytes"] as? Int,600)
      XCTAssertEqual(summary["unlinkedWriteBytes"] as? Int,0)
      XCTAssertEqual(summary["runs"] as? Int,1)
      let paths = try rows(all)
      XCTAssertEqual(paths.count,4)
      XCTAssertEqual(paths.first?["title"] as? String,"claude → zsh → cargo → rustc")
      XCTAssertEqual(paths.first?["writeBytes"] as? Int,480)
      XCTAssertEqual(paths.first?["sharePct"] as? Double,80)
      XCTAssertEqual(paths.first?["peakWriteBps"] as? Double,8)
      let run = try rows(ask(["--by","run","--labels"]))
      XCTAssertEqual(run.count,2)
      XCTAssertEqual(run.first?["writeBytes"] as? Int,588)
      XCTAssertTrue((run.first?["title"] as? String)?.contains("cargo") == true)
      let key = try XCTUnwrap(run.first?["key"] as? String)
      let view = try ask(["--by","tool","--filter-by","run","--filter",key,"--labels"])
      XCTAssertEqual(try rows(view).compactMap { $0["writeBytes"] as? Int },[480,78,30])
      let selected = try XCTUnwrap(view["summary"] as? ObjectMap)
      XCTAssertEqual(selected["selectedWriteBytes"] as? Int,588)
      XCTAssertEqual(selected["hostWriteBytes"] as? Int,720)
      XCTAssertEqual(try rows(ask(["--by","session"])).count,1)
      let job = try rows(ask(["--by","job"]))
      XCTAssertEqual(job.first?["writeBytes"] as? Int,588)
      XCTAssertEqual(job.first?["title"] as? String,"Job 1")
      let legacy = try StorageCommand.run(["--since","1h","--json","--labels"],now:now)
      let finding = try XCTUnwrap(legacy["writerFinding"] as? ObjectMap)
      XCTAssertEqual(finding["writeBytes"] as? Int,480)
      XCTAssertEqual(finding["key"] as? String,paths.first?["key"] as? String)
      let series = try XCTUnwrap(view["series"] as? [ObjectMap])
      XCTAssertEqual(series.compactMap { $0["writeBytes"] as? Int }.reduce(0,+),588)
      let csv = try EngineRouter.command(["storage","writers","--labels","--csv"],now:now).0
      XCTAssertFalse(csv.contains("rustc"))
      XCTAssertEqual(csv.split(whereSeparator:\.isNewline).count,5)
    }
  }

  func testRepetitionPIDsGapsAndAmbiguity() throws {
    try isolated { root in
      var tracker = StorageWorkTracker()
      let first = now-70
      _ = tracker.observe(data(first),meter:provider(first))
      let old = tracker.observe(data(first+10),meter:provider(first+10))
      XCTAssertEqual(old.leading.first?.id.chain.last,"rustc")
      let swap = tracker.observe(data(first+20,number:1),meter:provider(first+20))
      XCTAssertEqual(swap.leading.map(\.write),[2])
      XCTAssertEqual(swap.departed,3)
      let new = tracker.observe(data(first+30,number:1),meter:provider(first+30,ambiguous:true))
      XCTAssertTrue(new.leading.allSatisfy { $0.id.session == nil && $0.id.job == nil })
      XCTAssertNotEqual(new.leading.first?.id.run,old.leading.first?.id.run)
      var alerts = StorageWorkFindings()
      for entry in old.leading+new.leading { alerts.add(entry) }
      let rendered = try alerts.render(labels:true,total:200)
      XCTAssertTrue((rendered.first?["detail"] as? String)?.contains("2 observed cargo runs") == true)
      var lost = data(first+40,number:1)
      lost.rows.remove(at:1)
      XCTAssertEqual(tracker.observe(lost).leading.map(\.write),[2])
      XCTAssertTrue(tracker.observe(data(now+300)).leading.isEmpty)
      var duplicate = data(now+310)
      duplicate.rows.append(duplicate.rows[0])
      XCTAssertTrue(tracker.observe(duplicate).leading.isEmpty)
      var disabled = data(now+320)
      disabled.includeChildren = false
      _ = tracker.observe(disabled)
      disabled.load.t += 10
      XCTAssertEqual(tracker.observe(disabled).leading.map(\.write),[2])
      XCTAssertFalse(fm.fileExists(atPath:root.appendingPathComponent("activity.sqlite").path))
    }
  }

  func testKeyIsolationAndNoRecognitionByCoincidence() throws {
    try isolated { _ in
      var tracker = StorageWorkTracker()
      _ = tracker.observe(data(now-10,tool:"private-project-name"))
      let impact = data(now,tool:"private-project-name")
      var load = impact.storageReading()
      load.storage?.work = tracker.observe(impact).leading
      try write([load])
      let hidden = try ask()
      XCTAssertFalse(String(describing:hidden).contains("private-project-name"))
      XCTAssertTrue(String(describing:try ask(["--labels"])).contains("private-project-name"))
      let localKey = try XCTUnwrap(try rows(hidden).first?["key"] as? String)
      var remoteKeys = Set<String>()
      for salt:UInt8 in [2,4] {
        try StorageDisclosure.$fleetKey.withValue(Array(repeating:salt,count:32)) {
          let report = try ask(["--labels"])
          XCTAssertFalse(String(describing:report).contains("private-project-name"))
          let key = try XCTUnwrap(try rows(report).first?["key"] as? String)
          XCTAssertNotEqual(localKey,key)
          remoteKeys.insert(key)
          let drill = try ask(["--by","tool","--filter-by","chain","--filter",key])
          XCTAssertEqual(try rows(drill).first?["writeBytes"] as? Int,80)
          XCTAssertEqual(try rows(ask(["--filter-by","chain","--filter",localKey])).count,0)
        }
      }
      XCTAssertEqual(remoteKeys.count,2)
      for bad in [["--by","command"],["--filter","0123456789abcdef"],["--filter-by","tool"],
                  ["--filter-by","chain","--filter","raw name"],["--by","tool","--by","chain"]] {
        XCTAssertThrowsError(try ask(bad))
      }
    }
  }

  func testDuplicatePathAndExcessReadsCannotInflateRanking() throws {
    try isolated { _ in
      var tracker = StorageWorkTracker()
      _ = tracker.observe(data(now-10))
      let sample = data(now)
      let paths = tracker.observe(sample).leading
      let ld = try XCTUnwrap(paths.first { $0.id.chain.last == "ld" })
      var reading = sample.storageReading()
      reading.storage?.work = paths
      XCTAssertEqual(StorageWork.checked(reading)?.count,4)
      reading.read = 2
      XCTAssertEqual(StorageWork.checked(reading)?.count,4)
      reading.read = 1
      XCTAssertNil(StorageWork.checked(reading))
      reading.read = nil
      reading.storage?.work = [ld,ld] // 26 bytes would fit in the 98-byte child total.
      XCTAssertNil(StorageWork.checked(reading))
      try write([reading])
      let result = try ask()
      XCTAssertTrue(try rows(result).isEmpty)
      let summary = try XCTUnwrap(result["summary"] as? ObjectMap)
      XCTAssertEqual(summary["unlinkedWriteBytes"] as? Int,100)
    }
  }

  func testMissingAndExcessDetail() throws {
    try isolated { _ in
      var tracker = StorageWorkTracker()
      _ = tracker.observe(data(now-10))
      let impact = data(now)
      var over = impact.storageReading()
      var items = tracker.observe(impact).leading
      items[0].write = 900
      over.storage?.work = items
      try write([data(now-10).load,over])
      let result = try ask()
      let s = try XCTUnwrap(result["summary"] as? ObjectMap)
      XCTAssertTrue(try rows(result).isEmpty)
      XCTAssertTrue(s["trackedWriteBytes"] is NSNull)
      XCTAssertEqual(s["unlinkedWriteBytes"] as? Int,200)
      XCTAssertEqual(s["partial"] as? Bool,true)
      XCTAssertTrue(s["indirectPct"] is NSNull || s["indirectPct"] as? Double == 98)
    }
  }
}
