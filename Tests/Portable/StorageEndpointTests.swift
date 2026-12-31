import Foundation
import XCTest
@testable import AgentMeterEngine

/// Synthetic polls only. No live process, device or archive access.
final class StorageEndpointTests:XCTestCase {
  private let now = 1_805_123_400

  private func sample(_ offset:Int, direct:Int = 0, child:ImpactRow? = nil,
                      host:Int = 100, include:Bool = true) -> Impact {
    var rows = [ImpactRow(born:101,id:11,parent:1,root:11,name:"codex",provider:"Codex",
                          child:false,written:direct)]
    if let child { rows.append(child) }
    let load = Load(t:now+offset,seconds:10,cores:4,physical:65536,systemCPU:nil,swap:nil,
                    thermal:"Unknown",diskWrite:host,written:measuredSum(rows.map(\.written)),
                    direct:direct,children:child?.written,other:nil,visible:rows.count,
                    sampled:rows.compactMap(\.written).count,linked:rows.count)
    return Impact(load:load,rows:rows,notes:[],ioSource:ResourceSource.io,includeChildren:include)
  }

  private func tool(_ write:Int? = nil, born:UInt64? = 201) -> ImpactRow {
    ImpactRow(born:born,id:12,parent:11,root:11,name:"rustc",provider:"Codex",child:true,written:write)
  }

  private func totals(_ samples:[Load], seconds:Int = 60) throws -> ObjectMap {
    var result = StorageTotals((now+1-seconds)..<(now+1))
    for load in samples { XCTAssertTrue(try result.append(load)) }
    return result.json
  }

  func testPartialSurveyDoesNotProveExitsOrAnEmptyWriteShare() throws {
    var tracker = StorageWorkTracker()
    func tick(_ stamp:Int,complete:Bool,bytes:Int,child:ImpactRow? = nil) -> Load {
      var item = sample(stamp,direct:bytes,child:child)
      item.load.processScopeComplete = complete
      return item.storageReading(batch:tracker.observe(item,matchFolders:false))
    }
    _ = tick(-40,complete:true,bytes:0,child:tool(1))
    let gap = tick(-30,complete:false,bytes:50)
    let recovery = tick(-20,complete:true,bytes:4)
    let idle = tick(-10,complete:true,bytes:0)
    let active = tick(0,complete:true,bytes:25)
    for item in [gap,recovery] {
      XCTAssertNil(item.storage?.lostProcessEndpoints)
      XCTAssertEqual(item.storage?.missing,0)
      XCTAssertEqual(item.storage?.endpointCoveragePartial,true)
      XCTAssertEqual(item.storage?.matched,0)
    }
    XCTAssertEqual(idle.storage?.lostProcessEndpoints,0)
    let unverified = try totals([gap,recovery,idle],seconds:40)
    XCTAssertEqual(unverified["hostWriteBytes"] as? Int,300)
    XCTAssertEqual(unverified["aiWriteBytes"] as? Int,54)
    XCTAssertEqual(unverified["missingProcessSamples"] as? Int,0)
    XCTAssertTrue(unverified["aiSharePct"] is NSNull)
    XCTAssertTrue(unverified["otherWriteBytes"] is NSNull)
    let merged = Load.rollup([gap,recovery,idle,active])
    let restored = try JSONDecoder().decode(Load.self,from:JSONEncoder().encode(merged))
    for result in [try totals([gap,recovery,idle,active],seconds:40),try totals([restored],seconds:40)] {
      XCTAssertEqual(result["partial"] as? Bool,true)
      XCTAssertEqual(result["endpointCoveragePartial"] as? Bool,true)
      XCTAssertEqual(result["aiWriteBytes"] as? Int,79)
      XCTAssertEqual(result["measuredSeconds"] as? Int,40)
      XCTAssertEqual(result["observerSeconds"] as? Int,40)
      #if os(Windows)
      XCTAssertTrue(result["aiSharePct"] is NSNull)
      #else
      XCTAssertEqual(result["matchedSeconds"] as? Int,20)
      XCTAssertEqual(result["matchedHostWriteBytes"] as? Int,200)
      XCTAssertEqual(result["matchedAIWriteBytes"] as? Int,25)
      XCTAssertEqual(result["aiSharePct"] as? Double,12.5)
      #endif
    }
    var old = idle
    old.processScopeComplete = false
    old.storage?.endpointCoveragePartial = nil
    let historical = try totals([old])
    XCTAssertEqual(historical["matchedSeconds"] as? Int,0)
    XCTAssertTrue(historical["aiSharePct"] is NSNull)
  }

