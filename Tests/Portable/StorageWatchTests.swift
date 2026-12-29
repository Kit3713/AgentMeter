import Foundation
import XCTest
@testable import AgentMeterEngine

final class StorageWatchTests: XCTestCase {
  private let start = 1_805_123_400
  private func impact(_ t:Int) -> Impact {
    let rows = [
      ImpactRow(born:100,id:11,parent:1,root:11,name:"claude",provider:"Claude",child:false,written:100),
      ImpactRow(born:200,id:12,parent:11,root:11,name:"sh",provider:"Claude",child:true,written:0),
      ImpactRow(born:300,id:13,parent:12,root:11,name:"clang",provider:"Claude",child:true,written:900)
    ]
    let load = Load(t:t,seconds:60,cores:4,physical:65536,systemCPU:nil,swap:nil,thermal:"Unknown",
                    diskWrite:2000,written:1000,direct:100,children:900,other:nil,visible:3,sampled:3,linked:3)
    return Impact(load:load,rows:rows,notes:[],ioSource:ResourceSource.io,includeChildren:true)
  }

  private func meter(_ t:Int) -> Meter {
    var value = History().snapshot().meter
    let job = TerminalJob(id:"hidden-job",pid:12,start:start-120,tools:["hidden-tool"],processBorn:200)
    value.updated = t
    value.recent = [Agent(jobs:[job],processBorn:100,processID:11,id:"CC-hidden-session",
                          provider:1,model:"hidden-model",last:t,running:true)]
    return value
  }

  private func object<T:Encodable>(_ value:T) throws -> Any {
    try JSONSerialization.jsonObject(with:JSONEncoder().encode(value))
  }

  func testBridgePairsCurrentMeterAndNeverBorrowsStaleClaims() throws {
    try FleetFixtures.isolated {
      try StorageDevices.$offline.withValue(true) {
        func tick(_ t:Int,_ source:Meter?) throws -> [StorageWork] {
          var payload:ObjectMap = ["fleetAction":"watchHistory","indexedPartial":false,
                                   "impact":try object(impact(t))]
          if let source { payload["meter"] = try object(source) }
          let result = try FleetBridge.respond(payload,now:t)
          XCTAssertEqual(result["state"] as? String,"recorded")
          let load = try XCTUnwrap(Archive().loads(t,t+1).first)
          XCTAssertEqual(load.written,1000)
          let raw = String(decoding:try JSONEncoder().encode(load),as:UTF8.self)
          for token in ["hidden-", "\"pid\":", "\"born\":", "processBorn", home.path] {
            XCTAssertFalse(raw.contains(token))
            XCTAssertFalse(String(describing:result).contains(token))
          }
          return try XCTUnwrap(load.storage?.work)
        }
        XCTAssertTrue(try tick(start,meter(start)).isEmpty)
        let linked = try tick(start+60,meter(start+60))
        XCTAssertEqual(linked.map(\.write),[900,100])
        XCTAssertEqual(linked.first?.id.chain,["claude","sh","clang"])
        XCTAssertNotNil(linked.first?.id.session)
        XCTAssertNotNil(linked.first?.id.job)
        XCTAssertEqual(linked.first?.id.session,linked.last?.id.session)
        XCTAssertNil(linked.last?.id.job)
        // The previous meter is fresh but does not belong to this capture.
        let early = try tick(start+120,meter(start+60))
        XCTAssertEqual(early.first?.id.run,linked.first?.id.run)
        XCTAssertTrue(early.allSatisfy { $0.id.session == nil && $0.id.job == nil })
        let resumed = try tick(start+180,meter(start+180))
        XCTAssertNil(resumed.first?.id.session)
        XCTAssertNotNil(try tick(start+240,meter(start+240)).first?.id.session)
        var wrong = meter(start+300)
        wrong.profileKeys = Array(keys.reversed())
        XCTAssertNil(try tick(start+300,wrong).first?.id.session)
        XCTAssertNil(try tick(start+360,nil).first?.id.session)
        XCTAssertTrue(try tick(start+600,meter(start+600)).isEmpty)
        XCTAssertFalse(fm.fileExists(atPath:cache.path))
        XCTAssertFalse(fm.fileExists(atPath:Impact.file.path))
      }
    }
  }

