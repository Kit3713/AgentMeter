import Foundation
import XCTest
@testable import AgentMeterEngine

final class FleetSyncTests: XCTestCase {
  typealias Usage = FleetTimeline.Usage

  func testHeadlessHistorySingleTickPersistsLocallyAndYieldsToCollector() throws {
    try FleetFixtures.isolated {
      let now = epoch() / 60 * 60
      let args = ["watch","--history","--once"]
      let response = try FleetHub.response(args, now:now, folder:nil)
      XCTAssertEqual(response["results"] as? [String:String],[:])
      XCTAssertThrowsError(try FleetHub.response(args + ["--history"],now:now,folder:nil))
      XCTAssertThrowsError(try FleetHub.response(["watch","--unknown"],now:now,folder:nil))
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
      let load = FleetFixtures.impact(now-60).load
      let fields = try JSONSerialization.jsonObject(with:JSONEncoder().encode(load))
      let update = try FleetBridge.respond(["fleetAction":"watchHistory","load":fields],now:now-60)
      XCTAssertEqual(update["state"] as? String,"recorded")
      XCTAssertEqual(update["recorded"] as? Bool,true)
      XCTAssertFalse(fm.fileExists(atPath:Impact.file.path))
      XCTAssertFalse(fm.fileExists(atPath:cache.path))
      XCTAssertNil(try FleetPolicy.load())
      XCTAssertNil(HubRole.load())
      XCTAssertEqual(FleetSync.observe(load,now:now-60)["state"] as? String,"already-sampled")
      let next = FleetFixtures.impact(now)
      try IndexLease.withWriter(Archive.file) {
        XCTAssertEqual(FleetSync.observe(next.load,now:now)["state"] as? String,"busy")
      }
      try JSONEncoder().encode(next).write(to:Impact.file,options:.atomic)
      XCTAssertEqual(FleetSync.observe(next.load,now:now)["state"] as? String,"collector")
      XCTAssertEqual(FleetSync.observe(load,now:now+31)["state"] as? String,"unavailable")
      XCTAssertEqual(try Archive().loads(now-120,now+60).map(\.t),[now-60])
      let request = FleetRequest(kind:.sync,id:FleetID.make(),actor:FleetFixtures.north,
                                 target:FleetFixtures.south,at:now,since:now-120,until:now)
      XCTAssertThrowsError(try FleetOperator.receive(request,boundActor:FleetFixtures.north,now:now))
      var policy = FleetPolicy(machineID:FleetFixtures.south)
      policy.grants[FleetFixtures.north] = FleetGrant(role:.observer, allow:[.history],
                                                      revision:FleetID.make(), expires:now+120)
      try policy.save()
      let exported = try FleetOperator.receive(request,boundActor:FleetFixtures.north,now:now)
      XCTAssertEqual(exported.page?.points,[[now-60,250,400,30,-1]])
      XCTAssertEqual(exported.page?.usage,[])
    }
  }

