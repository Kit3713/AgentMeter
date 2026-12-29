import Foundation
import XCTest
@testable import AgentMeterEngine

/// Only temporary EngineContext locations. Even the controller/reporting
/// workflow uses typed in-process packets, never SSH or a real user's archive.
final class FleetArchiveActionTests:XCTestCase {
  private let now = 1_805_123_200
  private let actor = FleetID.make()
  private let target = FleetID.make()
  private let keep = FleetChange(operation:.indexRetention,value:"3")
  private let scopes:Set<FleetCapability> = [.insights,.indexControl,.archiveControl]

  private func fixture(_ body:() throws -> Void) throws {
    try FleetFixtures.isolated {
      var policy = FleetPolicy(machineID:target)
      policy.grants[actor] = FleetGrant(role:.administrator,allow:scopes,revision:FleetID.make(),expires:now+3600)
      try policy.save()
      let old = midnight(now,-10)
      let records = [old,now-60].map { stamp in
        ("private-\(stamp)",Fact(time:stamp,source:0,model:"private-model",session:"CX-private",
                                  counts:Counts(fresh:10,output:1)))
      }
      try Archive(write:true).save(records,changes:["private-cursor":200],
                                   samples:[FleetFixtures.impact(old).load,FleetFixtures.impact(now-60).load])
      try body()
    }
  }
  private func status() throws -> ObjectMap {
    let query = FleetToolQuery(name:.index)
    let req = FleetRequest(kind:.inspect,id:FleetID.make(),actor:actor,target:target,at:now,tool:query)
    let page = try XCTUnwrap(FleetOperator.receive(req,boundActor:actor,now:now).inspection)
    try masked(page.data)
    return try FleetToolReports.checked(query,XCTUnwrap(JSONSerialization.jsonObject(with:page.data) as? ObjectMap),at:now)
  }
  private func masked(_ data:Data) throws {
    let text = String(decoding:data,as:UTF8.self)
    for privateText in ["private-",home.path,".sqlite","manual-","recovery-","retention-","migration-"] {
      XCTAssertFalse(text.contains(privateText),privateText)
    }
  }
  private func ticket(_ change:FleetChange? = nil, kind:FleetRequest.Kind = .preview,
                      id:String = FleetID.make(), at:Int? = nil) throws -> FleetTicket {
    let t = at ?? now
    let request = FleetRequest(kind:kind,id:id,actor:actor,target:target,at:t,change:change)
    let result = try FleetOperator.receive(request,boundActor:actor,now:t)
    XCTAssertTrue(result.matches(request,now:t))
    try masked(JSONEncoder().encode(result))
    return try XCTUnwrap(result.ticket)
  }
  private func backup() throws -> (String,URL) {
    let name = try IndexBackup.capture(IndexDatabase(url:Archive.file),kind:"manual")
    let rows = try XCTUnwrap(status()["backups"] as? [ObjectMap])
    return (try XCTUnwrap(rows.first?["id"] as? String),IndexBackup.directory(Archive.file).appendingPathComponent(name))
  }

