import Foundation
import XCTest
@testable import AgentMeterEngine

/// Exercise the two collectors, their headless equivalent and old provider
/// data in a disposable archive. No provider process or live quota is used.
final class QuotaPatternArchiveTests:IndexFixture {
  private var at:Int { midnight(now)+10*3600 }

  private func q(_ time:Int,_ used:Double,_ reset:Int,provider:Int = 0,
                 minutes:Int = 300,source:String? = nil) -> Sample {
    Sample(provider:provider,minutes:minutes,used:used,reset:reset,time:time,feed:source)
  }

  func testLegacyRowsTrainAcrossCompletedLocalDaysAndRespectRetention() throws {
    try isolated { _ in
      let db = try Archive(write:true)
      let end = at
      let newest = q(end,50,end+3600)
      var rows = [Sample]()
      for day in 1...21 {
        let start = midnight(end,-day)+10*3600
        // Old rows have no profileKey. The archive's source maps each to
        // this account directory. Keep both ends of a flat confirmation.
        for tick in 0...120 {
          rows.append(q(start+tick*30,Double(tick/10),start+7200))
        }
      }
      let cutoff = midnight(end,-84)
      rows += [q(cutoff-1,99,cutoff+3000),q(cutoff,22,cutoff+3000),
               q(end-1800,40,newest.reset),newest,q(end+1,60,newest.reset)]
      try db.save([],changes:[:],samples:[],quotas:rows)
      let gen = try db.generation()
      let past = QuotaPatternHistory.past(through:newest,at:end)
      XCTAssertNotEqual(past.revision,0)
      XCTAssertEqual(past.samples.first?.time,cutoff)
      XCTAssertTrue(past.samples.allSatisfy { $0.time < midnight(end) && $0.profileKey == keys[0] })
      XCTAssertLessThan(past.samples.count,400)
      let recent = try db.quotaHistory([0],now:end)
      XCTAssertTrue(recent.allSatisfy { $0.time >= end-86400 })
      let measured = try XCTUnwrap(QuotaPace.measured(recent,through:newest,at:end))
      XCTAssertEqual(measured.pattern?.days,21)
      XCTAssertEqual(measured.pattern?.observedSeconds,21*3600)
      XCTAssertEqual(measured.pattern?.matchingDays,3)
      XCTAssertEqual(QuotaPatternHistory.past(through:newest,at:end).revision,past.revision)
      XCTAssertEqual(try db.generation(),gen)
      XCTAssertEqual(QuotaPatternHistory.training(through:newest,at:end).last?.time,end)
      try db.save([],changes:[:],samples:[],quotas:[q(end+60,55,newest.reset)])
      XCTAssertEqual(QuotaPatternHistory.past(through:newest,at:end).revision,past.revision)
      try db.save([],changes:[:],samples:[],names:["CX-sample":"fixture"])
      if IndexMetadata(db.url.path)?.inode != 0 {
        XCTAssertEqual(QuotaPatternHistory.past(through:newest,at:end).revision,past.revision)
      }
      let yesterday = midnight(end,-1)+10*3600
      try db.save([],changes:[:],samples:[],quotas:[q(yesterday+3600,5,yesterday+7200)])
      let corrected = QuotaPatternHistory.past(through:newest,at:end)
      XCTAssertNotEqual(corrected.revision,past.revision)
      XCTAssertEqual(corrected.samples.last?.used,5)
      XCTAssertEqual(corrected.samples.last?.beginsPaceInterval,true)
      try db.run("INSERT OR REPLACE INTO index_state VALUES('retentionDays',7)")
      try db.save([],changes:[:],samples:[],index:IndexResult(now:end))
      let kept = QuotaPatternHistory.past(through:newest,at:end)
      XCTAssertNotEqual(kept.revision,corrected.revision)
      XCTAssertTrue(kept.samples.allSatisfy { $0.time >= midnight(end,-6) })
      XCTAssertFalse(kept.samples.isEmpty)
      XCTAssertNil(QuotaPace.measured(recent,through:newest,at:end)?.pattern)
    }
  }

