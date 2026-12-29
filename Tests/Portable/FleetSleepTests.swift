import Foundation
import XCTest
@testable import AgentMeterEngine

/// Simulate elapsed wall time between polls. The isolated controller and
/// reporter still use their own archives, policy, serialized pages and audit.
final class FleetSleepTests: XCTestCase {
  func testAutomaticCatchUpPreservesSleepGapAndReplaysLateUsageOnce() throws {
    let homeAgain = epoch() / 60 * 60
    let lidClosed = homeAgain - 36 * 3600
    let wake = homeAgain - 4 * 3600
    try FleetDetailFixture.paired(now:lidClosed) { remote, actor, target, send in
      let peer = try XCTUnwrap(FleetHub.list().first)
      func store(_ events:[(Int,Int)], samples:[Int], at time:Int, partial:Bool = false) throws {
        try EngineContext.$active.withValue(remote) {
          let archive = try Archive(write:true)
          let facts = events.map { t, n in
            ("event-\(n)", Fact(time:t,source:0,model:"test",session:"CX-task",counts:Counts(output:n)))
          }
          try archive.save(facts, changes:[:], samples:samples.map { FleetFixtures.impact($0).load })
          try archive.saveCoverage(IndexResult(now:time,unfinished:partial ? 1:0), changed:true)
        }
      }
      // Renew the short-lived test grant so it covers the outage.
      _ = try EngineContext.$active.withValue(remote) {
        try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","history,usage,details",
                                     "--hours","48","--apply"],now:lidClosed)
      }
      _ = try FleetControlCommand.run(["enroll",peer.id,"--id",target,"--channel","restricted",
                                       "--sync","details","--apply"],now:lidClosed)
      let revision = try XCTUnwrap(FleetPolicy.load()?.devices[peer.id]?.revision)
      let options = try FleetControlCommand.Options(["sync",peer.id,"--sync","details"])
      func poll(_ time:Int, _ transport:FleetExchange.Transport) throws -> [String:Any] {
        try FleetSync.run(options, now:time, automatic:true, revision:revision, transport:transport)
      }
      let denied: FleetExchange.Transport = { _,_ in
        XCTFail("A sleeping or deferred host must not be contacted")
        throw FleetOperator.unavailable
      }
      func cursor() throws -> Int? { try FleetSync.cursor(key:target,usage:true,details:true) }

      try store([(lidClosed-110,3)],samples:[lidClosed-120],at:lidClosed)
      XCTAssertEqual(try poll(lidClosed,send)["until"] as? Int,lidClosed)
      let offline = lidClosed + 8 * 3600
      XCTAssertThrowsError(try poll(offline,denied))
      let old = try XCTUnwrap(MachineReport.read(FleetHub.file(peer)))
      let live = FleetSummary([old],now:offline)
      XCTAssertEqual(live.stale,1)
      XCTAssertEqual(live.hosts,0)
      XCTAssertEqual(live.tokens,0)
      XCTAssertNil(live.writeBps)
      XCTAssertEqual(try cursor(),lidClosed)

      // Work resumed while the network was down. A record from the final
      // minute before sleep reached the index late. The first index refresh
      // on reconnect is incomplete and cannot advance the saved cursor.
      try store([(lidClosed-25,7),(wake+2,11),(homeAgain-53,13)],
                samples:[wake,wake+60,homeAgain-60],at:homeAgain,partial:true)
      try FleetHub.save(FleetFixtures.report(peer.id,homeAgain,id:target),for:peer)
      let retry = try poll(homeAgain,send)
      XCTAssertEqual(retry["usagePartial"] as? Bool,true)
      XCTAssertEqual(try cursor(),lidClosed)
      XCTAssertEqual(try poll(homeAgain+60,denied)["current"] as? Bool,true)
      try store([],samples:[],at:homeAgain+60)
      // A deliberate retry is allowed even during automatic backoff.
      let first = try FleetSync.run(options,now:homeAgain+60,transport:send)
      XCTAssertEqual(first["from"] as? Int,lidClosed-300)
      XCTAssertEqual(first["hasMore"] as? Bool,true)
      XCTAssertEqual(first["missingMinutes"] as? Int,1439)
      XCTAssertEqual(first["detailCoverage"] as? String,"complete")
      let end = homeAgain+60
      let last = try poll(end,send)
      XCTAssertEqual(last["hasMore"] as? Bool,false)
      XCTAssertEqual(last["points"] as? Int,3)
      XCTAssertEqual(try cursor(),end)
      XCTAssertEqual(try poll(end,denied)["current"] as? Bool,true)

