import Foundation
import XCTest
@testable import AgentMeterEngine

final class QuotaTests: XCTestCase {
  private let now = 1_798_061_955
  private func isolated(_ body: (URL) throws -> Void) throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let directory = root.appendingPathComponent("receipts")
    let other = root.appendingPathComponent("profile/projects")
    try fm.createDirectory(at:directory,withIntermediateDirectories:true)
    try fm.createDirectory(at:other,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:root) }
    let source = Source(label:"Additional",key:"P01",kind:1,path:other.path,enabled:true)
    let ctx = EngineContext(home:root,support:root,sources:Source.defaults+[source],quotaStorage:directory)
    try EngineContext.$active.withValue(ctx) { try body(root) }
  }
  private func object(_ raw: Any?) throws -> ObjectMap { try XCTUnwrap(raw as? ObjectMap) }
  private func windows(_ args:[String] = []) throws -> [ObjectMap] {
    try XCTUnwrap(EngineRouter.query(["quotas","--json"]+args,now:now)["windows"] as? [ObjectMap])
  }
  private func sample(_ p:Int, _ minutes:Int, _ pct:Double, _ at:Int, plan:String?=nil) -> Sample {
    Sample(provider:p,minutes:minutes,used:pct,reset:now+3600,time:at,weeklyOnlyPlan:plan)
  }

  func testDecimalRemainingCannotUnlockAnEqualThresholdOrCreateUnsupportedWindows() throws {
    try isolated { _ in
      let threshold = try XCTUnwrap(QuotaWait.Threshold(["--window":"5h","--below":"9.1","--timeout":"0"]))
      let end = now+1200
      let date = ISO8601DateFormatter().string(from:dateAt(end))
      let text = ["5h limit remaining","15h limit remaining","5 hours unused","Biweekly limit used"]
        .map { "Gemini\t\($0)\t90.9%\t\(date)" }.joined(separator:"\n")
      let readings = PlanParser.antigravity(text,now:now)
      XCTAssertEqual(readings.map(\.minutes),[300])
      let ag = try XCTUnwrap(readings.first)
      XCTAssertEqual(ag.used,9.1)
      XCTAssertFalse(threshold.satisfied(ag.used))
      XCTAssertTrue(threshold.satisfied(9.09999999))
      let clock = "Current session\n90.9% left\nResets 8pm (UTC)"
      let at = stamp(try XCTUnwrap(ISO8601DateFormatter().date(from:"2026-12-25T19:00:00Z")))
      let claude = try XCTUnwrap(PlanParser.claude(clock,now:at).first)
      XCTAssertEqual(claude.used,9.1)
      XCTAssertFalse(threshold.satisfied(claude.used))
    }
  }

  func testMillisecondResetCannotMasqueradeAsUnixSeconds() throws {
    try isolated { _ in
      let wrong = (now+600)*1000
      let row = Sample(provider:1,minutes:300,used:3,reset:wrong,time:now)
      XCTAssertFalse(row.valid(now))
      XCTAssertNil(row.quotaDeadline)
      XCTAssertTrue(ClaudeFeed.merged([row],[],now:now).isEmpty)
      let rates:ObjectMap = ["five_hour":["used_percentage":3,"resets_at":wrong],
                             "seven_day":["used_percentage":1,"resets_at":now+1000]]
      XCTAssertEqual(ClaudeFeed.parseRates(rates,now:now).map(\.minutes),[10080])
      let plan:ObjectMap = ["primary":["window_minutes":300,"used_percent":3,"resets_at":wrong]]
      XCTAssertTrue(PlanParser.codexWindows(plan,account:false,index:0,at:now).isEmpty)
    }
  }

  func testBothCodexFormatsRequireIndependentValidWindows() throws {
    try isolated { _ in
      let weekly: ObjectMap = ["windowDurationMins":10080,"usedPercent":0,"resetsAt":now+320]
      var account: ObjectMap = ["primary":weekly,"secondary":NSNull(),"planType":"promax"]
      let feed: ObjectMap = ["primary":["window_minutes":10080,"used_percent":0,"resets_at":now+320],
                             "secondary":NSNull(),"plan_type":"promax"]
      let history = History()
      history.tick(now)
      let record: ObjectMap = ["type":"event_msg","timestamp":ISO8601DateFormatter().string(from:dateAt(now)),
                               "payload":["type":"token_count","rate_limits":feed] as ObjectMap]
      LogReader(history).parse(try JSONSerialization.data(withJSONObject:record),"CX-fixture",false)
      let recent = try XCTUnwrap(history.snapshot().meter.limit(0,10080))
      XCTAssertEqual(recent.weeklyOnlyPlan,"Pro Max")
      let parsed = PlanParser.codexWindows(account,account:true,index:0,at:now)
      XCTAssertEqual(parsed.first?.used,recent.used)
      XCTAssertEqual(parsed.first?.reset,recent.reset)
      let map = QuotaBridge.windows(parsed,now:now)
      XCTAssertEqual(try object(map["0/300"])["uncapped"] as? Bool,true)
      XCTAssertEqual(try object(map["0/10080"])["remainingPct"] as? Double,100)
      XCTAssertEqual(QuotaBridge.samples(map,now:now).count,1)
      account["secondary"] = nil
      XCTAssertNil(PlanParser.codexWindows(account,account:true,index:0,at:now).first?.weeklyOnlyPlan)
      account["limitId"] = "other"
      XCTAssertTrue(PlanParser.codexWindows(account,account:true,index:0,at:now).isEmpty)
      account["limitId"] = "codex"
      for invalid: Any in [false, true, "3.2", -1, 101.25, Int64(Int32.max)+1, Double.nan, Double.infinity] as [Any] {
        account["primary"] = ["windowDurationMins":300, "usedPercent":invalid, "resetsAt":now+200]
        XCTAssertTrue(PlanParser.codexWindows(account,account:true,index:0,at:now).isEmpty)
      }
    }
  }

  func testCodexOverageRetiresAPositiveBalanceAndStaysWithinTheAllowance() throws {
    try isolated { _ in
      let prior = sample(0,300,70,now-900)
      let limit = try XCTUnwrap(QuotaWait.Threshold(["--window":"5h","--below":"100","--timeout":"0"]))
      XCTAssertTrue(limit.satisfied(prior.used))
      for value in [100.0,101.0] {
        let payload:ObjectMap = ["primary":["windowDurationMins":300,"usedPercent":value,"resetsAt":prior.reset] as ObjectMap,
                                 "secondary":["windowDurationMins":10080,"usedPercent":35,"resetsAt":now+86400]]
        let data = try JSONSerialization.data(withJSONObject:["id":2,"result":["rateLimitsByLimitId":["codex":payload]]] as ObjectMap)
        let rows = PlanParser.codex(data,now:now)
        let next = try XCTUnwrap(QuotaPolicy.latest([prior]+rows,now:now)["0/300"])
        XCTAssertEqual(next.time,now)
        XCTAssertEqual(next.used,100)
        XCTAssertEqual(next.leftPct,0)
        XCTAssertFalse(limit.satisfied(next.used))
        let pace = try XCTUnwrap(QuotaPace.recent([prior],through:next,at:now))
        XCTAssertEqual(pace.state,"exhausted")
        XCTAssertNil(pace.remainingSeconds)
        XCTAssertTrue(try XCTUnwrap(pace.presentation(at:now)).detail.contains("No allowance remaining"))
        let windows = QuotaBridge.windows([prior]+rows,now:now)
        XCTAssertEqual(try object(windows["0/300"])["remainingPct"] as? Double,0)
        XCTAssertEqual(try object(windows["0/10080"])["remainingPct"] as? Double,65)
        XCTAssertEqual(QuotaBridge.samples(windows,now:now).first { $0.minutes == 300 }?.used,100)
      }

      let event:ObjectMap = ["type":"event_msg","timestamp":ISO8601DateFormatter().string(from:dateAt(now)),
        "payload":["type":"token_count","rate_limits":["primary":["window_minutes":300,"used_percent":100.25,
          "resets_at":prior.reset] as ObjectMap]] as ObjectMap]
      let history = History()
      history.tick(now)
      history.observe(prior)
      LogReader(history).parse(try JSONSerialization.data(withJSONObject:event),"CX-example",false)
      let current = try XCTUnwrap(history.snapshot().meter.limit(0,300))
      XCTAssertEqual(current.time,now)
      XCTAssertEqual(current.used,100)
      XCTAssertEqual(current.leftPct,0)

      // Only the two raw provider shapes have overage semantics.
      let unsupported:ObjectMap = ["0/300":["usedPct":101,"observed":now,"reset":prior.reset]]
      XCTAssertTrue(QuotaBridge.samples(unsupported,now:now).isEmpty)
      XCTAssertFalse(QuotaPolicy.valid(sample(0,300,101,now)))
      XCTAssertTrue(ClaudeFeed.parseRates(["five_hour":["used_percentage":101,"resets_at":prior.reset]],now:now).isEmpty)
      for malformed:Any in [true,"101",Double.infinity,-Double.infinity,Double.nan] as [Any] {
        let body:ObjectMap = ["primary":["window_minutes":300,"used_percent":malformed,"resets_at":prior.reset]]
        XCTAssertTrue(PlanParser.codexWindows(body,account:false,index:0,at:now).isEmpty)
      }
      XCTAssertTrue(PlanParser.codex(Data("{bad".utf8),now:now).isEmpty)
    }
  }

  func testExpiryBoundsStaleEvidenceAndActualSessionPrecedence() throws {
    try isolated { _ in
      let week = sample(1,10080,33.4,now-50,plan:"Ultra")
      let five = sample(1,300,0,now-100)
      let windows = QuotaBridge.windows([week,five],now:now)
      XCTAssertEqual(try object(windows["1/300"])["remainingPct"] as? Double,100)
      XCTAssertNil(try object(windows["1/300"])["uncapped"])
      let expired = try QuotaBridge.run(["fresh"],now:now,payload:["windows":windows,"now":now+1700])
      let remaining = try object(expired["windows"])
      XCTAssertEqual(try object(remaining["1/300"])["uncapped"] as? Bool,true)
      XCTAssertTrue(QuotaBridge.samples(remaining,now:now+1750).isEmpty)
      XCTAssertTrue(QuotaBridge.windows([sample(2,10080,11,now-600)],now:now).isEmpty)
      XCTAssertEqual(QuotaBridge.windows([sample(2,10080,11,now-599,plan:"Ultra")],now:now).count,1)
      XCTAssertTrue(QuotaBridge.windows([sample(0,300,8,now+6)],now:now).isEmpty)
      XCTAssertTrue(QuotaBridge.windows([sample(0,300,8,now+5)],now:now).count == 1)
      XCTAssertTrue(QuotaBridge.windows([sample(1,300,80,now-1800)],now:now).isEmpty)
      var stale = sample(1,300,12,now)
      stale.profileKey = "P01"
      XCTAssertFalse(stale.valid(now))
      let accepted = QuotaPolicy.latest([five,stale,sample(1,300,42,now+6)],now:now,allowStale:true)
      XCTAssertEqual(accepted["1/300"]?.used,0)
      var reset = sample(1,300,99,now-70)
      reset.reset = now-2
      for records in [[five,reset],[reset,five]] {
        XCTAssertNil(QuotaPolicy.latest(records,now:now)["1/300"])
        XCTAssertEqual(QuotaPolicy.latest(records,now:now,allowStale:true)["1/300"]?.state(now),"reset passed")
      }
      let unrelated = sample(1,10080,17,now,plan:"Pro Max")
      XCTAssertNil(QuotaPolicy.noFiveHourCap(1,five:nil,week:unrelated,now:now))
    }
  }

  func testSecondaryAccountCheckWithDisabledPrimary() throws {
    try isolated { root in
      var list = Source.defaults
      list[0].enabled = false
      list.append(Source(label:"Second",key:"P02",kind:0,path:root.path + "/sessions",enabled:true))
      let context = EngineContext(home:root,support:root,sources:list)
      try EngineContext.$active.withValue(context) {
        let row: ObjectMap = ["windowDurationMins":300,"usedPercent":12.5,"resetsAt":now+300]
        let reply: ObjectMap = ["id":2,"result":["rateLimits":["primary":row]]]
        let bytes = try JSONSerialization.data(withJSONObject:reply).base64EncodedString()
        let payload: ObjectMap = ["tool":"codex","account":"P02","bytes":bytes]
        let result = try QuotaBridge.run(["response"],now:now,payload:payload)
        let records = try object(result["windows"])
        XCTAssertEqual(try object(records["P02/300"])["usedPct"] as? Double,12.5)
        XCTAssertNil(records["0/300"])
        var disabled = payload
        disabled["account"] = "CX"
        XCTAssertThrowsError(try QuotaBridge.run(["response"],now:now,payload:disabled))
      }
    }
  }

  func testCallbackCompatibilityNumericOnlyAndProfileIsolation() throws {
    try isolated { root in
      let existing: ObjectMap = [
        "P01/300":["observed":now-12,"reset":now+300,"usedPct":8,"plan":"Ultra","extra":"do-not-keep"] as ObjectMap,
        "1/300":["observed":now-5,"reset":now+400,"usedPct":73]
      ]
      let rates: ObjectMap = [
        "seven_day":["used_percentage":0,"resets_at":now+700,"note":"do-not-keep"] as ObjectMap,
        "five_hour":["used_percentage":true,"resets_at":now+300] as ObjectMap,
        "spend_limit":["used_percentage":64.8] as ObjectMap
      ]
      let payload: ObjectMap = ["account":"P01","windows":existing,"rates":rates]
      let result = try EngineRouter.query(["quota-bridge","receipt"],now:now,payload:payload)
      XCTAssertTrue(result["changed"] as? Bool == true)
      let receipt = try object(result["receipt"])
      XCTAssertEqual(try object(receipt["P01/300"])["observed"] as? Int,now-12)
      XCTAssertEqual(try object(receipt["P01/10080"])["usedPct"] as? Double,0)
      XCTAssertNil(receipt["1/300"])
      XCTAssertNil(try object(receipt["P01/300"])["plan"])
      let raw = try JSONSerialization.data(withJSONObject:receipt)
      XCTAssertFalse(String(decoding:raw,as:UTF8.self).contains("do-not-keep"))
      XCTAssertFalse(String(decoding:raw,as:UTF8.self).contains(root.path))
      let url = QuotaBridge.receiptFile(5,directory:root.appendingPathComponent("receipts"))
      try raw.write(to:url)
      XCTAssertEqual(QuotaBridge.receipts(5,now:now).count,2)
      XCTAssertTrue(QuotaBridge.receipts(1,now:now).isEmpty)
      let counter = TokenCounter([5:root.appendingPathComponent("profile/projects")])
      _ = counter.update(now)
      XCTAssertEqual(counter.meter.limit(5,300)?.used,8)
      XCTAssertEqual(counter.meter.limit(5,10080)?.used,0)
      XCTAssertNil(counter.meter.limit(1,300))
      XCTAssertEqual(try windows(["--account","Additional","--window","7d"]).first?["usedPct"] as? Double,0)
      var changed = receipt
      changed["binding"] = "different-profile"
      XCTAssertTrue(QuotaBridge.receiptSamples(changed,provider:5,now:now).isEmpty)
      let repeatPayload: ObjectMap = ["account":"P01","windows":receipt,"rates":rates]
      let repeated = try QuotaBridge.run(["receipt"],now:now+4,payload:repeatPayload)
      XCTAssertEqual(repeated["changed"] as? Bool,false)
      XCTAssertThrowsError(try QuotaBridge.run(["receipt"],now:now,payload:["account":"CX","rates":rates]))
    }
  }

  func testArchivedLimitsCurrentSnapshotAndNewerReceipts() throws {
    try isolated { _ in
      let db = try Archive(write:true)
      try db.save([],changes:[:],samples:[],quotas:[sample(0,300,24,now-7),sample(0,10080,0,now-20)])
      var rows = try windows(["--account","codex"])
      XCTAssertEqual(rows.count,2)
      XCTAssertEqual(rows.first?["usedPct"] as? Double,24)
      XCTAssertEqual(rows.last?["remainingPct"] as? Double,100)
      var meter = History().snapshot().meter
      meter.updated = now-12
      meter.limits = [sample(1,10080,22,now-13,plan:"Ultra")]
      try JSONEncoder().encode(meter).write(to:cache)
      try ClaudeFeed.save([sample(1,300,8,now-2)],now:now)
      rows = try windows(["--account","CC"])
      XCTAssertEqual(rows.first?["state"] as? String,"no 5h cap")
      XCTAssertNil(rows.first?["usedPct"])
      rows = try windows(["--account","CC","--latest"])
      XCTAssertEqual(rows.first?["state"] as? String,"fresh")
      XCTAssertEqual(rows.first?["usedPct"] as? Double,8)
      XCTAssertEqual(rows.last?["usedPct"] as? Double,22)
      meter.updated = now-100
      try JSONEncoder().encode(meter).write(to:cache)
      rows = try windows(["--account","CC"])
      XCTAssertEqual(rows.last?["state"] as? String,"stale snapshot")
      XCTAssertNil(rows.last?["usedPct"])
      XCTAssertEqual(rows.first?["usedPct"] as? Double,8)
    }
  }

  func testNewerResetSuppressesOlderPercentAcrossBothReceiptFormats() throws {
    for native in [false, true] {
      try isolated { root in
        let url = QuotaBridge.receiptFile(5,directory:root.appendingPathComponent("receipts"))
        var receipt: ObjectMap = [:]
        func deliver(_ name: String, _ used: Double, at: Int, reset: Int) throws {
          let rates: ObjectMap = [name:["used_percentage":used, "resets_at":reset] as ObjectMap]
          let reply = try ClaudeFeed.accept(rates:rates, index:5, now:at, legacy:native ? nil : receipt)
          if !native {
            receipt = try object(reply["receipt"])
            try JSONSerialization.data(withJSONObject:receipt).write(to:url)
          }
        }
        let initial = sample(5,300,12,now-60)
        let history = History()
        history.tick(now-20)
        history.observe(initial)
        try JSONEncoder().encode(history.snapshot().meter).write(to:cache)
        history.tick(now)
        let wait = ["P01","--window","5h","--below","20","--timeout","0"]
        try deliver("five_hour",95,at:now-10,reset:now-1)
        // The ordinary command still represents the original immutable snapshot.
        XCTAssertEqual(try windows(["--account","P01"]).first?["usedPct"] as? Double,12)
        for partial in [false, true] {
          if partial { try deliver("seven_day",42,at:now,reset:now+1000) }
          let current = try windows(["--account","P01","--latest"])
          XCTAssertEqual(current.first?["state"] as? String,"reset passed")
          XCTAssertNil(current.first?["usedPct"])
          XCTAssertEqual(current.first?["observed"] as? Int,now-10)
          if partial { XCTAssertEqual(current.last?["usedPct"] as? Double,42) }
          XCTAssertThrowsError(try QuotaWait.run(wait,now:now)) {
            XCTAssertEqual(($0 as? EngineFailure)?.code,3)
          }
          let display = try QuotaBridge.local(QuotaBridge.windows([initial],now:now),now:now,history:history)
          XCTAssertNil(display["P01/300"])
          XCTAssertEqual(history.snapshot().meter.limit(5,300)?.state(now),"reset passed")
        }
        try deliver("five_hour",4,at:now,reset:now+900)
        XCTAssertEqual(try QuotaWait.run(wait,now:now)["usedPct"] as? Double,4)
      }
    }
  }

  func testNativeCallbackPreservesItsOwnWindowsOnly() throws {
    try isolated { root in
      let file = root.appendingPathComponent("input")
      func callback(_ input:Data, args:[String] = [], config:String? = nil) throws -> String? {
        try input.write(to:file)
        let handle = try FileHandle(forReadingFrom:file)
        defer { try? handle.close() }
        return try ClaudeFeed.accept(args,input:handle,config:config,now:now)
      }
      func rates(_ window:String, _ used:Int) throws -> Data {
        let row:ObjectMap = ["used_percentage":used,"resets_at":now+300]
        let data:ObjectMap = ["rate_limits":[window:row],"private":"do-not-copy"]
        return try JSONSerialization.data(withJSONObject:data)
      }
      let five = try rates("five_hour", 10), week = try rates("seven_day", 0)
      let other = root.appendingPathComponent("profile").path
      XCTAssertEqual(try callback(five, args:["--account","Additional"]), "P01 5h 90% left")
      XCTAssertEqual(try callback(week, config:other), "P01 7d 100% left")
      XCTAssertEqual(ClaudeFeed.readings(5).map(\.minutes),[300,10080])
      XCTAssertTrue(ClaudeFeed.readings(1).isEmpty)
      XCTAssertThrowsError(try callback(five, config:"relative-folder"))
      XCTAssertThrowsError(try callback(five, args:["--account","CX"]))
      XCTAssertNil(try callback(Data(repeating:32,count:1_048_577)))
      XCTAssertTrue(ClaudeFeed.readings(1).isEmpty)
      let data = try Data(contentsOf:ClaudeFeed.path(5))
      XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("do-not-copy"))
      try data.write(to:ClaudeFeed.path(1))
      XCTAssertTrue(ClaudeFeed.readings(1).isEmpty)
      XCTAssertEqual(try callback(week), "CC 7d 100% left")
      XCTAssertEqual(ClaudeFeed.readings(1).map(\.minutes),[10080])
    }
  }

  func testBothCallbackHostsShareBoundedHeartbeatAndPreserveTimestamps() throws {
    try isolated { root in
      let file = root.appendingPathComponent("input")
      try Data("{}".utf8).write(to:file)
      func native(_ at:Int) throws -> String? {
        let handle = try FileHandle(forReadingFrom:file)
        defer { try? handle.close() }
        return try ClaudeFeed.accept([],input:handle,config:nil,now:at)
      }
      func desktop(_ at:Int, _ key:String = "CC") throws -> ObjectMap {
        try QuotaBridge.run(["receipt"],now:at,payload:["rates":ObjectMap(),"account":key])
      }
      XCTAssertNil(ClaudeFeed.lastEmpty())
      XCTAssertEqual(try desktop(now,"P01")["changed"] as? Bool,false)
      XCTAssertNil(ClaudeFeed.lastEmpty())
      XCTAssertEqual(try desktop(now)["changed"] as? Bool,false)
      XCTAssertEqual(ClaudeFeed.lastEmpty(),now)
      XCTAssertNil(try native(now+299))
      XCTAssertEqual(ClaudeFeed.lastEmpty(),now)
      XCTAssertNil(try native(now+300))
      XCTAssertEqual(ClaudeFeed.lastEmpty(),now+300)
      XCTAssertEqual(try desktop(now+590)["changed"] as? Bool,false)
      XCTAssertEqual(ClaudeFeed.lastEmpty(),now+300)
      XCTAssertFalse(fm.fileExists(atPath:ClaudeFeed.file.path))
      XCTAssertTrue(QuotaBridge.receipts(1,now:now+590).isEmpty)
    }
  }

  func testClaudeNewYearScreenUsesExplicitYearAndAllModelsOnly() throws {
    let utc = ISO8601DateFormatter()
    let start = Int(try XCTUnwrap(utc.date(from:"2026-12-29T16:55:00Z")).timeIntervalSince1970)
    let end = Int(try XCTUnwrap(utc.date(from:"2027-01-05T03:00:00Z")).timeIntervalSince1970)
    let date = "Resets Jan 4, 2027 at 9pm (America/Chicago)"
    let lines = ["Claude Ultra","Current week (all models)","17% used",date,
                 "Current week (one model)","0% used",date]
    let result = PlanProbe.parse(.claude,bytes:Data(lines.joined(separator:"\r\n").utf8),now:start)
    XCTAssertNil(result.1)
    XCTAssertEqual(result.0.map(\.minutes),[10080])
    XCTAssertEqual(result.0.first?.weeklyOnlyPlan,"Ultra")
    XCTAssertEqual(result.0.first?.reset,end)
    XCTAssertEqual(result.0.first?.used,17)
    for text in ["Resets January 4, 2027, 9:00 PM (America/Chicago)",
                 "Resets Jan 4 at 9pm (America/Chicago)",
                 "Resets Jan 4 2027 at 9pm (America/Chicago)"] {
      XCTAssertEqual(PlanParser.reset(text,minutes:10080,now:start),end)
    }
    XCTAssertNil(PlanParser.reset(date,minutes:300,now:start))
    XCTAssertNil(PlanParser.reset(date,minutes:10080,now:end))
    for year in ["2026","2028","27","9999"] {
      XCTAssertNil(PlanParser.reset(date.replacingOccurrences(of:"2027",with:year),minutes:10080,now:start))
    }
    let short = "Current session\n12% used\nResets Jan 1, 2027 at 1:15am (UTC)"
    let midnight = Int(try XCTUnwrap(utc.date(from:"2026-12-31T23:45:00Z")).timeIntervalSince1970)
    let both = PlanParser.claude(([short]+lines).joined(separator:"\n"),now:midnight)
    XCTAssertEqual(both.map(\.minutes),[300,10080])
    XCTAssertEqual(both.first?.reset,midnight+5400)
    XCTAssertNil(both.last?.weeklyOnlyPlan)
  }

  func testBoundedTerminalAndTabularResponseParsing() throws {
    try isolated { _ in
      let screen = "Claude Ultra\r\nCurrent week (all models)\r\n0% used\r\nResets Dec 28 at 9pm (America/Chicago)"
      let (limits,problem) = PlanProbe.parse(.claude,bytes:Data(screen.utf8),now:now)
      XCTAssertNil(problem)
      XCTAssertEqual(limits.first?.weeklyOnlyPlan,"Ultra")
      XCTAssertEqual(limits.first?.used,0)
      let blocked = Data(("Trust this folder\r\n" + screen).utf8)
      XCTAssertTrue(PlanProbe.parse(.claude,bytes:blocked,now:now).0.isEmpty)
      XCTAssertNil(PlanParser.claude(screen.replacingOccurrences(of:"Claude Ultra",with:"Upgrade to Claude Ultra"),now:now).first?.weeklyOnlyPlan)
      XCTAssertTrue(PlanParser.claude(screen.replacingOccurrences(of:"America/Chicago",with:"Unknown/Nowhere"),now:now).isEmpty)
      let overlong = Data(repeating:65,count:PlanProbe.limit+1)
      XCTAssertTrue(PlanProbe.parse(.claude,bytes:overlong,now:now).0.isEmpty)
      let reset = ISO8601DateFormatter().string(from:dateAt(now+700))
      let text = "Gemini Models\tWeekly Limit Used\t0%\t\(reset)\r\n" +
        "Claude/GPT\tFive Hour Limit Remaining\t90%\t\(reset)\n" +
        "Unknown\tWeekly Limit Used\t16%\t\(reset)\n" +
        "Gemini\tWeekly Limit Remaining Used\t62%\t\(reset)\n"
      let rows = PlanParser.antigravity(text,now:now)
      XCTAssertEqual(rows.map(\.provider),[2,3])
      XCTAssertEqual(rows.map(\.used),[0,10])
      XCTAssertEqual(rows.map(\.minutes),[10080,300])
      let payload: ObjectMap = ["tool":"agy","bytes":Data(text.utf8).base64EncodedString()]
      let parsed = try QuotaBridge.run(["response"],now:now,payload:payload)
      XCTAssertEqual(try object(parsed["windows"]).count,2)
    }
  }

  func testPublicQueriesCannotTriggerProviderChecks() throws {
    try isolated { _ in
      XCTAssertFalse(EngineRouter.handles(["quota-bridge","check"]))
      for options in [["--check"],["--account","missing"],["--window","5d"],["--json"],["--latest","--latest"]] {
        XCTAssertThrowsError(try EngineRouter.query(["quotas","--json"]+options,now:now))
      }
      let empty: ObjectMap = ["account":"CC","tool":"claude"]
      XCTAssertThrowsError(try QuotaBridge.run(["check"],now:now,payload:empty))
      var forged = empty
      forged["approved"] = 1
      XCTAssertThrowsError(try QuotaBridge.run(["check"],now:now,payload:forged))
      let raw: ObjectMap = ["schema":1,"context":["home":home.path,"accounts":[]] as ObjectMap,
                            "args":["quota-bridge","check"],"cli":true]
      XCTAssertThrowsError(try EngineBridge.reply(JSONSerialization.data(withJSONObject:raw)))
    }
  }
}

