import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

final class AgentPolicyTests: IndexFixture {
  func testRollingAttentionAndRecentAtMidnight() throws {
    try isolated { _ in
      let clock = midnight(now) + 30
      let h = History()
      h.tick(clock)
      for offset in [0,120,121,899,900,901,1800] {
        h.record("r\(offset)",0,"model","CX-\(offset)",clock-offset,
                 Counts(fresh:10,telemetry:["finish-code":5]))
      }
      // A confirmed long job can still need review without a new event.
      h.claudeBusy("CC-busy",clock-3600,pid:300)
      h.record("local",5,"model","P01-inference",clock,Counts(fresh:12,telemetry:["finish-code":5]))
      for fast in [false,true] {
        let snapshot = h.snapshot(activityOnly:fast)
        XCTAssertEqual(Set(snapshot.meter.recent.map(\.id)),["CX-0","CX-120","CC-busy"])
        XCTAssertEqual(Set((snapshot.meter.quietReview ?? []).map(\.id)),["CX-121","CX-899"])
        XCTAssertEqual(snapshot.meter.totalToday,22)
        XCTAssertEqual(snapshot.activity["CX-900"]?.current.requests,0)
        XCTAssertEqual(snapshot.activity["CX-900"]?.previous.requests,1)
        XCTAssertNil(snapshot.activity["CX-1800"])
        for agent in snapshot.agents {
          for view in ["recent","running","attention","all"] {
            let visible = desktopAgentVisible(desktopAgentScope(view),Int64(clock),Int64(agent.last),
              agent.running ? 1 : 0,agent.review?.flagged == true ? 1 : 0,0,agent.provider == 5 ? 1 : 0,
              agent.counts.total > 0 ? 1 : 0)
            XCTAssertEqual(visible == 1,agent.visible(view,now:clock),"\(view) \(agent.id)")
          }
        }
        try JSONEncoder().encode(snapshot.meter).write(to:cache)
        let args = ["agents","--view","attention","--json","--compact"]
        let result = try EngineRouter.query(args,now:clock+35)
        let rows = try XCTUnwrap(result["sessions"] as? [ObjectMap])
        XCTAssertEqual(rows.count,5)
        XCTAssertEqual(rows.compactMap { $0["state"] as? String }.sorted(),["busy","quiet","quiet","recent","recent"])
      }
      h.tick(clock+1)
      let next = h.snapshot().meter
      XCTAssertEqual(Set(next.recent.map(\.id)),["CX-0","CC-busy"])
      XCTAssertEqual(Set((next.quietReview ?? []).map(\.id)),["CX-120","CX-121"])
    }
  }

  func testVerifiedWaitOverridesRecentUsageAndSearchFieldsAgree() throws {
    try isolated { _ in
      let h = History()
      h.tick(now)
      h.record("row",1,"Éclair","CC-job",now,Counts(fresh:9,telemetry:["finish-code":5]))
      h.child("CC-job","alias",now,"mini")
      var view = h.snapshot()
      var job = try XCTUnwrap(view.agents.first)
      job.signal = "Waiting for permission"
      job.processID = 412
      job.jobs = [TerminalJob(id:"compiling",pid:723,start:now-2,tools:["Wrapper"])]
      view.applyWaiting([job])
      XCTAssertTrue(view.meter.recent.isEmpty)
      XCTAssertTrue(view.meter.quietReview?.isEmpty == true)
      let displayed = try XCTUnwrap(view.agents.first)
      XCTAssertEqual(displayed.activityState(now:now),"waiting")
      XCTAssertTrue(displayed.matches("permission"))
      XCTAssertTrue(displayed.matches("723"))
      XCTAssertFalse(displayed.visible("recent",now:now))
      XCTAssertFalse(displayed.visible("attention",now:now))
      XCTAssertTrue(displayed.visible("waiting",now:now))
      XCTAssertEqual(view.meter.totalToday,9)
      try JSONEncoder().encode(view.meter).write(to:cache)
      let row:ObjectMap = ["name":"Orchard","pid":412,"lastModel":"Éclair","sourceKey":"CC",
        "signal":"Waiting for permission","reviewSummary":"1 failed","children":["alias"],
        "childModels":["alias":"mini"],"jobs":[["id":"compiling","pid":723,"tools":["Wrapper"]] as ObjectMap]]
      let bytes = [UInt8](try JSONSerialization.data(withJSONObject:row))
      for text in ["   ","cc","  ÉCLAIR ", "claude", "412", "723", "orchard","alias","mini", "compiling",
                   "wrapper","permission","failed","absent"] {
        let matched = text != "absent"
        XCTAssertEqual(job.matches(text,title:"Orchard"),matched,text)
        XCTAssertEqual(desktopAgentMatches("Claude Code · shortened",text,bytes,Int64(bytes.count)) == 1,matched,text)
        if text != "orchard" {
          let reply = try EngineRouter.query(["agents","--json","--compact","--filter",text,"--view","waiting"],now:now)
          XCTAssertEqual(reply["matches"] as? Int,matched ? 1 : 0)
          XCTAssertEqual(reply["busy"] as? Int,0)
          XCTAssertEqual(reply["recentOnly"] as? Int,0)
        }
      }
    }
  }

