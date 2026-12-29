import Foundation
import XCTest
@testable import AgentMeterEngine

enum FleetDetailFixture {
  /// Two isolated profiles using the same typed packets as OpenSSH. No socket,
  /// agent, SSH executable or remote configuration is involved.
  static func paired(now:Int, profiles:[Source] = Source.defaults,
                     test:(EngineContext,String,String,@escaping FleetExchange.Transport) throws -> Void) throws {
    try FleetFixtures.isolated {
      let actor = try XCTUnwrap(FleetControlCommand.run(["identity","--apply"],now:now)["machineID"] as? String)
      let secondary = home.appendingPathComponent("reporter",isDirectory:true)
      let remote = EngineContext(home:secondary,support:EngineContext.location(secondary),sources:profiles)
      let target = try EngineContext.$active.withValue(remote) {
        let id = try XCTUnwrap(FleetControlCommand.run(["identity","--apply"],now:now)["machineID"] as? String)
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","history,usage,details",
                                         "--hours","1","--apply"],now:now)
        return id
      }
      let peer = FleetPeer(host:"studio",windows:false,models:false)
      try FleetHub.add(peer)
      try FleetHub.save(FleetFixtures.report(peer.id,now,id:target),for:peer)
      _ = try FleetControlCommand.run(["enroll",peer.id,"--id",target,"--channel","restricted",
                                       "--role","observer","--sync","manual-details","--apply"],now:now)
      let send: FleetExchange.Transport = { alias, request in
        XCTAssertEqual(alias,"restricted")
        let packet = try FleetRequest.read(request.command(),actor:actor)
        return try EngineContext.$active.withValue(remote) {
          let response = try FleetExchange.answer(packet,boundActor:actor,now:packet.at)
          return try JSONDecoder().decode(FleetResponse.self,from:JSONEncoder().encode(response))
        }
      }
      try test(remote,actor,target,send)
    }
  }
}

final class FleetDetailTests: XCTestCase {
  typealias Options = FleetControlCommand.Options
  typealias Info = [String:Any]

  private func sync(_ at:Int,_ send:FleetExchange.Transport,mode:String = "details",
                    duration:Int = 600) throws -> Info {
    let args = ["sync","studio","--sync",mode,"--since",String(at/60*60-duration)]
    return try FleetSync.run(Options(args),now:at,transport:send)
  }

  private func read(_ key:String,_ now:Int) throws -> [FleetTimeline.DetailRow] {
    try FleetTimeline.detailedUsage(key:key,since:now-86_400,until:now,now:now)
  }

  private func seed(_ remote:EngineContext,now:Int) throws {
    try EngineContext.$active.withValue(remote) {
      let db = try Archive(write:true)
      func fact(_ model:String,_ time:Int,_ n:Int) -> Fact {
        Fact(time:time,source:1,model:model,session:"CC-private-user-session",counts:Counts(fresh:n,cached:n*2,output:1))
      }
      let first = fact("private-model",now-102,10)
      let facts = [("private-A",first),("private-A",first),("private-B",fact("private-model",now-100,7)),
                   ("private-C",fact("private-model",now-90,8)),("private-D",fact("/private/path",now-89,3)),
                   ("private-E",fact("private-model",now-60,2)),("private-current",fact("private-model",now,999))]
      let links = [(1,"private-A",first.session,"private-helper"),(1,"private-B",first.session,"private-helper"),
                   (1,"private-D",first.session,"private-one"),(1,"private-D",first.session,"private-two")]
      try db.save(facts,changes:[:],samples:[],helperLinks:links)
      try db.saveCoverage(IndexResult(now:now-60),changed:true)
    }
  }