extension QuotaTests {
  #if os(macOS) || os(Linux)
  func testDesktopAndNativeClaudeUseTheSelectedProfilesTrustFile() throws {
    try isolated { root in
      let primary = root.appendingPathComponent(".claude",isDirectory:true)
      let extra = root.appendingPathComponent("profile",isDirectory:true)
      func prepare(_ folder:URL,_ project:String) throws -> URL {
        let work = root.appendingPathComponent(project,isDirectory:true)
        for url in [folder,work] { try fm.createDirectory(at:url,withIntermediateDirectories:true) }
        let config = ["projects":[work.path:["hasTrustDialogAccepted":true]]]
        try JSONSerialization.data(withJSONObject:config).write(to:folder.appendingPathComponent(".claude.json"))
        return work
      }
      let normal = try prepare(root,"default-work")
      let explicit = try prepare(primary,"explicit-work")
      let other = try prepare(extra,"other-work")
      let qt = try EngineContext(desktop:["home":root.path,"accounts":[
        ["key":"CC","kind":1,"label":"Claude","folder":primary.appendingPathComponent("projects").path]
      ]],quotasOnly:true)
      func chosen(_ source:Source, _ env:[String:String] = [:]) throws -> String? {
        let directory = PlanProbe.claudeOverride(source,root:try XCTUnwrap(source.configRoot),environment:env)
        return PlanProbe.trustedFolder(root:directory,userHome:root)?.path
      }
      XCTAssertEqual(try chosen(sources[1]),normal.path)
      XCTAssertEqual(try chosen(qt.sources[1]),normal.path)
      XCTAssertEqual(try chosen(qt.sources[1],["CLAUDE_CONFIG_DIR":primary.path]),explicit.path)
      XCTAssertEqual(try chosen(qt.sources[1],["CLAUDE_CONFIG_DIR":extra.path]),normal.path)
      XCTAssertEqual(try chosen(sources[5]),other.path)
      var relocated = sources[1]
      relocated.path = sources[5].path
      XCTAssertEqual(try chosen(relocated),other.path)
    }
  }

