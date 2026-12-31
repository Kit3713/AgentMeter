import Foundation
import XCTest
@testable import AgentMeterEngine

final class UpdateCenterTests:XCTestCase {
  typealias Row = ObjectMap
  let now = 1_800_000_000
  private var catalog:ReleaseCatalog {
    ReleaseCatalog(asOf:now-15,versions:["agentmeter":"2.0.0","codex":"1.2.1","claude":"1.2.0",
                                      "ollama":"0.9.0","llama.cpp":"b4020"])
  }
  private func observation(_ scope:String = "local",_ fresh:Bool = true) -> Row {
    let raw:Row = ["asOf":now,"platform":"Linux","version":"1.8.0","tools":[
      "codex":"1.2.0","claude":"1.2.0","ollama":"0.9.2","llama.cpp":"0.9.9","vllm":"1.0.0"]]
    return ["doctor":raw,"host":"fixture","machineID":FleetFixtures.south,"source":scope,
            "fresh":fresh,"freshUntil":now+40]
  }
  private func items(_ doc:Row) throws -> [String:Row] {
    let rows = try XCTUnwrap(doc["items"] as? [Row])
    let results = try rows.map { (try XCTUnwrap($0["id"] as? String),$0) }
    XCTAssertEqual(Set(results.map(\.0)).count,rows.count)
    return Dictionary(uniqueKeysWithValues:results)
  }

  func testInventoryStatusOrderingGuidesAndMissingEvidence() throws {
    try FleetFixtures.isolated {
      let context = UpdateCenter.Context(observation(),catalog:catalog,now:now)
      let panel = context.render(now:now)
      let all = try items(panel)
      XCTAssertEqual(all.count,9)
      XCTAssertEqual(panel["detected"] as? Int,6)
      XCTAssertEqual(panel["available"] as? Int,2)
      XCTAssertEqual(panel["attention"] as? Int,2)
      XCTAssertNil(context.review)
      XCTAssertEqual((panel["items"] as? [Row])?.prefix(2).compactMap { $0["id"] as? String },["agentmeter","codex"])
      for (id,status) in ["agentmeter":"unsupported","codex":"available","claude":"current","ollama":"ahead",
        "llama.cpp":"unknown","vllm":"unchecked","gemini":"unknown"] {
        XCTAssertEqual(all[id]?["state"] as? String,status,id)
      }
      let allowed = ["github.com","code.claude.com","developers.openai.com","geminicli.com",
                     "ollama.com","lmstudio.ai","docs.vllm.ai"]
      for (_,entry) in all {
        let guide = try XCTUnwrap(URL(string:try XCTUnwrap(entry["guideURL"] as? String)))
        XCTAssertEqual(guide.scheme,"https")
        XCTAssertTrue(allowed.contains(guide.host ?? ""))
        XCTAssertNil(guide.query)
      }
      XCTAssertNil(UpdateCenter.guideURL("file:///tmp"))
      let filtered = try items(context.render(now:now,only:"codex"))
      XCTAssertEqual(filtered.count,1)
      XCTAssertNotNil(filtered["codex"])
    }
  }

  func testAConnectionFailureDoesNotPromoteOldReleases() throws {
    try FleetFixtures.isolated {
      try HubRole.write(JSONEncoder().encode(catalog),ReleaseCatalog.file)
      let checked = try ReleaseCatalog.check(now:now,only:"codex") { _ in throw ReleaseHTTP.unavailable }
      let context = UpdateCenter.Context(observation("live"),catalog:checked,now:now)
      let panel = context.render(now:now)
      let tools = try items(panel)
      XCTAssertEqual(tools["codex"]?["state"] as? String,"failed")
      XCTAssertEqual(tools["codex"]?["checkedAt"] as? Int,now-15)
      XCTAssertEqual(tools["codex"]?["failedAt"] as? Int,now)
      XCTAssertEqual(tools["codex"]?["canDefer"] as? Bool,false)
      XCTAssertEqual(panel["available"] as? Int,1)
      XCTAssertEqual(panel["failed"] as? Int,1)
      XCTAssertEqual(panel["attention"] as? Int,2)
      XCTAssertEqual(tools["claude"]?["state"] as? String,"current")
      XCTAssertNil(context.review)
      XCTAssertTrue((panel["history"] as? [Row])?.isEmpty == true)
    }
  }

  func testOlderSummariesAndHistoricalSnapshotsNeverPresentLocalActions() throws {
    try FleetFixtures.isolated {
      let shared = UpdateCenter.Context(observation("shared"),catalog:catalog,now:now)
      XCTAssertEqual(try items(shared.render(now:now)).count,1)
      XCTAssertTrue(try items(shared.render(now:now,only:"codex")).isEmpty)
      XCTAssertNil(shared.review)
      for (source,fresh,clock) in [("cached",false,now),("shared",true,now+40),("live",false,now)] {
        let context = UpdateCenter.Context(observation(source,fresh),catalog:catalog,now:clock)
        let panel = context.render(now:clock)
        XCTAssertEqual(panel["historical"] as? Bool,true)
        XCTAssertEqual(panel["available"] as? Int,0)
        XCTAssertEqual(panel["canCheck"] as? Bool,false)
        for row in try items(panel).values {
          XCTAssertEqual(row["canDefer"] as? Bool,false)
          XCTAssertEqual(row["state"] as? String,"historical")
        }
        XCTAssertNil(context.review)
      }
    }
  }