  func testTokenCoverageForMissingAndMeasuredZeros() throws {
    try isolated { _ in
      let h = History()
      h.tick(now)
      h.record("missing",0,"m","CX-one",now,Counts(fresh:10))
      h.record("zero",1,"m","CC-two",now,Counts(fresh:10,telemetry:["cache-observed":1]))
      try JSONEncoder().encode(h.snapshot().meter).write(to:cache)
      let result = try EngineRouter.query(["tokens","--json"],now:now)
      let rows = try XCTUnwrap(result["rows"] as? [ObjectMap])
      let missing = try XCTUnwrap(rows.first { $0["key"] as? String == "CX" })
      let zero = try XCTUnwrap(rows.first { $0["key"] as? String == "CC" })
      XCTAssertEqual(missing["cached"] as? Int,0)
      XCTAssertEqual(missing["cacheKnown"] as? Int,0)
      XCTAssertTrue(missing["cachePct"] is NSNull)
      XCTAssertEqual(zero["cacheKnown"] as? Int,1)
      XCTAssertEqual(zero["cachePct"] as? Double,0)
      let all = try XCTUnwrap(result["today"] as? ObjectMap)
      XCTAssertEqual(all["records"] as? Int,2)
      XCTAssertEqual(all["cacheKnown"] as? Int,1)
      let text = try XCTUnwrap(EngineRouter.query(["tokens"],now:now)["text"] as? String)
      XCTAssertTrue(text.contains("CX input:10 cached:?"))
      XCTAssertTrue(text.contains("CC input:10 cached:0 "))
      XCTAssertTrue(text.contains("ALL input:20 cached:0*"))
    }
  }

  func testWaitBeforeFirstUsageAppearsOnceAndNeverIncreasesActivity() throws {
    try isolated { _ in
      let h = History()
      h.tick(now)
      let first = Agent(signal:"Waiting",processID:419,id:"CC-new",provider:1,model:"Claude",last:now-1900)
      let latest = Agent(signal:"Waiting for permission",processID:419,id:"CC-new",provider:1,model:"Claude",last:now)
      var view = h.snapshot(activityOnly:true)
      view.applyWaiting([latest,first])
      XCTAssertEqual(view.meter.waiting?.count,1)
      XCTAssertEqual(view.agents.count,1)
      let agent = try XCTUnwrap(view.agents.first)
      XCTAssertTrue(agent.visible("waiting",now:now))
      XCTAssertTrue(agent.matches("permission"))
      XCTAssertFalse(agent.visible("recent",now:now))
      XCTAssertEqual(view.meter.totalToday,0)
      XCTAssertEqual(view.meter.estimatedAgents,0)

      let process:ObjectMap = ["name":"claude","provider":"Claude","pid":419,"born":"1000"]
      let signal:ObjectMap = ["key":"CC","session":"new","pid":419,"at":now,
                              "verified":true,"status":"waiting_for_permission"]
      let projected = try DesktopSession().project(["now":now,"from":midnight(now),"until":now+1,
        "live":true,"unlimited":true,"cores":2,"signals":[signal],"impact":["processes":[process]]],
        owner:nil,visitor:{ _,_ in })
      XCTAssertTrue((projected["active"] as? [ObjectMap])?.isEmpty == true)
      XCTAssertEqual(projected["activityTotals"] as? [String:Int],
                     ["busy":0,"recentOnly":0,"recentSubagents":0,"terminalJobs":0])
      let waits = try XCTUnwrap(projected["waiting"] as? [ObjectMap])
      XCTAssertEqual(waits.count,1)
      XCTAssertEqual(waits.first?["waiting"] as? Bool,true)
      XCTAssertEqual(waits.first?["id"] as? String,"new")
    }
  }