  func testClaudeCheckUsesATrustedFolderOutsideSyncedOnes() throws {
    try isolated { root in
      for name in ["Documents/app","Developer/untrusted","Developer/trusted-app"] {
        try fm.createDirectory(at:root.appendingPathComponent(name),withIntermediateDirectories:true)
      }
      try fm.createSymbolicLink(at:root.appendingPathComponent("link"),
                                withDestinationURL:root.appendingPathComponent("Documents/app"))
      let config = root.appendingPathComponent(".claude.json")
      func write(_ trusted:[String]) throws {
        var projects: ObjectMap = [root.path+"/Developer/untrusted":["hasTrustDialogAccepted":false]]
        for path in trusted { projects[path.isEmpty ? root.path : root.path+"/"+path] = ["hasTrustDialogAccepted":true] }
        try JSONSerialization.data(withJSONObject:["projects":projects]).write(to:config)
      }
      XCTAssertNil(PlanProbe.trustedFolder(userHome:root))
      try write(["","Documents","Documents/app","link","Developer/missing"])
      XCTAssertNil(PlanProbe.trustedFolder(userHome:root))
      try write(["Documents","link","Developer/trusted-app"])
      XCTAssertEqual(PlanProbe.trustedFolder(userHome:root)?.path,root.path+"/Developer/trusted-app")
    }
  }
  #endif