  func testPlatformHMACAndScopedStableIDs() throws {
    // RFC 4231 section 4.2, test case 1. Exercise the actual OS provider.
    let digest = try FleetPrivacy.mac(key:[UInt8](repeating:0x0b,count:20),input:Array("Hi There".utf8))
    XCTAssertEqual(digest.map { String(format:"%02x",$0) }.joined(),
                   "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7")
    XCTAssertThrowsError(try FleetPrivacy.mac(key:[],input:[0x01]))
    try FleetFixtures.isolated {
      let actor = FleetFixtures.north, target = FleetFixtures.south
      var event = Fact(time:epoch(),source:0,model:"linked",session:"linked",counts:Counts(),helper:"linked")
      func identity(_ actor:String,_ target:String,_ source:Source) throws -> FleetTimeline.Dimensions {
        var map = try FleetPrivacy(actor:actor,target:target)
        return try map.dimensions(event,source:source)
      }
      let source = sources[0]
      let first = try identity(actor,target,source)
      XCTAssertEqual(try identity(actor,target,source),first)
      XCTAssertNotEqual(first.modelID,first.sessionID)
      XCTAssertNotEqual(first.sessionID,first.helperID)
      XCTAssertNotEqual(try identity(FleetID.make(),target,source).sessionID,first.sessionID)
      XCTAssertNotEqual(try identity(actor,FleetID.make(),source).modelID,first.modelID)
      var other = source
      other.key = "P6"
      XCTAssertNotEqual(try identity(actor,target,other).sessionID,first.sessionID)
      event.session = "other"
      let second = try identity(actor,target,source)
      XCTAssertEqual(first.modelID,second.modelID)
      XCTAssertNotEqual(first.helperID,second.helperID)
      XCTAssertEqual(try Data(contentsOf:FleetPrivacy.file).count,32)
      #if !os(Windows)
      try fm.setAttributes([.posixPermissions:0o644],ofItemAtPath:FleetPrivacy.file.path)
      XCTAssertThrowsError(try identity(actor,target,source))
      try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:FleetPrivacy.file.path)
      #endif
      try Data([0]).write(to:FleetPrivacy.file)
      XCTAssertThrowsError(try identity(actor,target,source))
    }
  }

  func testPartitionsReconcileAndReplayWithoutRawLabels() throws {
    let now = epoch()/60*60
    try FleetDetailFixture.paired(now:now) { remote,_,target,send in
      try seed(remote,now:now)
      var payload = ""
      let response = try self.sync(now,{ alias,request in
        XCTAssertTrue(request.wantsDetails)
        let reply = try send(alias,request)
        payload = String(decoding:try JSONEncoder().encode(reply),as:UTF8.self)
        return reply
      })
      XCTAssertFalse(payload.contains("private"))
      XCTAssertFalse(payload.contains(remote.home.path))
      XCTAssertEqual(response["detailCoverage"] as? String,"complete")
      XCTAssertEqual(response["detailRows"] as? Int,4)
      let rows = try read(target,now)
      XCTAssertEqual(rows.count,4)
      XCTAssertTrue(rows.allSatisfy { $0.detail?.valid == true && $0.expiresAt == now+3600 })
      XCTAssertEqual(Set(rows.compactMap { $0.detail?.modelID }).count,2)
      XCTAssertEqual(Set(rows.compactMap { $0.detail?.sessionID }).count,1)
      XCTAssertEqual(rows.filter { $0.detail?.helperID != nil }.map { $0.usage.records },[2])
      XCTAssertEqual(rows.filter { $0.detail?.helperAmbiguous == true }.count,1)
      let totals = try FleetTimeline.usage(key:target,since:now-600,until:now)
      XCTAssertEqual(totals.map(\.records),[4,1])
      XCTAssertEqual(totals.reduce(0) { $0+$1.fresh },30)
      XCTAssertEqual(rows.reduce(0) { $0+$1.usage.fresh },30)
      _ = try sync(now,send)
      XCTAssertEqual(try read(target,now),rows)
      XCTAssertEqual(try FleetSync.cursor(key:target,usage:true,details:true),now)
      XCTAssertEqual(try FleetSync.cursor(key:target,usage:true),now)
      XCTAssertFalse(String(decoding:try Data(contentsOf:FleetTimeline.file),as:UTF8.self).contains("private"))
      let update = try sync(now,send,mode:"usage")
      XCTAssertNil(update["detailRows"])
      let aggregates = try read(target,now)
      XCTAssertEqual(aggregates.map(\.usage),totals)
      XCTAssertTrue(aggregates.allSatisfy { $0.detail == nil && $0.expiresAt == nil })
      _ = try sync(now,send)
      XCTAssertEqual(try read(target,now),rows)
    }
  }

  func testOlderPeerAndLegacyGrantsHaveNoDetailAuthority() throws {
    let now = epoch()/60*60
    try FleetDetailFixture.paired(now:now) { remote,actor,target,send in
      try seed(remote,now:now)
      try EngineContext.$active.withValue(remote) {
        XCTAssertThrowsError(try FleetControlCommand.run(["grant",actor,"--role","observer",
          "--allow","history,details","--apply"],now:now))
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer",
                                         "--allow","history,usage","--apply"],now:now)
        XCTAssertFalse(fm.fileExists(atPath:FleetPrivacy.file.path))
      }
      XCTAssertThrowsError(try sync(now,send))
      _ = try sync(now,{ channel,packet in
        let request = String(decoding:try JSONEncoder().encode(packet),as:UTF8.self)
        XCTAssertFalse(request.contains("details"))
        let response = try send(channel,packet)
        XCTAssertFalse(String(decoding:try JSONEncoder().encode(response),as:UTF8.self).contains("details"))
        return response
      },mode:"usage")
      let prior = try read(target,now)
      XCTAssertEqual(prior.count,2)
      XCTAssertTrue(prior.allSatisfy { $0.detail == nil })
      let legacy = try sync(now,{ channel,packet in
        var old = packet
        old.details = nil  // Old decoders ignore the new optional field.
        return try send(channel,old)
      })
      XCTAssertEqual(legacy["detailCoverage"] as? String,"unsupported")
      XCTAssertEqual(try read(target,now),prior)
      XCTAssertNil(try FleetSync.cursor(key:target,usage:true,details:true))
      XCTAssertFalse(EngineContext.$active.withValue(remote) { fm.fileExists(atPath:FleetPrivacy.file.path) })
      _ = try FleetControlCommand.run(["enroll","studio","--id",target,"--channel","restricted",
                                       "--sync","usage","--apply"],now:now)
      XCTAssertThrowsError(try sync(now,{ _,_ in XCTFail("Missing controller consent"); throw FleetOperator.denied }))
    }
  }

  func testOfflineRetentionExpiryAndVerifiedRevocation() throws {
    let now = epoch()/60*60
    try FleetDetailFixture.paired(now:now) { remote,actor,target,send in
      try seed(remote,now:now)
      _ = try sync(now,send)
      let first = try read(target,now)
      XCTAssertTrue(first.contains { $0.detail != nil })
      let interrupted:FleetExchange.Transport = { _,_ in throw FleetOperator.unavailable }
      XCTAssertThrowsError(try sync(now,interrupted))
      XCTAssertEqual(try read(target,now+200),first)
      XCTAssertEqual(try FleetTimeline.hosts(now:now+200,since:now-600,until:now+201).first?.state,"stale")
      let expired = try read(target,now+3600)
      XCTAssertEqual(expired.count,2)
      XCTAssertTrue(expired.allSatisfy { $0.detail == nil })
      let peer = try XCTUnwrap(FleetHub.list().first)
      try FleetHub.save(FleetFixtures.report(peer.id,now+300,id:target),for:peer)
      _ = try sync(now+300,send)
      let restored = try read(target,now+300)
      XCTAssertEqual(restored.filter { $0.usage.minute < now },first)
      // The originally open minute is complete on reconnect.
      XCTAssertEqual(restored.last?.usage.fresh,999)
      _ = try EngineContext.$active.withValue(remote) {
        try FleetControlCommand.run(["deny",actor,"--apply"],now:now+301)
      }
      XCTAssertThrowsError(try sync(now+301,send))
      let revoked = try read(target,now+301)
      XCTAssertEqual(revoked.filter { $0.usage.minute < now },expired)
      XCTAssertEqual(revoked.count,3)
      XCTAssertTrue(revoked.allSatisfy { $0.detail == nil })
      XCTAssertNil(try FleetSync.cursor(key:target,usage:true,details:true))
      XCTAssertEqual(try FleetSync.cursor(key:target,usage:true),now+300)
    }
  }

  func testWithdrawalBlocksReadsWhileHistoryWriterIsBusy() throws {
    let now = epoch()/60*60
    try FleetDetailFixture.paired(now:now) { remote,actor,target,send in
      try seed(remote,now:now)
      _ = try sync(now,send)
      let writer = try XCTUnwrap(FleetTimeline.database(FleetTimeline.file,write:true))
      XCTAssertNotNil(try FleetDetailReceipt.load(writer,key:target))
      _ = try EngineContext.$active.withValue(remote) {
        try FleetControlCommand.run(["deny",actor,"--apply"],now:now)
      }
      try writer.withTransaction {
        XCTAssertThrowsError(try sync(now,send))
        XCTAssertNil(try FleetDetailReceipt.load(writer,key:target))
        // The competing write lock prevents SQL cleanup. A cached detail
        // row alone must never be sufficient to read a revoked partition.
        XCTAssertEqual(try writer.scalar("SELECT count(*) FROM usage_details"),4)
        let totals = try read(target,now)
        XCTAssertEqual(totals.map(\.usage.records),[4,1])
        XCTAssertTrue(totals.allSatisfy { $0.detail == nil })
      }
      XCTAssertThrowsError(try sync(now,send))
      XCTAssertEqual(try writer.scalar("SELECT count(*) FROM usage_details"),0)
      let audit = try FleetControlCommand.run(["audit"],now:now)["rows"] as? [Info]
      XCTAssertEqual(audit?.first?["outcome"] as? String,"rejected")
    }
  }

  func testPeerClockLeadNeverExtendsControllerReceipt() throws {
    let now = epoch()/60*60
    try FleetDetailFixture.paired(now:now) { remote,actor,target,send in
      try seed(remote,now:now)
      let result = try sync(now,{ _,req in
        try EngineContext.$active.withValue(remote) {
          try FleetExchange.answer(req,boundActor:actor,now:now+8)
        }
      })
      let conservative = now + 3600 - 8
      XCTAssertEqual(result["detailsUntil"] as? Int,conservative)
      XCTAssertEqual(try sync(now,send)["detailsUntil"] as? Int,conservative)
      XCTAssertTrue(try read(target,conservative-1).allSatisfy { $0.expiresAt == conservative })
      XCTAssertFalse(try read(target,conservative).contains { $0.detail != nil })
    }
  }

  func testReporterDowngradeKeepsTotalsWithoutEarlierDetails() throws {
    let now = epoch()/60*60
    try FleetDetailFixture.paired(now:now) { remote,_,target,send in
      try seed(remote,now:now)
      _ = try sync(now,send)
      let original = try read(target,now)
      XCTAssertEqual(original.count,4)
      let older:FleetExchange.Transport = { alias,packet in
        var legacy = packet
        legacy.details = nil
        return try send(alias,legacy)
      }
      let result = try sync(now,older,duration:60)
      XCTAssertEqual(result["detailCoverage"] as? String,"unsupported")
      XCTAssertNil(result["detailsUntil"])
      XCTAssertNil(try FleetSync.cursor(key:target,usage:true,details:true))
      let fallback = try read(target,now)
      XCTAssertEqual(fallback.map(\.usage.records),[4,1])
      XCTAssertTrue(fallback.allSatisfy { $0.detail == nil })
      _ = try sync(now,send,duration:60)
      let fresh = try read(target,now)
      XCTAssertNil(fresh.first?.detail)
      XCTAssertEqual(fresh.last,original.last)
    }
  }
}

