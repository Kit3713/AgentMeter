import Foundation
import XCTest
@testable import AgentMeterEngine

final class FleetSavedToolsTests:XCTestCase {
  private let now = 1_799_800_000
  private let viewName = "weekly-builds"
  private let noContact:FleetExchange.Transport = { _,_ in
    XCTFail("Reading a saved selection contacted another machine")
    throw FleetOperator.unavailable
  }
  private var save:[String] {
    ["save-view",viewName,"studio","storage","writers","--by","chain","--since","7d","--limit","50"]
  }
  private func run(_ args:[String],at time:Int? = nil,using transport:FleetExchange.Transport? = nil) throws -> ObjectMap {
    let result = try FleetSavedTools.run(FleetControlCommand.Options(args),now:time ?? now,transport:transport ?? noContact)
    XCTAssertTrue(JSONSerialization.isValidJSONObject(result))
    return result
  }
  private func rows(_ flags:[String] = []) throws -> [ObjectMap] {
    let output = try EngineRouter.query(["manage","views","--json"] + flags,now:now)
    let items = try XCTUnwrap(output["rows"] as? [ObjectMap])
    XCTAssertEqual(output["count"] as? Int,items.count)
    return items
  }

  func testNoIdentityNoStoreOrImplicitEnrollment() throws {
    try FleetFixtures.isolated {
      XCTAssertTrue(try rows().isEmpty)
      XCTAssertThrowsError(try run(save+["--apply"]))
      XCTAssertThrowsError(try run(["open-view",viewName,"--source","live"]))
      XCTAssertNil(try FleetPolicy.load())
      XCTAssertFalse(fm.fileExists(atPath:FleetJournal.file.path))
    }
  }

  func testPreviewTypedSelectionAndRemoval() throws {
    try FleetDetailFixture.paired(now:now) { _,owner,target,_ in
      let path = FleetSavedTools.file(for:owner)
      let preview = try EngineRouter.query(["manage"] + save + ["--json"],now:now)
      let enrollment = try XCTUnwrap(preview["enrollmentRevision"] as? String)
      XCTAssertEqual(preview["applied"] as? Bool,false)
      XCTAssertFalse(fm.fileExists(atPath:path.path))
      XCTAssertTrue(try rows().isEmpty)
      XCTAssertThrowsError(try run(save+["--expected-id",FleetID.make(),"--apply"]))
      XCTAssertThrowsError(try run(save+["--enrollment-revision",FleetID.make(),"--apply"]))
      let created = try run(save+["--expected-id",target,"--enrollment-revision",enrollment,"--apply"])
      let revision = try XCTUnwrap(created["revision"] as? String)
      let scope = ["--host","studio","--expected-id",target]
      let row = try XCTUnwrap(rows(scope).first)
      XCTAssertEqual(row["host"] as? String,"studio")
      XCTAssertEqual(row["state"] as? String,"ready")
      XCTAssertEqual(row["liveOnly"] as? Bool,false)
      XCTAssertEqual(row["machineID"] as? String,target)
      XCTAssertEqual(row["revision"] as? String,revision)
      let query = try XCTUnwrap(row["query"] as? ObjectMap)
      XCTAssertEqual(query["name"] as? String,"storage writers")
      XCTAssertEqual(query["limit"] as? Int,50)
      XCTAssertEqual(query["by"] as? String,"chain")
      XCTAssertEqual(query["since"] as? String,"7d")
      let arguments = try XCTUnwrap(row["arguments"] as? [String])
      let exact = try FleetToolQuery(FleetControlCommand.Options(["inspect","studio"] + arguments),now:now)
      XCTAssertEqual(exact,try JSONDecoder().decode(FleetToolQuery.self,from:JSONSerialization.data(withJSONObject:query)))
      XCTAssertTrue(try rows(["--host","another"]).isEmpty)
      XCTAssertTrue(try rows(["--host","studio","--expected-id",FleetID.make()]).isEmpty)
      XCTAssertThrowsError(try run(save+["--apply"]))
      XCTAssertThrowsError(try run(["open-view",viewName,"--revision",FleetID.make(),"--source","live"]))
      XCTAssertThrowsError(try run(["open-view",viewName,"--expected-id",FleetID.make(),"--source","live"]))
      XCTAssertThrowsError(try run(["open-view",viewName]))
      XCTAssertFalse(fm.fileExists(atPath:FleetToolCache.file.path))
      let text = try String(contentsOf:path,encoding:.utf8)
      for value in ["restricted","--source","--apply","arguments","measurements","credentials",home.path] {
        XCTAssertFalse(text.contains(value))
      }
      let remove = ["remove-view",viewName,"--expected-id",target,"--revision",revision]
      XCTAssertEqual(try run(remove)["applied"] as? Bool,false)
      XCTAssertEqual(try rows().count,1)
      XCTAssertThrowsError(try run(["remove-view",viewName,"--revision",FleetID.make(),"--apply"]))
      XCTAssertEqual(try run(remove+["--apply"])["applied"] as? Bool,true)
      XCTAssertTrue(try rows().isEmpty)
      let second = try run(save+["--apply"])
      XCTAssertNotEqual(second["revision"] as? String,revision)
      XCTAssertThrowsError(try run(remove+["--apply"]))
      XCTAssertEqual(try rows().count,1)
      let request = try XCTUnwrap(created["request"] as? String)
      let audit = try FleetControlCommand.run(["audit","--request",request],now:now)
      XCTAssertEqual((audit["rows"] as? [ObjectMap])?.compactMap { $0["outcome"] as? String },["verified","started"])
    }
  }

