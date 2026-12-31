import Foundation
import XCTest
@testable import AgentMeterEngine

final class QuotaPatternTests:XCTestCase {
  let hour = 3600
  private var utc:Calendar {
    var cal = Calendar(identifier:.gregorian)
    cal.timeZone = TimeZone(secondsFromGMT:0)!
    return cal
  }
  private func tuesday(_ calendar:Calendar) -> Int {
    stamp(calendar.date(from:DateComponents(year:2026,month:8,day:18))!)
  }

  private func isolated(_ body:() throws -> Void) throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:root) }
    let context = EngineContext(home:root,support:root.appendingPathComponent("data"),
                                sources:Source.defaults,quotasOnly:true)
    try EngineContext.$active.withValue(context) {
      try ensureSupport()
      try StorageDevices.$offline.withValue(true) { try body() }
    }
  }

  private func sample(_ time:Int,_ used:Double,_ reset:Int,minutes:Int = 10080) -> Sample {
    Sample(provider:0,minutes:minutes,used:used,reset:reset,time:time,profileKey:"CX")
  }

  // Six complete weeks. The final week and all data from the prediction
  // day onward are held out. Tuesday starts each synthetic weekly cycle.
  private func weeks(before now:Int,missing:Bool = false,outlier:Bool = false,
                     off:Bool = true) -> [Sample] {
    var history = [Sample]()
    for week in 0..<6 {
      let start = now - (49-7*week)*86400
      var used = 0.0
      for h in 0..<168 {
        let t = start+h*hour
        if !missing || h >= 24 { history.append(sample(t,used,start+7*86400)) }
        if h < 24 && off {
          if outlier && week == 3 { used += 1 }
        } else { used += 0.5 }
      }
    }
    return history
  }

  private func recent(_ now:Int,deadline:Int = 72*3600,used:Double = 88) throws -> (Sample,QuotaPace) {
    let latest = sample(now,used,now+deadline)
    let prior = sample(now-2*hour,used-1,now+deadline)
    return (latest,try XCTUnwrap(QuotaPace.estimate([prior],through:latest,at:now)))
  }

  func testHeldOutTuesdayOffMovesRunOutCloserToActualThanAUniformRate() throws {
    try isolated {
      let now = tuesday(utc)
      XCTAssertEqual(utc.component(.weekday,from:dateAt(now)),3)
      let (latest,baseline) = try recent(now)
      XCTAssertEqual(baseline.pointsPerHour,0.5)
      XCTAssertEqual(baseline.remainingSeconds,24*hour)
      let history = weeks(before:now)
      let learned = try XCTUnwrap(QuotaPattern.estimate(history,through:latest,pace:baseline,calendar:utc))
      let seconds = try XCTUnwrap(learned.remainingSeconds)
      // Replay both unseen days hour by hour. Tuesday is quiet, then
      // Wednesday consumes the twelve remaining points at 0.5 point/h.
      let unseen = (1...48).map { h in
        sample(now+h*hour,88+Double(max(0,h-24))*0.5,latest.reset)
      }
      let heldOut = try XCTUnwrap(unseen.first { $0.used == 100 }).time-now
      XCTAssertEqual(heldOut,48*hour)
      XCTAssertEqual(QuotaPattern.estimate(history+unseen,through:latest,pace:baseline,calendar:utc),learned)
      XCTAssertLessThan(abs(heldOut-seconds),8*hour)
      XCTAssertGreaterThan(seconds,try XCTUnwrap(baseline.remainingSeconds))
      XCTAssertEqual(learned.matchingDays,6)
      XCTAssertEqual(learned.days,42)
      let continuous = try XCTUnwrap(QuotaPattern.estimate(weeks(before:now,off:false),through:latest,
                                                        pace:baseline,calendar:utc))
      XCTAssertEqual(continuous.remainingSeconds,24*hour)
      XCTAssertNil(QuotaPattern.estimate(weeks(before:now,missing:true),through:latest,pace:baseline,calendar:utc))
      let irregular = try XCTUnwrap(QuotaPattern.estimate(weeks(before:now,outlier:true),through:latest,
                                                        pace:baseline,calendar:utc))
      XCTAssertGreaterThan(try XCTUnwrap(irregular.remainingSeconds),35*hour)
      let aliases = Array(history.reversed()) + Array(history.prefix(100)) + [sample(now+hour,100,now+36000)]
      XCTAssertEqual(QuotaPattern.estimate(aliases,through:latest,pace:baseline,calendar:utc),learned)
      let (shorter,rate) = try recent(now,deadline:30*hour)
      let reserve = try XCTUnwrap(QuotaPattern.estimate(history,through:shorter,pace:rate,calendar:utc))
      XCTAssertNil(reserve.remainingSeconds)
      XCTAssertGreaterThan(reserve.remainingAtResetPct,4)
      XCTAssertEqual(rate.state,"projected")
      XCTAssertEqual(try XCTUnwrap(rate.withPattern(reserve)).patternDisplay(at:now)?["state"] as? String,"reset-first")
      // A real sudden burst on a usually quiet day takes precedence over
      // the schedule when only a few minutes of allowance might remain.
      let burst = sample(now,95,latest.reset)
      let measured = try XCTUnwrap(QuotaPace.estimate([sample(now-900,85,latest.reset)],through:burst,at:now))
      XCTAssertEqual(measured.remainingSeconds,450)
      XCTAssertNil(QuotaPattern.estimate(history,through:burst,pace:measured,calendar:utc))
    }
  }

  func testUnobservedOvernightGapCannotMasqueradeAsUsualActivity() throws {
    try isolated {
      let t = tuesday(utc)
      let (latest,pace) = try recent(t+20*hour,used:90)
      let regular = weeks(before:t,off:false)
      let workingHours = regular.filter { (8...22).contains(utc.component(.hour,from:dateAt($0.time))) }
      XCTAssertEqual(pace.remainingSeconds,20*hour)
      XCTAssertNil(QuotaPattern.estimate(workingHours,through:latest,pace:pace,calendar:utc))
      // Eleven supported hours do not justify predicting a depletion
      // during the first hour after the laptop normally disappears.
      let (afterDark,lateRate) = try recent(t+11*hour,used:94)
      XCTAssertEqual(lateRate.remainingSeconds,12*hour)
      XCTAssertNil(QuotaPattern.estimate(workingHours,through:afterDark,pace:lateRate,calendar:utc))
      // Sixteen matching hours in a day could still hide a single eight-hour gap.
      let longShift = regular.filter { (6...22).contains(utc.component(.hour,from:dateAt($0.time))) }
      let (tomorrow,nextRate) = try recent(t+10*hour,used:88)
      XCTAssertEqual(nextRate.remainingSeconds,24*hour)
      XCTAssertNil(QuotaPattern.estimate(longShift,through:tomorrow,pace:nextRate,calendar:utc))
      let smallGap = regular.filter { utc.component(.hour,from:dateAt($0.time)) != 2 }
      let forecast = try XCTUnwrap(QuotaPattern.estimate(smallGap,through:latest,pace:pace,calendar:utc))
      XCTAssertEqual(forecast.matchedSeconds,18*hour)
      let display = try XCTUnwrap(pace.withPattern(forecast)).patternDisplay(at:latest.time)
      XCTAssertTrue((display?["evidence"] as? String)?.contains("90% of forecast matched") == true)
      for unsupported in [0,10*hour,20*hour+1,Int.max] {
        var raw = forecast.json
        raw["matchedSeconds"] = unsupported
        XCTAssertNil(QuotaPattern.checked(raw,for:pace))
      }
    }
  }

  func testNoLeakageAcrossProfilesFeedsPlansWindowsResetsOrMissingDays() throws {
    try isolated {
      let now = tuesday(utc)
      let (latest,baseline) = try recent(now)
      let records = weeks(before:now)
      let mutations:[(inout Sample)->Void] = [
        { $0.provider = 1; $0.profileKey = "CC" },{ $0.profileKey = "P01" },
        { $0.feed = "Codex account" },{ $0.weeklyOnlyPlan = "Pro" },{ $0.minutes = 300 },
        { $0.beginsPaceInterval = true },{ $0.used = 0 },{ $0.used = 100 },
        { $0.reset = $0.time+18000 }
      ]
      for change in mutations {
        let wrong = records.map { row -> Sample in var changed = row; change(&changed); return changed }
        XCTAssertNil(QuotaPattern.estimate(wrong,through:latest,pace:baseline,calendar:utc))
      }
      XCTAssertNil(QuotaPattern.estimate(Array(records.suffix(14*24)),through:latest,pace:baseline,calendar:utc))
      let idle = try XCTUnwrap(QuotaPace.estimate([sample(now-1800,88,latest.reset)],through:latest,at:now))
      XCTAssertEqual(idle.state,"idle")
      XCTAssertNil(QuotaPattern.estimate(records,through:latest,pace:idle,calendar:utc))
      var refill = latest
      refill.beginsPaceInterval = true
      XCTAssertNil(QuotaPattern.estimate(records,through:refill,pace:baseline,calendar:utc))
      let behind = sample(now-3601,20,latest.reset)
      XCTAssertTrue(QuotaPattern.intervals([behind],through:latest,calendar:utc).isEmpty)
      let forced = [sample(now-2700,50,latest.reset),sample(now-1800,30,latest.reset),
                    sample(now-900,35,latest.reset)]
      let pairs = QuotaPattern.intervals(forced,through:latest,calendar:utc,splitHours:false)
      XCTAssertEqual(pairs.map(\.points),[5,53])
      XCTAssertEqual(pairs.first?.from,now-1800)
    }
  }

  func testQuietHoursMoveTheFirstConstraintFromFiveHoursToWeekly() throws {
    try isolated {
      let t = tuesday(utc)
      let now = t+hour
      var history = [Sample]()
      for day in -42 ..< 0 {
        let start = t+day*86400
        // Busy during the first hour of a shift. Repeated real readings
        // then show a flat balance through the rest of each short window.
        for offset in [0,3600,7200,10800,14400,17100] {
          history.append(sample(start+offset,offset == 0 ? 0:20,start+18000,minutes:300))
        }
      }
      let short = sample(now,50,t+17400,minutes:300)
      let first = sample(now-1800,30,short.reset,minutes:300)
      let pace = try XCTUnwrap(QuotaPace.estimate([first],through:short,at:now))
      XCTAssertEqual(pace.remainingSeconds,4500)
      let learned = try XCTUnwrap(QuotaPattern.estimate(history,through:short,pace:pace,calendar:utc))
      XCTAssertNil(learned.remainingSeconds)
      XCTAssertGreaterThan(learned.remainingAtResetPct,28)
      XCTAssertLessThan(learned.remainingAtResetPct,36)
      let personal = try XCTUnwrap(pace.withPattern(learned))
      let alternate = sample(now,50,now+72000)
      let weekly = try XCTUnwrap(QuotaPace.estimate([sample(now-1800,40,alternate.reset)],through:alternate,at:now))
      func row(_ p:QuotaPace) -> ObjectMap {
        ["minutes":p.minutes,"observed":p.asOf,"usedPct":p.usedPct,"reset":p.reset,"state":"fresh","pace":p.json]
      }
      let recentOnly = try XCTUnwrap(QuotaGuidance.plan([row(pace),row(weekly)],at:now))
      XCTAssertEqual(recentOnly["minutes"] as? Int,300)
      let combined = try XCTUnwrap(QuotaGuidance.plan([row(personal),row(weekly)],at:now))
      XCTAssertEqual(combined["minutes"] as? Int,10080)
      XCTAssertEqual(combined["remainingSeconds"] as? Int,9000)
      XCTAssertEqual(combined["secondsBeforeReset"] as? Int,63000)
      XCTAssertEqual(combined["basis"] as? String,"recent")
      XCTAssertEqual(combined["coverage"] as? String,"full")
      XCTAssertEqual(personal.remainingSeconds,4500)
      // If the worker keeps going through its usual quiet time, the
      // five-hour cap could intervene before the weekly estimate.
      XCTAssertNil(recentOnly["recentWarning"])
      let risk = try XCTUnwrap(combined["recentLimit"] as? ObjectMap)
      XCTAssertEqual(risk["minutes"] as? Int,300)
      XCTAssertEqual(risk["remainingSeconds"] as? Int,4500)
      XCTAssertEqual(risk["secondsBeforeReset"] as? Int,9300)
      XCTAssertEqual(combined["recentWarning"] as? String,"At recent pace, 5h could run out in 1h 15m")
      XCTAssertEqual(QuotaGuidance.current(combined,at:now+60)?["recentWarning"] as? String,
                     "At recent pace, 5h could run out in 1h 14m")
      // With a different observation time, compare wall-clock deadlines.
      // The weekly reading is two minutes older and projects 4,560 seconds
      // from capture, so it would actually run out first.
      let older = sample(now-120,50,now+72000)
      let prior = sample(older.time-1824,30,older.reset)
      let early = try XCTUnwrap(QuotaPace.estimate([prior],through:older,at:now))
      XCTAssertEqual(early.remainingSeconds,4560)
      let mixed = try XCTUnwrap(QuotaGuidance.plan([row(personal),row(early)],at:now))
      XCTAssertNil(mixed["recentWarning"])
      let alone = try XCTUnwrap(QuotaGuidance.plan([row(personal)],at:now))
      XCTAssertEqual(alone["state"] as? String,"reset-first")
      XCTAssertNil(alone["secondsBeforeReset"])
      XCTAssertEqual((alone["recentLimit"] as? ObjectMap)?["secondsBeforeReset"] as? Int,9300)
      XCTAssertNotNil(alone["recentWarning"])
      XCTAssertNil(QuotaGuidance.current(alone,at:try XCTUnwrap(alone["validUntil"] as? Int)))
      for field in ["asOf","remainingSeconds","reset","minutes"] {
        var broken = risk, invalid = combined
        broken[field] = Int.max
        invalid["recentLimit"] = broken
        XCTAssertNil(QuotaGuidance.current(invalid,at:now))
      }
      let another = sample(now+1,3,short.reset,minutes:300)
      let afterRefill = try XCTUnwrap(QuotaPace.estimate(history+[first,short],through:another,at:now+1))
      XCTAssertNil(afterRefill.pattern)
      XCTAssertEqual(afterRefill.state,"insufficient")
      XCTAssertNil(QuotaGuidance.plan([row(afterRefill),row(weekly)],at:now+1)?["recentWarning"])
    }
  }

  func testDaylightSavingHoursUseElapsedTimeAndCountEachInstantOnce() throws {
    try isolated {
      var local = utc
      local.timeZone = try XCTUnwrap(TimeZone(identifier:"America/New_York"))
      for (stamp,hours) in [("2026-03-08T06:30:00Z",[1,3]),("2026-11-01T05:30:00Z",[1,1])] {
        let start = try XCTUnwrap(parseTime(stamp))
        let old = sample(start,20,start+86400), next = sample(start+3600,21,start+86400)
        let parts = QuotaPattern.intervals([old],through:next,calendar:local)
        XCTAssertEqual(parts.map(\.hour),hours)
        XCTAssertEqual(parts.map(\.seconds),[1800,1800])
        XCTAssertEqual(parts.map(\.points),[0.5,0.5])
        XCTAssertEqual(Set(parts.map(\.day)).count,1)
        let measured = QuotaPattern.intervals([old],through:next,calendar:local,splitHours:false)
        XCTAssertEqual(measured.map(\.seconds),[3600])
      }
    }
  }

  func testPersonalDeadlineAndStrictProjectionKeepTheRecentComparison() throws {
    try isolated {
      let now = tuesday(utc)
      let (latest,pace) = try recent(now)
      let learned = QuotaPattern(from:now-28*86400,asOf:now,days:28,matchingDays:4,
                                 observedSeconds:28*12*3600,usedPoints:200,
                                 remainingAtResetPct:0,remainingSeconds:300,matchedSeconds:300)
      let enriched = try XCTUnwrap(pace.withPattern(learned))
      XCTAssertEqual(enriched.remainingSeconds,24*hour)
      XCTAssertEqual(enriched.validUntil,now+300)
      XCTAssertEqual(enriched.patternDisplay(at:now+60)?["title"] as? String,"Usual pattern · About 4m left")
      XCTAssertNil(enriched.patternDisplay(at:now+300))
      let row:ObjectMap = ["state":"fresh","observed":now,"minutes":10080,
                           "reset":latest.reset,"usedPct":latest.used,"pace":enriched.json]
      XCTAssertEqual(QuotaPace.checked(enriched.json,window:row,at:now),enriched)
      XCTAssertNil(QuotaPace.checked(enriched.json,window:row,at:now+300))
      let guide = try XCTUnwrap(QuotaGuidance.plan([row],at:now))
      XCTAssertEqual(guide["basis"] as? String,"pattern")
      XCTAssertEqual(guide["remainingSeconds"] as? Int,300)
      XCTAssertEqual(guide["coverage"] as? String,"partial")
      XCTAssertNil(guide["recentWarning"])
      XCTAssertNil(guide["recentLimit"])
      let encoded = try JSONEncoder().encode(enriched)
      XCTAssertEqual(try JSONDecoder().decode(QuotaPace.self,from:encoded),enriched)
      for (key,value) in ["from":Int.min,"asOf":now-1,"days":85,"matchingDays":2,"observedSeconds":Int.max,
                           "usedPoints":Double.nan,"remainingAtResetPct":0.1,"remainingSeconds":true,
                           "schedule":[1,2,3],"profile":"private"] as ObjectMap {
        var raw = enriched.json, fake = learned.json
        fake[key] = value
        raw["pattern"] = fake
        XCTAssertNil(QuotaPace.checked(raw,window:row,at:now),key)
      }
      var untrusted = enriched.json
      untrusted["validUntil"] = now+1800
      XCTAssertNil(QuotaPace.checked(untrusted,window:row,at:now))
      XCTAssertNil(QuotaPace.checked(enriched.json,window:row,at:Int.max))
    }
  }

  func testCLIAndLiveMeterUseSameLocalCalendarAndNeverForwardASchedule() throws {
    try isolated {
      let now = tuesday(.autoupdatingCurrent)
      let (latest,baseline) = try recent(now)
      let prior = sample(now-2*hour,87,latest.reset)
      let db = try Archive(write:true)
      try db.save([],changes:[:],samples:[],quotas:weeks(before:now)+[prior,latest],index:IndexResult(now:now))
      let generation = try db.generation()
      let doc = try QuotaCommand.run(["--account","CX","--window","7d","--latest","--json"],now:now)
      let row = try XCTUnwrap((doc["windows"] as? [ObjectMap])?.first)
      let raw = try XCTUnwrap(row["pace"] as? ObjectMap)
      let verified = try XCTUnwrap(QuotaPace.checked(raw,window:row,at:now))
      XCTAssertEqual(verified.remainingSeconds,baseline.remainingSeconds)
      XCTAssertNotNil(verified.pattern)
      let wire = try XCTUnwrap(raw["pattern"] as? ObjectMap)
      XCTAssertEqual(Set(wire.keys),["from","asOf","days","matchingDays","observedSeconds","usedPoints",
                                     "remainingAtResetPct","remainingSeconds","matchedSeconds"])
      XCTAssertTrue(wire.values.allSatisfy { QuotaPolicy.number($0) != nil })
      let text = QuotaCommand.table(doc)
      XCTAssertTrue(text.contains("Usual pattern"))
      XCTAssertTrue(text.contains("Recent pace"))
      let live = History()
      live.tick(now)
      live.observe(prior)
      live.observe(latest)
      let meter = live.snapshot().meter
      XCTAssertEqual(meter.pace(0,10080,at:now),verified)
      XCTAssertEqual(meter.planGuidance(0,at:now)?["basis"] as? String,"pattern")
      XCTAssertEqual(try db.generation(),generation)
    }
  }
}
