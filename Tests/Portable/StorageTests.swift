import Foundation
import XCTest
@testable import AgentMeterEngine

final class StorageTests: XCTestCase {
  private let now = 1_798_320_000
  private func isolated(_ body: (URL) throws -> Void) throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:root) }
    let context = EngineContext(home:root,support:root.appendingPathComponent("data"),sources:Source.defaults,
                                quotasOnly:true)
    try EngineContext.$active.withValue(context) { try body(root) }
  }
  private func sample(_ at:Int, seconds:Double = 10, disk:Int? = 100, direct:Int? = 4,
                      child:Int? = 32, include:Bool = true) -> Impact {
    let rows = [
      ImpactRow(id:11,parent:1,root:11,name:"codex",provider:"Codex",child:false,read:0,written:direct),
      ImpactRow(id:12,parent:11,root:11,name:"rustc",provider:"Codex",child:true,read:3,written:child)
    ]
    var load = Load(t:at,seconds:seconds,cores:6,physical:16_000,systemCPU:nil,swap:nil,thermal:"Unknown",
                    diskRead:0,diskWrite:disk,read:3,written:measuredSum([direct,child]),
                    direct:direct,children:child,other:nil,visible:11,sampled:9)
    load.linked = 2
    load.monitorWrites = 2
    return Impact(load:load,rows:rows,notes:[],ioSource:ResourceSource.io,includeChildren:include)
  }
  private func storageRequest(_ args:[String] = []) throws -> ObjectMap {
    try EngineRouter.query(["storage"]+args+["--json"],now:now)
  }
  private func saved(_ list:[Load]) throws {
    try IndexDatabase.ensureDirectory(support)
    try Archive(write:true).save([],changes:[:],samples:list)
  }
  private func summary(_ report:ObjectMap) throws -> ObjectMap {
    try XCTUnwrap(report["summary"] as? ObjectMap)
  }

  func testWindowIncludesEveryPollAndPeakRatherThanExtrapolatingOne() throws {
    try isolated { root in
      var window = StorageWindow()
      for i in 1...6 {
        let impact = sample(now - 60 + 10*i, child:i == 4 ? 100 : 0)
        window.observe(impact,profile:root,capacity:false)
      }
      XCTAssertEqual(window.pending.count,1)
      let minute = try XCTUnwrap(window.pending.first)
      XCTAssertEqual(minute.seconds,60)
      XCTAssertEqual(minute.written,124)
      XCTAssertEqual(minute.diskWrite,600)
      XCTAssertEqual(minute.storage?.peak,10.4)
      XCTAssertEqual(minute.storage?.peakAt,now-20)
      XCTAssertEqual(minute.storage?.writers.first?.name,"rustc")
      XCTAssertEqual(minute.storage?.writers.first?.write,100)
      XCTAssertEqual(minute.storage?.writers.first?.provider,"Codex")
      try saved(window.pending)
      window.committed()
      XCTAssertTrue(window.pending.isEmpty)
      let result = try storageRequest(["--since","1h","--labels"])
      let totals = try summary(result)
      XCTAssertEqual(totals["aiWriteBytes"] as? Int,124)
      XCTAssertEqual(totals["directWriteBytes"] as? Int,24)
      XCTAssertEqual(totals["childWriteBytes"] as? Int,100)
      XCTAssertEqual(totals["monitorWriteBytes"] as? Int,12)
      XCTAssertEqual(totals["hostWriteBytes"] as? Int,600)
      XCTAssertEqual(totals["measuredSeconds"] as? Int,60)
      XCTAssertEqual(totals["gapSeconds"] as? Int,3540)
      XCTAssertEqual(totals["peakAt"] as? Int,now-20)
      let names = try XCTUnwrap(result["writers"] as? [ObjectMap])
      XCTAssertEqual(names.first?["name"] as? String,"rustc")
      XCTAssertEqual(names.first?["role"] as? String,"child")
      let hidden = try EngineRouter.output(["storage","--json"],result:storageRequest())
      XCTAssertFalse(hidden.contains("rustc"))
      XCTAssertFalse(hidden.contains("Codex"))
      XCTAssertFalse(hidden.contains(root.path))
      XCTAssertNil(try storageRequest(["--compact"])["series"])
      #if os(Windows)
      XCTAssertTrue(totals["aiSharePct"] is NSNull)
      XCTAssertEqual(result["ioKind"] as? String,"transfer")
      #else
      XCTAssertEqual(try XCTUnwrap(totals["aiSharePct"] as? Double),12400.0/600,accuracy:0.0001)
      XCTAssertEqual(totals["matchedSeconds"] as? Int,60)
      #endif
    }
  }

  func testDuplicateOrContradictoryWriterGroupsNeverReplaceMeasuredBytes() throws {
    try isolated { _ in
      var value = sample(now).storageReading()
      let valid = try XCTUnwrap(value.storage)
      XCTAssertTrue(valid.consistentWriters(value))
      let client = try XCTUnwrap(valid.writers.first { !$0.child })
      value.storage?.writers = [client,client]
      XCTAssertEqual(value.storage?.consistentWriters(value),false)
      var excess = client
      excess.read = 100
      value.storage?.writers = [excess]
      XCTAssertEqual(value.storage?.consistentWriters(value),false)
      try saved([value])
      let report = try storageRequest(["--since","1h"])
      XCTAssertEqual(try summary(report)["aiWriteBytes"] as? Int,36)
      XCTAssertEqual(report["writersLimited"] as? Bool,true)
      XCTAssertEqual((report["writers"] as? [ObjectMap])?.count,0)
    }
  }

  func testOverlapIsRejectedBeforeRollupAndAcrossCommits() throws {
    try isolated { root in
      var window = StorageWindow()
      window.observe(sample(now-40),profile:root,capacity:false)
      window.observe(sample(now-32,disk:999),profile:root,capacity:false)
      window.observe(sample(now-22),profile:root,capacity:false)
      window.flush(capacity:false)
      XCTAssertEqual(window.pending.map(\.diskWrite),[100,100])
      window.committed()
      window.observe(sample(now-14,disk:999),profile:root,capacity:false)
      window.observe(sample(now-4,seconds:10.5),profile:root,capacity:false)
      window.flush(capacity:false)
      XCTAssertEqual(window.pending.map(\.diskWrite),[100])
      var totals = StorageTotals(now-60..<now+1)
      let short = sample(now,seconds:0.8).storageReading()
      XCTAssertTrue(try totals.append(short))
      XCTAssertFalse(try totals.append(short))
      XCTAssertEqual(totals.hostWrite,100)
      XCTAssertTrue(totals.partial)
    }
  }

  func testEndRoundingCannotCompoundIntoExtraWrites() throws {
    try isolated { root in
      let polls = [sample(now-40),sample(now-30,seconds:10.55),
                   sample(now-20,seconds:10.55,disk:999),sample(now-10)]
      var totals = StorageTotals(now-100..<now+1)
      var window = StorageWindow()
      for (i,poll) in polls.enumerated() {
        XCTAssertEqual(try totals.append(poll.storageReading()),i != 2)
        window.observe(poll,profile:root,capacity:false)
      }
      window.flush(capacity:false)
      XCTAssertEqual(totals.hostWrite,300)
      XCTAssertEqual(totals.host.count,31)
      XCTAssertEqual(totals.incomplete,1)
      XCTAssertEqual(window.pending.compactMap(\.diskWrite).reduce(0,+),300)
      // Repeated half-second fractions with the expected advancing end
      // times are legal. A rejected poll cannot poison the next baseline.
      var clock = StorageSpan.Timeline()
      for i in 0..<100 {
        XCTAssertTrue(clock.accept(end:100+i*10+i/2,seconds:10.5))
      }
      var overlap = StorageSpan.Timeline()
      let kept = (1...20).filter { overlap.accept(end:100+$0,seconds:2) }
      XCTAssertEqual(kept.count,11)
      // The inverse case is a growing gap. Keep the measured deltas,
      // but never move the earlier polls into a later contiguous minute.
      var spaced = StorageWindow()
      for i in 0..<6 { spaced.observe(sample(now-55+i*11),profile:root,capacity:false) }
      spaced.flush(capacity:false)
      XCTAssertEqual(spaced.pending.map(\.seconds),[20,20,20])
      XCTAssertEqual(spaced.pending.compactMap(\.diskWrite).reduce(0,+),600)
    }
  }

  func testSleepDiscontinuityBusyWriterAndProfileIsolation() throws {
    try isolated { root in
      var window = StorageWindow()
      window.observe(sample(now-650),profile:root,capacity:false)
      window.observe(sample(now-640),profile:root,capacity:false)
      window.observe(sample(now-1,seconds:0),profile:root,capacity:false)
      window.observe(sample(now,seconds:1),profile:root,capacity:false)
      window.flush(capacity:false)
      XCTAssertEqual(window.pending.map(\.seconds),[20,1])
      try saved(window.pending)
      let totals = try summary(storageRequest(["--since","1h"]))
      XCTAssertEqual(totals["measuredSeconds"] as? Int,21)
      XCTAssertEqual(totals["hostWriteBytes"] as? Int,300)
      window.observe(sample(now+10),profile:root.appendingPathComponent("second"),capacity:false)
      XCTAssertTrue(window.pending.isEmpty)
      window.exclude(before:now+11)
      window.flush(capacity:false)
      XCTAssertTrue(window.pending.isEmpty)
      for i in 1...20 { window.observe(sample(now+60*i,seconds:60),profile:root,capacity:false) }
      XCTAssertEqual(window.pending.count,8)
    }
  }

  func testUnknownZeroUnmatchedIntervalsAndCumulativeUnderflow() throws {
    try isolated { _ in
      let a = sample(now-50,disk:20,direct:nil,child:nil).storageReading()
      let b = sample(now-40,disk:nil,direct:50,child:nil).storageReading()
      let c = sample(now-30,disk:100,direct:4,child:0).storageReading()
      let d = sample(now-20,disk:0,direct:0,child:0).storageReading()
      try saved([Load.rollup([a,b,c,d])])
      let t = try summary(storageRequest())
      XCTAssertEqual(t["hostWriteBytes"] as? Int,120)
      XCTAssertEqual(t["aiWriteBytes"] as? Int,54)
      XCTAssertEqual(t["measuredSeconds"] as? Int,30)
      XCTAssertEqual(t["observerSeconds"] as? Int,30)
      XCTAssertEqual(t["childWriteBytes"] as? Int,0)
      XCTAssertEqual(t["partial"] as? Bool,true)
      #if !os(Windows)
      XCTAssertEqual(t["aiSharePct"] as? Double,4)
      XCTAssertEqual(t["matchedHostWriteBytes"] as? Int,100)
      XCTAssertEqual(t["matchedSeconds"] as? Int,20)
      #endif
      try saved([sample(now,seconds:1,disk:2,direct:500,child:0).storageReading()])
      let conflict = try summary(storageRequest())
      XCTAssertTrue(conflict["aiSharePct"] is NSNull)
      XCTAssertTrue(conflict["otherWriteBytes"] is NSNull)
    }
  }

  func testOlderArchiveGapsCapacityAndRedaction() throws {
    try isolated { _ in
      let empty = try storageRequest()
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
      XCTAssertTrue(try summary(empty)["aiWriteBytes"] is NSNull)
      let old = sample(now-500).load
      var a = sample(now-120).storageReading()
      a.storage?.capacity = 1000
      a.storage?.available = 400
      var b = sample(now-60).storageReading()
      b.storage?.capacity = 1000
      b.storage?.available = 490
      try saved([old,a,b])
      let report = try storageRequest(["--since","7d","--timezone","UTC"])
      let t = try summary(report)
      XCTAssertEqual(t["spaceChangeBytes"] as? Int,-90)
      XCTAssertEqual(t["legacySamples"] as? Int,1)
      XCTAssertEqual(t["hostWriteBytes"] as? Int,300)
      XCTAssertEqual(report["from"] as? Int,now+1-604800)
      let csv = try EngineRouter.command(["storage","--since","7d","--csv","--timezone","UTC"],now:now).0
      XCTAssertTrue(csv.contains("hostWriteBytes"))
      XCTAssertFalse(csv.contains("rustc"))
      XCTAssertEqual(csv.split(whereSeparator:\.isNewline).count,
                     (report["series"] as? [ObjectMap] ?? []).count+1)
      for bad in [["--since","7d","--since","7d"],["--limit","0"],["--since","999d"],
                  ["--bucket","month"],["--timezone","Wrong/Zone"],["--csv"],["--until","today","--since","today"]] {
        XCTAssertThrowsError(try storageRequest(bad))
      }
    }
  }

  func testBoundedBudgetPreviewWarningAndNoWearProjection() throws {
    try isolated { _ in
      let opt = ["budget","--weekly-tb","1.250"]
      XCTAssertEqual(try storageRequest(opt)["weeklyBytes"] as? Int,1_250_000_000_000)
      XCTAssertFalse(fm.fileExists(atPath:StorageBudget.path.path))
      XCTAssertEqual(try storageRequest(opt+["--apply"])["applied"] as? Bool,true)
      try saved([sample(now-259200,disk:1_000_000_000_000).load,sample(now,disk:22).load])
      let x = try storageRequest(["--since","1h"])
      XCTAssertEqual(try summary(x)["hostWriteBytes"] as? Int,22)
      let budget = try XCTUnwrap(x["budget"] as? ObjectMap)
      XCTAssertEqual(budget["warning"] as? Bool,true)
      XCTAssertEqual(budget["over"] as? Bool,false)
      XCTAssertEqual(budget["hostBytes"] as? Int,1_000_000_000_022)
      XCTAssertNil(budget["wear"])
      for v in ["1e6","NaN","0","-1","100001","0.0001","2.",".25","1 2"] {
        XCTAssertThrowsError(try storageRequest(["budget","--weekly-tb",v,"--apply"]))
      }
      XCTAssertEqual(try storageRequest(["budget","--weekly-tb","off","--apply"])["weeklyBytes"] is NSNull,true)
    }
  }

  func testFootprintUsesOnlyKnownRootsWithoutReadingContentsOrClaimingProjects() throws {
    try isolated { root in
      let models = root.appendingPathComponent(".ollama/models")
      let logs = root.appendingPathComponent(".codex/sessions")
      let project = root.appendingPathComponent("shared-project")
      for path in [models,logs,project] { try fm.createDirectory(at:path,withIntermediateDirectories:true) }
      try Data(repeating:0x21,count:12345).write(to:models.appendingPathComponent("do-not-report-name"))
      try Data(repeating:0x31,count:9999).write(to:project.appendingPathComponent("private"))
      let roots = [StorageFootprint.Root(label:"Test model",category:"Model",url:models),
                   StorageFootprint.Root(label:"Test log",category:"Log",url:logs)]
      let one = try StorageFootprint.scan(roots,now:now,prior:nil)
      XCTAssertEqual(one.logical,12345)
      XCTAssertFalse(one.partial)
      let bytes = try JSONEncoder().encode(one)
      let text = String(decoding:bytes,as:UTF8.self)
      XCTAssertFalse(text.contains("do-not-report-name"))
      XCTAssertFalse(text.contains(root.path))
      try Data(repeating:0x2a,count:8192).write(to:logs.appendingPathComponent("add"))
      let two = try StorageFootprint.scan(roots,now:now+5,prior:one)
      XCTAssertEqual(two.logical,12345+8192)
      if let a = one.allocated, let b = two.allocated {
        XCTAssertEqual(two.growth,b-a)
      }
      let small = try StorageFootprint.scan(roots,now:now+8,prior:two,entryLimit:1)
      XCTAssertTrue(small.partial)
      XCTAssertNil(small.growth)
      XCTAssertTrue(small.rows.allSatisfy { $0.growth == nil })
      XCTAssertNil(small.render(now:now+8)["largestIncrease"])
      // Keep per-tool comparisons and overall growth on the same complete
      // scan, even after two interrupted measurements and a restart.
      let other = try StorageFootprint.scan(roots,now:now+12,prior:small,entryLimit:1)
      let recovered = try JSONDecoder().decode(StorageFootprint.Record.self,from:JSONEncoder().encode(other))
      try Data(repeating:0x5a,count:32_768).write(to:logs.appendingPathComponent("extra"))
      let latest = try StorageFootprint.scan(roots,now:now+14,prior:recovered)
      XCTAssertFalse(latest.partial)
      XCTAssertEqual(latest.comparedAt,two.at)
      XCTAssertNil(latest.carriedAllocations)
      let change = try XCTUnwrap(latest.rows.first { $0.label == "Test log" }?.growth)
      XCTAssertEqual(latest.growth,change)
      if change > 0 {
        let leader = try XCTUnwrap(latest.render(now:now+14)["largestIncrease"] as? ObjectMap)
        XCTAssertEqual(leader["label"] as? String,"Test log")
        XCTAssertEqual(leader["growthBytes"] as? Int,change)
        XCTAssertEqual(leader["baselineAt"] as? Int,two.at)
      }
    }
  }

  func testDSTAndUnsupportedRates() throws {
    let settings = try StorageRange(["--since","2026-11-01","--until","2026-11-02",
                                     "--timezone","America/Chicago","--bucket","hour"],now:now+86400*120)
    let parts = try settings.slices()
    XCTAssertEqual(parts.count,25)
    XCTAssertEqual(parts.reduce(0) { $0 + $1.count },25*3600)
    let mixed = StorageEvidence.Writer(.init("private/provider","a/secret.txt",true),write:0,read:nil)
    XCTAssertEqual(mixed.provider,"Unknown")
    XCTAssertEqual(mixed.name,"Unknown")
  }

  func testControllerComparisonIncludesOnlyCompleteNativeIntervals() throws {
    try isolated { _ in
      let start = now - 35
      let before = sample(start,disk:2000).storageReading()
      let straddle = sample(start+5,disk:999).storageReading()
      let full = sample(start+15).storageReading()
      let latest = sample(now,disk:0,direct:0,child:0).storageReading()
      try saved([before,straddle,full,latest,sample(now+10,disk:5000).load])
      let interval:ObjectMap = ["state":"measured","previousAt":start,"seconds":35]
      let device:ObjectMap = ["origin":"native","sampledAt":now,"change":interval]
      var imported = device, reset = device, old = device
      imported["origin"] = "imported"
      reset["change"] = ["state":"counter-reset"]
      old["change"] = ["state":"measured","previousAt":now-91*86400] as ObjectMap
      let document = StorageReport.withObservations(["devices":[device,device,imported,reset,old]],now:now)
      let controllers = try XCTUnwrap(document["devices"] as? [ObjectMap])
      for (index,item) in controllers.enumerated() {
        let change = try XCTUnwrap(item["change"] as? ObjectMap)
        if index > 1 { XCTAssertNil(change["observed"]); continue }
        let sameWindow = try XCTUnwrap(change["observed"] as? ObjectMap)
        XCTAssertEqual(sameWindow["scope"] as? String,"whole-machine")
        XCTAssertEqual(sameWindow["measuredSeconds"] as? Int,20)
        XCTAssertEqual(sameWindow["hostWriteBytes"] as? Int,100)
        XCTAssertEqual(sameWindow["aiWriteBytes"] as? Int,36)
        XCTAssertEqual(sameWindow["partial"] as? Bool,true)
        XCTAssertEqual(sameWindow["from"] as? Int,start)
        XCTAssertEqual(sameWindow["until"] as? Int,now)
        XCTAssertNil(sameWindow["aiSharePct"])
        XCTAssertNil(sameWindow["percentUsed"])
      }
    }
  }

  func testHealthAndOverviewAgreeAcrossIndependentPeriods() throws {
    try isolated { _ in
      try StorageDevices.$offline.withValue(true) {
        let tag = Data(repeating:0x22,count:32)
        func record(_ stamp:Int, _ units:String) throws {
          var reading = StorageDeviceReading(source:.apple,transport:.nvme,sampledAt:stamp)
          reading.localTag = tag
          reading.unitsWritten = StorageCounter(units)
          try StorageDeviceStore.save(StorageDeviceHistory(sampledAt:stamp,current:[reading]),imported:false)
        }
        try record(now-120,"1000")
        try record(now,"1100")
        try saved([sample(now-60,seconds:60).storageReading(),sample(now,seconds:60).storageReading()])
        let standalone = try storageRequest(["health"])
        let old = try storageRequest(["--since",String(now-86400),"--until",String(now-3600)])
        XCTAssertTrue(try summary(old)["hostWriteBytes"] is NSNull)
        let nested = try XCTUnwrap(old["devices"] as? ObjectMap)
        for response in [standalone,nested] {
          let row = try XCTUnwrap((response["devices"] as? [ObjectMap])?.first)
          let change = try XCTUnwrap(row["change"] as? ObjectMap)
          XCTAssertEqual(change["hostBytesWritten"] as? Int,51_200_000)
          let observed = try XCTUnwrap(change["observed"] as? ObjectMap)
          XCTAssertEqual(observed["hostWriteBytes"] as? Int,200)
          XCTAssertEqual(observed["aiWriteBytes"] as? Int,72)
          XCTAssertEqual(observed["coveragePct"] as? Double,100)
          XCTAssertEqual(observed["partial"] as? Bool,false)
          XCTAssertTrue(StorageCommand.text(response)?.contains("Whole machine") == true)
        }
      }
    }
  }

  func testSchedulesRequireAnOptInAndReserveFailedAttempts() throws {
    try isolated { _ in
      let config = ["health","schedule","--every-hours","6"]
      XCTAssertEqual(try storageRequest(config)["applied"] as? Bool,false)
      XCTAssertFalse(fm.fileExists(atPath:StorageSchedule.file.path))
      let isManual = try XCTUnwrap(storageRequest(["health"])["schedule"] as? ObjectMap)
      XCTAssertEqual(isManual["state"] as? String,"manual")
      let change = try storageRequest(config+["--apply"])
      XCTAssertEqual(change["nextAt"] as? Int,now+21_600)
      _ = try storageRequest(["footprint","schedule","--every-hours","24","--apply"])
      let early = try StorageSchedule.performDue(now:now+21_599) { _ in XCTFail("too early") }
      XCTAssertFalse(early)
      var seen = [StorageSchedule.Topic]()
      XCTAssertThrowsError(try StorageSchedule.performDue(now:now+21_600) { topic in
        seen.append(topic)
        throw EngineFailure("fixture")
      })
      XCTAssertFalse(try StorageSchedule.performDue(now:now+21_601) { _ in XCTFail("retry") })
      XCTAssertEqual(seen,[.health])
      _ = try storageRequest(["health","schedule","--every-hours","off","--apply"])
      XCTAssertTrue(try StorageSchedule.performDue(now:now+100_000) { seen.append($0) })
      XCTAssertEqual(seen,[.health,.footprint])
      XCTAssertFalse(try StorageSchedule.performDue(now:now+100_001) { _ in XCTFail("backfill") })
      XCTAssertFalse(fm.fileExists(atPath:StorageDeviceStore.directory.path))
      for bad in [["0"],["06"],["6","--apply","--apply"],["24","--start"],["3"],["off","--path","/"]] {
        XCTAssertThrowsError(try storageRequest(["footprint","schedule","--every-hours"] + bad))
      }
    }
  }

  func testDifferentCountersAndInvalidWindowsNeverPolluteTotals() throws {
    try isolated { _ in
      var item = sample(now-30,disk:1_000).storageReading()
      item.storage?.basis = "other-os"
      var missing = sample(now-20,disk:2_000).storageReading()
      missing.storage?.observed = 0
      try saved([item,missing,sample(now-10).storageReading()])
      let totals = try summary(storageRequest())
      XCTAssertEqual(totals["aiWriteBytes"] as? Int,36)
      XCTAssertEqual(totals["hostWriteBytes"] as? Int,100)
      XCTAssertTrue(totals["aiSharePct"] is NSNull)
      XCTAssertEqual(totals["partial"] as? Bool,true)
    }
  }

  #if os(macOS)
  func testMacDiskCheckKeepsHostProcessAndControllerSeparate() throws {
    let start = now-10
    func device(_ t:Int, _ units:String) -> StorageDeviceHistory {
      var drive = StorageDeviceReading(source:.apple,transport:.nvme,sampledAt:t)
      drive.localTag = Data(repeating:9,count:32)
      drive.unitsWritten = StorageCounter(units)
      return StorageDeviceHistory(sampledAt:t,current:[drive])
    }
    let a = device(start,"1000"), b = device(now,"1002")
    let one = sample(now,seconds:1,disk:150_000,direct:50_000,child:20_000)
    let doc = StorageMacAudit.summarize(seconds:10,now:start,elapsed:10,samples:Array(repeating:one,count:10),
                                       before:a,after:b)
    XCTAssertEqual(doc["observedWriteBytes"] as? Int,1_500_000)
    XCTAssertEqual(doc["aiWriteBytes"] as? Int,700_000)
    XCTAssertEqual(doc["controllerWriteBytes"] as? Int,1_024_000)
    XCTAssertTrue(doc["unassignedWriteBytes"] is NSNull)
    XCTAssertNil(doc["aiSharePct"])
    XCTAssertNil(StorageMacAudit.deviceBytes(a,device(now,"999")))
    var multiple = b
    multiple.current.append(b.current[0])
    XCTAssertNil(StorageMacAudit.deviceBytes(a,multiple))
    let gap = StorageMacAudit.summarize(seconds:10,now:start,elapsed:50,samples:[one],before:a,after:b)
    XCTAssertEqual(gap["state"] as? String,"unavailable")
    XCTAssertTrue(gap["aiWriteBytes"] is NSNull)
  }
  #endif
}
