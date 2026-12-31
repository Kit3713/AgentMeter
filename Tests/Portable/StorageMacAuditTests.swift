#if os(macOS)
import Foundation
import XCTest
@testable import AgentMeterEngine

/// Synthetic lifetimes only. Never scan the test runner's process table.
final class StorageMacAuditTests:XCTestCase {
  private let start = 1_800_000_000

  private func reading(_ tick:Int, _ tracker:inout ProcessTracker, compiler:Int? = nil,
                       tool:String = "rustc", birth:UInt64 = 400, owner:UInt64 = 100) -> Impact {
    var records = [
      11: Counter(pid:11,parent:1,born:owner,name:"codex",written:1_000 + tick * 5),
      12: Counter(pid:12,parent:11,born:200,name:"zsh",written:1_000),
      13: Counter(pid:13,parent:12,born:300,name:"cargo",written:2_000)
    ]
    if let compiler {
      records[14] = Counter(pid:14,parent:13,born:birth,name:tool,written:compiler)
    }
    let load = Load(t:start + tick/4,seconds:tick == 0 ? 0 : 0.25,cores:4,physical:16_000,
                    systemCPU:nil,swap:nil,thermal:"Unknown",diskWrite:1_000,
                    direct:nil,children:nil,other:nil,visible:records.count,sampled:0)
    return tracker.update(records,load:load,monitor:99,children:true)
  }

  private func result(_ window:StorageMacAudit.Window, labels:Bool = true) -> ObjectMap {
    func device(_ tick:Int) -> StorageDeviceHistory {
      var drive = StorageDeviceReading(source:.apple,transport:.nvme,sampledAt:start + tick)
      drive.localTag = Data(repeating:7,count:32)
      drive.unitsWritten = StorageCounter(String(100 + tick))
      return StorageDeviceHistory(sampledAt:start + tick,current:[drive])
    }
    return window.report(seconds:1,now:start,elapsed:1,before:device(0),after:device(1),labels:labels)
  }

  func testCompilerVisibleOnlyWithinOneSecondIsMeasuredOnce() throws {
    var probe = ProcessTracker()
    var window = StorageMacAudit.Window(baseline:reading(0,&probe))
    window.add(reading(1,&probe,compiler:9_000))
    window.add(reading(2,&probe,compiler:9_700))
    window.add(reading(3,&probe))
    window.add(reading(4,&probe))
    let report = result(window)
    XCTAssertEqual(report["state"] as? String,"partial")
    XCTAssertEqual(report["samples"] as? Int,4)
    XCTAssertEqual(report["sampledProcesses"] as? Int,4)
    XCTAssertEqual(report["unpairedProcesses"] as? Int,1)
    XCTAssertEqual(report["directWriteBytes"] as? Int,20)
    XCTAssertEqual(report["childWriteBytes"] as? Int,700)
    XCTAssertEqual(report["aiWriteBytes"] as? Int,720)
    XCTAssertEqual(report["observedWriteBytes"] as? Int,4_000)
    XCTAssertTrue(report["unassignedWriteBytes"] is NSNull)
    let writers = try XCTUnwrap(report["writers"] as? [ObjectMap])
    XCTAssertEqual(writers.first?["chain"] as? [String],["codex","zsh","cargo","rustc"])
    XCTAssertEqual(writers.first?["writeBytes"] as? Int,700)
    XCTAssertEqual(writers.first?["samples"] as? Int,1)
    XCTAssertEqual(report["otherWriterBytes"] as? Int,0)
    let masked = try JSONSerialization.data(withJSONObject:result(window,labels:false))
    XCTAssertFalse(String(decoding:masked,as:UTF8.self).contains("rustc"))
    let receipt = FleetStorageReceipt.audit(report,now:start+1,platform:"macOS")
    XCTAssertTrue(receipt.valid(for:FleetChange(operation:.diskAudit,value:"1"),from:start,until:start+60))
    for field in ["samples","sampledProcesses","unpairedProcesses","directWriteBytes","childWriteBytes","aiWriteBytes"] {
      XCTAssertEqual(receipt.json[field] as? Int,report[field] as? Int,field)
    }
    XCTAssertTrue(try XCTUnwrap(StorageMacAudit.text(report)).contains("4 intervals"))
  }

  func testTerminalReadingClosesOnlyTheVerifiedLifetime() {
    for final in [true,false] {
      var tracker = ProcessTracker()
      var window = StorageMacAudit.Window(baseline:reading(0,&tracker,compiler:4_000))
      window.add(reading(1,&tracker,compiler:4_200),finalReadings:final ? [14] : [])
      for tick in 2...4 { window.add(reading(tick,&tracker)) }
      let report = result(window)
      XCTAssertEqual(report["childWriteBytes"] as? Int,200)
      XCTAssertEqual(report["unpairedProcesses"] as? Int,final ? 0 : 1)
      XCTAssertEqual(report["state"] as? String,final ? "reported" : "partial")
    }
    var tracker = ProcessTracker()
    var window = StorageMacAudit.Window(baseline:reading(0,&tracker,compiler:4_000))
    for tick in 1...4 { window.add(reading(tick,&tracker)) }
    let report = result(window)
    XCTAssertEqual(report["unpairedProcesses"] as? Int,1)
    XCTAssertEqual(report["childWriteBytes"] as? Int,0)
  }