extension FleetDetailTests {
  func testLinkedAndUnlinkedProfilesNeverMergeSourceIdentities() throws {
    let now = epoch()/60*60
    var profiles = Source.defaults
    let link = "0123456789abcdef"
    profiles[1].fleetID = link
    profiles += [Source(label:"private-second",key:"P6",kind:1,path:"~/second/projects",enabled:true,fleetID:link),
                 Source(label:"private-local",key:"P7",kind:6,path:"~/local",enabled:true)]
    try FleetDetailFixture.paired(now:now,profiles:profiles) { remote,_,target,send in
      try EngineContext.$active.withValue(remote) {
        let db = try Archive(write:true)
        for source in [1,5,6] {
          let fact = Fact(time:now-120,source:source,model:"private-model",
                          session:keys[source]+"-private-session",counts:Counts(fresh:source,output:2))
          try db.save([("private-example",fact)],changes:[:],samples:[],
                      helperLinks:[(source,"private-example",fact.session,"private-helper")])
        }
        try db.saveCoverage(IndexResult(now:now),changed:true)
      }
      _ = try sync(now,send)
      let totals = try FleetTimeline.usage(key:target,since:now-180,until:now)
      XCTAssertEqual(totals.count,2)
      XCTAssertEqual(totals.first { $0.account == link }?.records,2)
      let rows = try read(target,now)
      XCTAssertEqual(rows.map(\.usage).filter { $0.account == nil }.first?.provider,"Local AI")
      XCTAssertEqual(rows.count,3)
      XCTAssertEqual(Set(rows.compactMap { $0.detail?.sessionID }).count,3)
      XCTAssertEqual(Set(rows.compactMap { $0.detail?.helperID }).count,3)
      XCTAssertEqual(Set(rows.compactMap { $0.detail?.modelID }).count,3)
      XCTAssertEqual(rows.reduce(0) { $0+$1.usage.fresh },12)
      // Reordering two configured profiles must preserve the scoped IDs.
      profiles.swapAt(5,6)
      let reordered = EngineContext(home:remote.home,support:remote.support,sources:profiles)
      _ = try sync(now,{ _,req in
        try EngineContext.$active.withValue(reordered) {
          try FleetExchange.answer(req,boundActor:req.actor,now:now)
        }
      })
      XCTAssertEqual(try read(target,now),rows)
    }
  }