  func testDeferralPreviewRestoreIdentityAndExactExpiry() throws {
    try FleetFixtures.isolated {
      func change(_ flags:[String],_ scope:String = "live",fresh:Bool = true) throws -> Row {
        let query = try DeveloperCheckOptions(flags,updatesOnly:true)
        let context = UpdateCenter.Context(observation(scope,fresh),catalog:catalog,now:now)
        return try query.preview(XCTUnwrap(query.change),context:context,center:context.render(now:now),at:now)
      }
      let plan = ["--defer","codex","--version","1.2.1"]
      let undo = ["--restore","codex","--version","1.2.1"]
      XCTAssertEqual(try change(plan)["state"] as? String,"preview")
      XCTAssertTrue(UpdateDeferral(at:now).saved.isEmpty)
      XCTAssertThrowsError(try change(plan+["--apply"],fresh:false))
      XCTAssertThrowsError(try change(["--defer","codex","--version","1.2.2","--apply"]))
      XCTAssertThrowsError(try change(undo+["--apply"]))
      XCTAssertEqual(try change(plan+["--apply"])["state"] as? String,"applied")
      let receipt = UpdateDeferral(at:now)
      let until = now+86400
      XCTAssertEqual(receipt.until(target:FleetFixtures.south,tool:"codex",version:"1.2.1"),until)
      for (host,version) in [(FleetFixtures.north,"1.2.1"),(FleetFixtures.south,"1.2.2"),("local","1.2.1")] {
        XCTAssertNil(receipt.until(target:host,tool:"codex",version:version))
      }
      let panel = UpdateCenter.Context(observation("cached"),catalog:catalog,now:now).render(now:now)
      XCTAssertEqual(panel["deferred"] as? Int,1)
      XCTAssertEqual(panel["available"] as? Int,1)
      XCTAssertEqual(try items(panel)["codex"]?["deferredUntil"] as? Int,until)
      XCTAssertFalse(UpdateDeferral(at:until-1).saved.isEmpty)
      XCTAssertTrue(UpdateDeferral(at:until).saved.isEmpty)
      XCTAssertThrowsError(try change(plan+["--apply"]))
      XCTAssertEqual(try change(undo)["state"] as? String,"preview")
      XCTAssertEqual(try change(undo+["--apply"])["state"] as? String,"applied")
      XCTAssertTrue(UpdateDeferral(at:now).saved.isEmpty)
    }
  }

  func testSelectedCLIIncludesOnlyTargetSourcesAndRejectsMixedActions() throws {
    try StorageDevices.$offline.withValue(true) {
      try FleetFixtures.isolated {
        let peer = FleetPeer(host:"builder",windows:false,models:false)
        try FleetHub.add(peer)
        var sample = FleetFixtures.report(peer.id,now)
        sample.agentMeterVersion = "0.9.1"
        try FleetHub.save(sample,for:peer)
        try HubRole.write(JSONEncoder().encode(catalog),ReleaseCatalog.file)
        let args = ["update","--machine","builder","--tool","agentmeter"]
        let data = try EngineRouter.query(args,now:now)
        XCTAssertNil(data["update"])
        XCTAssertNil(data["privacy"])
        XCTAssertTrue(try EngineRouter.output(args,result:data).contains("builder"))
        let center = try XCTUnwrap(data["updateCenter"] as? Row)
        XCTAssertEqual(try items(center)["agentmeter"]?["installed"] as? String,"0.9.1")
        XCTAssertEqual((center["history"] as? [Row])?.count,0)
        let preview = ["update","--machine","builder","--defer","agentmeter","--version","2.0.0"]
        let reviewed = try EngineRouter.query(preview,now:now)
        XCTAssertEqual((reviewed["preference"] as? Row)?["state"] as? String,"preview")
        let saved = try EngineRouter.query(preview+["--apply"],now:now)
        XCTAssertEqual((saved["updateCenter"] as? Row)?["deferred"] as? Int,1)
        for flags in [["doctor","--privacy","--refresh"],["doctor","--tool","codex"],
          ["doctor","--privacy","--tool","claude"],["doctor","--tool","unrecognized","--refresh"],
          ["doctor","--inspect","--refresh"],["doctor","--json","--json"],["update","--all","--tool","codex"],
          ["update","--all","--history"],["update","--machine","builder","--apply"],
          ["update","--machine","builder","--resume",UUID().uuidString,"--apply"],
          ["update","--machine","builder","--discard",UUID().uuidString,"--apply"],
          ["update","--tool","https://invalid.local"],["update","--machine","somewhere","--all"]] {
          XCTAssertThrowsError(try EngineRouter.query(flags,now:now),flags.joined(separator:" "))
        }
      }
    }
  }
}