  func testWaitUsesStrictThresholdAndIndependentProfiles() throws {
    try isolated { root in
      let qt = root.appendingPathComponent("receipts")
      let url = QuotaBridge.receiptFile(5,directory:qt)
      let row = sample(5,300,12.5,now-30)
      try JSONSerialization.data(withJSONObject:QuotaBridge.windows([row],now:now)).write(to:url)
      func waitFor(_ identity:[String], _ threshold:String, _ window:String = "5h") throws -> ObjectMap {
        let args = ["wait"] + identity + ["--window",window,"--below",threshold,"--timeout","0","--json"]
        return try EngineRouter.query(args,now:now)
      }
      let result = try waitFor(["--account","P01"],"12.51")
      XCTAssertEqual(result["account"] as? String,"P01")
      XCTAssertEqual(result["usedPct"] as? Double,12.5)
      XCTAssertEqual(result["remainingPct"] as? Double,87.5)
      XCTAssertTrue(try EngineRouter.output(["wait"],result:result).hasPrefix("P01 5h"))
      XCTAssertEqual(try waitFor(["Additional"],"13")["minutes"] as? Int,300)
      for test in [("P01","12.5","5h"),("P01","100","7d"),("CC","13","5h")] {
        XCTAssertThrowsError(try waitFor([test.0],test.1,test.2)) { error in
          XCTAssertEqual((error as? EngineFailure)?.code,3)
        }
      }
      for raw in ["101","0","nan","inf","-1","1/2"] {
        XCTAssertThrowsError(try waitFor(["P01"],raw)) { error in XCTAssertEqual((error as? EngineFailure)?.code,1) }
      }
      for invalid in [["--account"],["CX","--json","--json"],["CX","--below","2","--window","1h"],
                      ["CX","--below","2","--window","5h","--timeout","604801"]] {
        XCTAssertThrowsError(try QuotaWait.run(invalid,now:now)) { error in
          XCTAssertEqual((error as? EngineFailure)?.code,1)
        }
      }
    }
  }