  func testAuthorizationLocalOnlyDataMinimizationAndIdempotentReplay() throws {
    try FleetFixtures.isolated {
      let local = FleetFixtures.north, remote = FleetFixtures.south
      let now = epoch() / 60 * 60
      let otherHome = home.appendingPathComponent("remote")
      let reporter = EngineContext(home:otherHome, support:EngineContext.location(otherHome), sources:Source.defaults)
      let request = FleetRequest(kind:.sync,id:FleetID.make(),actor:local,target:remote,at:now,
                                 since:now - 3600,until:now,usage:true)
      let page = try EngineContext.$active.withValue(reporter) {
        try ensureSupport()
        var policy = FleetPolicy(machineID:remote)
        policy.grants[local] = FleetGrant(role:.observer,allow:[.history],revision:FleetID.make(),expires:now + 60)
        try policy.save()
        let db = try Archive(write:true)
        let counts = Counts(fresh:20, cached:100, output:6, reasoning:2)
        let a = Fact(time:now-80,source:0,model:"privateModel",session:"CX-privateSession",counts:counts)
        let b = Fact(time:now-65,source:0,model:"privateModel",session:"CX-privateSession",counts:counts)
        let later = Fact(time:now,source:0,model:"current",session:"CX-live",counts:counts)
        try db.save([("private-a",a),("private-b",b),("private-b",b),("private-c",later)],
                    changes:[:], samples:[FleetFixtures.impact(now-100).load,FleetFixtures.impact(now-90).load])
        try db.saveCoverage(IndexResult(now:now-240),changed:true)
        XCTAssertThrowsError(try FleetOperator.receive(request,boundActor:local,now:now))
        var plain = request
        plain.usage = false
        let resources = try XCTUnwrap(FleetOperator.receive(plain,boundActor:local,now:now).page)
        XCTAssertTrue(resources.usage.isEmpty)
        XCTAssertEqual(resources.points,[[now-90,250,400,30,-1]])
        policy.grants[local] = FleetGrant(role:.observer,allow:[.history,.usage],revision:FleetID.make(),expires:now + 60)
        try policy.save()
        let reply = try FleetOperator.receive(request,boundActor:local,now:now)
        let raw = String(decoding:try JSONEncoder().encode(reply),as:UTF8.self)
        XCTAssertFalse(raw.contains("private"))
        XCTAssertFalse(raw.contains(home.path))
        let result = try XCTUnwrap(reply.page)
        XCTAssertTrue(result.matches(request))
        XCTAssertEqual(result.usage,[Usage(minute:now-120,provider:"Codex",account:"CX",
                                            fresh:40,cached:200,output:12,records:2,partial:false)])
        return result
      }
      let host = FleetFixtures.report("station",now,id:remote)
      for _ in 0..<2 { try FleetSync.ingest(page,request:request,report:host,now:now) }
      XCTAssertEqual(try FleetSync.cursor(key:remote,usage:true),now)
      let restored = try FleetTimeline.usage(key:remote,since:now-3600,until:now)
      XCTAssertEqual(restored,page.usage)
      XCTAssertTrue(try FleetTimeline.usage(key:"station",since:0,until:now).isEmpty)
      XCTAssertTrue(try FleetTimeline.usage(key:remote,since:now-119,until:now).isEmpty)
      XCTAssertTrue(try FleetTimeline.usage(key:remote,since:0,until:now-61).isEmpty)
      let recent = try FleetTimeline.hosts(now:now,since:now-3600,until:now)
      XCTAssertEqual(recent.first?.history,page.points)
      // A partial replay cannot add a newly linked key to a complete minute.
      let replacement = Usage(minute:now-120,provider:"Codex",account:"1234567890abcdef",
                              fresh:40,cached:200,output:12,records:2,partial:true)
      let partial = FleetSync.Page(from:page.from,until:page.until,points:[],usage:[replacement],partial:true)
      try FleetSync.ingest(partial,request:request,report:host,now:now)
      XCTAssertEqual(try FleetTimeline.usage(key:remote,since:0,until:now),page.usage)
      var linked = replacement
      linked.partial = false
      let complete = FleetSync.Page(from:page.from,until:page.until,points:[],usage:[linked],partial:false)
      try FleetSync.ingest(complete,request:request,report:host,now:now)
      XCTAssertEqual(try FleetTimeline.usage(key:remote,since:0,until:now),[linked])
    }
  }

  func testIncompletePagesDoNotAdvanceCursorAndMalformedPagesAreAtomic() throws {
    try FleetFixtures.isolated {
      let now = epoch()/60*60, key = FleetFixtures.south
      let host = FleetFixtures.report("lab",now,id:key)
      let request = FleetRequest(kind:.sync,id:FleetID.make(),actor:FleetFixtures.north,target:key,
                                 at:now,since:now-3600,until:now,usage:true)
      let valid = Usage(minute:now-60,provider:"Claude",account:"CC",fresh:1,cached:2,output:3,records:1,partial:true)
      let aggregate = Usage(minute:now-60,provider:"Claude",account:nil,fresh:1,cached:2,output:3,records:1,partial:true)
      func page(_ items: [Usage], _ points: [[Int]] = []) -> FleetSync.Page {
        .init(from:now-3600,until:now,points:points,usage:items,partial:true)
      }
      try FleetSync.ingest(page([valid]),request:request,report:host,now:now)
      XCTAssertNil(try FleetSync.cursor(key:key,usage:true))
      let item = [now-80,400,3000,0,-1]
      let invalid = [
        page([valid,aggregate]), page([valid,valid]), page([], [item,item]), page([], [[now,400,3000,0,-1]]),
        page([], [[now-80,1011,3000,0,-1]]), page([], [[now-80]]), page([], [[now-80,0,0,0,-2]])
      ]
      for bad in invalid {
        XCTAssertThrowsError(try FleetSync.ingest(bad,request:request,report:host,now:now))
      }
      XCTAssertEqual(try FleetTimeline.usage(key:key,since:0,until:now),[valid])
      XCTAssertThrowsError(try FleetSync.ingest(page([valid]),request:request,
                                               report:FleetFixtures.report("lab",now),now:now))
      XCTAssertThrowsError(try FleetSync.ingest(page([valid]),request:request,report:host,now:now+151))
    }
  }

