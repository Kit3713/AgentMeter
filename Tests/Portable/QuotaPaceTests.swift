import Foundation
import XCTest
@testable import AgentMeterEngine

final class QuotaPaceTests:XCTestCase {
  let now = 1_800_000_000

  private func isolated(_ action:(URL)throws -> Void) throws {
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    try fm.createDirectory(at:dir,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:dir) }
    let second = Source(label:"Secondary",key:"P01",kind:0,path:dir.path+"/other/sessions",enabled:true)
    let context = EngineContext(home:dir,support:dir.appendingPathComponent("data"),
                                sources:Source.defaults+[second],quotasOnly:true)
    try EngineContext.$active.withValue(context) {
      try ensureSupport()
      try StorageDevices.$offline.withValue(true) { try action(dir) }
    }
  }

  private func q(_ used:Double, _ age:Int = 0, p:Int = 0, m:Int = 300,
                 reset:Int = 9000, feed:String? = nil) -> Sample {
    Sample(provider:p,minutes:m,used:used,reset:now+reset,time:now-age,feed:feed,profileKey:keys[p])
  }

  func testExactDecimalThresholdsSurvivePaceSelectionAndWireValidation() throws {
    try isolated { _ in
      let latest = q(8.2)
      let short = try XCTUnwrap(QuotaPace.estimate([q(7.2,900)],through:latest,at:now))
      XCTAssertEqual(short.pointsPerHour,4)
      XCTAssertEqual(short.remainingSeconds,82_620)
      XCTAssertEqual(short.state,"reset-first")
      let row:ObjectMap = ["minutes":300,"observed":now,"reset":latest.reset,"usedPct":8.2,"remainingPct":91.8]
      XCTAssertEqual(QuotaPace.checked(short.json,window:row,at:now),short)
      // The latest observed hour qualifies on its own. Do not let binary
      // rounding reach farther back to the earlier surge.
      let recent = try XCTUnwrap(QuotaPace.recent([q(1,5400),q(7.2,3600),q(7.8,1200)],through:latest,at:now))
      XCTAssertEqual(recent.from,now-3600)
      XCTAssertEqual(recent.pointsPerHour,1)
      let week = try XCTUnwrap(QuotaPace.estimate([q(7.78,10800,m:10080)],through:q(8.03,m:10080),at:now))
      XCTAssertEqual(week.pointsPerHour,1.0/12)
      XCTAssertEqual(week.remainingSeconds,3_973_104)
      // 33.3 points left × 900 seconds / 64.8 points spent = 462.5 seconds.
      let halfway = try XCTUnwrap(QuotaPace.recent([q(1.9,900)],through:q(66.7),at:now))
      XCTAssertEqual(halfway.remainingSeconds,463)
      XCTAssertEqual(halfway.validUntil,now+463)
      // Reproduce the pre-0.9.3 value, including its exact original deadline.
      let window:ObjectMap = ["minutes":300,"observed":now,"reset":now+9000,"usedPct":66.7,"state":"fresh"]
      var legacy = halfway.json
      legacy["remainingSeconds"] = 462
      legacy["validUntil"] = now+462
      legacy["pointsPerHour"] = (66.7-1.9)*3600.0/900.0
      XCTAssertEqual(try FleetQuotaPace.project(legacy,window:window,at:now)?["remainingSeconds"] as? Int,462)
      XCTAssertNil(QuotaPace.checked(legacy,window:window,at:now+462))
      legacy["remainingSeconds"] = 461
      legacy["validUntil"] = now+461
      XCTAssertThrowsError(try FleetQuotaPace.project(legacy,window:window,at:now))
      var learning = short.json
      learning["state"] = "insufficient"
      learning["remainingSeconds"] = nil
      learning["pointsPerHour"] = nil
      XCTAssertEqual(QuotaPace.checked(learning,window:row,at:now)?.state,"insufficient")
      XCTAssertNil(QuotaPace.recent([q(7.20000001,900)],through:latest,at:now)?.pointsPerHour)
      XCTAssertNil(QuotaPace.recent([q(7.2000000001,900)],through:latest,at:now)?.pointsPerHour)
      let intervals = QuotaPattern.intervals([q(7.2,900)],through:latest,splitHours:false)
      XCTAssertEqual(intervals.map(\.points),[1])
      // Independent integer oracle for every 1-point rise on a 0.1-point
      // grid short of exhaustion. One remaining tenth buys 90 seconds.
      for first in 0..<990 {
        let lower = q(Double(first)/10,900)
        let upper = q(Double(first+10)/10)
        let pace = try XCTUnwrap(QuotaPace.recent([lower],through:upper,at:now))
        XCTAssertEqual(pace.pointsPerHour,4)
        XCTAssertEqual(pace.remainingSeconds,(990-first)*90)
        XCTAssertEqual(pace.state,first > 890 ? "projected":"reset-first")
      }
    }
  }

  func testSeparateProfilesAndWindowsPreserveRiskAndExpiry() throws {
    try isolated { _ in
      let history = History()
      history.tick(now)
      history.record("usage",0,"synthetic","CX-session",now,Counts(fresh:10_000_000))
      let weekly = [q(40,1800,m:10080,reset:86400),q(50,m:10080,reset:86400)]
      let other = [q(0,1800,p:5,reset:3600),q(2,p:5,reset:3600)]
      for reading in [q(30,1800),q(40,900),q(50)] + other + weekly { history.observe(reading) }
      let meter = history.snapshot().meter
      let short = try XCTUnwrap(meter.pace(0,300,at:now))
      XCTAssertEqual(short.state,"projected")
      XCTAssertEqual(short.samples,3)
      XCTAssertEqual(short.pointsPerHour,40)
      XCTAssertEqual(short.remainingSeconds,4500)
      XCTAssertEqual(short.validUntil,now+1800)
      XCTAssertEqual(short.presentation(at:now)?.title,"About 1h 15m left")
      XCTAssertEqual(short.presentation(at:now+300)?.title,"About 1h 10m left")
      XCTAssertNil(short.presentation(at:now+1800))
      XCTAssertNil(meter.pace(0,300,at:now+91))
      XCTAssertEqual(meter.risk(0,10080),now+9000)
      XCTAssertEqual(meter.pace(0,10080,at:now)?.pointsPerHour,20)
      XCTAssertNil(meter.pace(5,10080,at:now))
      let second = try XCTUnwrap(meter.pace(5,300,at:now))
      XCTAssertEqual(second.pointsPerHour,4)
      XCTAssertEqual(second.state,"reset-first")
      XCTAssertEqual(second.presentation(at:now)?.title,"Lasts to reset")
      XCTAssertTrue(second.presentation(at:now)?.detail.contains("4 points/h") == true)
      XCTAssertFalse(meter.quotaAlerts(now).contains { $0.sample.provider == 5 })
      XCTAssertEqual(try JSONDecoder().decode(Meter.self,from:JSONEncoder().encode(meter)).quotaPace,meter.quotaPace)
    }
  }

  func testSourceResetCorrectionAndDuplicateBoundaries() throws {
    try isolated { _ in
      let latest = q(50)
      var changedProfile = q(1,900)
      changedProfile.profileKey = "P01"
      let first = q(10,1800)
      for samples in [[q(10,899)],[q(10,3601)],[q(10,1800,reset:9001)],
                      [q(10,1800,p:5)],[q(10,1800,m:10080)],
                      [first,q(40,400,feed:"Codex account")],[first,q(52,400)],
                      [first,q(40,400,reset:9200)],[first,q(49)],
                      [first,q(11,1800)],[changedProfile]] {
        let reading = try XCTUnwrap(QuotaPace.estimate(samples,through:latest,at:now))
        XCTAssertEqual(reading.state,"insufficient")
        XCTAssertNil(reading.remainingSeconds)
        XCTAssertNil(reading.pointsPerHour)
      }
      let reordered = try XCTUnwrap(QuotaPace.estimate([q(40,900),first,first,q(12,-1)],
                                                      through:latest,at:now))
      XCTAssertEqual(reordered.samples,3)
      XCTAssertEqual(reordered.startUsedPct,10)
      XCTAssertEqual(reordered.pointsPerHour,80)
      XCTAssertNil(QuotaPace.estimate([first],through:q(50,-6),at:now))
      XCTAssertNil(QuotaPace.estimate([first],through:q(50,1800),at:now))
      XCTAssertNil(QuotaPace.estimate([first],through:q(50,1,reset:0),at:now))
      XCTAssertNil(QuotaPace.estimate([first],through:q(50,600,p:2),at:now))
      XCTAssertNil(QuotaPace.estimate([first],through:changedProfile,at:now))
      let h = History()
      h.tick(now)
      h.observe(changedProfile)
      XCTAssertTrue(h.quotas.isEmpty)
      h.observe(q(10,1800))
      h.observe(q(40,900))
      h.observe(q(50))
      XCTAssertNotNil(h.snapshot().meter.risk(0,300))
      h.observe(q(50,feed:"Codex account"))
      XCTAssertNil(h.snapshot().meter.risk(0,300))
    }
  }

  func testLongWeeklyEvidenceIdleAndLowRates() throws {
    try isolated { _ in
      let history = [q(30,14_400,m:10080),q(30.1,7200,m:10080)]
      let weekly = try XCTUnwrap(QuotaPace.estimate(history,through:q(30.25,m:10080),at:now))
      XCTAssertEqual(weekly.state,"reset-first")
      XCTAssertEqual(weekly.pointsPerHour,0.0625)
      XCTAssertEqual(weekly.remainingSeconds,4_017_600)
      XCTAssertEqual(weekly.from,now-14400)
      let single = QuotaPace.estimate([q(40,3600,m:10080)],through:q(41,m:10080),at:now)
      XCTAssertTrue(single?.presentation(at:now)?.detail.contains("1 point/h") == true)
      let slow = QuotaPace.estimate([q(49.99,1800)],through:q(50),at:now)
      XCTAssertEqual(slow?.state,"insufficient")
      XCTAssertNil(slow?.remainingSeconds)
      let gap = QuotaPace.estimate([q(10,21601,m:10080)],through:q(90,m:10080),at:now)
      XCTAssertEqual(gap?.state,"insufficient")
      let stopped = QuotaPace.estimate([q(5,2700),q(80,1800),q(80,900)],through:q(80),at:now)
      XCTAssertEqual(stopped?.state,"idle")
      XCTAssertEqual(stopped?.from,now-1800)
      XCTAssertNil(stopped?.remainingSeconds)
      XCTAssertNil(stopped?.pointsPerHour)
      let empty = QuotaPace.estimate([],through:q(100),at:now)
      XCTAssertEqual(empty?.state,"exhausted")
      XCTAssertNil(empty?.remainingSeconds)
      let near = QuotaPace.estimate([q(30,1800,p:2)],through:q(90,p:2),at:now)
      XCTAssertEqual(near?.remainingSeconds,300)
      XCTAssertEqual(near?.validUntil,now+300)
      XCTAssertNil(near?.presentation(at:now+300))
      XCTAssertNil(QuotaPace.estimate([q(30,1800,p:2)],through:q(90,p:2),at:now+300))
    }
  }

  func testExpiredProjectionCannotRenewFromSameReadingOrProducePastAlarm() throws {
    try isolated { _ in
      let h = History()
      h.tick(now)
      h.observe(q(9,1800))
      h.observe(q(99))
      var meter = h.snapshot().meter
      XCTAssertEqual(meter.quotaAlerts(now).first?.projected,now+20)
      XCTAssertNotNil(meter.pace(0,300,at:now+19))
      XCTAssertNil(meter.pace(0,300,at:now+20))
      XCTAssertNil(QuotaPace.resolve([],through:q(99),meter:meter,at:now+20))
      XCTAssertNil(meter.quotaAlerts(now+20).first?.projected)
      XCTAssertEqual(meter.quotaAlerts(now+20).count,1)
      meter.exhaust["0-300"] = Int.min
      XCTAssertNil(meter.quotaAlerts(now).first?.projected)
      XCTAssertFalse(q(20).valid(Int.max))
    }
  }

  func testStrictPaceFieldsAndBridgeRefresh() throws {
    try isolated { _ in
      let history = History()
      history.tick(now)
      history.observe(q(30,1800))
      let windows = try QuotaBridge.local(QuotaBridge.windows([q(50)],now:now),now:now,history:history)
      let row = try XCTUnwrap(windows["0/300"] as? ObjectMap)
      let raw = try XCTUnwrap(row["pace"] as? ObjectMap)
      XCTAssertEqual(row["validUntil"] as? Int,now+1800)
      let trusted = try XCTUnwrap(QuotaPace.checked(raw,window:row,at:now))
      XCTAssertEqual(trusted.remainingSeconds,4500)
      for (key,value) in ["asOf":Int.min,"from":Int.max,"samples":Int.max,"reset":Int.max,
                          "remainingSeconds":true,"pointsPerHour":Double.nan,"state":"idle","extra":"bad"] as ObjectMap {
        var bad = raw
        bad[key] = value
        XCTAssertNil(QuotaPace.checked(bad,window:row,at:now),key)
      }
      var badSample = q(20)
      badSample.reset = Int.max
      XCTAssertNil(QuotaPace.estimate([],through:badSample,at:now))
      XCTAssertNil(QuotaPace.estimate([],through:q(20),at:Int.max))
      var fake = row
      fake["paceDisplay"] = ["title":"private-instruction"]
      let refreshed = try QuotaBridge.run(["fresh"],now:now+60,payload:["windows":["0/300":fake]])
      XCTAssertFalse(String(describing:refreshed).contains("private-instruction"))
      let rows = try XCTUnwrap(refreshed["windows"] as? ObjectMap)
      let next = try XCTUnwrap(rows["0/300"] as? ObjectMap)
      XCTAssertEqual((next["paceDisplay"] as? ObjectMap)?["title"] as? String,trusted.presentation(at:now+60)?.title)
      for update in [q(51),q(50,-2),q(50,feed:"Codex account"),q(50,reset:8900)] {
        let replacement = QuotaBridge.windows([update],now:now+5)
        let merged = try QuotaBridge.run(["merge"],now:now+5,payload:["windows":rows,"updates":replacement])
        let current = try XCTUnwrap((merged["windows"] as? ObjectMap)?["0/300"] as? ObjectMap)
        XCTAssertNil(current["pace"])
        XCTAssertNil(current["paceDisplay"])
      }
      var week = q(30,m:10080)
      week.weeklyOnlyPlan = "Pro"
      let prior = QuotaBridge.windows([week],now:now,history:history)
      XCTAssertNotNil((prior["0/10080"] as? ObjectMap)?["pace"])
      week.weeklyOnlyPlan = "Pro Max"
      let updated = QuotaBridge.windows([week],now:now,retaining:[prior])
      XCTAssertNil((updated["0/10080"] as? ObjectMap)?["pace"])
    }
  }

  func testBoundedIndexedReadAndSnapshotCutoff() throws {
    try isolated { _ in
      let archive = try Archive(write:true)
      let hot = (0..<2600).map { i in q(30+Double(i)/260,2599-i) }
      let quiet = [q(30,1800,p:5),q(40,900,p:5),q(50,p:5)]
      try archive.save([],changes:[:],samples:[],quotas:hot+quiet)
      let generation = try archive.generation()
      let all = try archive.quotaHistory([0,5,0],now:now)
      XCTAssertEqual(all.filter { $0.provider == 0 }.count,QuotaPace.sampleLimit)
      XCTAssertEqual(all.filter { $0.provider == 5 }.count,3)
      XCTAssertEqual(try archive.quotaHistory([5],now:now).map(\.used),[30,40,50])
      var plan = [String]()
      try archive.rows("EXPLAIN QUERY PLAN SELECT t,data FROM quota_samples WHERE src=1 AND minutes=300 AND t>=1 AND t<2 ORDER BY t DESC LIMIT 2500") {
        plan.append(archive.string($0,3))
      }
      XCTAssertTrue(plan.contains { $0.contains("SEARCH") && $0.contains("quota_samples") && $0.contains("src=") && $0.contains("minutes=") })
      XCTAssertFalse(plan.contains { $0.contains("TEMP B-TREE") || $0.contains("SCAN ") })
      var old = History().snapshot().meter
      old.updated = now-45
      old.limits = [q(49.5,45,p:5)]
      old.quotaPace = nil
      let saved = try JSONEncoder().encode(old)
      try saved.write(to:cache)
      func report(_ extra:[String]) throws -> ObjectMap {
        let doc = try QuotaCommand.run(["--account","P01","--window","5h","--json"]+extra,now:now)
        return try XCTUnwrap((doc["windows"] as? [ObjectMap])?.first)
      }
      let current = try report([])
      let latest = try report(["--latest"])
      let captured = try XCTUnwrap(current["pace"] as? ObjectMap)
      XCTAssertEqual(captured["asOf"] as? Int,now-45)
      XCTAssertEqual(captured["samples"] as? Int,3)
      XCTAssertEqual(captured["remainingSeconds"] as? Int,4545)
      XCTAssertEqual((latest["pace"] as? ObjectMap)?["remainingSeconds"] as? Int,4500)
      XCTAssertEqual(try Data(contentsOf:cache),saved)
      XCTAssertEqual(try archive.generation(),generation)
    }
  }

  func testDesktopCheckRestartReusesEvidenceWithoutRefreshingItsTime() throws {
    try isolated { _ in
      func poll(_ session:DesktopSession,_ observation:Sample?,at time:Int) throws -> ObjectMap {
        let input:ObjectMap = ["live":true,"collect":true,"now":time,"from":midnight(time),"until":time+1,
                               "cores":4,"unlimited":true,"impact":["processes":[]],
                               "quotas":QuotaBridge.windows(observation.map { [$0] } ?? [],now:time)]
        return try session.project(input,owner:nil,visitor:{ _,_ in })
      }
      let original = DesktopSession()
      _ = try poll(original,q(30,1800,feed:"Codex account"),at:now-1800)
      _ = try poll(original,q(40,900,feed:"Codex account"),at:now-900)
      let saved = try JSONDecoder().decode(Meter.self,from:Data(contentsOf:cache))
      let old = try XCTUnwrap(saved.limit(0,300))
      XCTAssertEqual(saved.retainedQuotaSamples(old).map(\.used),[30,40])
      XCTAssertTrue(try Archive().quotaHistory([0],now:now).isEmpty)
      let restarted = DesktopSession()
      let response = try poll(restarted,q(50,feed:"Codex account"),at:now)
      let window = try XCTUnwrap((response["quotas"] as? ObjectMap)?["0/300"] as? ObjectMap)
      let pace = try XCTUnwrap(window["pace"] as? ObjectMap)
      XCTAssertEqual(pace["remainingSeconds"] as? Int,4500)
      XCTAssertEqual(pace["asOf"] as? Int,now)
      XCTAssertNil((response["meter"] as? ObjectMap)?["quotaTrace"])
      let latest = try JSONDecoder().decode(Meter.self,from:Data(contentsOf:cache))
      XCTAssertEqual(latest.pace(0,300,at:now)?.remainingSeconds,4500)
      let publicReport = try MonitorCommand.run("summary",["--json"],now:now)
      XCTAssertNotNil(publicReport["quotaPace"])
      XCTAssertNil(publicReport["quotaTrace"])
      let staleReport = try MonitorCommand.run("summary",["--json"],now:now+91)
      XCTAssertNil(staleReport["quotaPace"])
      XCTAssertNil(staleReport["quotaTrace"])
      let noReading = try poll(DesktopSession(),nil,at:now+300)
      XCTAssertNil((noReading["quotas"] as? ObjectMap)?["0/300"])
      XCTAssertTrue(((noReading["meter"] as? ObjectMap)?["limits"] as? [ObjectMap] ?? []).isEmpty)
      let hidden = try QuotaCommand.run(["--account","CX","--window","5h","--json"],now:now+300)
      XCTAssertNil((hidden["windows"] as? [ObjectMap])?.first?["pace"])
    }
  }

  func testMidnightActivityRebuildKeepsSameCycleProviderHistory() throws {
    try isolated { _ in
      let session = DesktopSession()
      let end = midnight(now) + 60
      var windows = ObjectMap()
      for (age,used) in [(1800,30.0),(900,40.0),(0,50.0)] {
        let t = end-age
        let sample = Sample(provider:0,minutes:300,used:used,reset:end+9000,time:t,feed:"Codex account")
        let input:ObjectMap = ["live":true,"collect":true,"now":t,"from":midnight(t),"until":t+1,
                               "cores":4,"unlimited":true,"impact":["processes":[]],
                               "quotas":QuotaBridge.windows([sample],now:t)]
        let result = try session.project(input,owner:nil,visitor:{ _,_ in })
        windows = try XCTUnwrap(result["quotas"] as? ObjectMap)
      }
      let last = try XCTUnwrap(windows["0/300"] as? ObjectMap)
      let pace = try XCTUnwrap(last["pace"] as? ObjectMap)
      XCTAssertEqual(pace["remainingSeconds"] as? Int,4500)
      XCTAssertEqual(pace["asOf"] as? Int,end)
      XCTAssertEqual(pace["samples"] as? Int,3)
    }
  }

  func testCachedPointsAreBoundedAndAttachedToTheirOriginalProfile() throws {
    try isolated { root in
      let history = History()
      history.tick(now)
      for i in 0...180 { history.observe(q(Double(i)/3,3600-i*20,p:5)) }
      var week = q(80,p:5,m:10080)
      week.weeklyOnlyPlan = "Pro"
      history.observe(week)
      let meter = history.cachedMeter(history.snapshot().meter)
      let selected = try XCTUnwrap(meter.limit(5,300))
      let source = meter.retainedQuotaSamples(selected)
      XCTAssertLessThanOrEqual(source.count,QuotaPace.Trace.maximum)
      XCTAssertEqual(source.first?.time,now-3600)
      XCTAssertEqual(source.last?.time,now)
      XCTAssertEqual(QuotaPace.estimate(source,through:selected,at:now)?.remainingSeconds,
                     meter.pace(5,300,at:now)?.remainingSeconds)
      var profiles = sources
      profiles[5].path = root.appendingPathComponent("other-account/sessions").path
      let moved = EngineContext(home:root,support:support,sources:profiles,quotasOnly:true)
      try JSONEncoder().encode(meter).write(to:cache)
      try EngineContext.$active.withValue(moved) {
        XCTAssertTrue(meter.retainedQuotaSamples(selected).isEmpty)
        XCTAssertNil(meter.tightest(5,at:now))
        XCTAssertNil(meter.noFiveHourCap(5,at:now))
        XCTAssertNil(meter.planGuidance(5,at:now))
        XCTAssertNil(meter.pace(5,300,at:now))
        XCTAssertNil(QuotaPace.resolve([],through:selected,meter:meter,at:now))
        let result = try QuotaCommand.run(["--account","P01","--window","5h","--json"],now:now)
        let window = try XCTUnwrap((result["windows"] as? [ObjectMap])?.first)
        XCTAssertNil(window["usedPct"])
        XCTAssertNil(window["pace"])
      }
      let encoded = String(decoding:try JSONEncoder().encode(meter.quotaTrace),as:UTF8.self)
      XCTAssertFalse(encoded.contains("other/sessions"))
    }
  }

  func testSameSecondRefillEndsThePreviousIntervalAcrossArchiveAndRestart() throws {
    try isolated { _ in
      let db = try Archive(write:true)
      let previous = [q(10,1800),q(20,900),q(50)]
      try db.save([],changes:[:],samples:[],quotas:previous)
      let live = History()
      live.tick(now)
      live.quotaEvidence(previous)
      for reading in previous { live.observe(reading) }
      let old = live.cachedMeter(live.snapshot().meter)
      XCTAssertEqual(old.pace(0,300,at:now)?.state,"projected")
      try JSONEncoder().encode(old).write(to:cache)
      // This is higher than the older baseline but lower than the value
      // replaced at this same instant, with the exact same reset deadline.
      let refill = q(25)
      live.observe(refill)
      let reset = live.cachedMeter(live.snapshot().meter)
      XCTAssertEqual(reset.pace(0,300,at:now)?.state,"insufficient")
      XCTAssertNil(reset.risk(0,300))
      XCTAssertNil(reset.planGuidance(0,at:now)?["remainingSeconds"])
      XCTAssertEqual(reset.retainedQuotaSamples(try XCTUnwrap(reset.limit(0,300))).map(\.used),[25])
      try db.save([],changes:[:],samples:[],quotas:[refill])
      let generation = try db.generation()
      try db.save([],changes:[:],samples:[],quotas:[refill])
      XCTAssertEqual(try db.generation(),generation)
      let corrected = try db.quotaHistory([0],now:now)
      XCTAssertEqual(corrected.map(\.used),[10,20,25])
      XCTAssertEqual(corrected.last?.beginsPaceInterval,true)
      func query(_ at:Int) throws -> ObjectMap {
        let doc = try QuotaCommand.run(["--account","CX","--latest","--explain","--json"],now:at)
        return try XCTUnwrap((doc["windows"] as? [ObjectMap])?.first)
      }
      let changed = try query(now)
      XCTAssertEqual(changed["usedPct"] as? Double,25)
      XCTAssertEqual((changed["pace"] as? ObjectMap)?["state"] as? String,"insufficient")
      let details = try XCTUnwrap(changed["explanation"] as? ObjectMap)
      XCTAssertEqual(details["state"] as? String,"insufficient")
      XCTAssertNil(details["day"])
      XCTAssertNil(details["totals"])
      let next = q(35,-900)
      try db.save([],changes:[:],samples:[],quotas:[next])
      let renewed = try query(now+900)
      let pace = try XCTUnwrap(renewed["pace"] as? ObjectMap)
      XCTAssertEqual(pace["from"] as? Int,now)
      XCTAssertEqual(pace["startUsedPct"] as? Double,25)
      XCTAssertEqual(pace["pointsPerHour"] as? Double,40)
      XCTAssertEqual((renewed["explanation"] as? ObjectMap)?["changePoints"] as? Double,10)
      live.tick(now+900)
      live.observe(next)
      let saved = live.cachedMeter(live.snapshot().meter)
      let trace = saved.retainedQuotaSamples(try XCTUnwrap(saved.limit(0,300)))
      XCTAssertEqual(trace.first?.beginsPaceInterval,true)
      let restarted = History()
      restarted.tick(now+1800)
      restarted.quotaEvidence(previous+trace)
      restarted.observe(q(45,-1800))
      XCTAssertEqual(restarted.snapshot().meter.pace(0,300,at:now+1800)?.from,now)
    }
  }

  func testMovedResetExpiresWithoutRevivingAnOlderFeedThenUsesOnlyNewReadings() throws {
    try isolated { _ in
      let history = History()
      history.tick(now)
      let old = q(60,0,reset:9000,feed:"Codex account")
      history.observe(q(20,1800,reset:9000,feed:"Codex account"))
      history.observe(old)
      let previous = QuotaBridge.windows([old],now:now,history:history)
      XCTAssertNotNil((previous["0/300"] as? ObjectMap)?["pace"])
      let earlier = q(61,-10,reset:100,feed:"Codex account")
      history.tick(now+10)
      let checked = try QuotaBridge.local(QuotaBridge.windows([earlier],now:now+10),
                                           now:now+10,samples:[old],history:history)
      let row = try XCTUnwrap(checked["0/300"] as? ObjectMap)
      XCTAssertEqual((row["pace"] as? ObjectMap)?["state"] as? String,"insufficient")
      XCTAssertNil((row["planGuidance"] as? ObjectMap)?["remainingSeconds"])
      let expired = try QuotaBridge.run(["fresh"],now:now+100,payload:["windows":checked])
      XCTAssertTrue((expired["windows"] as? ObjectMap)?.isEmpty == true)
      history.tick(now+100)
      XCTAssertTrue(try QuotaBridge.local([:],now:now+100,samples:[old],history:history).isEmpty)
      XCTAssertNil(history.snapshot().meter.planGuidance(0,at:now+100))
      let after = q(15,-110,reset:18110,feed:"Codex account")
      history.tick(now+110)
      history.observe(after)
      XCTAssertNil(history.snapshot().meter.pace(0,300,at:now+110)?.remainingSeconds)
      history.tick(now+1010)
      history.observe(q(30,-1010,reset:18110,feed:"Codex account"))
      let resumed = try XCTUnwrap(history.snapshot().meter.pace(0,300,at:now+1010))
      XCTAssertEqual(resumed.from,now+110)
      XCTAssertEqual(resumed.remainingSeconds,4200)
      // A later provider deadline supersedes even a still-fresh earlier one.
      let moved = q(31,-1020,reset:18700,feed:"Codex account")
      history.tick(now+1020)
      history.observe(moved)
      let changed = try XCTUnwrap(history.snapshot().meter.pace(0,300,at:now+1020))
      XCTAssertEqual(changed.reset,now+18700)
      XCTAssertEqual(changed.state,"insufficient")
      XCTAssertFalse(changed.canExplain)
    }
  }

  func testSecondaryAccountOnlyFeedRenewsWithoutLogsAndKeepsWeeklyEvidenceIndependent() throws {
    try isolated { _ in
      let history = History()
      func push(_ time:Int,_ used:Double,_ deadline:Int) throws -> ObjectMap {
        let primary:ObjectMap = ["windowDurationMins":300,"usedPercent":used,"resetsAt":deadline]
        let data:ObjectMap = ["id":2,"result":["rateLimits":["primary":primary]]]
        let payload:ObjectMap = ["tool":"codex","account":"P01","bytes":try JSONSerialization.data(withJSONObject:data).base64EncodedString()]
        let incoming = try QuotaBridge.run(["response"],now:time,payload:payload)
        let checked = try XCTUnwrap(incoming["windows"] as? ObjectMap)
        history.tick(time)
        let all = try QuotaBridge.local(checked,now:time,history:history)
        return try XCTUnwrap(all["P01/300"] as? ObjectMap)
      }
      history.tick(now)
      history.observe(q(30,1800,p:5,m:10080,reset:40000,feed:"Codex account"))
      history.observe(q(31,p:5,m:10080,reset:40000,feed:"Codex account"))
      _ = try push(now,20,now+1300)
      let old = try push(now+900,50,now+1300)
      XCTAssertEqual((old["pace"] as? ObjectMap)?["state"] as? String,"reset-first")
      let changed = try push(now+901,55,now+12000)
      XCTAssertEqual((changed["pace"] as? ObjectMap)?["state"] as? String,"insufficient")
      XCTAssertEqual(history.snapshot().meter.pace(5,10080,at:now+901)?.from,now-1800)
      XCTAssertNil(history.snapshot().meter.limit(0,300))
      let resumed = try push(now+1801,65,now+12000)
      XCTAssertEqual((resumed["pace"] as? ObjectMap)?["from"] as? Int,now+901)
      XCTAssertEqual((resumed["pace"] as? ObjectMap)?["remainingSeconds"] as? Int,3150)
      let refill = try push(now+1811,5,now+12000)
      XCTAssertEqual(refill["source"] as? String,"Codex account")
      XCTAssertEqual((refill["pace"] as? ObjectMap)?["state"] as? String,"insufficient")
      XCTAssertNil(history.snapshot().meter.risk(5,300))
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
    }
  }
}