  func testReducedHistorySignalsTruncationAndPreservesExhaustionTime() throws {
    try isolated { _ in
      let db = try Archive(write:true)
      let start = at-1200
      let readings = [q(start,98,at+60),q(start+40,100,at+60),q(start+80,100,at+60),q(start+200,100,at+60)]
      try db.save([],changes:[:],samples:[],quotas:readings)
      var limited = false
      let rows = try db.patternReadings(provider:0,minutes:300,through:at) { limited = true }
      XCTAssertEqual(rows.map(\.time),[start,start+40,start+200])
      XCTAssertFalse(limited)
      let id = try XCTUnwrap(db.profileID(0))
      // Each generated row starts a distinct interval. The reader should
      // return the latest bounded subset and flag its incomplete coverage.
      try db.run("""
        WITH RECURSIVE ticks(t) AS (
          SELECT \(at - QuotaPatternHistory.pointLimit) UNION ALL SELECT t+1 FROM ticks WHERE t<\(at)
        ) INSERT INTO quota_samples SELECT \(id),10080,t,
          '{"provider":0,"minutes":10080,"time":'||t||',"used":5,"reset":'||(t+3000)||'}' FROM ticks
        """)
      let full = try db.patternReadings(provider:0,minutes:10080,through:at) { limited = true }
      XCTAssertTrue(limited)
      XCTAssertEqual(full.count,QuotaPatternHistory.pointLimit)
      XCTAssertEqual(full.last?.time,at)
      XCTAssertEqual(full.first?.beginsPaceInterval,true)
    }
  }

  func testProfileBindingAndWindowSeparateCachedAndHistoricalReadings() throws {
    try isolated { root in
      let old = try Archive(write:true)
      let yesterday = midnight(at,-1)+3600
      let historical = q(yesterday,23,yesterday+3600,source:"Codex account")
      try old.save([],changes:[:],samples:[],quotaEvidence:[historical])
      let current = q(at,20,at+7200,source:"Codex account")
      let original = QuotaPatternHistory.past(through:current,at:at)
      XCTAssertEqual(original.samples.map(\.used),[23])
      let logged = q(at,20,at+7200)
      XCTAssertNotEqual(QuotaPatternHistory.past(through:logged,at:at).revision,original.revision)
      XCTAssertTrue(QuotaPatternHistory.past(through:q(at,2,at+7200,minutes:10080),at:at).samples.isEmpty)
      var profiles = sources
      profiles[0].path = root.appendingPathComponent("second/sessions").path
      let context = EngineContext(home:root,support:support,sources:profiles,quotasOnly:true)
      try EngineContext.$active.withValue(context) {
        let replacement = try Archive(write:true)
        XCTAssertTrue(QuotaPatternHistory.past(through:current,at:at).samples.isEmpty)
        let replacementRow = q(yesterday,54,yesterday+3500,source:"Codex account")
        try replacement.save([],changes:[:],samples:[],quotaEvidence:[replacementRow])
        let changed = QuotaPatternHistory.past(through:current,at:at)
        XCTAssertNotEqual(changed.revision,original.revision)
        XCTAssertEqual(changed.samples.map(\.used),[54])
      }
      XCTAssertEqual(QuotaPatternHistory.past(through:current,at:at).samples.map(\.used),[23])
    }
  }

