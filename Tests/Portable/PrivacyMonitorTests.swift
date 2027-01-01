import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

final class PrivacyMonitorTests:XCTestCase {
  private let now = 1_800_000_000

  private func read(_ meter:PrivacyMonitor,_ id:UUID,_ t:Int,
                    platform:String = "Linux", local:Bool = false,
                    machine:String = String(repeating:"a",count:32),
                    setting:String = "Ask", version:String = "1.0.0", stale:Bool = false,
                    tcp:Int = 0,partial:Bool = false,authorized:Bool = true,
                    expires:Int? = nil,sample:Int? = nil) -> ObjectMap {
    let stamp = sample ?? t
    var details = AIPrivacyEvidence()
    details.observedAt = stamp
    details.networkAt = stamp
    details.activity["codex"] = .init(processes:1,children:0,helpers:[],tcp:tcp,tcpChecked:1,tcpPartial:partial)
    let report = AIPrivacyReport(evidence:details,platform:platform,scope:local ? "local":"cached",
      asOf:stamp,now:t,historical:stale,detailed:true,tools:["codex":version])
    let row = AIPrivacyReport.row("Approval prompts",setting,"private-note",setting == "Never" ? "review":"info")
    let app:ObjectMap = ["id":"codex","sections":[report.section("settings","Configuration","",[row])]]
    var context:ObjectMap = ["host":local ? "This computer":"machine","fresh":!stale]
    if !local { context["machineID"] = machine; context["expiresAt"] = expires ?? now+900 }
    return meter.observe(id,report:report,context:context,apps:[app],authorized:authorized)
  }

  func testSameMeaningForLocalAndManagedAcrossPlatforms() throws {
    for platform in ["macOS","Linux","Windows"] {
      for local in [false,true] {
        let monitor = PrivacyMonitor(), id = UUID()
        XCTAssertEqual(read(monitor,id,now,platform:platform,local:local)["state"] as? String,"baseline")
        let changed = read(monitor,id,now+30,platform:platform,local:local,setting:"Never",
                           version:"1.0.1",tcp:Int(AM_AI_LISTEN_OTHER))
        XCTAssertEqual(changed["differences"] as? Int,3)
        let rows = try XCTUnwrap(changed["rows"] as? [ObjectMap])
        XCTAssertEqual(rows.filter { $0["state"] as? String == "review" }.count,2)
        let text = String(decoding:try JSONSerialization.data(withJSONObject:changed),as:UTF8.self)
        XCTAssertFalse(text.contains("private-note"))
        XCTAssertFalse(text.contains("aaaaaaaa"))
        XCTAssertTrue(text.contains("Ask → Never"))
        let gap = read(monitor,id,now+60,platform:platform,local:local,tcp:Int(AM_AI_TCP_OTHER),partial:true)
        XCTAssertEqual(gap["differences"] as? Int,0)
        XCTAssertTrue((gap["note"] as? String)?.contains("unavailable") == true)
        monitor.forget(id)
        XCTAssertEqual(read(monitor,id,now+61,platform:platform,local:local)["state"] as? String,"paused")
      }
    }
  }

  func testRepeatedStaleReplacedExpiredAndChangedGrants() {
    let monitor = PrivacyMonitor(), id = UUID()
    _ = read(monitor,id,now)
    XCTAssertEqual(read(monitor,id,now+30,sample:now)["repeated"] as? Bool,true)
    XCTAssertEqual(read(monitor,id,now+60,stale:true)["state"] as? String,"paused")
    XCTAssertEqual(read(monitor,id,now+61,setting:"Never")["state"] as? String,"baseline")
    XCTAssertEqual(read(monitor,id,now+62,machine:String(repeating:"b",count:32))["state"] as? String,"baseline")
    XCTAssertEqual(read(monitor,id,now+63,machine:"")["state"] as? String,"paused")
    _ = read(monitor,id,now+64,expires:now+70)
    XCTAssertEqual(read(monitor,id,now+70,setting:"Never")["state"] as? String,"baseline")
    XCTAssertEqual(read(monitor,id,now+71,authorized:false)["state"] as? String,"baseline")
    XCTAssertEqual(read(monitor,id,now+72,expires:now+71)["state"] as? String,"paused")
    _ = read(monitor,id,now+73)
    XCTAssertEqual(read(monitor,id,now+200,setting:"Never")["state"] as? String,"baseline")
  }

  func testFirstObservationDoesNotSilenceCurrentReviews() throws {
    try FleetFixtures.isolated {
      let folder = home.appendingPathComponent(".codex")
      try fm.createDirectory(at:folder,withIntermediateDirectories:true)
      let file = folder.appendingPathComponent("config.toml")
      let token = UUID().uuidString
      let flags = ["doctor","--privacy","--monitor",token,"--json"]
      func sample(_ policy:String,_ at:Int) throws -> ObjectMap {
        try Data("approval_policy = \"\(policy)\"\n".utf8).write(to:file)
        let value = try EngineRouter.query(flags,now:at)
        return try XCTUnwrap(value["privacy"] as? ObjectMap)
      }
      let first = try sample("never",now)
      XCTAssertGreaterThan(first["reviewCount"] as? Int ?? 0,0)
      let change = try sample("on-request",now+30)
      let monitor = try XCTUnwrap(change["monitor"] as? ObjectMap)
      XCTAssertEqual(monitor["state"] as? String,"changed")
      XCTAssertFalse((change["support"] as? String ?? "").contains("→"))
      let single = try EngineRouter.query(["privacy","--json"],now:now+31)
      XCTAssertNil((single["privacy"] as? ObjectMap)?["monitor"])
      _ = try EngineRouter.query(["privacy","--forget",token,"--json"])
      for invalid in [["doctor","--monitor",token],["doctor","--privacy","--monitor","test"],
                      ["privacy","--refresh"],["privacy","--inspect","--watch"],["privacy","--watch","--samples","0"]] {
        XCTAssertThrowsError(try EngineRouter.command(invalid,now:now))
      }
    }
  }

  func testSummaryUsesOnlySharedCountsAndNeedsAnIdentity() throws {
    let meter = PrivacyMonitor(), token = UUID()
    func shared(_ time:Int,_ children:Int?,_ identity:String) -> ObjectMap {
      var e = AIPrivacyEvidence()
      e.observedAt = time
      e.activity["ollama"] = .init(processes:3,children:children)
      let report = AIPrivacyReport(evidence:e,platform:"Linux",scope:"shared",asOf:time,now:time,
        historical:false,detailed:true,tools:[:])
      return meter.observe(token,report:report,context:["host":"studio","machineID":identity],
        apps:report.json["apps"] as? [ObjectMap] ?? [],authorized:false)
    }
    let identity = String(repeating:"b",count:32)
    XCTAssertEqual(shared(now,1,"")["state"] as? String,"paused")
    XCTAssertEqual(shared(now,1,identity)["state"] as? String,"baseline")
    let change = shared(now+30,2,identity)
    XCTAssertEqual(change["differences"] as? Int,1)
    let row = try XCTUnwrap((change["rows"] as? [ObjectMap])?.first)
    XCTAssertEqual(row["value"] as? String,"1 → 2")
    let partial = shared(now+60,nil,identity)
    XCTAssertEqual(partial["compared"] as? Int,1)
    XCTAssertEqual(partial["differences"] as? Int,0)
  }
}