  func testTamperedOrUnrequestedBreakdownsNeverMutateHistory() throws {
    let now = epoch()/60*60
    try FleetDetailFixture.paired(now:now) { remote,_,target,send in
      try seed(remote,now:now)
      _ = try sync(now,send)
      let prior = try read(target,now)
      for mode in ["mismatch","duplicate","private","wrong-grant","expired","unrequested","partial","oversized"] {
        XCTAssertThrowsError(try sync(now,{ alias,request in
          var requested = request
          requested.details = true
          var response = try send(alias,requested)
          let block = try XCTUnwrap(response.page?.details)
          var rows = block.rows
          switch mode {
          case "mismatch": rows[0].usage.output += 1
          case "duplicate": rows.append(rows[0])
          case "private": rows[0] = .init(usage:rows[0].usage,
            detail:.init(modelID:"/private/model",sessionID:nil,helperID:nil))
          case "partial": rows[0].usage.partial = true
          case "oversized": rows = Array(repeating:rows[0],count:FleetSync.Breakdown.limit+1)
          default: break
          }
          response.page?.details = FleetSync.Breakdown(schema:1,grant:mode == "wrong-grant" ? "bad" : block.grant,
            expiresAt:mode == "expired" ? now : block.expiresAt,rows:rows,omittedMinutes:[])
          return response
        },mode:mode == "unrequested" ? "usage" : "details"),mode)
        XCTAssertEqual(try read(target,now),prior)
      }
      // A damaged cache can never substitute a partial partition for the total.
      let db = try XCTUnwrap(FleetTimeline.database(FleetTimeline.file,write:true))
      try db.run("UPDATE usage_details SET fresh=fresh+1")
      let fallback = try read(target,now)
      XCTAssertEqual(fallback.map(\.usage.records),[4,1])
      XCTAssertTrue(fallback.allSatisfy { $0.detail == nil })
    }
  }

