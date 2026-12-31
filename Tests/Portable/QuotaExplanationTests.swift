import Foundation
import XCTest
@testable import AgentMeterEngine

final class QuotaExplanationTests:XCTestCase {
  let now = 1_800_000_000

  private func isolated(_ body:() throws -> Void) throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:root) }
    let context = EngineContext(home:root,support:root.appendingPathComponent("data"),
                                sources:Source.defaults,quotasOnly:true)
    try EngineContext.$active.withValue(context) {
      try ensureSupport()
      try StorageDevices.$offline.withValue(true) { try body() }
    }
  }

  private func sample(_ pct:Double,_ age:Int = 0,_ minutes:Int = 300,reset:Int = 9000) -> Sample {
    Sample(provider:0,minutes:minutes,used:pct,reset:now+reset,time:now-age,profileKey:"CX")
  }

  private func window(_ start:Double,_ used:Double,_ minutes:Int,age:Int = 0,reset:Int = 9000) throws -> ObjectMap {
    let first = sample(start,age+1800,minutes,reset:reset), last = sample(used,age,minutes,reset:reset)
    let pace = try XCTUnwrap(QuotaPace.estimate([first],through:last,at:now))
    return ["minutes":minutes,"usedPct":used,"reset":last.reset,"observed":last.time,
            "state":"fresh","pace":pace.json,"validUntil":last.quotaDeadline as Any]
  }

  func testProjectedGapIsFixedAtObservationAndOmittedAtATie() throws {
    try isolated {
      for (reset,expected) in [(3000,1200),(1801,1),(1800,0),(1799,0)] {
        // Thirty points left at 60 points/hour means depletion in 1,800s.
        let row = try window(40,70,300,reset:reset)
        let plan = try XCTUnwrap(QuotaGuidance.plan([row],at:now))
        let later = try XCTUnwrap(QuotaGuidance.current(plan,at:now+60))
        let measured = try XCTUnwrap(QuotaPace.checked(try XCTUnwrap(row["pace"] as? ObjectMap),window:row,at:now))
        let display = try XCTUnwrap(measured.display(at:now+60))
        for result in [plan,later,display] {
          if expected == 0 {
            XCTAssertNil(result["secondsBeforeReset"])
          } else {
            XCTAssertEqual(result["secondsBeforeReset"] as? Int,expected)
            XCTAssertTrue((result["detail"] as? String)?.contains(duration(expected)+" before") == true)
          }
        }
        XCTAssertEqual(plan["state"] as? String,expected > 0 ? "projected":"reset-first")
        XCTAssertNil(QuotaGuidance.current(plan,at:now+min(reset,1800)))
        var altered = plan
        altered["secondsBeforeReset"] = Int.max
        let recomputed = try XCTUnwrap(QuotaGuidance.current(altered,at:now+61))
        XCTAssertEqual(recomputed["secondsBeforeReset"] as? Int,expected == 0 ? nil:expected)
      }
      for row in [try window(30,30,300),try window(30,30.1,300),try window(90,100,300)] {
        XCTAssertNil(QuotaGuidance.plan([row],at:now)?["secondsBeforeReset"])
      }
    }
  }

  func testFirstConstraintUsesAbsoluteObservationTimeAndResetsIndependently() throws {
    try isolated {
      let short = try window(30,50,300)
      let week = try window(40,60,10080,age:50,reset:86400)
      let first = try XCTUnwrap(QuotaGuidance.plan([short,week],at:now))
      XCTAssertEqual(first["minutes"] as? Int,10080)
      XCTAssertEqual(first["remainingSeconds"] as? Int,3600)
      XCTAssertEqual(first["secondsBeforeReset"] as? Int,86400+50-3600)
      XCTAssertEqual(first["asOf"] as? Int,now-50)
      XCTAssertEqual(first["validUntil"] as? Int,now+1750)
      XCTAssertEqual(first["coverage"] as? String,"full")
      XCTAssertEqual(first["title"] as? String,"About 59m left · 7d limit")
      let refreshed = try XCTUnwrap(QuotaGuidance.current(first,at:now+60))
      XCTAssertEqual(refreshed["title"] as? String,"About 58m left · 7d limit")
      XCTAssertNil(QuotaGuidance.current(first,at:now+1750))
      let fastReset = try window(30,50,300,reset:600)
      let answer = try XCTUnwrap(QuotaGuidance.plan([week,fastReset],at:now))
      XCTAssertEqual(answer["minutes"] as? Int,10080)
      XCTAssertEqual(answer["secondsBeforeReset"] as? Int,86400+50-3600)
      XCTAssertEqual(answer["otherResetsFirst"] as? Bool,true)
      XCTAssertEqual(answer["validUntil"] as? Int,now+600)
      let used = try window(90,100,10080,reset:86400)
      let empty = try XCTUnwrap(QuotaGuidance.plan([short,used],at:now))
      XCTAssertEqual(empty["title"] as? String,"7d allowance used")
      XCTAssertEqual(empty["state"] as? String,"exhausted")
      XCTAssertNil(empty["remainingSeconds"])
      let both = try XCTUnwrap(QuotaGuidance.plan([try window(99,100,300),used],at:now))
      XCTAssertEqual(both["bothExhausted"] as? Bool,true)
      XCTAssertEqual(both["reset"] as? Int,now+86400)
      let h = History()
      h.tick(now)
      for value in [sample(30,1800),sample(50),sample(90,1800,10080),sample(100,0,10080)] { h.observe(value) }
      let meter = h.snapshot().meter
      XCTAssertEqual(meter.planGuidance(0,at:now)?["state"] as? String,"exhausted")
      XCTAssertEqual(meter.pace(0,300,at:now)?.sustainablePointsPerHour,20)
      XCTAssertEqual(meter.pace(0,300,at:now)?.budget,"20 points/h to reach reset")
      XCTAssertTrue(meter.pace(0,10080,at:now)?.canExplain == true)
      XCTAssertNil(meter.planGuidance(0,at:now+91))
      let rows = QuotaBridge.windows(meter.limits,now:now,history:h)
      let bridge = try XCTUnwrap(rows["0/300"] as? ObjectMap)
      XCTAssertEqual((bridge["planGuidance"] as? ObjectMap)?["title"] as? String,"7d allowance used")
      XCTAssertEqual((bridge["paceDisplay"] as? ObjectMap)?["sustainablePointsPerHour"] as? Double,20)
    }
  }

  func testMissingConflictUncappedAndControllerExpiry() throws {
    try isolated {
      var week = try window(30,31,10080,reset:3600)
      let missing = try XCTUnwrap(QuotaGuidance.plan([week],at:now))
      XCTAssertEqual(missing["coverage"] as? String,"partial")
      XCTAssertTrue((missing["detail"] as? String)?.contains("5h balance unknown") == true)
      XCTAssertNil(missing["remainingSeconds"])
      week["paceValidUntil"] = now+30
      let noShort:ObjectMap = ["minutes":300,"state":"uncapped","observed":now]
      let single = try XCTUnwrap(QuotaGuidance.plan([noShort,week],at:now))
      XCTAssertEqual(single["coverage"] as? String,"full")
      XCTAssertEqual(single["state"] as? String,"reset-first")
      XCTAssertEqual(single["weeklyOnly"] as? Bool,true)
      XCTAssertEqual(single["validUntil"] as? Int,now+30)
      XCTAssertNil(QuotaGuidance.current(single,at:now+30))
      XCTAssertNil(QuotaGuidance.plan([noShort,week],at:now+30))
      XCTAssertNil(QuotaGuidance.plan([week,week],at:now))
      var short = try window(10,50,300)
      short["account"] = "CX"
      week["account"] = "CC"
      XCTAssertNil(QuotaGuidance.plan([short,week],at:now))
      week["account"] = "CX"
      week["paceIssue"] = "multiple-accounts"
      XCTAssertNil(QuotaGuidance.plan([short,week],at:now))
      week["paceIssue"] = nil
      week["state"] = "conflict"
      XCTAssertNil(QuotaGuidance.plan([short,week],at:now))
      week["state"] = "stale"
      let only = try XCTUnwrap(QuotaGuidance.plan([short,week],at:now))
      XCTAssertEqual(only["minutes"] as? Int,300)
      XCTAssertEqual(only["coverage"] as? String,"partial")
    }
  }

  private func audit(_ account:String = "CX",window:String = "5h",at time:Int? = nil) throws -> ObjectMap {
    let result = try QuotaCommand.run(["--explain","--latest","--account",account,"--window",window,"--json"],now:time ?? now)
    XCTAssertNil(result["plans"])
    return try XCTUnwrap((result["windows"] as? [ObjectMap])?.first)
  }

  func testNoMatchesUnavailableHistoryAndThinEvidenceStayDistinct() throws {
    try isolated {
      let history = History()
      history.tick(now)
      history.observe(sample(10.1,1800))
      history.observe(sample(10.2))
      history.observe(sample(12,0,10080))
      let meter = history.snapshot().meter
      try JSONEncoder().encode(meter).write(to:cache)
      let short = try audit()
      let unavailable = try XCTUnwrap(short["explanation"] as? ObjectMap)
      XCTAssertEqual(unavailable["state"] as? String,"unavailable")
      XCTAssertNil(unavailable["totals"])
      XCTAssertEqual(unavailable["changePoints"] as? Double ?? 0,0.1,accuracy:1e-9)
      let week = try audit(window:"7d")
      XCTAssertEqual((week["explanation"] as? ObjectMap)?["state"] as? String,"insufficient")
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
      let db = try Archive(write:true)
      try db.save([],changes:[:],samples:[],index:IndexResult(now:now,unreadable:1))
      let result = try audit()
      let empty = try XCTUnwrap(result["explanation"] as? ObjectMap)
      XCTAssertEqual(empty["state"] as? String,"unexplained")
      XCTAssertEqual(empty["partial"] as? Bool,true)
      XCTAssertEqual((empty["totals"] as? ObjectMap)?["responses"] as? Int,0)
      let pace = try XCTUnwrap(meter.pace(0,300,at:now))
      XCTAssertTrue(pace.canExplain)
      let display = try XCTUnwrap(QuotaExplanation.display(for:0,pace:pace,at:now))
      XCTAssertTrue((display["detail"] as? String)?.contains("Unexplained") == true)
      XCTAssertNil(QuotaExplanation.display(for:0,pace:pace,at:now+1800))
      XCTAssertNil(try audit(at:now+1800)["explanation"])
      let idle = try window(30,30,300)
      var flat = empty
      flat["changePoints"] = 0
      flat["state"] = "empty"
      XCTAssertNotNil(QuotaExplanation.checked(flat,window:idle,at:now))
      XCTAssertThrowsError(try QuotaCommand.run(["--explain","--explain"],now:now))
    }
  }

  func testDayEvidenceStartsNearMidnightAndStopsAtCorrections() throws {
    try isolated {
      let day = midnight(now), end = day+8*3600
      func week(_ offset:Int,_ pct:Double) -> Sample {
        Sample(provider:0,minutes:10080,used:pct,reset:end+86400,time:day+offset,profileKey:"CX")
      }
      let samples = [week(120,20),week(14400,25),week(25200,30),week(27000,35),week(28800,40)]
      let db = try Archive(write:true)
      try db.save([],changes:[:],samples:[],quotas:samples,index:IndexResult(now:end))
      let row = try audit(window:"7d",at:end)
      let explanation = try XCTUnwrap(row["explanation"] as? ObjectMap)
      let earlier = try XCTUnwrap(explanation["day"] as? ObjectMap)
      XCTAssertEqual(earlier["midnight"] as? Int,day)
      XCTAssertEqual(earlier["from"] as? Int,day+120)
      XCTAssertEqual(earlier["changePoints"] as? Double,20)
      XCTAssertEqual(explanation["changePoints"] as? Double,10)
      XCTAssertEqual(explanation["from"] as? Int,day+25200)
      XCTAssertNotNil(QuotaExplanation.checked(explanation,window:row,at:end))
      var bad = explanation
      var invalid = earlier
      invalid["midnight"] = Int.max
      bad["day"] = invalid
      XCTAssertNil(QuotaExplanation.checked(bad,window:row,at:end))
      invalid = earlier
      invalid["note"] = "private"
      bad["day"] = invalid
      XCTAssertNil(QuotaExplanation.checked(bad,window:row,at:end))
      let latest = try XCTUnwrap(samples.last)
      let pace = try XCTUnwrap(QuotaPace.estimate(samples,through:latest,at:end))
      var changed = samples
      changed[1].used = 60
      XCTAssertNil(pace.dayChange(changed,through:latest,at:end))
      changed = samples
      changed[0].time = day+901
      XCTAssertNil(pace.dayChange(changed,through:latest,at:end))
      changed = samples
      changed[1].reset += 1
      XCTAssertNil(pace.dayChange(changed,through:latest,at:end))
    }
  }

  func testReadLimitKeepsPartialCountsAndRejectsCorruptTokens() throws {
    try isolated {
      let db = try Archive(write:true)
      try db.save([],changes:[:],samples:[],quotas:[sample(30,1800),sample(50)],index:IndexResult(now:now))
      let source = try XCTUnwrap(db.profileID(0))
      try db.run("""
        WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<=\(QuotaExplanation.limit))
        INSERT INTO events(src,eid,t,model,session,fresh,cached,output)
          SELECT \(source),'private-'||i,\(now),'hidden','private',1,0,0 FROM n
        """)
      let limited = try XCTUnwrap(try audit()["explanation"] as? ObjectMap)
      XCTAssertEqual(limited["partial"] as? Bool,true)
      XCTAssertEqual(limited["truncated"] as? Bool,true)
      XCTAssertEqual((limited["totals"] as? ObjectMap)?["responses"] as? Int,QuotaExplanation.limit)
      try db.run("UPDATE events SET fresh=9223372036854775807 WHERE src=\(source)")
      let invalid = try XCTUnwrap(try audit()["explanation"] as? ObjectMap)
      XCTAssertEqual(invalid["state"] as? String,"unavailable")
      XCTAssertNil(invalid["totals"])
    }
  }

  func testExplainOpenClosedIntervalAndAnonymousDisjointGroups() throws {
    try isolated {
      let db = try Archive(write:true)
      func event(_ id:String,_ at:Int,_ counts:Counts,model:String = "private-model",source:Int = 0) -> (String,Fact) {
        ("private-"+id,Fact(time:at,source:source,model:model,session:keys[source]+"-private-session",counts:counts))
      }
      let events = [
        event("earlier",now-1801,Counts(fresh:9000)),
        event("boundary",now-1800,Counts(fresh:9000)),
        event("parent",now-1700,Counts(fresh:10,cached:100,output:4)),
        event("child",now-900,Counts(fresh:32,output:5,telemetry:["cache-observed":1])),
        event("child",now-800,Counts(fresh:9999)),
        event("outside",now-100,Counts(fresh:8000),source:1),
        event("latest",now,Counts(fresh:1,output:9),model:"/private-path"),
        event("later",now+1,Counts(fresh:9000))
      ]
      let samples = [sample(30,1800),sample(40,900),sample(50),
                     sample(20,1800,10080),sample(21,900,10080),sample(22,0,10080)]
      try db.save(events,changes:[:],samples:[],names:["CX-private-session":"private-title"],
                  helperLinks:[(0,"private-child","CX-private-session","private-helper")],
                  quotas:samples,index:IndexResult(now:now))
      let generation = try db.generation()
      let ordinary = try QuotaCommand.run(["--account","CX","--json"],now:now)
      XCTAssertNil((ordinary["windows"] as? [ObjectMap])?.first?["explanation"])
      XCTAssertEqual((ordinary["plans"] as? [ObjectMap])?.first?["minutes"] as? Int,300)
      let result = try QuotaCommand.run(["--explain","--account","CX","--json"],now:now)
      let rows = try XCTUnwrap(result["windows"] as? [ObjectMap])
      XCTAssertEqual(rows.count,2)
      XCTAssertFalse(QuotaCommand.table(result).contains("private-"))
      XCTAssertFalse(String(decoding:try JSONSerialization.data(withJSONObject:result),as:UTF8.self).contains("private-"))
      for row in rows {
        let raw = try XCTUnwrap(row["explanation"] as? ObjectMap)
        XCTAssertEqual(raw["from"] as? Int,now-1800)
        XCTAssertEqual(raw["asOf"] as? Int,now)
        XCTAssertEqual(raw["state"] as? String,"observed")
        XCTAssertEqual(raw["changePoints"] as? Double,row["minutes"] as? Int == 300 ? 20 : 2)
        XCTAssertEqual(raw["partial"] as? Bool,false)
        let totals = try XCTUnwrap(raw["totals"] as? ObjectMap)
        XCTAssertEqual(totals["responses"] as? Int,3)
        XCTAssertEqual(totals["input"] as? Int,43)
        XCTAssertEqual(totals["cached"] as? Int,100)
        XCTAssertEqual(totals["output"] as? Int,18)
        XCTAssertEqual(totals["total"] as? Int,161)
        XCTAssertEqual(totals["cacheKnown"] as? Int,2)
        let models = try XCTUnwrap(raw["models"] as? [ObjectMap])
        let sessions = try XCTUnwrap(raw["sessions"] as? [ObjectMap])
        XCTAssertEqual(models.count,2)
        XCTAssertEqual(models.first?["total"] as? Int,151)
        XCTAssertEqual(sessions.count,2)
        XCTAssertEqual(sessions.last?["kind"] as? Int,1)
        XCTAssertEqual(sessions.last?["total"] as? Int,37)
        XCTAssertEqual(sessions.compactMap { $0["total"] as? Int }.reduce(0,+),161)
        let display = try XCTUnwrap(row["explanationDisplay"] as? ObjectMap)
        XCTAssertEqual(display["asOf"] as? Int,now)
        XCTAssertTrue((display["detail"] as? String)?.contains("2 of 3 responses") == true)
        XCTAssertTrue((display["detail"] as? String)?.contains("Other clients") == true)
        let serialized = try JSONSerialization.data(withJSONObject:row)
        let roundTrip = try XCTUnwrap(JSONSerialization.jsonObject(with:serialized) as? ObjectMap)
        let evidence = try XCTUnwrap(roundTrip["explanation"] as? ObjectMap)
        XCTAssertNotNil(QuotaExplanation.checked(evidence,window:roundTrip,at:now))
        XCTAssertNil(QuotaExplanation.checked(evidence,window:roundTrip,at:now+1800))
        for (field,replacement) in ["model":"private-model","from":now-1900,"partial":1,"changePoints":30,
              "state":"arbitrary","models":models+[["rank":4]],"sessions":sessions+sessions] as ObjectMap {
          var invalid = evidence
          invalid[field] = replacement
          XCTAssertNil(QuotaExplanation.checked(invalid,window:row,at:now),field)
        }
        for field in ["models","sessions"] {
          var invalid = evidence
          var groups = try XCTUnwrap(evidence[field] as? [ObjectMap])
          groups[0]["id"] = "private"
          invalid[field] = groups
          XCTAssertNil(QuotaExplanation.checked(invalid,window:row,at:now))
        }
        var invalid = raw
        var excessive = totals
        excessive["total"] = Int.max
        invalid["totals"] = excessive
        XCTAssertNil(QuotaExplanation.checked(invalid,window:row,at:now))
      }
      XCTAssertEqual(try db.generation(),generation)
      XCTAssertFalse(fm.fileExists(atPath:cache.path))
      var plan = [String]()
      try db.rows("EXPLAIN QUERY PLAN SELECT model FROM events INDEXED BY profileTime WHERE src=1 AND t>1 AND t<=2 ORDER BY t DESC LIMIT 20001") {
        plan.append(db.string($0,3))
      }
      XCTAssertTrue(plan.contains { $0.contains("SEARCH") && $0.contains("profileTime") })
      XCTAssertFalse(plan.contains { $0.contains("TEMP B-TREE") || $0.contains("SCAN ") })
    }
  }
}