  func testNoPairBridgesResetAccountSourceCorruptionOrGapWithinReducedRows() throws {
    try isolated { _ in
      let db = try Archive(write:true)
      let start = at-7200
      func sample(_ t:Int,_ used:Double,source:String? = nil) -> Sample {
        q(start+t,used,start+14000,source:source)
      }
      var keyChange = sample(160,20)
      keyChange.profileKey = "P42"
      var marker = sample(300,30)
      marker.beginsPaceInterval = true
      let rows = [sample(0,10),sample(20,10),sample(40,10),sample(60,11),
                  sample(80,4),sample(100,5),sample(120,8,source:"Codex account"),
                  sample(140,10),keyChange,sample(180,22),sample(200,25),sample(220,28),
                  marker,sample(320,32),sample(350,40),sample(4000,44),sample(4100,46),
                  q(start+4200,80,start+15000),q(start+4300,90,start+15000),
                  q(start+4300,93,start+15000,minutes:10080)]
      try db.save([],changes:[:],samples:[],quotas:rows)
      try db.run("UPDATE quota_samples SET data='bad' WHERE t=\(start+200)")
      let saved = try db.patternReadings(provider:0,minutes:300,through:at)
      let byOffset = Dictionary(uniqueKeysWithValues:saved.map { ($0.time-start,$0) })
      for boundary in [80,120,140,180,220,300,4000,4200] {
        XCTAssertEqual(byOffset[boundary]?.beginsPaceInterval,true,"offset \(boundary)")
      }
      XCTAssertNil(byOffset[160])
      XCTAssertNil(byOffset[200])
      XCTAssertEqual(byOffset[0]?.used,10)
      XCTAssertEqual(byOffset[60]?.used,11)
      XCTAssertEqual(byOffset[4300]?.used,90)
      XCTAssertEqual(try db.patternReadings(provider:0,minutes:10080,through:at).map(\.used),[93])
      XCTAssertTrue(try db.patternReadings(provider:0,minutes:3600,through:at).isEmpty)
      XCTAssertTrue(try db.patternReadings(provider:1,minutes:300,through:at).isEmpty)
      XCTAssertTrue(try db.patternReadings(provider:0,minutes:300,through:at,from:at+1).isEmpty)
      var plan = [String]()
      try db.rows("EXPLAIN QUERY PLAN SELECT t,data FROM quota_samples WHERE src=1 AND minutes=300 AND t>=1 AND t<=2 ORDER BY t DESC LIMIT 131072") {
        plan.append(db.string($0,3))
      }
      XCTAssertTrue(plan.contains { $0.contains("SEARCH") && $0.contains("src=") && $0.contains("minutes=") })
      XCTAssertFalse(plan.contains { $0.contains("TEMP B-TREE") || $0.contains("SCAN ") })
    }
  }

  func testHistoryOnlyChecksDoNotReviveDirectReadingsOrReplaceLiveRows() throws {
    try isolated { _ in
      try StorageDevices.$offline.withValue(true) {
        let session = DesktopSession()
        func poll(_ time:Int,_ sample:Sample?,collect:Bool = true,using reader:DesktopSession) throws -> ObjectMap {
          let input:ObjectMap = ["live":true,"collect":collect,"now":time,"from":midnight(time),"until":time+1,
                                 "cores":4,"unlimited":true,"impact":["processes":[]],
                                 "quotas":QuotaBridge.windows(sample.map { [$0] } ?? [],now:time)]
          return try reader.project(input,owner:nil,visitor:{ _,_ in })
        }
        let check = q(at-1800,30,at+7200,source:"Codex account")
        _ = try poll(check.time,check,collect:false,using:session)
        let db = try Archive(write:true)
        XCTAssertTrue(try db.patternReadings(provider:0,minutes:300,through:at).isEmpty)
        _ = try poll(check.time,check,using:session)
        let next = q(at-900,40,at+7200,source:"Codex account")
        _ = try poll(next.time,next,using:session)
        XCTAssertEqual(try db.quotaSeries([0],now:at).evidence.map(\.used),[30,40])
        XCTAssertTrue(try db.quotaSamples(0,at+1).isEmpty)
        XCTAssertTrue(try db.quotaHistory([0],now:at).isEmpty)
        let empty = try poll(at,nil,using:DesktopSession())
        XCTAssertTrue((empty["quotas"] as? ObjectMap)?.isEmpty == true)
        XCTAssertTrue(QuotaReadings([0],now:at,latest:true).values.isEmpty)
        let current = q(at,50,at+7200,source:"Codex account")
        let fresh = try poll(at,current,using:DesktopSession())
        let window = try XCTUnwrap((fresh["quotas"] as? ObjectMap)?["0/300"] as? ObjectMap)
        XCTAssertEqual((window["pace"] as? ObjectMap)?["pointsPerHour"] as? Double,40)
        let direct = try db.quotaSeries([0],now:at)
        XCTAssertEqual(direct.evidence.count,3)
        let original = try db.generation()
        try db.save([],changes:[:],samples:[],quotaEvidence:direct.evidence)
        XCTAssertEqual(try db.generation(),original)
        let log = q(at,44,at+7200)
        try db.save([],changes:[:],samples:[],quotas:[log],quotaEvidence:[current])
        XCTAssertEqual(try db.quotaHistory([0],now:at).map(\.used),[44])
        XCTAssertEqual(try db.quotaSeries([0],now:at).evidence.count,2)
      }
    }
  }

