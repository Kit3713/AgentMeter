import Foundation
import XCTest
@testable import AgentMeterEngine

final class FleetStorageControlTests:XCTestCase {
  typealias Options = FleetControlCommand.Options
  let now = 1_798_000_000
  typealias Send = FleetExchange.Transport

  private func pair(_ test:(EngineContext,String,String,@escaping Send)throws->Void) throws {
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      #if os(Windows)
      throw XCTSkip("Paired fixture uses a Unix controller route.")
      #else
      var report = MachineReport(name:"studio",platform:FleetInspection.platformName,sample:FleetFixtures.impact(now))
      report.machineID = target
      report.tools = [FleetTool(id:"Codex",input:4,cached:5,output:1,records:1)]
      try FleetHub.save(report,for:FleetPeer(host:"studio",windows:false,models:false))
      _ = try FleetControlCommand.run(["enroll","studio","--role","operator","--id",target,
                                      "--channel","restricted","--apply"],now:now)
      try StorageDevices.$offline.withValue(true) { try test(reporter,actor,target,send) }
      #endif
    }
  }

  private func grant(_ actor:String,in reporter:EngineContext,allow:String = "storage,storage-control") throws {
    try EngineContext.$active.withValue(reporter) {
      _ = try FleetControlCommand.run(["grant",actor,"--role","operator","--allow",allow,"--apply"],now:now)
    }
  }
  private func invoke(_ args:[String],_ send:Send,_ offset:Int = 0) throws -> ObjectMap {
    try FleetExchange.execute(Options(args),now:now+offset,transport:send)
  }
  private func issue(_ args:[String],_ send:Send) throws -> String {
    let page = try invoke(["preview","studio"] + args,send)
    XCTAssertEqual(page["phase"] as? String,"prepared")
    return try XCTUnwrap(page["request"] as? String)
  }
  private func apply(_ id:String,_ send:Send) throws -> ObjectMap {
    let result = try invoke(["apply","studio",id,"--apply"],send,1)
    XCTAssertEqual(result["phase"] as? String,"verified")
    return result
  }

  func testNoImplicitOperatorRightsAndExactTarget() throws {
    try pair { reporter,actor,target,send in
      for caps in ["storage-control","costs-control","index-control","incident-control"] {
        XCTAssertThrowsError(try grant(actor,in:reporter,allow:caps))
      }
      try grant(actor,in:reporter,allow:"storage,configuration,maintenance")
      XCTAssertThrowsError(try issue(["write-budget","1.5"],send))
      XCTAssertThrowsError(try issue(["disk-audit","3"],send))
      XCTAssertThrowsError(try issue(["footprint-scan"],send))
      try grant(actor,in:reporter)
      for bad in [["health-schedule","1"],["footprint-schedule","0"],["disk-audit","31"],
                  ["write-budget","1e8"],["health-refresh","test"],["folders-scan","/"],
                  ["folder-schedule","unknown","1"],["incident-ack","literal"]] {
        XCTAssertThrowsError(try issue(bad,send))
      }
      XCTAssertThrowsError(try issue(["write-budget","1","--expected-id",FleetID.make()],{ _,_ in
        XCTFail("A replacement must not be contacted."); throw FleetOperator.changed
      }))
      let id = try issue(["write-budget","1.250","--expected-id",target],send)
      XCTAssertNil(try EngineContext.$active.withValue(reporter) { try StorageBudget.read().weeklyBytes })
      _ = try apply(id,send)
      XCTAssertEqual(try EngineContext.$active.withValue(reporter) { try StorageBudget.read().weeklyBytes },1_250_000_000_000)
      XCTAssertNil(try StorageBudget.read().weeklyBytes)
      XCTAssertThrowsError(try invoke(["apply","studio",id,"--apply"],send))
      let recovery = try invoke(["recover","studio",id],send,2)
      let undo = try XCTUnwrap(recovery["request"] as? String)
      _ = try invoke(["apply","studio",undo,"--apply"],send,3)
      XCTAssertNil(try EngineContext.$active.withValue(reporter) { try StorageBudget.read().weeklyBytes })
    }
  }

  func testSchedulePreviewConflictRevocationAndUnprivilegedAudit() throws {
    try pair { reporter,actor,_,send in
      try grant(actor,in:reporter)
      let pending = try issue(["health-schedule","6"],send)
      try EngineContext.$active.withValue(reporter) {
        _ = try StorageSchedule.command(.health,["--every-hours","24","--apply"],now:now)
      }
      XCTAssertThrowsError(try invoke(["apply","studio",pending,"--apply"],send,1))
      XCTAssertEqual(try EngineContext.$active.withValue(reporter) { try StorageSchedule.setting(.health) },"24")
      let live = try issue(["footprint-schedule","6"],send)
      _ = try apply(live,send)
      XCTAssertEqual(try EngineContext.$active.withValue(reporter) { try StorageSchedule.setting(.footprint) },"6")
      XCTAssertFalse(fm.fileExists(atPath:reporter.support.appendingPathComponent("storage-footprint.json").path))
      let audit = try issue(["disk-audit","3"],send)
      let answer = try apply(audit,send)
      let measurement = try XCTUnwrap(answer["measurement"] as? ObjectMap)
      XCTAssertEqual(measurement["state"] as? String,"unavailable")
      XCTAssertTrue(measurement["aiWriteBytes"] is NSNull)
      XCTAssertThrowsError(try invoke(["recover","studio",audit],send,2))
      let revoked = try issue(["footprint-scan"],send)
      try grant(actor,in:reporter,allow:"storage")
      XCTAssertThrowsError(try invoke(["apply","studio",revoked,"--apply"],send,1))
      XCTAssertFalse(fm.fileExists(atPath:reporter.support.appendingPathComponent("storage-footprint.json").path))
    }
  }

  func testOpaqueFolderControlAndIdentityChanges() throws {
    try pair { reporter,actor,_,send in
      try grant(actor,in:reporter)
      let id = try EngineContext.$active.withValue(reporter) {
        let path = home.appendingPathComponent("private-project")
        try fm.createDirectory(at:path,withIntermediateDirectories:true)
        try Data(repeating:3,count:1024).write(to:path.appendingPathComponent("test"))
        return try XCTUnwrap(StorageFolders.action(["add","--path",path.path,"--apply"],now:now)["id"] as? String)
      }
      let report = try FleetTools.inspect(Options(["inspect","studio","storage","folders","--source","live"]),now:now,transport:send)
      let opaque = try XCTUnwrap((report["folders"] as? [ObjectMap])?.first?["id"] as? String)
      XCTAssertNotEqual(id,opaque)
      let schedule = try issue(["folder-schedule",opaque,"6"],send)
      let reply = try apply(schedule,send)
      XCTAssertFalse(String(describing:reply).contains("private-project"))
      let approved = try issue(["folders-scan"],send)
      let scanned = try apply(approved,send)
      XCTAssertEqual((scanned["measurement"] as? ObjectMap)?["state"] as? String,"reported")
      let second = try issue(["folders-scan"],send)
      try EngineContext.$active.withValue(reporter) {
        let listing = try StorageFolders.action(["list"],now:now+1)
        let sample = try XCTUnwrap((listing["folders"] as? [ObjectMap])?.first)
        XCTAssertEqual(sample["everyHours"] as? Int,6)
        XCTAssertEqual(sample["logicalBytes"] as? Int,1024)
        _ = try StorageFolders.action(["add","--path",home.appendingPathComponent("other").path,"--apply"],now:now+1)
      }
      XCTAssertThrowsError(try invoke(["apply","studio",second,"--apply"],send,2))
      try grant(actor,in:reporter)
      XCTAssertThrowsError(try issue(["folder-schedule",opaque,"24"],send))
    }
  }

  func testReceiptLimitsAndPreviewForgery() throws {
    let op = FleetChange(operation:.diskAudit,value:"10")
    var reply = FleetStorageReceipt(at:now,state:"partial",platform:"Windows",hostBytes:100,processBytes:93,
                                    directBytes:3,childBytes:90,elapsedMs:10000)
    reply.writers = [.init(chain:["codex","cargo","rustc"],bytes:90)]
    XCTAssertTrue(reply.valid(for:op,from:now,until:now+120))
    reply.writers = [.init(chain:["codex","private-build"],bytes:90)]
    XCTAssertFalse(reply.valid(for:op,from:now,until:now+120))
    reply.writers = [.init(chain:["codex","rustc"],bytes:91)]
    XCTAssertFalse(reply.valid(for:op,from:now,until:now+120))
    reply.writers = nil
    reply.hostBytes = 1
    XCTAssertFalse(reply.valid(for:op,from:now,until:now+120))
    XCTAssertFalse(reply.valid(for:.init(operation:.refreshHealth),from:now,until:now+120))
    XCTAssertFalse(FleetEffect(before:"Ready",after:"anything").valid(for:op))
  }

  func testControlAnIncidentOnlyAfterActiveIdentityMatch() throws {
    try pair { reporter,actor,_,send in
      try grant(actor,in:reporter,allow:"insights,incident-control")
      try EngineContext.$active.withValue(reporter) {
        var samples = [Load]()
        for i in 0..<90 {
          var sample = FleetFixtures.impact(now-i*60).load
          sample.seconds = 60
          sample.cpu = i<15 ? 720 : 24
          sample.children = i<15 ? 200_000_000 : 0
          sample.written = sample.children
          samples.append(sample)
        }
        try Archive(write:true).save([],changes:[:],samples:samples)
      }
      let report = try FleetTools.inspect(Options(["inspect","studio","incidents","--source","live"]),now:now,transport:send)
      let records = try XCTUnwrap(report["rows"] as? [ObjectMap])
      let key = try XCTUnwrap(records.first?["id"] as? String)
      XCTAssertThrowsError(try issue(["incident-clear",key],send))
      let plan = try issue(["incident-ack",key],send)
      _ = try apply(plan,send)
      let list = try FleetTools.inspect(Options(["inspect","studio","incidents","--source","live"]),now:now+2,transport:send)
      let status = try XCTUnwrap((list["rows"] as? [ObjectMap])?.first { $0["id"] as? String == key })
      XCTAssertEqual(status["state"] as? String,"acknowledged")
      let renew = try invoke(["preview","studio","incident-unack",key],send,2)
      _ = try invoke(["apply","studio",XCTUnwrap(renew["request"] as? String),"--apply"],send,3)
    }
  }
}