      let items = try FleetTimeline.detailedUsage(key:target,since:lidClosed-120,until:end,now:end)
      XCTAssertEqual(items.map { $0.usage.output },[3,7,11,13])
      XCTAssertTrue(items.allSatisfy { $0.detail?.sessionID != nil && !$0.usage.partial })
      XCTAssertEqual(Set(items.compactMap { $0.detail?.sessionID }).count,1)
      let hosts = try FleetTimeline.hosts(now:end,since:lidClosed-120,until:end+1)
      XCTAssertEqual(hosts.count,1)
      XCTAssertEqual(hosts.first?.state,"fresh")
      XCTAssertEqual(hosts.first?.history.map { $0[0] },[lidClosed-120,lidClosed,wake,wake+60,homeAgain-60,homeAgain])
    }
  }

  func testWakeAfterRetentionResumesAtOldestRemainingPage() throws {
    let now = epoch()/60*60
    let earliest = now - FleetTimeline.retention
    let departed = earliest - 3600
    try FleetFixtures.isolated {
      let target = FleetFixtures.south
      let other = FleetID.make()
      var policy = FleetPolicy(machineID:FleetFixtures.north)
      policy.devices["lab"] = FleetDevice(machineID:target,role:.observer,channel:"control",
                                          revision:FleetID.make(),tags:[],revoked:false,sync:.usage)
      try policy.save()
      func ingest(_ start:Int, _ end:Int, _ time:Int, partial:Bool = false, elsewhere:Bool = false) throws {
        let host = elsewhere ? other : target
        let request = FleetRequest(kind:.sync,id:FleetID.make(),actor:FleetFixtures.north,
                                   target:host,at:time,since:start,until:end,usage:true)
        let page = FleetSync.Page(from:start,until:end,points:[],usage:[],partial:partial)
        let report = FleetFixtures.report(elsewhere ? "desk":"lab",time,id:host)
        try FleetSync.ingest(page,request:request,report:report,now:time)
      }
      func cursor() throws -> Int? { try FleetSync.cursor(key:target,usage:true) }
      try ingest(departed-60,departed,departed)
      XCTAssertEqual(try cursor(),departed)
      try ingest(now-60,now,now,elsewhere:true)
      XCTAssertEqual(try cursor(),0)
      try ingest(earliest,earliest+86_400,now,partial:true)
      XCTAssertEqual(try cursor(),earliest)
      try ingest(earliest,earliest+86_400,now)
      XCTAssertEqual(try cursor(),earliest+86_400)
      // A new manual interval cannot jump over a gap in a valid cursor.
      try ingest(now-60,now,now)
      XCTAssertEqual(try cursor(),earliest+86_400)
      let hosts = try FleetTimeline.hosts(now:now,since:earliest,until:now+1)
      XCTAssertEqual(hosts.first { $0.machineID == target }?.timestamp,now)
      XCTAssertEqual(hosts.first { $0.machineID == target }?.state,"stale")
      // Expiration must release abandoned markers after local revocation.
      policy.devices["lab"]?.revoked = true
      try policy.save()
      let future = now + FleetTimeline.retention + 60
      try ingest(future-60,future,future,elsewhere:true)
      XCTAssertNil(try cursor())
    }
  }

  func testDifferentHostCoverageAndUnfinishedMinutesStaySeparate() throws {
    let start = 1_798_761_600
    let end = start + 190
    let args = ["--fleet","--metric","write-bps","--since",String(start+15),"--until",String(end),
                "--labels","--compare","--heatmap","--timezone","UTC"]
    let report = AnalyticsReport(try AnalyticsQuery(args,now:end))
    let complete = FleetTimeline.Host(id:"one",machineID:nil,history:[
      [start+30,0,1,10,0], [start+91,0,1,0,0], [start+179,0,1,20,0]],state:"fresh")
    let sparse = FleetTimeline.Host(id:"two",machineID:nil,history:[
      [start+131,0,1,5,0], [start+181,0,1,-1,0]],state:"stale")
    let missing = FleetTimeline.Host(id:"three",machineID:nil)
    let blocked = FleetTimeline.Host(id:"four",machineID:nil,state:"revoked")
    try report.readFleet(now:end,hosts:{ _,_,_ in [complete,sparse,missing,blocked] })
    // Each of three eligible hosts has two complete minutes, and only
    // two of the six possible edge fragments have recorded samples.
    let page = report.result()
    let coverage = try XCTUnwrap(page["coverage"] as? [String:Any])
    XCTAssertEqual(coverage["resources"] as? [String:Int],
                   ["selectedHostMinutes":8,"sampledHostMinutes":5,"measuredHostMinutes":4,
                    "unknownHostMinutes":1,"missingHostMinutes":3])
    let rows = try XCTUnwrap(page["rows"] as? [[String:Any]])
    func host(_ label:String) throws -> [String:Any] {
      try XCTUnwrap(rows.first { $0["key"] as? String == label })
    }
    XCTAssertEqual(try host("one")["state"] as? String,"observed")
    XCTAssertEqual(try host("one")["missingHostMinutes"] as? Int,0)
    XCTAssertEqual(try host("two")["state"] as? String,"partial")
    XCTAssertEqual(try host("two")["missingHostMinutes"] as? Int,1)
    XCTAssertEqual(try host("two")["unknownHostMinutes"] as? Int,1)
    XCTAssertEqual(try host("three")["state"] as? String,"empty")
    XCTAssertEqual(try host("three")["missingHostMinutes"] as? Int,2)
    XCTAssertEqual(try host("four")["missingHostMinutes"] as? Int,0)
    let total = try XCTUnwrap(page["overall"] as? [String:Any])
    XCTAssertTrue(total["delta"] is NSNull)
    let prior = try XCTUnwrap(total["previous"] as? [String:Any])
    XCTAssertEqual(prior["missingHostMinutes"] as? Int,6)
    XCTAssertTrue(AnalyticsExport.csv(page).contains("previous.missingHostMinutes"))
  }

  func testResourceCoverageFollowsRepeatedLocalHoursAndFilters() throws {
    let first = try XCTUnwrap(parseTime("2026-11-01T05:30:00Z"))
    let end = first+86_400
    let args = ["--fleet","--metric","write-bps","--since","2026-11-01","--until","2026-11-02",
                "--by","hour","--weekday","7","--hour","1","--heatmap","--timezone","America/New_York"]
    let report = AnalyticsReport(try AnalyticsQuery(args,now:end))
    let host = FleetTimeline.Host(id:"west",machineID:nil,history:[
      [first-3600,0,1,999,0], [first,0,1,0,0], [first+3600,0,1,100,0]],state:"fresh")
    try report.readFleet(now:end,hosts:{ _,_,_ in [host] })
    let page = report.result()
    let total = try XCTUnwrap(page["overall"] as? [String:Any])
    XCTAssertEqual(total["value"] as? Double,50)
    XCTAssertEqual(total["missingHostMinutes"] as? Int,118)
    let rows = try XCTUnwrap(page["rows"] as? [[String:Any]])
    XCTAssertEqual(rows.compactMap { $0["missingHostMinutes"] as? Int },[59,59])
    let cells = try XCTUnwrap(page["heatmap"] as? [[String:Any]])
    XCTAssertEqual(cells.compactMap { $0["missingHostMinutes"] as? Int },[118])
  }

  func testPriorOnlyComparisonKeepsCurrentGapAndSparseHeatmap() throws {
    let start = try XCTUnwrap(parseTime("2026-12-03T08:00:00Z"))
    let prior = start-7*86_400, span = 3*3600
    let args = ["--fleet","--metric","cpu-pct","--since",String(start),"--until",String(start+span),
                "--compare-since",String(prior),"--compare-until",String(prior+span),
                "--by","hour","--heatmap","--timezone","UTC"]
    let report = AnalyticsReport(try AnalyticsQuery(args,now:start+span))
    let host = FleetTimeline.Host(id:"away",machineID:nil,history:[[prior,0,1,0,0]],state:"stale")
    try report.readFleet(now:start+span,hosts:{ _,_,_ in [host] })
    let page = report.result()
    for key in ["rows","heatmap"] {
      let items = try XCTUnwrap(page[key] as? [[String:Any]])
      XCTAssertEqual(items.count,1)
      let row = try XCTUnwrap(items.first)
      XCTAssertEqual(row["state"] as? String,"empty")
      XCTAssertEqual(row["missingHostMinutes"] as? Int,60)
      let before = try XCTUnwrap(row["previous"] as? [String:Any])
      XCTAssertEqual(before["missingHostMinutes"] as? Int,59)
    }
  }
}