  func testHeadlessAndQtPairedMinutesRetainOnlyExistingStatusReceipts() throws {
    try isolated { _ in
      try StorageDevices.$offline.withValue(true) {
        let db = try Archive(write:true)
        let observations:[(Int,Double,Bool?)] = [(at-1800,20,nil),(at-900,30,true),(at,40,false)]
        for (time,used,paired) in observations {
          let row = q(time,used,at+7200,provider:1)
          try JSONEncoder().encode([row]).write(to:ClaudeFeed.path(1))
          let impact = FleetFixtures.impact(time)
          let result = FleetSync.observe(impact.load,now:time,indexedPartial:paired)
          XCTAssertEqual(result["recorded"] as? Bool,true)
          if let paired { XCTAssertEqual(result["partial"] as? Bool,paired) }
        }
        XCTAssertTrue(try db.quotaHistory([1],now:at).isEmpty)
        let evidence = try db.quotaSeries([1],now:at).evidence
        XCTAssertEqual(evidence.map(\.used),[20,30,40])
        let readings = QuotaReadings([1],now:at,latest:true)
        let active = try XCTUnwrap(readings.values[QuotaBridge.key(1,300)])
        XCTAssertEqual(readings.pace(active,at:at)?.pointsPerHour,40)
        let settings = FinanceSettings(plans:[.init(id:"test",accounts:[keys[1]],monthlyCents:2000)])
        try fm.createDirectory(at:FinanceSettings.file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(settings).write(to:FinanceSettings.file)
        func pace(_ panel:ObjectMap) throws -> Double? {
          let plans = try XCTUnwrap((panel["sections"] as? [ObjectMap])?.first { $0["title"] as? String == "Plans" })
          let first = try XCTUnwrap((plans["rows"] as? [ObjectMap])?.first)
          let five = try XCTUnwrap((first["windows"] as? [ObjectMap])?.first)
          return (five["pace"] as? ObjectMap)?["pointsPerHour"] as? Double
        }
        let panel = try FinanceCommand.run(["--panel"],now:at)
        XCTAssertEqual(try pace(panel),40)
        XCTAssertEqual(try pace(FinanceCommand.refreshPlans(panel,now:at+1)),40)
        let later = q(at+2,50,at+7200,provider:1)
        try JSONEncoder().encode([later]).write(to:ClaudeFeed.path(1))
        XCTAssertEqual(FleetSync.observe(FleetFixtures.impact(at+2).load,now:at+2)["state"] as? String,"already-sampled")
        XCTAssertEqual(try db.quotaSeries([1],now:at+2).evidence.count,3)
        try fm.removeItem(at:ClaudeFeed.path(1))
        XCTAssertTrue(QuotaReadings([1],now:at+3,latest:true).values.isEmpty)
        XCTAssertNil(try pace(FinanceCommand.refreshPlans(panel,now:at+3)))
      }
    }
  }
}
