import Foundation
import XCTest
@testable import AgentMeterEngine

/// Synthetic absolute observations. No account, provider or host is contacted.
final class QuotaDaysTests:XCTestCase {
  private func clock(_ zone:String) throws -> Calendar {
    var calendar = Calendar(identifier:.gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(identifier:zone))
    return calendar
  }
  private func point(_ time:Int,_ used:Double,_ reset:Int,minutes:Int = 300) -> Sample {
    Sample(provider:0,minutes:minutes,used:used,reset:reset,time:time,profileKey:"CX")
  }

  func testDSTAndWeekdayAveragesUseOnlyObservedDatesAndRealElapsedSeconds() throws {
    try FleetFixtures.isolated {
      let calendar = try clock("America/New_York")
      for (month,day,hours) in [(3,8,23),(11,1,25)] {
        let start = try XCTUnwrap(calendar.date(from:DateComponents(year:2026,month:month,day:day)))
        let end = try XCTUnwrap(calendar.date(byAdding:.day,value:1,to:start))
        let now = stamp(end)+1800
        var days = try XCTUnwrap(QuotaDays.Series(minutes:300,through:now,pace:nil,calendar:calendar))
        let i = days.count-2
        XCTAssertEqual(days.starts[i],stamp(start))
        XCTAssertEqual(days.starts[i+1]-days.starts[i],hours*3600)
        // The first pair spans the local clock change. The entire real
        // hour counts once. Another Sunday was flat and one was missing.
        var history = [Sample]()
        for (slot,rise) in [(i-14,0.0),(i,16.0)] {
          let t = days.starts[slot]+5400
          history += [point(t,10,t+7200),point(t+3600,10+rise,t+7200)]
        }
        days.observe(history,through:try XCTUnwrap(history.last),calendar:calendar)
        XCTAssertTrue(days.valid(at:now))
        XCTAssertEqual(days.coveredSeconds[i],3600)
        XCTAssertEqual(days.points[i],16)
        XCTAssertEqual(days.points[i-14],0)
        XCTAssertNil(days.points[i-7])
        let display = try XCTUnwrap(QuotaDays.display(days.wire))
        let rows = try XCTUnwrap(display["dates"] as? [ObjectMap])
        XCTAssertEqual(rows.count,16)
        XCTAssertEqual(rows[1]["coveragePct"] as? Double ?? 0,100/Double(hours),accuracy:1e-9)
        XCTAssertEqual(rows[1]["weekday"] as? Int,7)
        XCTAssertEqual(rows[1]["changePoints"] as? Double,16)
        XCTAssertEqual(rows[1]["from"] as? Int,stamp(start))
        XCTAssertEqual(rows[1]["through"] as? Int,stamp(end)-1)
        XCTAssertEqual(rows[8]["value"] as? String,"Unobserved")
        XCTAssertNil(rows[8]["changePoints"])
        XCTAssertEqual(rows[15]["value"] as? String,"0 pp")
        let weekday = try XCTUnwrap((display["weekdays"] as? [ObjectMap])?.last)
        XCTAssertEqual(weekday["label"] as? String,"Sunday")
        XCTAssertEqual(weekday["value"] as? String,"8 pp / day")
        XCTAssertEqual(weekday["averagePoints"] as? Double,8)
        XCTAssertEqual(weekday["observedDays"] as? Int,2)
        XCTAssertEqual(weekday["days"] as? Int,3)
        let projected = try XCTUnwrap(QuotaDays.project(display,at:now))
        XCTAssertNil(projected["dates"])
        XCTAssertNil(projected["title"])
        XCTAssertLessThan(try JSONSerialization.data(withJSONObject:projected).count,12_288)
        let restored = try XCTUnwrap(QuotaDays.display(projected))
        XCTAssertEqual((restored["dates"] as? [ObjectMap])?[1]["label"] as? String,rows[1]["label"] as? String)
      }
    }
  }