  func testLongLivedWaitCannotWakeOnStaleOrUncappedEvidence() throws {
    try isolated { root in
      let at = now
      func wait(_ window:String = "5h") throws -> ObjectMap {
        try QuotaWait.run(["cx","--window",window,"--below","50","--timeout","0"],now:at)
      }
      var meter = History().snapshot().meter
      meter.updated = now-100
      meter.limits = [sample(0,300,0,now-20)]
      try JSONEncoder().encode(meter).write(to:cache)
      XCTAssertThrowsError(try wait())
      meter.updated = now
      meter.limits = [sample(0,10080,3,now-15,plan:"Pro Max")]
      try JSONEncoder().encode(meter).write(to:cache)
      XCTAssertThrowsError(try wait())
      XCTAssertEqual(try wait("7d")["usedPct"] as? Double,3)
      meter.profileKeys = ["irrelevant"]
      try JSONEncoder().encode(meter).write(to:cache)
      XCTAssertThrowsError(try wait("7d"))
      let file = root.appendingPathComponent("receipts/desktop-summary.json")
      let legacy: ObjectMap = ["asOf":now-20,"profileKeys":["CX","CC","AGG","AGC","P01"],
         "quotas":QuotaBridge.windows([sample(0,300,10,now-20)],now:now)]
      try JSONSerialization.data(withJSONObject:legacy).write(to:file)
      XCTAssertEqual(try wait()["usedPct"] as? Double,10)
      var mismatched = legacy
      mismatched["profileKeys"] = ["CX","CC","AGG","AGC"]
      try JSONSerialization.data(withJSONObject:mismatched).write(to:file)
      XCTAssertThrowsError(try wait())
      let db = try Archive(write:true)
      try db.save([],changes:[:],samples:[],quotas:[sample(0,300,23,now-20)])
      XCTAssertThrowsError(try wait())
      try db.save([],changes:[:],samples:[],index:IndexResult(now:now))
      XCTAssertEqual(try wait()["usedPct"] as? Double,23)
    }
  }

