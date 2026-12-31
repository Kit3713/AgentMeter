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
      for ms in ["0","-1","30001","0005","5.1","1e3","500/2"] {
        XCTAssertThrowsError(try issue(["folders-scan",ms],send))
        XCTAssertThrowsError(try issue(["folder-scan",opaque,ms],send))
      }
      XCTAssertThrowsError(try issue(["folder-scan",opaque + "/3000"],send))
      XCTAssertThrowsError(try issue(["folder-scan",id],send))
      let one = try issue(["folder-scan",opaque,"2500"],send)
      let measured = try apply(one,send)
      XCTAssertEqual((measured["measurement"] as? ObjectMap)?["state"] as? String,"reported")
      XCTAssertFalse(String(describing:measured).contains(id))
      XCTAssertTrue((measured["after"] as? String ?? "").contains("2500"))
      XCTAssertThrowsError(try invoke(["recover","studio",one],send,2))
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
      let limited = try issue(["folders-scan","30000"],send)
      XCTAssertEqual(try apply(limited,send)["after"] as? String,"Measure registered folders within 30000 ms")
      try grant(actor,in:reporter)
      XCTAssertThrowsError(try issue(["folder-schedule",opaque,"24"],send))
      XCTAssertThrowsError(try issue(["folder-scan",opaque],send))
    }
  }

  func testForgetImportedReadingsRequiresDistinctGrantAndExactReviewedContents() throws {
    try pair { reporter,actor,target,send in
      let allow = "storage,storage-control,storage-purge"
      func replaceBatch(_ wear:Int) throws {
        try EngineContext.$active.withValue(reporter) {
          let sample = StorageDeviceReading(source:.imported,transport:.nvme,sampledAt:now,percentUsed:wear)
          try StorageDeviceStore.save(StorageDeviceHistory(sampledAt:now,current:[sample]),imported:true)
        }
      }
      try replaceBatch(7)
      try EngineContext.$active.withValue(reporter) {
        let native = StorageDeviceReading(source:.apple,transport:.nvme,sampledAt:now,percentUsed:11)
        try StorageDeviceStore.save(.init(sampledAt:now,current:[native]),imported:false)
      }
      XCTAssertThrowsError(try grant(actor,in:reporter,allow:allow))
      try EngineContext.$active.withValue(reporter) {
        XCTAssertThrowsError(try FleetControlCommand.run(["grant",actor,"--role","administrator",
          "--allow","storage,storage-purge","--apply"],now:now))
        _ = try FleetControlCommand.run(["grant",actor,"--role","administrator","--allow",allow,"--apply"],now:now)
      }
      XCTAssertThrowsError(try issue(["health-clear"],send),"An enrolled operator cannot request removal")
      _ = try FleetControlCommand.run(["enroll","studio","--role","administrator","--id",target,
        "--channel","restricted","--apply"],now:now)
      let first = try issue(["health-clear"],send)
      try replaceBatch(8)
      XCTAssertThrowsError(try invoke(["apply","studio",first,"--apply"],send,1))
      try EngineContext.$active.withValue(reporter) {
        XCTAssertEqual(try StorageDeviceStore.read(imported:true)?.current.first?.percentUsed,8)
        XCTAssertThrowsError(try StorageDeviceStore.clearImport { _ in false })
        XCTAssertNotNil(try StorageDeviceStore.read(imported:true))
      }
      let request = try issue(["health-clear"],send)
      let result = try apply(request,send)
      XCTAssertEqual(result["required"] as? String,"storage-purge")
      XCTAssertTrue((result["before"] as? String ?? "").hasPrefix("1 imported reading"))
      XCTAssertThrowsError(try invoke(["recover","studio",request],send,2))
      XCTAssertThrowsError(try issue(["health-clear"],send))
      try EngineContext.$active.withValue(reporter) {
        XCTAssertNil(try StorageDeviceStore.read(imported:true))
        XCTAssertEqual(try StorageDeviceStore.read(imported:false)?.current.first?.percentUsed,11)
      }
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

  func testAuditReceiptPreservesEvidenceAndSeparatesOmittedToolsFromUnassignedIO() throws {
    let change = FleetChange(operation:.diskAudit,value:"5")
    func verified(_ receipt:FleetStorageReceipt) -> Bool {
      receipt.valid(for:change,from:now,until:now+120)
    }
    let win:ObjectMap = [
      "state":"partial","elapsedMs":5000,"observedWriteBytes":1000,"hostBracketBytes":1000,
      "aiWriteBytes":700,"directWriteBytes":100,"childWriteBytes":600,"unassignedWriteBytes":300,
      "completedWrites":10,"unmatchedWrites":2,"eventsLost":0,"buffersLost":0,"invalidEvents":0,
      "notes":["not for export"],"arguments":["personal"],"controllerSeconds":5,
      "writers":[["chain":["codex","private-tool","rustc"],"writeBytes":500,"completedWrites":3],
                 ["chain":Array(repeating:"private-tool",count:17),"writeBytes":100,"completedWrites":1]]
    ]
    var receipt = StorageDisclosure.$fleetKey.withValue([]) {
      FleetStorageReceipt.audit(win,now:now,platform:"Windows")
    }
    XCTAssertTrue(verified(receipt))
    let json = receipt.json
    XCTAssertEqual(json["hostBracketBytes"] as? Int,1000)
    XCTAssertEqual(json["unassignedWriteBytes"] as? Int,300)
    XCTAssertEqual(json["otherWriterBytes"] as? Int,200)
    XCTAssertEqual(json["writersTruncated"] as? Bool,true)
    XCTAssertEqual(json["eventsLost"] as? Int,0)
    XCTAssertEqual(json["confidence"] as? String,"audit-only")
    XCTAssertEqual((json["writers"] as? [ObjectMap])?.first?["completedWrites"] as? Int,3)
    XCTAssertNil(json["controllerSeconds"])
    let encoded = try JSONSerialization.data(withJSONObject:json)
    for word in ["private-tool","personal","not for export"] {
      XCTAssertFalse(String(decoding:encoded,as:UTF8.self).contains(word))
    }
    let copy = try JSONDecoder().decode(FleetStorageReceipt.self,from:JSONEncoder().encode(receipt))
    XCTAssertEqual(copy,receipt)
    for (name,value) in ["completedWrites":4,"eventsLost":1,"invalidEvents":1,"unassignedWriteBytes":1,
                        "buffersLost":1,"hostBracketBytes":999,"private-key":1,"unmatchedWrites":-1] {
      receipt = copy
      receipt.counters?[name] = value
      XCTAssertFalse(verified(receipt),name)
    }
    for (field,n) in [("unmatchedWrites",11),("completedWrites",1_001)] {
      receipt = copy
      receipt.counters?[field] = n
      XCTAssertFalse(verified(receipt),field)
    }
    receipt = copy
    receipt.writers = [.init(chain:["codex"],bytes:2,count:3)]
    XCTAssertFalse(verified(receipt))
    var linux = FleetStorageReceipt.audit(["state":"partial","groupWriteBytes":450,"observedWriteBytes":1000,
      "hostBracketBytes":1000,"groupsMeasured":2,"groupsExcluded":1,"processesUnavailable":1,"disksMeasured":2,
      "elapsedMs":5000],now:now,platform:"Linux")
    XCTAssertTrue(verified(linux))
    XCTAssertEqual(linux.json["groupsExcluded"] as? Int,1)
    XCTAssertTrue(linux.json["aiWriteBytes"] is NSNull)
    linux.counters?["groupsMeasured"] = 0
    XCTAssertFalse(verified(linux))
    let mac = FleetStorageReceipt.audit(["state":"partial","observedWriteBytes":500,"controllerWriteBytes":600,
      "sampledProcesses":10,"unpairedProcesses":2,"controllerSeconds":5,"elapsedMs":5000,"samples":4,
      "aiWriteBytes":600,"directWriteBytes":100,"childWriteBytes":500],now:now,platform:"macOS")
    XCTAssertTrue(verified(mac))
    XCTAssertEqual(mac.json["controllerSeconds"] as? Int,5)
    XCTAssertEqual(mac.json["unpairedProcesses"] as? Int,2)
    XCTAssertNil(mac.json["unassignedWriteBytes"])
    XCTAssertEqual(mac.json["otherWriterBytes"] as? Int,600)
    let summary = FleetDisplay.description(["measurement":json],action:"status")
    XCTAssertTrue(summary.contains("3") && summary.contains("lost events") && summary.contains("Unassigned"))
    XCTAssertFalse(summary.contains("private-tool"))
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
      for seconds in ["0","59","060","604801","1hr"] {
        XCTAssertThrowsError(try issue(["incident-ack",key,seconds],send))
      }
      XCTAssertThrowsError(try issue(["incident-ack",key+"/120"],send))
      let plan = try issue(["incident-ack",key,"120"],send)
      _ = try apply(plan,send)
      let list = try FleetTools.inspect(Options(["inspect","studio","incidents","--source","live"]),now:now+2,transport:send)
      let status = try XCTUnwrap((list["rows"] as? [ObjectMap])?.first { $0["id"] as? String == key })
      XCTAssertEqual(status["state"] as? String,"acknowledged")
      try EngineContext.$active.withValue(reporter) {
        let data = try Data(contentsOf:support.appendingPathComponent("incident-state.json"))
        let ledger = try JSONDecoder().decode(IncidentState.self,from:data)
        let entry = try XCTUnwrap(ledger.entries.values.first)
        XCTAssertEqual(entry.muted - entry.changed,120)
        let active = try DiagnosticsCommand.run(["list"],now:entry.changed)["rows"] as? [ObjectMap]
        XCTAssertTrue(active?.contains(where: { $0["acknowledgedUntil"] as? Int == entry.muted }) == true)
      }
      let renew = try invoke(["preview","studio","incident-unack",key],send,2)
      _ = try invoke(["apply","studio",XCTUnwrap(renew["request"] as? String),"--apply"],send,3)
    }
  }
}