  func testApprovedRetentionAndRecoveryRestoresRequireSeparateReviews() throws {
    try fixture {
      let preview = try ticket(keep)
      let info = try XCTUnwrap(preview.effect.archive)
      XCTAssertEqual(info.events,2)
      XCTAssertEqual(info.nextEvents,1)
      XCTAssertEqual(info.nextSamples,1)
      XCTAssertEqual(info.cutoff,midnight(now,-2))
      XCTAssertTrue(IndexBackup.list(Archive.file).isEmpty)
      let applied = try ticket(kind:.apply,id:preview.id)
      XCTAssertEqual(applied.phase,.verified)
      XCTAssertNil(applied.recovery)
      XCTAssertThrowsError(try ticket(kind:.apply,id:preview.id))
      XCTAssertEqual(try ticket(kind:.status,id:preview.id),applied)
      let receipt = try XCTUnwrap(applied.archiveReceipt)
      XCTAssertTrue(receipt.matches(info))
      var wrong = preview
      wrong.archiveReceipt = receipt
      XCTAssertFalse(wrong.valid)
      wrong = applied
      wrong.archiveReceipt = nil
      XCTAssertFalse(wrong.valid)
      wrong.archiveReceipt = FleetArchiveReceipt(completedAt:receipt.completedAt,generation:receipt.generation,
          events:receipt.events+1,samples:receipt.samples,days:receipt.days,recoveryID:receipt.recoveryID)
      XCTAssertFalse(wrong.valid)
      XCTAssertEqual(try Archive().positions()["private-cursor"],200)
      XCTAssertEqual(try Archive().settings()["retentionDays"],3)
      XCTAssertEqual(try Archive().scalar("SELECT count(*) FROM events"),1)
      let row = try XCTUnwrap((try status()["backups"] as? [ObjectMap])?.first)
      XCTAssertEqual(row["kind"] as? String,"retention")
      XCTAssertEqual(row["id"] as? String,receipt.recoveryID)
      let restore = try ticket(.init(operation:.restoreIndex,value:receipt.recoveryID))
      XCTAssertEqual(restore.effect.archive?.nextEvents,2)
      XCTAssertEqual(IndexBackup.list(Archive.file).count,1)
      let restored = try ticket(kind:.apply,id:restore.id)
      XCTAssertEqual(restored.phase,.verified)
      XCTAssertEqual(try Archive().scalar("SELECT count(*) FROM machine"),2)
      XCTAssertEqual(try Archive().scalar("SELECT count(*) FROM events"),2)
      XCTAssertNil(try Archive().settings()["retentionDays"])
      XCTAssertEqual(IndexBackup.list(Archive.file).count,2)
      let next = try XCTUnwrap(restored.archiveReceipt)
      XCTAssertGreaterThan(next.generation,receipt.generation)
      XCTAssertNotEqual(next.recoveryID,receipt.recoveryID)
      let revert = try ticket(.init(operation:.restoreIndex,value:next.recoveryID))
      XCTAssertEqual(try ticket(kind:.apply,id:revert.id).phase,.verified)
      XCTAssertEqual(try Archive().scalar("SELECT count(*) FROM events"),1)
      XCTAssertEqual(try Archive().settings()["retentionDays"],3)
      XCTAssertEqual(IndexBackup.list(Archive.file).count,3)
    }
  }

  func testReplacedBackupChangedArchiveAndExpiredOrRevokedTicketCannotApply() throws {
    try fixture {
      let (_,file) = try backup()
      let stamp = Date(timeIntervalSince1970:Double(now-1800))
      try fm.setAttributes([.modificationDate:stamp],ofItemAtPath:file.path)
      let id = try XCTUnwrap((try status()["backups"] as? [ObjectMap])?.first?["id"] as? String)
      let restore = FleetChange(operation:.restoreIndex,value:id)
      let saved = try ticket(restore)
      let expiry = try ticket(keep)
      XCTAssertThrowsError(try ticket(kind:.apply,id:expiry.id,at:expiry.expires))
      let writer = try Archive(write:true)
      try writer.save([],changes:["private-cursor":234],samples:[FleetFixtures.impact(now).load])
      for t in [saved,expiry] { XCTAssertThrowsError(try ticket(kind:.apply,id:t.id)) }
      let latest = try ticket(restore)
      try IndexDatabase(url:file,write:true).run("UPDATE events SET model='private-other'")
      try fm.setAttributes([.modificationDate:stamp],ofItemAtPath:file.path)
      // Same file, bytes, time, schema, generation and row count. Only the
      // content signature distinguishes the changed model field.
      XCTAssertEqual((try status()["backups"] as? [ObjectMap])?.first?["id"] as? String,id)
      XCTAssertThrowsError(try ticket(kind:.apply,id:latest.id))
      let prepared = try ticket(keep)
      var policy = try XCTUnwrap(FleetPolicy.load())
      policy.grants[actor] = FleetGrant(role:.administrator,allow:scopes,revision:FleetID.make(),expires:now+3600)
      try policy.save()
      XCTAssertThrowsError(try ticket(kind:.apply,id:prepared.id))
      XCTAssertThrowsError(try ticket(restore))
      policy.grants[actor] = nil
      try policy.save()
      XCTAssertThrowsError(try ticket(keep))
      XCTAssertEqual(IndexBackup.list(Archive.file).count,1)
      XCTAssertEqual(try writer.scalar("SELECT count(*) FROM machine"),3)
    }
  }