  func testBirthlessBaselineLossAppearsOnceOnDesktopAndWatch() throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    let context = EngineContext(home:root,support:root,sources:Source.defaults,quotasOnly:true)
    try EngineContext.$active.withValue(context) {
      try StorageDevices.$offline.withValue(true) {
        var baseline = sample(-20,child:tool(born:nil))
        baseline.load.seconds = 0
        baseline.rows[1].name = "hidden-tool"
        let next = sample(-10), clean = sample(0)
        let watch = StorageWatch()
        _ = watch.reading(baseline,meter:nil,now:now-20)
        let loss = watch.reading(next,meter:nil,now:now-10)
        let quiet = watch.reading(clean,meter:nil,now:now)
        XCTAssertEqual(loss.storage?.lostChildEndpoints,1)
        XCTAssertEqual(loss.storage?.missing,1)
        XCTAssertEqual(loss.storage?.matched,0)
        XCTAssertNil(loss.storage?.matchedHost)
        XCTAssertEqual(quiet.storage?.lostProcessEndpoints,0)
        XCTAssertEqual(quiet.storage?.lostChildEndpoints,0)
        XCTAssertEqual(quiet.storage?.missing,0)
        let headless = try totals([loss,quiet],seconds:20)
        var window = StorageWindow()
        for poll in [baseline,next,clean] { window.observe(poll,profile:root,capacity:false) }
        window.flush(capacity:false)
        let minute = try XCTUnwrap(window.pending.first)
        let encoded = String(decoding:try JSONEncoder().encode(minute),as:UTF8.self)
        for field in ["hidden-tool","\"pid\":","\"born\":",root.path] {
          XCTAssertFalse(encoded.contains(field))
        }
        for summary in [headless,try totals([minute],seconds:20)] {
          XCTAssertEqual(summary["hostWriteBytes"] as? Int,200)
          XCTAssertEqual(summary["aiWriteBytes"] as? Int,0)
          XCTAssertTrue(summary["childWriteBytes"] is NSNull)
          XCTAssertEqual(summary["lostProcessEndpoints"] as? Int,1)
          XCTAssertEqual(summary["lostChildEndpoints"] as? Int,1)
          XCTAssertEqual(summary["missingProcessSamples"] as? Int,1)
          XCTAssertEqual(summary["coveragePct"] as? Double,100)
          XCTAssertEqual(summary["observerCoveragePct"] as? Double,100)
          XCTAssertEqual(summary["endpointCoveragePartial"] as? Bool,false)
          XCTAssertEqual(summary["partial"] as? Bool,true)
          XCTAssertTrue(summary["aiSharePct"] is NSNull)
          XCTAssertTrue(summary["otherWriteBytes"] is NSNull)
        }
        #if !os(Windows)
        XCTAssertEqual(try totals([quiet])["aiSharePct"] as? Double,0)
        #endif
      }
    }
  }

  func testIdentityChangeDoesNotDoubleCountTheSameCounterGap() {
    var tracker = StorageWorkTracker()
    func tick(_ impact:Impact) -> StorageEvidence {
      StorageEvidence(impact,batch:tracker.observe(impact,matchFolders:false))
    }
    let first = tick(sample(-50,child:tool()))
    XCTAssertNil(first.lostProcessEndpoints)
    var moved = tool()
    moved.parent = 13
    moved.name = "changed"
    let reparented = tick(sample(-40,child:moved))
    XCTAssertEqual(reparented.missing,1)
    XCTAssertEqual(reparented.lostProcessEndpoints,0)
    let unreadable = tick(sample(-30,child:tool(born:nil)))
    XCTAssertEqual(unreadable.missing,1)
    XCTAssertEqual(unreadable.lostChildEndpoints,0)
    let back = tick(sample(-20,child:tool()))
    XCTAssertEqual(back.missing,1)
    XCTAssertEqual(back.lostChildEndpoints,0)
    // A different birth establishes two distinct unpaired lifetimes.
    let reused = tick(sample(-10,child:tool(born:301)))
    XCTAssertEqual(reused.lostChildEndpoints,1)
    XCTAssertEqual(reused.missing,2)
    let stable = tick(sample(0,child:tool(7,born:301)))
    XCTAssertEqual(stable.missing,0)
    XCTAssertEqual(stable.work?.first?.write,7)
    var gone = sample(10)
    gone.rows = []
    gone.load.linked = 0
    gone.load.written = nil
    gone.load.direct = nil
    let empty = tick(gone)
    XCTAssertEqual(empty.lostProcessEndpoints,2)
    XCTAssertEqual(empty.lostChildEndpoints,1)
    XCTAssertEqual(empty.missing,2)
    XCTAssertEqual(empty.observed,0)
    XCTAssertEqual(empty.host,10)
  }

  func testDirectOnlyResetAndIncompleteDesktopInventory() throws {
    var tracker = StorageWorkTracker()
    func tick(_ impact:Impact) -> Load {
      impact.storageReading(batch:tracker.observe(impact,matchFolders:false))
    }
    _ = tick(sample(-60,child:tool()))
    let direct = tick(sample(-50,direct:10,include:false))
    XCTAssertEqual(direct.storage?.missing,0)
    XCTAssertEqual(direct.storage?.lostProcessEndpoints,0)
    XCTAssertNil(direct.storage?.lostChildEndpoints)
    let scoped = try totals([direct])
    XCTAssertEqual(scoped["directOnly"] as? Bool,true)
    XCTAssertTrue(scoped["indirectPct"] is NSNull)
    #if !os(Windows)
    XCTAssertEqual(scoped["aiSharePct"] as? Double,10)
    #endif
    let resumed = tick(sample(-40,child:tool()))
    XCTAssertNil(resumed.storage?.lostChildEndpoints)
    XCTAssertEqual(resumed.storage?.endpointCoveragePartial,true)
    let rows:[ObjectMap] = [["pid":11,"born":"101","name":"codex","provider":"Codex","writeBps":0],
                            ["pid":12,"provider":"Codex","child":true]]
    let qt:ObjectMap = ["sampleSeconds":10,"linkedProcesses":2,"processes":rows,
                        "writeBps":0,"diskWriteBps":10,"includeChildren":true,"ioSource":ResourceSource.io]
    let dropped = tick(Impact.desktop(qt,at:now-30,cores:4))
    XCTAssertEqual(dropped.linked,2)
    XCTAssertEqual(dropped.storage?.missing,1)
    XCTAssertNil(dropped.storage?.lostProcessEndpoints)
    XCTAssertEqual(dropped.storage?.matched,0)
    var earlierQt = qt
    earlierQt["linkedProcesses"] = nil
    XCTAssertEqual(Impact.desktop(earlierQt,at:now-30,cores:4).load.linked,2)
    XCTAssertNil(tick(sample(-20,child:tool())).storage?.lostProcessEndpoints)
    var duplicate = sample(-10,child:tool())
    duplicate.rows.append(duplicate.rows[1])
    let ambiguous = tick(duplicate)
    XCTAssertNil(ambiguous.storage?.lostProcessEndpoints)
    XCTAssertEqual(ambiguous.storage?.missing,1)
    XCTAssertNil(tick(sample(0,child:tool())).storage?.lostProcessEndpoints)
    XCTAssertNil(tick(sample(300)).storage?.lostProcessEndpoints)
    XCTAssertNil(tick(sample(300)).storage?.lostChildEndpoints)
  }

  func testMixedMinuteRetainsThreadBytesAndOnlyComparesCleanPolls() throws {
    var tracker = StorageWorkTracker()
    func tick(_ impact:Impact) -> Load {
      impact.storageReading(batch:tracker.observe(impact,matchFolders:false))
    }
    _ = tick(sample(-30,child:tool()))
    let clean = tick(sample(-20,direct:4,child:tool(6)))
    var thread = tool(70)
    thread.taskIOPartial = true
    let changed = tick(sample(-10,direct:2,child:thread,host:200))
    let departed = tick(sample(0,direct:5,host:400))
    XCTAssertEqual(changed.storage?.work?.first?.write,70)
    XCTAssertEqual(changed.storage?.missing,1)
    XCTAssertEqual(changed.storage?.lostChildEndpoints,0)
    let minute = Load.rollup([clean,changed,departed])
    let data = try JSONEncoder().encode(minute)
    for detail in [StorageEvidence.Detail.all,.totals,.work] {
      let decoder = JSONDecoder()
      decoder.userInfo[StorageEvidence.detailKey] = detail
      let summary = try totals([decoder.decode(Load.self,from:data)])
      XCTAssertEqual(summary["hostWriteBytes"] as? Int,700)
      XCTAssertEqual(summary["aiWriteBytes"] as? Int,87)
      XCTAssertEqual(summary["childWriteBytes"] as? Int,76)
      XCTAssertEqual(summary["directWriteBytes"] as? Int,11)
      XCTAssertEqual(summary["missingProcessSamples"] as? Int,2)
      XCTAssertEqual(summary["lostProcessEndpoints"] as? Int,1)
      XCTAssertEqual(summary["lostChildEndpoints"] as? Int,1)
      XCTAssertEqual(summary["measuredSeconds"] as? Int,30)
      XCTAssertEqual(summary["observerSeconds"] as? Int,30)
      #if os(Windows)
      XCTAssertTrue(summary["aiSharePct"] is NSNull)
      XCTAssertEqual(summary["matchedSeconds"] as? Int,0)
      #else
      XCTAssertEqual(summary["matchedSeconds"] as? Int,10)
      XCTAssertEqual(summary["matchedHostWriteBytes"] as? Int,100)
      XCTAssertEqual(summary["matchedAIWriteBytes"] as? Int,10)
      XCTAssertEqual(summary["aiSharePct"] as? Double,10)
      #endif
    }
    // Prior archives retain the totals but cannot isolate their clean pairs.
    var old = clean
    old.storage?.lostProcessEndpoints = nil
    old.storage?.lostChildEndpoints = nil
    old.storage?.missing = 1
    let legacy = try JSONDecoder().decode(Load.self,from:JSONEncoder().encode(old))
    let historical = try totals([legacy])
    XCTAssertTrue(historical["lostProcessEndpoints"] is NSNull)
    XCTAssertTrue(historical["lostChildEndpoints"] is NSNull)
    XCTAssertTrue(historical["aiSharePct"] is NSNull)
    XCTAssertEqual(historical["hostWriteBytes"] as? Int,100)
    let mixed = try totals([legacy,departed])
    XCTAssertEqual(mixed["lostChildEndpoints"] as? Int,1)
    XCTAssertEqual(mixed["endpointCoveragePartial"] as? Bool,true)
  }

  func testFleetSummaryRetainsLossCountsAndAcceptsEarlierReporters() throws {
    var tracker = StorageWorkTracker()
    _ = tracker.observe(sample(-10,child:tool(born:nil)),matchFolders:false)
    let latest = sample(0)
    let measured = latest.storageReading(batch:tracker.observe(latest,matchFolders:false))
    for group in [[],["writers"]] {
      let args = ["inspect","studio","storage"] + group + ["--since","1h","--bucket","hour"]
      let query = try FleetToolQuery(FleetControlCommand.Options(args),now:now)
      let range = try XCTUnwrap(query.interval(at:now))
      var scope = StorageTotals(range)
      XCTAssertTrue(try scope.append(measured))
      let projection = FleetProjection(query:query,key:[UInt8](repeating:0x11,count:32))
      func report(_ summary:ObjectMap) throws -> ObjectMap {
        let raw:ObjectMap = ["summary":summary,"from":range.lowerBound,"until":range.upperBound,
                             "bucket":"hour","ioKind":StorageEvidence.kind,
                             "series":[ObjectMap](),"rows":[ObjectMap]()]
        let data = try JSONSerialization.data(withJSONObject:projection.project(raw))
        return try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? ObjectMap)
      }
      let wire = try report(scope.json)
      let decoded = try FleetToolReports.checked(query,wire,at:now)
      var received = try XCTUnwrap(decoded["summary"] as? ObjectMap)
      XCTAssertEqual(received["lostProcessEndpoints"] as? Int,1)
      XCTAssertEqual(received["lostChildEndpoints"] as? Int,1)
      XCTAssertEqual(received["endpointCoveragePartial"] as? Bool,false)
      XCTAssertEqual(received["missingProcessSamples"] as? Int,1)
      XCTAssertTrue(received["aiSharePct"] is NSNull)
      var malformed = wire
      received["lostChildEndpoints"] = true
      malformed["summary"] = received
      XCTAssertThrowsError(try FleetToolReports.checked(query,malformed,at:now))
      var old = scope.json
      for key in ["lostProcessEndpoints","lostChildEndpoints","endpointCoveragePartial"] { old[key] = nil }
      let previous = try FleetToolReports.checked(query,report(old),at:now)
      let summary = try XCTUnwrap(previous["summary"] as? ObjectMap)
      XCTAssertNil(summary["lostProcessEndpoints"])
      XCTAssertNil(summary["lostChildEndpoints"])
      XCTAssertNil(summary["endpointCoveragePartial"])
      XCTAssertEqual(summary["missingProcessSamples"] as? Int,1)
    }
  }
}
