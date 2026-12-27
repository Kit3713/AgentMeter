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
      for invalid: Any in [false, true, "3.2", -1, 101, Double.nan] as [Any] {
        account["primary"] = ["windowDurationMins":300, "usedPercent":invalid, "resetsAt":now+200]
        XCTAssertTrue(PlanParser.codexWindows(account,account:true,index:0,at:now).isEmpty)
      }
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
      let unrelated = sample(1,10080,17,now,plan:"Pro Max")
      XCTAssertNil(QuotaPolicy.noFiveHourCap(1,five:nil,week:unrelated,now:now))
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