  func testBackupFailureBusyAndInterruptedOperationsPreserveOriginal() throws {
    try fixture {
      try IndexLease.withWriter(Archive.file) {
        XCTAssertThrowsError(try ticket(keep)) { error in
          XCTAssertEqual((error as? EngineFailure)?.message,FleetArchiveAction.busy.message)
        }
      }
      var pending = try ticket(keep)
      pending.phase = .executing
      let dir = IndexBackup.directory(Archive.file)
      try Data("blocked".utf8).write(to:dir)
      let policy = try XCTUnwrap(FleetPolicy.load())
      XCTAssertThrowsError(try FleetArchiveAction.commit(pending,policy:policy,current:{ self.now }))
      XCTAssertEqual(try Archive().scalar("SELECT count(*) FROM events"),2)
      XCTAssertNil(try Archive().settings()["retentionDays"])
      try fm.removeItem(at:dir)
      let (id,_) = try backup()
      var restore = try ticket(.init(operation:.restoreIndex,value:id))
      restore.phase = .executing
      for (ticket,initial) in [(pending,1),(restore,2)] {
        XCTAssertThrowsError(try FleetArchiveAction.commit(ticket,policy:policy,current:{
          IndexBackup.list(Archive.file).count > initial ? ticket.expires : self.now
        }))
        XCTAssertEqual(IndexBackup.list(Archive.file).count,initial+1)
        XCTAssertEqual(try Archive().generation(),ticket.effect.archive?.generation)
        XCTAssertEqual(try Archive().scalar("SELECT count(*) FROM events"),2)
        XCTAssertNil(try Archive().settings()["retentionDays"])
        let remains = try fm.contentsOfDirectory(atPath:dir.path).filter { $0.contains(".partial") }
        XCTAssertEqual(remains,[])
      }
    }
  }

  func testScopedBackupListIsBoundedAndRejectsUntrustedFields() throws {
    try fixture {
      let (id,_) = try backup()
      let result = try status()
      let rows = try XCTUnwrap(result["backups"] as? [ObjectMap])
      XCTAssertEqual(rows.count,1)
      XCTAssertTrue(FleetID.valid(id))
      XCTAssertEqual(Set(rows[0].keys),["id","kind","createdAt","bytes"])
      for _ in 0..<12 { _ = try IndexBackup.capture(IndexDatabase(url:Archive.file),kind:"manual") }
      let listed = try status()
      XCTAssertEqual((listed["backups"] as? [ObjectMap])?.count,12)
      XCTAssertEqual(listed["backupCount"] as? Int,13)
      XCTAssertEqual(listed["backupsTruncated"] as? Bool,true)
      let query = FleetToolQuery(name:.index)
      var old = result
      for key in ["backupCount","backups","backupsTruncated"] { old[key] = nil }
      XCTAssertNil(try FleetToolReports.checked(query,old,at:now)["backups"])
      var changed = result, forged = rows
      forged[0]["name"] = "private-file"
      changed["backups"] = forged
      XCTAssertThrowsError(try FleetToolReports.checked(query,changed,at:now))
      changed = result
      changed["backupCount"] = 12
      XCTAssertThrowsError(try FleetToolReports.checked(query,changed,at:now))
      var policy = try XCTUnwrap(FleetPolicy.load())
      policy.grants[actor] = FleetGrant(role:.operations,allow:[.insights,.indexControl],revision:FleetID.make(),expires:now+3600)
      try policy.save()
      let other = try XCTUnwrap(status()["backups"] as? [ObjectMap])
      XCTAssertFalse(other.contains { $0["id"] as? String == id })
      XCTAssertThrowsError(try ticket(keep))
      XCTAssertThrowsError(try ticket(.init(operation:.restoreIndex,value:id)))
    }
  }