  func testDashboardSlotsUseQueryRulesIncludingMissingAndMeasuredZero() throws {
    var values = Report.Values()
    values.add(Counts(fresh:9,output:4,write:0,telemetry:["cache-observed":1,"ttft-ms":0,
      "eval-ms":100,"reported-tps":23_500,"finish-code":1]))
    values.add(Counts(fresh:3,output:1,telemetry:["ttft-ms":5]))
    values.cost = APICost(input:0.0000125,priced:1,records:2)
    var bucket = AMBucketV1()
    bucket.fresh = 12
    bucket.output = 5
    bucket.writesKnown = 1
    bucket.records = 2
    bucket.peak = 13
    bucket.inputUSD = values.cost.input
    bucket.priced = 1
    for (index,key) in DashboardMetric.keys.enumerated() {
      let measured = desktopBucketMetric(&bucket,Int32(index),1,Int64(values.sums[key] ?? 0),
        Int64(values.samples[key] ?? 0),Int64(values.sums[key+"-duration"] ?? 0))
      XCTAssertEqual(measured,Int64(values.value(key) ?? -1),key)
    }
    XCTAssertEqual(desktopBucketMetric(&bucket,2,0,0,0,0),-1)
    XCTAssertEqual(desktopBucketMetric(&bucket,2,1,0,0,0),0)
    XCTAssertEqual(desktopBucketMetric(&bucket,2,3,0,0,0),-1)
    XCTAssertEqual(desktopBucketMetric(&bucket,11,1,0,0,0),3)
    XCTAssertEqual(desktopBucketMetric(&bucket,22,1,42,1,0),-1)
    bucket.cached = Int64.max
    XCTAssertEqual(desktopBucketMetric(&bucket,0,1,0,0,0),-1)
    values.add(Counts(fresh:1,cached:4,telemetry:["cache-observed":0]))
    XCTAssertEqual(values.value("cache-reads"),0)
  }

  func testDesktopCacheRateUsesTheCurrentRollingWindowOnly() throws {
    try isolated { _ in
      let clock = midnight(now) + 120
      let db = try Archive(write:true)
      let facts = [
        ("past",Fact(time:clock-900,source:0,model:"m",session:"CX-one",counts:Counts(cached:900))),
        ("missing",Fact(time:clock-899,source:0,model:"m",session:"CX-one",counts:Counts(fresh:200))),
        ("zero",Fact(time:clock,source:0,model:"m",session:"CX-one",counts:Counts(fresh:100,telemetry:["cache-observed":1]))),
        ("unknown",Fact(time:clock,source:1,model:"m",session:"CC-two",counts:Counts(fresh:100)))]
      try db.save(facts,changes:[:],samples:[])
      let result = try DesktopSession().project(["now":clock,"from":midnight(clock),"until":clock+1,
        "cores":8,"live":true,"unlimited":true],owner:nil,visitor:{ _,_ in })
      let rows = try XCTUnwrap(result["active"] as? [ObjectMap])
      let measured = try XCTUnwrap(rows.first { $0["sourceKey"] as? String == "CX" })
      XCTAssertEqual(measured["last15mRecords"] as? Int,2)
      XCTAssertEqual(measured["last15mCachePct"] as? Double,0)
      XCTAssertEqual(measured["last15mCacheKnown"] as? Int,1)
      XCTAssertEqual(measured["last15mCachePartial"] as? Bool,true)
      let unknown = try XCTUnwrap(rows.first { $0["sourceKey"] as? String == "CC" })
      XCTAssertTrue(unknown["last15mCachePct"] is NSNull)
      XCTAssertEqual(unknown["last15mCacheKnown"] as? Int,0)
      XCTAssertEqual(unknown["last15mCachePartial"] as? Bool,false)
    }
  }
}