  func testHeadlessProviderStatusChecksOwnershipAndBoundsBeforePairing() throws {
    try FleetFixtures.isolated {
      let directory = home.appendingPathComponent(".claude/sessions")
      try fm.createDirectory(at:directory,withIntermediateDirectories:true)
      func status(_ name:String,_ state:String,at:Int) throws {
        let doc:ObjectMap = ["sessionId":name,"pid":11,"status":state,"statusUpdatedAt":at*1000,
                             "name":"hidden-title"]
        try JSONSerialization.data(withJSONObject:doc).write(to:directory.appendingPathComponent(name+".json"))
      }
      let job = TerminalJob(id:"hidden-job",pid:12,start:start-360,tools:[],processBorn:200)
      var owner = StorageWatchMeter.Owner(born:100,started:start-600)
      var probes = 0
      func capture(_ time:Int,profile:Int = 1) -> Meter? {
        StorageWatchMeter.collect(impact(time),profiles:[profile],budgetMS:2_000) { _,_ in
          probes += 1
          return owner
        }
      }
      try status("hidden","busy",at:start-1)
      XCTAssertNil(capture(start,profile:0))
      XCTAssertNil(StorageWatchMeter.collect(impact(start),profiles:[1],budgetMS:0) { _,_ in
        XCTFail("Budget exhausted before scanning")
        return nil
      })
      XCTAssertEqual(probes,0)
      let watch = StorageWatch()
      _ = watch.reading(impact(start),meter:capture(start),now:start)
      let second = watch.reading(impact(start+60),meter:capture(start+60),now:start+60)
      XCTAssertEqual(probes,2)
      XCTAssertNotNil(second.storage?.work?.first?.id.session)
      XCTAssertNil(second.storage?.work?.first?.id.job)
      try status("hidden","idle",at:start)
      XCTAssertNil(capture(start))
      try status("hidden","waiting_for_permission",at:start)
      XCTAssertNotNil(capture(start))
      try status("hidden","busy",at:start-601)
      XCTAssertNil(capture(start))
      try status("hidden","busy",at:start+6)
      XCTAssertNil(capture(start))
      try status("hidden","busy",at:start)
      owner = StorageWatchMeter.Owner(born:101,started:start-600)
      XCTAssertNil(capture(start))
      owner = StorageWatchMeter.Owner(born:100,started:start-600,jobs:[job])
      let withJob = ExecutionSnapshot(now:start,meter:capture(start),impact:impact(start))
      XCTAssertEqual(withJob.jobOwners[12],job.id)
      try status("another","busy",at:start)
      let conflict = ExecutionSnapshot(now:start,meter:capture(start),impact:impact(start))
      XCTAssertTrue(conflict.owners.isEmpty)
      XCTAssertTrue(conflict.jobOwners.isEmpty)
      #if !os(Windows)
      let link = directory.appendingPathComponent("redirect.json")
      try fm.createSymbolicLink(at:link,withDestinationURL:directory.appendingPathComponent("hidden.json"))
      let before = probes
      XCTAssertNil(capture(start))
      XCTAssertEqual(probes,before)
      try fm.removeItem(at:link)
      #endif
      try Data(repeating:0,count:131_073).write(to:directory.appendingPathComponent("oversized.json"))
      XCTAssertNil(capture(start))
      XCTAssertNil(StorageWatchMeter.local(impact(start)))
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
    }
  }

  func testOnlyCommittedWatcherMinuteStartsOneDueFolderScan() throws {
    try FleetFixtures.isolated {
      func enroll(_ name:String,automatic:Bool) throws {
        let folder = home.appendingPathComponent(name)
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        try Data(repeating:1,count:42).write(to:folder.appendingPathComponent("file"))
        let schedule = automatic ? ["--every-hours","6"] : []
        _ = try StorageFolders.action(["add","--path",folder.path,"--alias",name,"--apply"]+schedule,
                                      now:start-21_600)
      }
      try enroll("manual",automatic:false)
      try enroll("first",automatic:true)
      try enroll("second",automatic:true)
      func completed() throws -> [ObjectMap] {
        let data = try StorageFolders.action(["list","--labels"],now:start+60)
        return try XCTUnwrap(data["folders"] as? [ObjectMap]).filter { $0["lastAutomatic"] as? Bool == true }
      }
      var calls = 0
      func observe(_ t:Int) -> String? {
        let r = FleetSync.observe(impact:impact(t),now:max(t,start),indexedPartial:false) {
          calls += 1
          return nil
        }
        return r["state"] as? String
      }
      XCTAssertEqual(observe(start-120),"unavailable")
      try IndexLease.withWriter(Archive.file) { XCTAssertEqual(observe(start),"busy") }
      try JSONEncoder().encode(impact(start)).write(to:Impact.file)
      XCTAssertEqual(observe(start),"collector")
      XCTAssertEqual(calls,0)
      XCTAssertTrue(try completed().isEmpty)
      try JSONEncoder().encode(impact(start-120)).write(to:Impact.file)
      XCTAssertEqual(observe(start),"recorded")
      XCTAssertEqual(observe(start),"already-sampled")
      XCTAssertEqual(calls,1)
      XCTAssertEqual(try completed().count,1)
      XCTAssertEqual(observe(start+60),"recorded")
      let saved = try completed()
      XCTAssertEqual(calls,2)
      XCTAssertEqual(Set(saved.compactMap { $0["alias"] as? String }),["first","second"])
      XCTAssertEqual(saved.compactMap { $0["logicalBytes"] as? Int },[42,42])
      XCTAssertEqual(saved.compactMap { ($0["history"] as? [ObjectMap])?.count },[1,1])
    }
  }
}