  func testPositiveWaitStopsBeforeAnotherReadAtTheDeadline() throws {
    try isolated { _ in
      let args = ["CX","--window","5h","--below","50","--timeout","1"]
      var clock = 0.0
      var pauses = [Double]()
      XCTAssertThrowsError(try QuotaWait.run(args,now:now,uptime:{ clock },pause:{ delay in
        pauses.append(delay)
        clock += delay
      })) { XCTAssertEqual(($0 as? EngineFailure)?.code,3) }
      XCTAssertEqual(pauses,[1])
      var meter = History().snapshot().meter
      meter.updated = now
      meter.limits = [sample(0,300,10,now)]
      try JSONEncoder().encode(meter).write(to:cache)
      // Even a qualifying response is late if the read consumed the budget.
      var checks = 0
      XCTAssertThrowsError(try QuotaWait.run(args,now:now,uptime:{
        defer { checks += 1 }
        return Double(checks)
      })) { XCTAssertEqual(($0 as? EngineFailure)?.code,3) }
      XCTAssertEqual(checks,2)
    }
  }
}

#if os(macOS) || os(Linux)
extension QuotaTests {
  func testIsolatedProviderTransportsUseOnlySyntheticPrograms() throws {
    try isolated { root in
      let bin = root.appendingPathComponent(".local/bin",isDirectory:true)
      let profile = root.appendingPathComponent("isolated-profile",isDirectory:true)
      try fm.createDirectory(at:bin,withIntermediateDirectories:true)
      try fm.createDirectory(at:profile,withIntermediateDirectories:true)
      try Data().write(to:profile.appendingPathComponent("test-marker"))
      let stamp = epoch() + 3600
      let reset = ISO8601DateFormatter().string(from:dateAt(stamp))
      let f = DateFormatter()
      f.locale = Locale(identifier:"en_US_POSIX")
      f.timeZone = TimeZone(secondsFromGMT:0)
      f.dateFormat = "h:mma"
      let clock = f.string(from:dateAt(stamp))
      let scripts: [(PlanProbe.Tool,String)] = [
        (.claude, """
        test "$#" = 7 && test "$1" = --safe-mode && test "$2" = --strict-mcp-config || exit 2
        test "$3" = --no-chrome && test "$4" = --tools && test -z "$5" || exit 3
        test "$6" = -- && test "$7" = /usage && test -t 0 && test -t 1 || exit 4
        test -f "$CLAUDE_CONFIG_DIR/test-marker" || exit 5
        printf 'Current session\\n20%% used\\nResets \(clock) (UTC)\\n'
        """),
        (.codex, """
        test "$1" = app-server && test -f "$CODEX_HOME/test-marker" || exit 2
        IFS= read -r one
        IFS= read -r two
        IFS= read -r three
        case "$three" in *account/rateLimits/read*) ;; *) exit 3 ;; esac
        printf '%s\\n' '{"id":2,"result":{"rateLimits":{"primary":{"windowDurationMins":300,"usedPercent":20,"resetsAt":\(stamp)}}}}'
        """),
        (.agy, """
        test "$1" = usage || exit 2
        printf 'Gemini Models\\tFive Hour Limit Used\\t20%%\\t\(reset)\\n'
        """)
      ]
      for (tool,script) in scripts {
        let executable = bin.appendingPathComponent(tool.rawValue)
        try ("#!/bin/sh\nset -eu\n" + script + "\n").write(to:executable,atomically:true,encoding:.utf8)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:executable.path)
        // Never execute a real provider in a test, even if the host has one.
        guard PlanProbe.executable(tool.rawValue) == executable.path,
              home.path == root.path, home != EngineContext.defaultHome else {
          XCTFail("Synthetic command did not resolve inside the isolated profile.")
          return
        }
        let (readings,error) = PlanProbe.read(tool, root:tool == .agy ? nil : profile)
        XCTAssertNil(error,tool.rawValue)
        XCTAssertEqual(readings.count,1,tool.rawValue)
        XCTAssertEqual(readings.first?.used,20,tool.rawValue)
        XCTAssertEqual(readings.first?.minutes,300,tool.rawValue)
      }
    }
  }
}
#endif