  func testOptInCatchUpSkipsRecentSyncAndRechecksRouteBeforeSaving() throws {
    try FleetFixtures.isolated {
      let now = epoch() / 60 * 60
      let key = FleetFixtures.south
      let peer = FleetPeer(host:"studio",windows:false,models:false)
      let host = FleetFixtures.report(peer.id,now,id:key)
      try FleetHub.add(peer)
      var policy = FleetPolicy(machineID:FleetFixtures.north)
      policy.devices[peer.id] = FleetDevice(machineID:key,role:.observer,channel:"channel",revision:FleetID.make(),
                                            tags:[],revoked:false,sync:.history)
      try policy.save()
      try FleetHub.save(host,for:peer)
      let options = try FleetControlCommand.Options(["sync",peer.id])
      let revision = try XCTUnwrap(policy.devices[peer.id]?.revision)
      let result = try FleetSync.run(options,now:now,automatic:true,revision:revision) { channel, request in
        XCTAssertEqual(channel,"channel")
        XCTAssertEqual(request.since,now-86_400)
        XCTAssertFalse(request.usage)
        var reply = FleetResponse(request,now:now)
        reply.page = .init(from:now-86_400,until:now,points:[[now-300,0,-1,0,80]],usage:[],partial:false)
        return reply
      }
      XCTAssertEqual(result["points"] as? Int,1)
      XCTAssertEqual(result["minutes"] as? Int,1440)
      XCTAssertEqual(result["missingMinutes"] as? Int,1439)
      XCTAssertEqual(result["partial"] as? Bool,true)
      XCTAssertEqual(result["usagePartial"] as? Bool,false)
      let next = try FleetSync.run(options,now:now+60,automatic:true,revision:revision) { _,_ in
        XCTFail("Ineligible automatic request")
        throw FleetOperator.denied
      }
      XCTAssertEqual(next["current"] as? Bool,true)
      XCTAssertThrowsError(try FleetSync.run(options,now:now+60) { _, request in
        var reply = FleetResponse(request,now:now+60)
        reply.page = .init(from:now-300,until:now+60,points:[[now,250,10,0,-1]],usage:[],partial:false)
        try FleetHub.pause(peer,true)
        return reply
      })
      XCTAssertEqual(try FleetSync.cursor(key:key,usage:false),now)
    }
  }
}

extension FleetSyncTests {
  func testConsentIsRecheckedBeforeAutomaticSyncAndDuringIngestion() throws {
    try FleetFixtures.isolated {
      let now = epoch()
      let peer = FleetPeer(host:"studio",windows:false,models:false)
      try FleetHub.add(peer)
      var policy = FleetPolicy(machineID:FleetFixtures.north)
      let revision = FleetID.make()
      policy.devices[peer.id] = FleetDevice(machineID:FleetFixtures.south,role:.observer,channel:"restricted",
                                            revision:revision,tags:[],revoked:false,sync:.history)
      try policy.save()
      try FleetHub.save(FleetFixtures.report(peer.id, now, id:FleetFixtures.south),for:peer)
      let history = try FleetControlCommand.Options(["sync",peer.id])
      let usage = try FleetControlCommand.Options(["sync",peer.id,"--sync","usage"])
      let never: FleetExchange.Transport = { _,_ in XCTFail("Unexpected transport"); throw FleetOperator.denied }
      XCTAssertThrowsError(try FleetSync.run(usage,now:now,automatic:true,revision:revision,transport:never))
      XCTAssertThrowsError(try FleetSync.run(history,now:now,automatic:true,revision:FleetID.make(),transport:never))
      policy.suspended = true
      try policy.save()
      XCTAssertThrowsError(try FleetSync.run(history,now:now,automatic:true,revision:revision,transport:never))
      policy.suspended = false
      try policy.save()
      XCTAssertThrowsError(try FleetSync.run(history,now:now,automatic:true,revision:revision) { _,request in
        // A second client cannot race an earlier in-flight history response.
        XCTAssertThrowsError(try FleetSync.run(history,now:now,transport:never))
        policy.suspended = true
        try policy.save()
        var reply = FleetResponse(request,now:now)
        reply.page = .init(from:try XCTUnwrap(request.since),until:try XCTUnwrap(request.until),
                           points:[],usage:[],partial:false)
        return reply
      })
      XCTAssertNil(try FleetSync.cursor(key:FleetFixtures.south,usage:false))
    }
  }

  func testRetainedPrefixAndReadTimeExpiration() throws {
    try FleetFixtures.isolated {
      let now = epoch()/60*60
      let host = FleetFixtures.report("studio",now,id:FleetFixtures.south)
      let request = FleetRequest(kind:.sync,id:FleetID.make(),actor:FleetFixtures.north,target:FleetFixtures.south,
                                 at:now,since:now-600,until:now,usage:true)
      let old = Usage(minute:now-540,provider:"Codex",account:"CX",fresh:80,cached:10,output:1,records:1,partial:false)
      let lost = Usage(minute:now-60,provider:"Codex",account:"CX",fresh:80,cached:10,output:1,records:1,partial:false)
      let first = FleetSync.Page(from:now-600,until:now,points:[],usage:[old,lost],partial:false)
      try FleetSync.ingest(first,request:request,report:host,now:now)
      let pruned = FleetSync.Page(from:now-600,until:now,points:[],usage:[],partial:false,availableFrom:now-300)
      try FleetSync.ingest(pruned,request:request,report:host,now:now)
      XCTAssertEqual(try FleetTimeline.usage(key:FleetFixtures.south,since:0,until:now),[old])
      let after = now + FleetTimeline.retention + 1
      XCTAssertTrue(try FleetTimeline.usage(key:FleetFixtures.south,since:0,until:now,now:after).isEmpty)
      let cached = MachineReport.Inventory(items:[host])
      let hosts = try FleetTimeline.hosts(now:after,since:0,until:after+1,file:FleetTimeline.file,inventory:cached,
                                         peers:[],policy:nil)
      XCTAssertTrue(hosts.isEmpty)
    }
  }
}
