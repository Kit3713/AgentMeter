import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

final class StorageBuildEvidenceTests:XCTestCase {
  private let now = 1_800_000_000

  private func projection(_ name:String,_ input:ObjectMap) throws -> ObjectMap {
    let options = try FleetControlCommand.Options(["inspect","studio","storage",name])
    let query = try FleetToolQuery(options,now:now)
    let wire = try FleetProjection(query:query,key:[UInt8](repeating:0x37,count:32)).project(input)
    let bytes = try JSONSerialization.data(withJSONObject:wire)
    XCTAssertLessThanOrEqual(bytes.count,FleetInspection.maximum)
    let text = String(decoding:bytes,as:UTF8.self)
    for privateValue in ["sensitive", "private-file", "example-alias", "amprogress", "directoryName", "cloneID"] {
      XCTAssertFalse(text.contains(privateValue))
    }
    let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? ObjectMap)
    return try FleetToolReports.checked(query,decoded,at:now)
  }

  func testCleanupCanHideTwoLargeRisesWithoutExplainingWhoWroteTheFiles() throws {
    var record = StorageFootprint.Record(at:now)
    record.history = [.init(at:now-180,allocated:500,used:9000,volume:17,capacity:20000),
                      .init(at:now-120,allocated:600,used:1000,volume:17,capacity:20000),
                      .init(at:now-60,allocated:650,used:3000,volume:17,capacity:20000)]
    record.allocated = 720
    record.used = 5500
    record.volume = 17
    record.capacity = 20000
    record.comparedAt = now-60
    record.growth = 70
    let raw = record.render(now:now)
    let peer = try projection("footprint",raw)
    for input in [raw,peer] {
      let balance = try XCTUnwrap(input["balance"] as? ObjectMap)
      XCTAssertEqual(balance["scopeVerified"] as? Bool,true)
      XCTAssertEqual(balance["gapBytes"] as? Int,-3720)
      let peak = try XCTUnwrap(balance["peak"] as? ObjectMap)
      XCTAssertEqual(peak["gapBytes"] as? Int,4380)
      XCTAssertEqual(peak["from"] as? Int,now-120)
      XCTAssertEqual(peak["until"] as? Int,now)
      XCTAssertEqual(peak["toolChangeBytes"] as? Int,120)
      XCTAssertEqual(peak["homeUsedChangeBytes"] as? Int,4500)
      let serialized = String(decoding:try JSONSerialization.data(withJSONObject:input),as:UTF8.self)
      XCTAssertFalse(serialized.contains("\"volume\":"))
      let window = StorageBuildEvidence.Window.choose(now:now,previous:nil,peak:peak)
      XCTAssertEqual(window.basis,.footprint)
      XCTAssertEqual(window.from,now-120)
    }
    let slice = record.render(now:now,period:now-120..<now)
    XCTAssertEqual((slice["balance"] as? ObjectMap)?["gapBytes"] as? Int,1950)
    record.volume = 31
    let replaced = record.render(now:now)
    XCTAssertNil(replaced["homeUsedChangeBytes"])
    XCTAssertEqual((replaced["balance"] as? ObjectMap)?["state"] as? String,"unavailable")
    record.volume = nil
    let legacy = try projection("footprint",record.render(now:now))
    XCTAssertEqual((legacy["balance"] as? ObjectMap)?["scopeVerified"] as? Bool,false)
  }

  func testGapsAreSignedAndNeverInventedFromPartialOrAmbiguousReadings() throws {
    let old = StorageFootprint.Point(at:now-30,allocated:10,used:100)
    let flat = StorageFootprint.Point(at:now,allocated:30,used:100)
    func compare(_ series:[StorageFootprint.Point],partial:Bool = false) -> ObjectMap {
      StorageBalance.report(StorageBalance.history(series),period:nil,now:now,partial:partial)
    }
    XCTAssertEqual(compare([old,flat])["gapBytes"] as? Int,-20)
    XCTAssertNil(compare([old,flat])["peak"])
    XCTAssertEqual(compare([old,flat],partial:true)["stale"] as? Bool,true)
    for bad in [[old], [old,old], [flat,old], [old,.init(at:now+1,allocated:1,used:2)],
                [old,.init(at:now,allocated:10,used:nil)],
                [.init(at:now-1,allocated:0,used:Int.max),.init(at:now,allocated:Int.max,used:0)]] {
      XCTAssertNil(compare(bad)["gapBytes"])
    }
    XCTAssertEqual(StorageBuildEvidence.Window.choose(now:now,previous:now-40,peak:nil).basis,.previous)
    XCTAssertEqual(StorageBuildEvidence.Window.choose(now:now,previous:nil,peak:nil).basis,.day)
  }

  private func item(id:UInt64=7, parent:Bool = false, depth:Int32=1, created:Int64,
                    modified:Int64=100, size:Int64=8192, exclusive:Int64 = -1) -> AMStorageEntry {
    var e = AMStorageEntry()
    e.volume = 17
    e.low = id
    e.depth = depth
    e.directory = parent ? 1 : 0
    e.createdAt = created
    e.modifiedAt = modified
    e.changeSeconds = 10
    e.logical = size
    e.allocated = size
    e.privateBytes = exclusive
    return e
  }

  func testAggregateSeparatesBirthModificationRetainedAndPrivateAllocation() throws {
    var x = StorageBuildEvidence(window:.init(from:100,until:200,basis:.footprint),now:now)
    var clone = item(created:100,modified:199,exclusive:0)
    clone.cloneReferences = 2
    XCTAssertTrue(x.observe(clone,kind:.rustIncremental))
    XCTAssertTrue(x.observe(item(created:101,modified:200,exclusive:4096),kind:.rustIncremental))
    XCTAssertTrue(x.observe(item(created:90,modified:110),kind:.rustDeps))
    XCTAssertTrue(x.observe(item(created:200,modified:220),kind:.other))
    XCTAssertTrue(x.observe(item(created:-1,modified:125),kind:.other))
    XCTAssertTrue(x.valid)
    XCTAssertEqual(x.total.allocated,40960)
    XCTAssertEqual(x.total.created,16384)
    XCTAssertEqual(x.total.unchanged,8192)
    XCTAssertEqual(x.total.changed,8192)
    XCTAssertEqual(x.total.unknownBirth,8192)
    XCTAssertEqual(x.total.createdPrivate,4096)
    XCTAssertEqual(x.total.cloned,8192)
    XCTAssertEqual(x.render()["coveragePct"] as? Double,80)
    XCTAssertEqual(x.render()["privateCoveragePct"] as? Double,40)
    x.compare(["Rust incremental":12288,".build":5000],at:now-60)
    XCTAssertEqual(x.changes?[.swift],-5000)
    XCTAssertEqual(x.changes?[.rustIncremental],4096)
    XCTAssertEqual(x.changes?[.rustDeps],8192)
    var unknown = StorageBuildEvidence(window:x.window,now:now)
    XCTAssertTrue(unknown.observe(item(created:-1,modified:-1),kind:.other))
    XCTAssertTrue(unknown.render()["createdBytes"] is NSNull)
    XCTAssertTrue(unknown.render()["privateBytes"] is NSNull)
    XCTAssertTrue(unknown.observe(item(created:150,size:-1),kind:.other))
    XCTAssertNil(unknown.baseline)
    XCTAssertEqual(StorageBuildEvidence.Kind.build.descend("core").descend("target").descend("debug").descend("incremental"),.rustIncremental)
    XCTAssertEqual(StorageBuildEvidence.Kind.build.descend(".build").descend("Products"),.products)
  }

  func testSeparateFilesCannotProveAPairedObservation() throws {
    var x = StorageBuildEvidence(window:.init(from:100,until:200,basis:.footprint),now:now)
    XCTAssertTrue(x.observe(item(created:50,modified:0),kind:.other))
    XCTAssertTrue(x.observe(item(created:0,modified:110,exclusive:420),kind:.other))
    let fields = ["unchangedBytes","changedBytes","createdPrivateBytes"]
    for key in fields { XCTAssertTrue(x.render()[key] is NSNull,key) }
    XCTAssertEqual(x.render()["createdBytes"] as? Int,0)
    XCTAssertEqual(x.render()["privateBytes"] as? Int,420)
    XCTAssertTrue(x.observe(item(created:0,modified:0),kind:.other))
    XCTAssertTrue(x.observe(item(created:12,modified:20,exclusive:0),kind:.other))
    let data = try JSONEncoder().encode(x.total)
    let paired = try JSONDecoder().decode(StorageBuildEvidence.Amount.self,from:data)
    XCTAssertTrue(paired.valid)
    for key in fields { XCTAssertEqual(paired.render()[key] as? Int,0,key) }
    var old = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? ObjectMap)
    old["pairedTimes"] = nil
    old["pairedPrivate"] = nil
    old["newFileTime"] = nil
    old["olderFileTime"] = nil
    var legacy = try JSONDecoder().decode(StorageBuildEvidence.Amount.self,
      from:JSONSerialization.data(withJSONObject:old))
    for key in fields { XCTAssertTrue(legacy.render()[key] is NSNull,key) }
    XCTAssertTrue(legacy.add(item(created:150,modified:151,exclusive:125),window:x.window))
    XCTAssertEqual(legacy.render()["unchangedBytes"] as? Int,8192)
    XCTAssertEqual(legacy.render()["createdPrivateBytes"] as? Int,125)
  }

  func testModificationAndCloneEvidenceUseTheirOwnEligibleFiles() {
    var x = StorageBuildEvidence(window:.init(from:100,until:200,basis:.footprint),now:now)
    XCTAssertTrue(x.observe(item(created:150,modified:0,exclusive:50),kind:.other))
    XCTAssertTrue(x.observe(item(created:50,modified:70),kind:.other))
    XCTAssertTrue(x.render()["unchangedBytes"] is NSNull)
    XCTAssertEqual(x.render()["changedBytes"] as? Int,0)
    XCTAssertTrue(x.render()["fullCloneBytes"] is NSNull)
    var clone = item(created:150,modified:250)
    clone.cloneReferences = 2
    XCTAssertTrue(x.observe(clone,kind:.rustDeps))
    XCTAssertEqual(x.render()["unchangedBytes"] as? Int,0)
    let deps = x.groups[.rustDeps]?.render()
    XCTAssertTrue(deps?["privateBytes"] is NSNull)
    XCTAssertEqual(deps?["fullCloneBytes"] as? Int,8192)
    XCTAssertTrue(x.observe(item(created:50,modified:0),kind:.rustDeps))
    XCTAssertTrue(x.groups[.rustDeps]?.render()["changedBytes"] is NSNull)
  }

  func testResumeCursorPinsIdentityAndPreviouslyVisitedPrefix() throws {
    let root = item(id:1,parent:true,depth:0,created:10)
    let first = item(id:2,created:20)
    let branch = item(id:3,parent:true,depth:1,created:30)
    var initial = StorageFolderCursor()
    for e in [root,first,branch] { XCTAssertEqual(initial.record(e),.count) }
    XCTAssertTrue(initial.canSave)
    var replay = StorageFolderCursor(initial.frames)
    var changed = root
    changed.changeSeconds = 88
    XCTAssertEqual(replay.record(changed),.count)
    XCTAssertEqual(replay.record(item(id:5,created:40)),.deferred)
    XCTAssertEqual(replay.record(first),.skip)
    XCTAssertEqual(replay.record(branch),.descend)
    XCTAssertEqual(replay.record(item(id:6,depth:2,created:30)),.count)
    XCTAssertFalse(replay.pending)
    XCTAssertEqual(replay.deferred,1)
    var moved = StorageFolderCursor(initial.frames)
    changed.low = 10
    XCTAssertEqual(moved.record(changed),.invalid)
    var drift = StorageFolderCursor(initial.frames)
    XCTAssertEqual(drift.record(root),.count)
    XCTAssertEqual(drift.record(item(id:2,created:20,size:0)),.skip)
    XCTAssertEqual(drift.record(branch),.invalid)
  }

  func testUnstartedFolderDoesNotClaimZeroBytesOrCompleteEvidence() throws {
    try FleetFixtures.isolated {
      let scan = StorageFolderWalk(budgetMS:0)
      let measured = try scan.measure(home.path,diagnostic:.init(
        folder:String(repeating:"c",count:32),now:now,
        window:.init(from:now-120,until:now,basis:.previous),earlier:nil,pages:[]))
      XCTAssertEqual(measured.state,"budget")
      XCTAssertNil(measured.analysis)
      XCTAssertNil(measured.observedAllocatedBytes)
      XCTAssertNil(measured.allocatedBytes)
    }
  }

  func testDeepTreesAndSiblingsUseTheSameManualBudget() throws {
    try FleetFixtures.isolated {
      let folder = home.appendingPathComponent("deep")
      #if os(Windows)
      let depth = 69
      #else
      let depth = 128
      #endif
      var dir = folder
      for _ in 0..<depth { dir = dir.appendingPathComponent("d") }
      try fm.createDirectory(at:dir,withIntermediateDirectories:true)
      try Data(repeating:7,count:4096).write(to:dir.appendingPathComponent("tail"))
      try Data(repeating:8,count:42).write(to:folder.appendingPathComponent("peer"))
      let short = try StorageFolderWalk().measure(folder.path)
      XCTAssertEqual(short.depthLimit,1)
      XCTAssertTrue(short.partial)
      let registration = try StorageFolders.action(["add","--alias","Depth","--path",folder.path,"--apply"],now:now)
      let id = try XCTUnwrap(registration["id"] as? String)
      let scan = try StorageFolders.action(["scan","--id",id],now:now+1)
      let row = try XCTUnwrap((scan["folders"] as? [ObjectMap])?.first)
      XCTAssertEqual(row["directories"] as? Int,depth)
      XCTAssertEqual(row["files"] as? Int,2)
      XCTAssertEqual(row["logicalBytes"] as? Int,4138)
      XCTAssertEqual(row["depthLimit"] as? Int,0)
    }
  }

  func testOrdinarySchedulePreservesTheDatedManualAnalysisAndItsBaseline() throws {
    try FleetFixtures.isolated {
      let folder = home.appendingPathComponent("build")
      try fm.createDirectory(at:folder,withIntermediateDirectories:true)
      try Data(repeating:6,count:4096).write(to:folder.appendingPathComponent("before"))
      _ = try StorageFolders.action(["add","--path",folder.path,"--alias","Tests","--every-hours","6","--apply"],now:now)
      let start = try StorageFolders.action(["scan","--alias","Tests"],now:now)
      let first = try XCTUnwrap((start["folders"] as? [ObjectMap])?.first)
      XCTAssertNotNil(first["analysis"])
      XCTAssertTrue(try StorageFolders.runDue(now:now+21600))
      let rows = try StorageFolders.report(now:now+21601,since:now-1,until:now+21602,labels:false)
      let scheduled = try XCTUnwrap((rows["folders"] as? [ObjectMap])?.first)
      XCTAssertEqual((scheduled["analysis"] as? ObjectMap)?["sampledAt"] as? Int,now)
      let late = try StorageFolders.report(now:now+21601,since:now+2,until:now+21602,labels:false)
      XCTAssertNil((late["folders"] as? [ObjectMap])?.first?["analysis"])
      let second = try StorageFolders.action(["scan","--alias","Tests"],now:now+21602)
      let result = try XCTUnwrap((second["folders"] as? [ObjectMap])?.first)
      XCTAssertEqual(result["baselineAt"] as? Int,now+21600)
      XCTAssertEqual((result["analysis"] as? ObjectMap)?["baselineAt"] as? Int,now)
    }
  }

  func testBoundedPassesRetainHardLinkIdentityAndPrivateNamesStayLocal() throws {
    try FleetFixtures.isolated {
      let folder = home.appendingPathComponent("sensitive-build")
      let path = folder.appendingPathComponent("build/slots")
      var original:URL?
      for slot in 0..<12 {
        let dir = path.appendingPathComponent("slot\(slot)/repo/target/debug/incremental")
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        for number in 0..<6 {
          let file = dir.appendingPathComponent("private-file\(number)")
          if number == 0, let first = original { try fm.linkItem(at:first,to:file) }
          else {
            try Data(repeating:7,count:4096).write(to:file)
            if original == nil { original = file }
          }
        }
      }
      let registration = try StorageFolders.action(["add","--alias","example-alias","--path",folder.path,"--apply"],now:now)
      let id = try XCTUnwrap(registration["id"] as? String)
      let stamp = epoch()
      let window = StorageBuildEvidence.Window(from:stamp-180,until:stamp+5,basis:.previous)
      var prior = StorageFolderMeasurement()
      var pages = [StorageFolderProgress.Page]()
      defer { for page in pages { page.discard() } }
      for i in 0..<24 {
        let diagnostic = StorageFolderWalk.Diagnostic(folder:id,now:stamp+6+i,window:window,earlier:prior.analysis,pages:pages)
        prior = try StorageFolderWalk(entryLimit:30).measure(folder.path,diagnostic:diagnostic)
        guard let new = prior.progress else { break }
        pages = new
        let bytes = try Data(contentsOf:XCTUnwrap(pages.last).url)
        XCTAssertFalse(String(decoding:bytes,as:UTF8.self).contains("private-file"))
        XCTAssertFalse(String(decoding:bytes,as:UTF8.self).contains("sensitive-build"))
        XCTAssertNil(prior.allocatedBytes)
        XCTAssertEqual(prior.analysis?.resumable,true)
      }
      XCTAssertEqual(prior.state,"ready","\(prior.issues)")
      XCTAssertGreaterThan(prior.analysis?.passes ?? 0,1)
      XCTAssertEqual(prior.files,61)
      XCTAssertEqual(prior.hardLinks,11)
      XCTAssertEqual(prior.logicalBytes,61*4096)
      XCTAssertEqual(prior.analysis?.groups[.rustIncremental]?.files,61)
      let full = try StorageFolderWalk().measure(folder.path)
      XCTAssertEqual(prior.allocatedBytes,full.allocatedBytes)
      XCTAssertEqual(prior.logicalBytes,full.logicalBytes)
      XCTAssertEqual(prior.directories,full.directories)
      _ = try StorageFolders.action(["scan","--id",id,"--labels"],now:now)
      let query = try FleetToolQuery(FleetControlCommand.Options(["inspect","studio","storage","folders"]),now:now)
      let period = try XCTUnwrap(query.interval(at:now))
      let local = try StorageFolders.report(now:now,since:period.lowerBound,until:period.upperBound,labels:true)
      let remote = try projection("folders",local)
      let first = try XCTUnwrap((local["folders"] as? [ObjectMap])?.first)
      let peer = try XCTUnwrap((remote["folders"] as? [ObjectMap])?.first)
      XCTAssertNotEqual(peer["id"] as? String,id)
      XCTAssertNil(peer["alias"])
      let a = try XCTUnwrap(first["analysis"] as? ObjectMap), b = try XCTUnwrap(peer["analysis"] as? ObjectMap)
      XCTAssertEqual(a["allocatedBytes"] as? Int,b["allocatedBytes"] as? Int)
      XCTAssertEqual(b["state"] as? String,"reported")
      XCTAssertEqual((b["rows"] as? [ObjectMap])?.first?["name"] as? String,"Rust incremental")
    }
  }
}