  func testIncompleteProcessSurveyCannotClaimFullAuditCoverage() throws {
    for missed in [0,2,4] {
      var tracker = ProcessTracker()
      var baseline = reading(0,&tracker)
      baseline.load.processScopeComplete = missed != 0
      var window = StorageMacAudit.Window(baseline:baseline)
      for i in 1...4 {
        var point = reading(i,&tracker)
        point.load.processScopeComplete = missed != i
        window.add(point)
      }
      let report = result(window)
      XCTAssertEqual(report["state"] as? String,"partial")
      XCTAssertEqual(report["aiWriteBytes"] as? Int,20)
      XCTAssertEqual(report["observedWriteBytes"] as? Int,4_000)
      XCTAssertEqual(report["unpairedProcesses"] as? Int,0)
      XCTAssertTrue(try XCTUnwrap(StorageMacAudit.text(report)).contains("inventory was incomplete"))
      let receipt = FleetStorageReceipt.audit(report,now:start+1,platform:"macOS")
      XCTAssertTrue(receipt.valid(for:FleetChange(operation:.diskAudit,value:"1"),from:start,until:start+60))
      XCTAssertEqual(receipt.state,"partial")
      XCTAssertEqual(receipt.processBytes,20)
    }
  }

  func testCachedExitRequiresMatchingLifetimeAndAnInWindowExit() {
    let child = Counter(pid:14,parent:13,born:400,name:"rustc",written:500)
    func accept(_ prior:Counter?, start:UInt64 = 5, exit:UInt64 = 20, after:UInt64? = 10) -> Bool {
      MacProbe.isFinalReading(child,prior:prior,start:start,exit:exit,after:after,through:20)
    }
    XCTAssertTrue(accept(child))
    XCTAssertFalse(accept(nil))
    XCTAssertFalse(accept(child,after:nil))
    XCTAssertFalse(accept(child,start:0))
    XCTAssertFalse(accept(child,start:11))
    XCTAssertFalse(accept(child,exit:10))
    XCTAssertFalse(accept(child,exit:21))
    var changed = child
    changed.born = 301
    XCTAssertFalse(accept(changed))
    changed = child
    changed.parent = 11
    XCTAssertFalse(accept(changed))
    changed = child
    changed.name = "clang"
    XCTAssertFalse(accept(changed))
    changed = child
    changed.pid = 20
    XCTAssertFalse(accept(changed))
  }

  func testReusedProcessResetAndOwnerChangeCannotDonateTheirLifetime() {
    var tracker = ProcessTracker()
    var window = StorageMacAudit.Window(baseline:reading(0,&tracker,compiler:1_000))
    window.add(reading(1,&tracker,compiler:200))
    window.add(reading(2,&tracker,compiler:9_000,birth:500))
    window.add(reading(3,&tracker,compiler:10_000,birth:500,owner:125))
    window.add(reading(4,&tracker,compiler:10_018,birth:500,owner:125))
    let report = result(window)
    XCTAssertEqual(report["childWriteBytes"] as? Int,18)
    XCTAssertEqual(report["directWriteBytes"] as? Int,15)
    XCTAssertEqual(report["state"] as? String,"partial")
  }

  func testSubsecondMatchingRemainsRestrictedToForegroundChecks() {
    var probe = ProcessTracker(), ordinary = StorageWorkTracker()
    let baseline = reading(0,&probe,compiler:1_000)
    _ = ordinary.observe(baseline,matchFolders:false)
    let next = reading(1,&probe,compiler:1_200)
    XCTAssertTrue(ordinary.observe(next,matchFolders:false).leading.isEmpty)
    var window = StorageMacAudit.Window(baseline:baseline)
    window.add(next)
    XCTAssertEqual(result(window)["state"] as? String,"unavailable")
    XCTAssertTrue(result(window)["aiWriteBytes"] is NSNull)
    XCTAssertEqual(StorageMacAudit.deadline(slot:1,slots:4,start:1,previous:1,now:1.01),1.25)
    XCTAssertNil(StorageMacAudit.deadline(slot:2,slots:4,start:1,previous:1.2,now:1.51))
    XCTAssertNil(StorageMacAudit.deadline(slot:3,slots:4,start:1,previous:1.70,now:1.71))
    XCTAssertEqual(StorageMacAudit.deadline(slot:4,slots:4,start:1,previous:1.95,now:1.96),2.075)
  }
}
#endif