  func testPartialReplayAndReplacedGrantCannotResurrectWithdrawnRows() throws {
    let now = epoch()/60*60
    try FleetDetailFixture.paired(now:now) { remote,actor,target,send in
      try seed(remote,now:now)
      _ = try sync(now,send)
      let prior = try read(target,now)
      try EngineContext.$active.withValue(remote) {
        let db = try Archive(write:true)
        try db.saveCoverage(IndexResult(now:now,unfinished:1),changed:true)
      }
      let partial = try sync(now+60,send)
      XCTAssertEqual(partial["detailCoverage"] as? String,"partial")
      XCTAssertEqual(partial["detailRows"] as? Int,0)
      let replayed = try read(target,now+60)
      XCTAssertEqual(replayed.filter { $0.usage.minute < now },prior)
      XCTAssertTrue(replayed.last?.usage.partial == true && replayed.last?.detail == nil)
      XCTAssertEqual(try FleetSync.cursor(key:target,usage:true,details:true),now)
      try EngineContext.$active.withValue(remote) {
        let db = try Archive(write:true)
        try db.saveCoverage(IndexResult(now:now),changed:true)
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","history,usage,details",
                                         "--hours","2","--apply"],now:now+60)
      }
      _ = try sync(now+60,send,duration:60)
      let replacement = try read(target,now+60)
      XCTAssertEqual(replacement.filter { $0.detail != nil }.count,1)
      XCTAssertEqual(replacement.last?.expiresAt,now+60+7200)
      XCTAssertTrue(replacement.dropLast().allSatisfy { $0.detail == nil })
      _ = try FleetControlCommand.run(["revoke","studio","--apply"],now:now+62)
      XCTAssertFalse(try read(target,now+62).contains { $0.detail != nil })
      let db = try XCTUnwrap(FleetTimeline.database(FleetTimeline.file,write:false))
      XCTAssertEqual(try db.scalar("SELECT count(*) FROM usage_details"),0)
      XCTAssertNil(try FleetDetailReceipt.load(db,key:target))
    }
  }

  func testManualConsentDoesNotAuthorizePollingOrSurviveEnrollmentChange() throws {
    let now = epoch()/60*60
    try FleetDetailFixture.paired(now:now) { remote,_,target,send in
      try seed(remote,now:now)
      let args = try Options(["sync","studio","--sync","details"])
      let old = try XCTUnwrap(FleetPolicy.load()?.devices["studio"])
      XCTAssertFalse(old.synchronization.automatic)
      let never: FleetExchange.Transport = { _,_ in XCTFail("Unexpected automatic request"); throw FleetOperator.denied }
      XCTAssertThrowsError(try FleetSync.run(args,now:now,automatic:true,revision:old.revision,transport:never))
      let approve = ["enroll","studio","--id",target,"--channel","restricted","--sync"]
      _ = try FleetControlCommand.run(approve+["details","--apply"],now:now)
      let current = try XCTUnwrap(FleetPolicy.load()?.devices["studio"])
      XCTAssertTrue(current.synchronization.automatic)
      XCTAssertThrowsError(try FleetSync.run(args,now:now,automatic:true,revision:old.revision,transport:never))
      _ = try FleetSync.run(args,now:now,automatic:true,revision:current.revision,transport:send)
      XCTAssertFalse(try read(target,now).isEmpty)
      XCTAssertThrowsError(try sync(now,{ channel,request in
        let response = try send(channel,request)
        _ = try FleetControlCommand.run(approve+["off","--apply"],now:now)
        return response
      }))
      XCTAssertFalse(try read(target,now).contains { $0.detail != nil })
      XCTAssertNil(try FleetSync.cursor(key:target,usage:true,details:true))
    }
  }

  func testDensePagesStopAtMinuteBoundariesAndCanAdvance() throws {
    let now = epoch()/60*60
    try FleetDetailFixture.paired(now:now) { remote,_,target,send in
      let count = FleetSync.Breakdown.limit + 1
      try EngineContext.$active.withValue(remote) {
        let db = try Archive(write:true)
        let items = (0..<count).map { index in
          ("evt-\(index)",Fact(time:now-120,source:1,model:"demo",session:"CC-session-\(index)",counts:Counts(output:1)))
        }
        let final = Fact(time:now-60,source:1,model:"demo",session:"CC-last",counts:Counts(output:6))
        try db.save(items+[("end",final)],changes:[:],samples:[])
        try db.saveCoverage(IndexResult(now:now),changed:true)
      }
      let first = try sync(now,send,duration:240)
      XCTAssertEqual(first["until"] as? Int,now-120)
      XCTAssertEqual(first["hasMore"] as? Bool,true)
      let args = try Options(["sync","studio","--sync","details"])
      let second = try FleetSync.run(args,now:now,transport:send)
      XCTAssertEqual(second["until"] as? Int,now)
      XCTAssertEqual(second["omittedDetailMinutes"] as? Int,1)
      XCTAssertEqual(second["detailCoverage"] as? String,"partial")
      let rows = try read(target,now)
      XCTAssertEqual(rows.count,2)
      XCTAssertNil(rows.first?.detail)
      XCTAssertEqual(rows.first?.usage.records,count)
      XCTAssertNotNil(rows.last?.detail)
      XCTAssertEqual(rows.last?.usage.output,6)
    }
  }
}