  func testNoActionsArbitraryFlagsOrStoredLiveSelection() throws {
    try FleetDetailFixture.paired(now:now) { _,owner,_,_ in
      for invalid in ["A","9name","view/path","invalid name","--bad",".",String(repeating:"s",count:49)] {
        XCTAssertThrowsError(try run(["save-view",invalid,"studio","tokens","--apply"]))
      }
      for flags in [["--labels"],["--source","live"],["--source","cached"],["--path","private"],
                    ["--since","7d"],["--refresh"],["--start"],["--folder","unauthorized"],
                    ["--filter-by","category","--filter","raw-key"]] {
        XCTAssertThrowsError(try run(save+flags+["--apply"]))
      }
      for operation in FleetChange.Operation.allCases {
        XCTAssertThrowsError(try run(["save-view",viewName,"studio",operation.rawValue,"--apply"]))
      }
      for args in [["views","--apply"],["views","--source","live"],["save-view",viewName,"studio","storage","audit"],
                   ["open-view",viewName,"--by","model"],["open-view",viewName,"--source","auto"],
                   ["remove-view",viewName,"--source","live"]] {
        XCTAssertThrowsError(try run(args))
      }
      let path = FleetSavedTools.file(for:owner)
      XCTAssertFalse(fm.fileExists(atPath:path.path))
      _ = try run(save+["--apply"])
      var obj = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:path)) as? ObjectMap)
      var entries = try XCTUnwrap(obj["entries"] as? [ObjectMap])
      var raw = try XCTUnwrap(entries[0]["query"] as? ObjectMap)
      raw["source"] = "live"
      entries[0]["query"] = raw
      obj["entries"] = entries
      let data = try JSONSerialization.data(withJSONObject:obj)
      try HubRole.write(data,path)
      XCTAssertThrowsError(try rows())
      XCTAssertThrowsError(try run(["open-view",viewName,"--source","live"]))
      XCTAssertThrowsError(try run(["remove-view",viewName,"--apply"]))
      XCTAssertEqual(try Data(contentsOf:path),data)
    }
  }

  func testNativeSamplesAlwaysRequireExplicitLiveChoice() throws {
    try FleetDetailFixture.paired(now:now) { _,_,target,_ in
      let query = ["save-view","probe","studio","diagnose","--sample","--expected-id",target]
      XCTAssertEqual(try run(query)["liveOnly"] as? Bool,true)
      XCTAssertThrowsError(try run(query + ["--source","live","--apply"]))
      let saved = try run(query + ["--apply"])
      XCTAssertEqual(saved["liveOnly"] as? Bool,true)
      let row = try XCTUnwrap(rows(["--host","studio"]).first)
      XCTAssertEqual(row["liveOnly"] as? Bool,true)
      XCTAssertEqual(row["arguments"] as? [String],["diagnose","--sample"])
      let revision = try XCTUnwrap(row["revision"] as? String)
      let open = ["open-view","probe","--revision",revision]
      var requests = 0
      let stopBeforeReading:FleetExchange.Transport = { _,packet in
        requests += 1
        XCTAssertEqual(packet.target,target)
        XCTAssertEqual(packet.tool?.liveOnly,true)
        XCTAssertEqual(packet.tool?.name,.diagnose)
        // Never invoke an actual native adapter from this test.
        throw FleetOperator.unavailable
      }
      for attempt in 1...2 {
        XCTAssertThrowsError(try run(open))
        XCTAssertThrowsError(try run(open+["--source","cached"]))
        XCTAssertThrowsError(try run(open+["--source","live"],using:stopBeforeReading))
        XCTAssertEqual(requests,attempt)
      }
      XCTAssertThrowsError(try run(open))
      XCTAssertFalse(fm.fileExists(atPath:FleetToolCache.file.path))

      let peer = FleetPeer(host:"windows-fixture",windows:true,models:false)
      var report = MachineReport(name:peer.id,platform:"Windows",sample:FleetFixtures.impact(now))
      let machineID = FleetID.make()
      report.machineID = machineID
      try FleetHub.add(peer)
      try FleetHub.save(report,for:peer)
      _ = try FleetControlCommand.run(["enroll",peer.id,"--id",machineID,"--channel","fixture-ctl","--apply"],now:now)
      let command = ["save-view","probe-win",peer.id,"diagnose","--sample","--apply"]
      XCTAssertThrowsError(try run(command)) { error in
        XCTAssertEqual((error as? EngineFailure)?.message,FleetTools.sampleRequirement)
      }
      XCTAssertTrue(try rows(["--host",peer.id]).isEmpty)
    }
  }

  func testSavedFiltersRetainOnlyTypedSelectors() throws {
    try FleetDetailFixture.paired(now:now) { _,actor,target,_ in
      let file = FleetSavedTools.file(for:actor)
      let model = FleetID.make(), left = FleetID.make(), right = FleetID.make()
      for flags in [["--model","/private/model"],["--account","first@example.org"],
                    ["--project","project"],["--provider","bad"],["--hour","25"],
                    ["--timezone","/private/zone"],["--details","--details"],["--compare-until",String(now)]] {
        XCTAssertThrowsError(try run(["save-view","bad","studio","analytics"]+flags+["--apply"]))
      }
      XCTAssertFalse(fm.fileExists(atPath:file.path))
      let queries = [
        ["analytics","--model",model,"--hour","8","--by","provider","--session",FleetID.make(),
         "--details","--timezone","UTC","--offset","10","--unassigned-project"],
        ["query","costs","--by","model","--left",left,"--right",right],
        ["impact","--at",String(now-120)],
        ["quotas","--latest"],
        ["storage","--since","24h","--bucket","hour","--timezone","UTC"],
        ["lab","compare","--vary","model","--before",left,"--after",right,"--state","warm"]
      ]
      for (i,arguments) in queries.enumerated() {
        let name = "report-\(i)"
        let command = ["save-view",name,"studio"] + arguments
        let preview = try run(command)
        let result = try run(command + ["--apply","--expected-id",target])
        XCTAssertEqual(preview["arguments"] as? [String],result["arguments"] as? [String])
        let row = try XCTUnwrap(rows(["--host","studio"]).first(where: { $0["name"] as? String == name }))
        let canonical = try XCTUnwrap(row["arguments"] as? [String])
        let restored = try XCTUnwrap(row["query"] as? ObjectMap)
        let original = try FleetToolQuery(FleetControlCommand.Options(["inspect","studio"] + arguments),now:now)
        XCTAssertEqual(restored["selections"] as? [String:String],original.selections)
        XCTAssertEqual(canonical,original.arguments)
        XCTAssertEqual(try FleetToolQuery(FleetControlCommand.Options(["inspect","studio"] + canonical),now:now),original)
      }
      XCTAssertEqual(try rows().count,queries.count)
      XCTAssertFalse(fm.fileExists(atPath:FleetToolCache.file.path))
    }
  }

  func testPrivateStoreIsBoundedAndRevalidatesSelectionsOnRead() throws {
    try FleetDetailFixture.paired(now:now) { _,owner,_,_ in
      let path = FleetSavedTools.file(for:owner)
      _ = try run(["save-view","n0","studio","analytics","--model",FleetID.make(),"--apply"])
      var obj = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:path)) as? ObjectMap)
      let first = try XCTUnwrap((obj["entries"] as? [ObjectMap])?.first)
      // Exercise the bound without issuing dozens of edits and audit records.
      var entries = (0..<64).map { index -> ObjectMap in
        var entry = first
        entry["name"] = "n\(index)"
        entry["revision"] = FleetID.make()
        return entry
      }
      obj["entries"] = entries
      let full = try JSONSerialization.data(withJSONObject:obj)
      try HubRole.write(full,path)
      XCTAssertEqual(try rows().count,64)
      XCTAssertThrowsError(try run(save+["--apply"]))
      XCTAssertEqual(try Data(contentsOf:path),full)
      #if !os(Windows)
      let mode = try XCTUnwrap(fm.attributesOfItem(atPath:path.path)[.posixPermissions] as? NSNumber)
      XCTAssertEqual(mode.intValue & 0o077,0)
      try fm.setAttributes([.posixPermissions:0o640],ofItemAtPath:path.path)
      XCTAssertThrowsError(try rows())
      try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:path.path)
      #endif
      var query = try XCTUnwrap(first["query"] as? ObjectMap)
      query["selections"] = ["--model":"private-model"]
      entries[0]["query"] = query
      obj["entries"] = entries
      try HubRole.write(JSONSerialization.data(withJSONObject:obj),path)
      XCTAssertThrowsError(try rows())
      XCTAssertThrowsError(try run(["open-view","n0","--source","live"]))
    }
  }

  func testInternalQuotaWaitModeCannotBeStoredAsAnInspection() throws {
    try FleetDetailFixture.paired(now:now) { _,owner,_,_ in
      let path = FleetSavedTools.file(for:owner)
      let command = ["save-view","limit","studio","quotas","--by","5h","--account",FleetID.make(),
                     "--latest","--limit","1","--apply"]
      _ = try run(command)
      var obj = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:path)) as? ObjectMap)
      var entries = try XCTUnwrap(obj["entries"] as? [ObjectMap])
      var q = try XCTUnwrap(entries[0]["query"] as? ObjectMap)
      q["quotaWait"] = true
      let data = try JSONSerialization.data(withJSONObject:q)
      XCTAssertTrue(try JSONDecoder().decode(FleetToolQuery.self,from:data).valid(at:now))
      entries[0]["query"] = q
      obj["entries"] = entries
      try HubRole.write(JSONSerialization.data(withJSONObject:obj),path)
      XCTAssertThrowsError(try rows())
      XCTAssertThrowsError(try run(["open-view","limit","--source","live"]))
    }
  }

  func testReplacingHostUnderSameAliasRequiresANewView() throws {
    try FleetDetailFixture.paired(now:now) { _,_,oldTarget,_ in
      let peer = FleetPeer(host:"studio",windows:false,models:false)
      let first = try run(save+["--apply"])
      let oldRevision = try XCTUnwrap(first["revision"] as? String)
      let enrollment = try XCTUnwrap(first["enrollmentRevision"] as? String)
      try FleetHub.remove(peer)
      _ = try FleetControlCommand.run(["forget","studio","--apply"],now:now)
      let newTarget = FleetID.make()
      try FleetHub.add(peer)
      try FleetHub.save(FleetFixtures.report(peer.id,now,id:newTarget),for:peer)
      _ = try FleetControlCommand.run(["enroll","studio","--id",newTarget,"--channel","restricted","--apply"],now:now)
      XCTAssertTrue(try rows(["--host","studio"]).isEmpty)
      XCTAssertEqual(try rows().first?["state"] as? String,"unavailable")
      XCTAssertThrowsError(try run(["open-view",viewName,"--source","live"]))
      XCTAssertThrowsError(try run(save + ["--apply"]))
      _ = try run(["remove-view",viewName,"--revision",oldRevision,"--apply"])
      XCTAssertThrowsError(try run(save + ["--expected-id",oldTarget,"--apply"]))
      XCTAssertThrowsError(try run(save + ["--enrollment-revision",enrollment,"--apply"]))
      _ = try run(save + ["--expected-id",newTarget,"--apply"])
      XCTAssertEqual(try rows().first?["machineID"] as? String,newTarget)
      XCTAssertThrowsError(try run(["open-view",viewName,"--revision",oldRevision,"--source","live"]))
    }
  }

  func testRevocationReEnrollmentAndReplacementNeverRetargetSavedViews() throws {
    try FleetDetailFixture.paired(now:now) { _,owner,target,_ in
      let saved = try run(save+["--apply"])
      let enrollment = try XCTUnwrap(saved["enrollmentRevision"] as? String)
      let selection = ["open-view",viewName,"--source","live"]
      let scope = ["--host","studio","--expected-id",target]
      _ = try FleetControlCommand.run(["label","studio","--group","east","--apply"],now:now)
      XCTAssertEqual(try rows(scope).count,1)
      _ = try FleetControlCommand.run(["enroll","studio","--id",target,"--channel","restricted","--apply"],now:now)
      XCTAssertTrue(try rows(scope).isEmpty)
      let inactive = try XCTUnwrap(rows().first)
      XCTAssertEqual(inactive["state"] as? String,"unavailable")
      for key in ["host","query","tool","arguments","machineID","liveOnly"] { XCTAssertNil(inactive[key]) }
      XCTAssertThrowsError(try run(selection))
      XCTAssertThrowsError(try run(["save-view","new","studio","storage","--enrollment-revision",enrollment,"--apply"]))
      _ = try run(["remove-view",viewName,"--apply"])
      _ = try run(save+["--apply"])
      _ = try FleetControlCommand.run(["revoke","studio","--apply"],now:now)
      XCTAssertTrue(try rows(scope).isEmpty)
      XCTAssertThrowsError(try run(selection))
      XCTAssertThrowsError(try run(["open-view",viewName]))
      let prior = try XCTUnwrap(FleetPolicy.load())
      XCTAssertEqual(prior.publicID,owner)
      try FleetPolicy().save()
      XCTAssertTrue(try rows().isEmpty)
      XCTAssertThrowsError(try run(selection))
    }
  }

  func testLiveReadOnlyOnRequestAndCacheFollowsGrantLifetime() throws {
    try FleetDetailFixture.paired(now:now) { remote,actor,target,send in
      let peer = FleetPeer(host:"studio",windows:false,models:false)
      var report = MachineReport(name:"studio",platform:FleetInspection.platformName,sample:FleetFixtures.impact(now))
      report.machineID = target
      try FleetHub.save(report,for:peer)
      try EngineContext.$active.withValue(remote) {
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights","--hours","1","--apply"],now:now)
        let db = try Archive(write:true)
        let fact = Fact(time:now-120,source:0,model:"private-model",session:"CX-private-session",
                        counts:Counts(fresh:8,cached:4,output:3))
        try db.save([("record",fact)],changes:[:],samples:[])
        try db.saveCoverage(IndexResult(now:now-120),changed:true)
      }
      let created = try run(["save-view",viewName,"studio","analytics","--by","model","--metric","total","--apply"])
      let stored = FleetSavedTools.file(for:actor)
      let bytes = try Data(contentsOf:stored)
      let args = ["open-view",viewName,"--expected-id",target,"--revision",try XCTUnwrap(created["revision"] as? String)]
      XCTAssertThrowsError(try run(args))
      var requests = 0
      let live = try run(args+["--source","live"],using:{ alias,packet in
        requests += 1
        XCTAssertEqual(packet.tool?.name,.analytics)
        XCTAssertEqual(packet.tool?.by,"model")
        return try send(alias,packet)
      })
      XCTAssertEqual(requests,1)
      XCTAssertEqual((live["overall"] as? ObjectMap)?["total"] as? Int,15)
      XCTAssertEqual(live["view"] as? String,viewName)
      XCTAssertEqual(try Data(contentsOf:stored),bytes)
      let stale = try run(args,at:now+200)
      XCTAssertEqual((stale["fleet"] as? ObjectMap)?["source"] as? String,"cached")
      XCTAssertEqual((stale["fleet"] as? ObjectMap)?["stale"] as? Bool,true)
      XCTAssertThrowsError(try run(args,at:now+3600))
      try EngineContext.$active.withValue(remote) {
        _ = try FleetControlCommand.run(["deny",actor,"--apply"],now:now+10)
      }
      XCTAssertThrowsError(try run(args+["--source","live"],at:now+11,using:send))
      XCTAssertThrowsError(try run(args,at:now+12))
      XCTAssertEqual(try Data(contentsOf:stored),bytes)
    }
  }
}