  func testBoundariesNeverAllocateAnUnobservedChange() throws {
    try FleetFixtures.isolated {
      let calendar = try clock("Asia/Kathmandu")
      let t = stamp(calendar.startOfDay(for:dateAt(1_800_000_000)))
      var report = try XCTUnwrap(QuotaDays.Series(minutes:300,through:t+15_000,pace:nil,calendar:calendar))
      var previous = point(t+1200,32,t+9_000)
      previous.feed = "Codex account"
      var correction = point(t+3600,10,t+9_000)
      correction.beginsPaceInterval = true
      let history = [
        point(t-100,0,t+9_000),point(t+100,30,t+9_000), // spans midnight
        previous,point(t+1600,33,t+9_000),             // different source
        point(t+1800,6,t+9_000),correction,            // correction, explicit boundary
        point(t+3601,20,t+12_000),                    // reset
        point(t+7202,50,t+12_000),                    // longer than an hour
        point(t+7502,52,t+12_000)
      ]
      report.observe(history,through:try XCTUnwrap(history.last),calendar:calendar)
      let i = report.count-1
      XCTAssertEqual(report.coveredSeconds[i],300)
      XCTAssertEqual(report.pairs[i],1)
      XCTAssertEqual(report.points[i],2)
      XCTAssertEqual(report.pairs.reduce(0,+),1)
      XCTAssertNotNil(QuotaDays.project(report.wire,at:report.asOf))
      for key in ["bad-clock","negative","oversized","future","extra-samples","fake-reset"] {
        var edited = report
        switch key {
        case "bad-clock": edited.starts[1] = Int.max
        case "negative": edited.points[edited.count-1] = -1
        case "oversized": edited.coveredSeconds[edited.count-1] = 8000
        case "future": edited.lastObservation = edited.asOf+600
        case "extra-samples": edited.pairs.append(0)
        default: edited.reset = edited.asOf+60
        }
        XCTAssertNil(QuotaDays.project(edited.wire,at:report.asOf),key)
      }
    }
  }

  func testExplicitCommandFencesProfilesAndTokenDatesAndKeepsHistoricalRows() throws {
    try FleetFixtures.isolated {
      let now = midnight(1_800_000_000)+12*3600
      let older = midnight(now,-3)+12*3600
      let args = ["--account","CX","--window","5h","--explain"]
      XCTAssertThrowsError(try QuotaCommand.run([],now:now))
      let empty = try XCTUnwrap(QuotaCommand.run(args,now:now)["days"] as? ObjectMap)
      XCTAssertEqual(empty["historical"] as? Bool,true)
      XCTAssertNil(empty["lastObservation"])
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
      let db = try Archive(write:true)
      let other = Sample(provider:1,minutes:300,used:98,reset:now+3600,time:now,profileKey:keys[1])
      let history = [point(older-600,5,older+3600),point(older,16,older+3600),
                     point(now-1800,20,now+3600),point(now,35,now+3600),other]
      try db.save([],changes:[:],samples:[],quotas:history,index:IndexResult(now:now))
      let account = try XCTUnwrap(db.profileID(0)), unrelated = try XCTUnwrap(db.profileID(1))
      for (owner,at,tokens) in [(account,older,31),(account,now,11),(account,now+1,55),(unrelated,now,900)] {
        try db.run("INSERT INTO events(src,eid,t,model,session,fresh,cached,output) VALUES(\(owner),'hidden-\(at)',\(at),'hidden-model','hidden-session',\(tokens),10,1)")
      }
      let report = try QuotaCommand.run(args,now:now)
      let data = try XCTUnwrap(report["days"] as? ObjectMap)
      let dates = try XCTUnwrap(data["dates"] as? [ObjectMap])
      XCTAssertEqual(dates[0]["tokens"] as? Int,22)
      XCTAssertEqual(dates[3]["tokens"] as? Int,42)
      XCTAssertEqual(dates[0]["value"] as? String,"15 pp")
      XCTAssertEqual(dates[3]["value"] as? String,"11 pp")
      XCTAssertNil(dates[1]["tokens"])
      XCTAssertEqual(data["historical"] as? Bool,false)
      XCTAssertEqual(data["asOf"] as? Int,now)
      XCTAssertEqual(data["reset"] as? Int,now+3600)
      XCTAssertFalse(String(decoding:try JSONSerialization.data(withJSONObject:data),as:UTF8.self).contains("hidden-"))
      XCTAssertTrue(QuotaCommand.table(report).contains("Weekday averages"))
      XCTAssertNil(try QuotaCommand.run(["--explain"],now:now)["days"])
      XCTAssertNil(try QuotaCommand.run(["--account","CX"],now:now)["days"])
      let stale = try XCTUnwrap(QuotaCommand.run(args,now:now+4000)["days"] as? ObjectMap)
      XCTAssertEqual(stale["historical"] as? Bool,true)
      XCTAssertNil(stale["validUntil"])
      XCTAssertEqual(stale["lastObservation"] as? Int,now)
      XCTAssertEqual((stale["dates"] as? [ObjectMap])?.first?["value"] as? String,"15 pp")
      let week = try XCTUnwrap(QuotaDays.history(for:0,minutes:10080,at:now))
      XCTAssertEqual(week["historical"] as? Bool,true)
      XCTAssertTrue((week["dates"] as? [ObjectMap])?.allSatisfy { $0["value"] as? String == "Unobserved" } == true)
      XCTAssertNil(QuotaDays.history(for:450,minutes:300,at:now))
    }
  }
}