  func testInterruptedSQLitePublicationRollsBackEvenAfterFirstPageBatch() throws {
    enum Cancel:Error { case requested }
    try fixture {
      try IndexLease.withWriter(Archive.file) {
        let target = try IndexDatabase(url:Archive.file,write:true)
        let before = try IndexSchema.generation(target)
        let name = try IndexBackup.capture(target,kind:"recovery")
        let dir = IndexBackup.directory(Archive.file)
        // Give the staged copy one extra batch. A real SQLite rollback must
        // preserve the existing destination when publication is interrupted.
        let selected = try IndexBackup.capture(target,kind:"manual")
        let source = try IndexDatabase(url:dir.appendingPathComponent(selected),write:true)
        let size = try XCTUnwrap(source.scalar("PRAGMA page_size"))
        try source.run("DELETE FROM events; CREATE TABLE pad(v BLOB); INSERT INTO pad VALUES(zeroblob(\(size*256)))")
        let pages = try XCTUnwrap(source.scalar("PRAGMA page_count"))
        let batches = (pages+255)/256
        XCTAssertGreaterThan(batches,1)
        var calls = 0
        XCTAssertThrowsError(try IndexBackup.publish(source,to:target) {
          calls += 1
          // A check before each copy and each batch. Interrupt the second
          // destination batch after the initial staging copy has completed.
          if calls == batches+4 { throw Cancel.requested }
        }) { error in XCTAssertTrue(error is Cancel) }
        XCTAssertEqual(try IndexSchema.generation(target),before)
        XCTAssertEqual(try target.scalar("SELECT count(*) FROM events"),2)
        XCTAssertTrue(IndexBackup.list(Archive.file).contains(name))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath:dir.path).contains { $0.contains(".partial") })
      }
    }
  }

  func testExplicitAdministratorScopeAndCanonicalSelectionOnly() {
    for role in [FleetRole.observer,.operations] {
      XCTAssertFalse(FleetGrant(role:role,allow:scopes,revision:FleetID.make(),expires:now+1).valid)
    }
    for missing in [FleetCapability.insights,.indexControl] {
      XCTAssertFalse(FleetGrant(role:.administrator,allow:scopes.subtracting([missing]),revision:FleetID.make(),expires:now+1).valid)
    }
    for raw in ["all","36500","1","90"] { XCTAssertTrue(FleetChange(operation:.indexRetention,value:raw).valid) }
    for raw in ["0","012","+1","-2","36501","90d","--apply","../private","file.sqlite",""] {
      XCTAssertFalse(FleetChange(operation:.indexRetention,value:raw).valid)
      XCTAssertFalse(FleetChange(operation:.restoreIndex,value:raw).valid)
    }
  }

  func testPairedControllerRejectsBusyOnceThenRequiresReviewAndReturnsMaskedRecovery() throws {
    try FleetDetailFixture.paired(now:now) { remote,owner,machine,send in
      typealias Options = FleetControlCommand.Options
      let url = remote.support.appendingPathComponent("activity.sqlite")
      #if !os(Windows)
      // The generic Unix pairing fixture starts with a Linux report. Match
      // the local implementation that actually signs this synthetic reply.
      var report = MachineReport(name:"studio",platform:FleetInspection.platformName,sample:FleetFixtures.impact(now))
      report.machineID = machine
      report.tools = [FleetTool(id:"Codex",input:4,cached:5,output:1,records:1)]
      try FleetHub.save(report,for:FleetPeer(host:"studio",windows:false,models:false))
      #endif
      try EngineContext.$active.withValue(remote) {
        _ = try FleetControlCommand.run(["grant",owner,"--role","administrator","--allow",
             "insights,index-control,archive-control","--apply"],now:now)
        try Archive(write:true).save([],changes:[:],samples:[FleetFixtures.impact(midnight(now,-10)).load])
      }
      var attempts = 0
      let wire:FleetExchange.Transport = { channel,request in
        attempts += 1
        let reply = try send(channel,request)
        if reply.archiveBusy == true {
          XCTAssertTrue(reply.busyArchive(request,now:self.now))
          XCTAssertFalse(reply.matches(request,now:self.now))
          let other = FleetRequest(kind:.preview,id:FleetID.make(),actor:owner,target:machine,at:self.now,change:self.keep)
          XCTAssertFalse(reply.busyArchive(other,now:self.now))
          XCTAssertNil(reply.ticket)
        }
        try self.masked(JSONEncoder().encode(reply))
        return reply
      }
      func call(_ args:[String]) throws -> ObjectMap {
        try FleetExchange.execute(Options(args),now:now,transport:wire)
      }
      let review = ["preview","studio","index-retention","3"]
      XCTAssertThrowsError(try call(review)) // Still enrolled as observer.
      XCTAssertEqual(attempts,0)
      _ = try FleetControlCommand.run(["enroll","studio","--id",machine,"--channel","restricted",
                                      "--role","administrator","--apply"],now:now)
      try IndexLease.withWriter(url) {
        XCTAssertThrowsError(try call(review)) { error in
          XCTAssertEqual((error as? EngineFailure)?.message,FleetArchiveAction.busy.message)
        }
      }
      XCTAssertEqual(attempts,1)
      XCTAssertTrue(IndexBackup.list(url).isEmpty)
      let request = try XCTUnwrap(call(review)["request"] as? String)
      XCTAssertThrowsError(try call(["apply","studio",request]))
      XCTAssertTrue(IndexBackup.list(url).isEmpty)
      let applied = try call(["apply","studio",request,"--apply"])
      let receipt = try XCTUnwrap(applied["archiveReceipt"] as? ObjectMap)
      let token = try XCTUnwrap(receipt["recoveryID"] as? String)
      #if os(Windows)
      let query = FleetToolQuery(name:.index)
      let packet = FleetRequest(kind:.inspect,id:FleetID.make(),actor:owner,target:machine,at:now,tool:query)
      let page = try XCTUnwrap(wire("restricted",packet).inspection)
      let status = try FleetToolReports.checked(query,XCTUnwrap(JSONSerialization.jsonObject(with:page.data) as? ObjectMap),at:now)
      #else
      let status = try FleetTools.inspect(Options(["inspect","studio","index","status","--source","live"]),now:now,transport:wire)
      #endif
      XCTAssertEqual((status["backups"] as? [ObjectMap])?.first?["id"] as? String,token)
      XCTAssertThrowsError(try call(["recover","studio",request]))
      let restore = try XCTUnwrap(call(["preview","studio","restore-index",token])["request"] as? String)
      XCTAssertEqual(try call(["apply","studio",restore,"--apply"])["phase"] as? String,"verified")
      XCTAssertEqual(try call(["status","studio",restore])["phase"] as? String,"verified")
      XCTAssertEqual(IndexBackup.list(url).count,2)
      XCTAssertEqual(try IndexDatabase(url:url).scalar("SELECT count(*) FROM machine"),1)
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
    }
  }

  func testLocalAdministratorCanExtendPolicyWithoutRecreatingExpiredRows() throws {
    try FleetFixtures.isolated {
      func manage(_ args:[String]) throws -> ObjectMap {
        try FleetControlCommand.run(args,now:now)
      }
      _ = try manage(["identity","--apply"])
      _ = try manage(["grant","self","--role","administrator","--allow",
                      "insights,index-control,archive-control","--apply"])
      try Archive(write:true).save([],changes:[:],samples:[FleetFixtures.impact(midnight(now,-5)).load])
      for days in ["1","all"] {
        let preview = try manage(["preview","@local","index-retention",days])
        let id = try XCTUnwrap(preview["request"] as? String)
        let result = try manage(["apply","@local",id,"--apply"])
        XCTAssertEqual(result["phase"] as? String,"verified")
        XCTAssertEqual(try Archive().settings()["retentionDays"],Int(days))
        XCTAssertEqual(try Archive().scalar("SELECT count(*) FROM machine"),0)
      }
      XCTAssertEqual(IndexBackup.list(Archive.file).count,2)
    }
  }
}
