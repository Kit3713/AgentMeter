import Foundation
import XCTest
@testable import AgentMeterEngine

final class UpdateCenterChannelTests:XCTestCase {
  private let now = 1_800_000_000
  private let fixtures = ["grok":"2.0.99","grok-legacy":"1.0.122","grok-unified":"2.0.31",
    "grok-unified-windows":"2.0.25","agy":"0.0.1","agy-mac-arm64":"1.6.7",
    "agy-linux-x64":"1.6.9","agy-windows-x64":"1.6.10","antigravity":"2.43.1","antigravity-ide":"2.10.0"]

  private func view(_ platform:String,_ arch:String,_ versions:[String:String],source:String = "cached",
                    fresh:Bool = true,using catalog:ReleaseCatalog? = nil,at time:Int? = nil) -> ObjectMap {
    let t = time ?? now
    let raw:ObjectMap = ["platform":platform,"version":"0.9.3","tools":versions,
                         "system":DeveloperSystem(platform:platform,architecture:arch).json]
    let input:ObjectMap = ["doctor":raw,"host":source == "local" ? "This computer":"studio",
                           "source":source,"machineID":FleetFixtures.south,"fresh":fresh,
                           "freshUntil":now+300,"expiresAt":now+3600]
    let data = catalog ?? ReleaseCatalog(asOf:now-7,versions:fixtures)
    return UpdateCenter.Context(input,catalog:data,now:t).render(now:t)
  }

  private func item(_ center:ObjectMap,_ id:String) throws -> ObjectMap {
    try XCTUnwrap((center["items"] as? [ObjectMap])?.first { $0["id"] as? String == id })
  }

  func testPerPlatformStatusAndConsentMatchSelectedMachine() throws {
    try FleetFixtures.isolated {
      let versions = ["grok":"1.0.122","agy":"1.6.7","antigravity":"2.43.1","antigravity-ide":"2.7.0"]
      for source in ["local","live","cached"] {
        let mac = view("macOS","arm64",versions,source:source)
        let grok = try item(mac,"grok")
        XCTAssertEqual(grok["state"] as? String,"current")
        XCTAssertEqual(grok["latest"] as? String,"1.0.122")
        XCTAssertEqual(grok["canStart"] as? Bool,false)
        XCTAssertEqual(grok["checkedAt"] as? Int,now-7)
        XCTAssertTrue((grok["releaseSource"] as? String)?.contains("legacy") == true)
        XCTAssertTrue((grok["checkHint"] as? String)?.contains("3 Grok") == true)
        XCTAssertTrue((mac["checkHint"] as? String)?.contains(String(ReleaseHTTP.catalogs.count)) == true)
        let agy = try item(mac,"agy")
        XCTAssertEqual(agy["state"] as? String,"current")
        XCTAssertTrue((agy["checkHint"] as? String)?.contains("5 Google") == true)
        XCTAssertEqual(try item(mac,"antigravity")["state"] as? String,"current")
        let ide = try item(mac,"antigravity-ide")
        XCTAssertEqual(ide["state"] as? String,"available")
        XCTAssertEqual(ide["guideLabel"] as? String,source == "local" ? "Get installer…" : "Publisher guide")
        XCTAssertNotNil(ide["updateReason"])
        XCTAssertEqual(mac["available"] as? Int,1)
        let linux = view("Linux","x86_64",["grok":"2.0.30","agy":"1.6.9"],source:source)
        XCTAssertEqual(try item(linux,"grok")["state"] as? String,"available")
        XCTAssertEqual(try item(linux,"agy")["state"] as? String,"current")
        let windows = view("Windows","x86_64",["grok":"2.0.25.0","agy":"1.6.7"],source:source)
        XCTAssertEqual(try item(windows,"grok")["latest"] as? String,"2.0.25")
        XCTAssertEqual(try item(windows,"grok")["state"] as? String,"current")
        XCTAssertEqual(try item(windows,"agy")["latest"] as? String,"1.6.10")
      }
    }
  }

  func testUnverifiedChannelsOldReceiptsAndMissingArchitectureNeverInventAnUpgrade() throws {
    try FleetFixtures.isolated {
      let old = ReleaseCatalog(asOf:now-1,versions:["grok":"2.0.31","agy":"1.9.0"])
      for key in ["grok","agy"] {
        let panel = view("macOS","arm64",[key:"1.0.30"],using:old)
        let row = try item(panel,key)
        XCTAssertEqual(row["state"] as? String,"unchecked")
        XCTAssertNil(row["latest"])
        XCTAssertNil(row["checkedAt"])
        XCTAssertFalse(row["canDefer"] as? Bool == true)
      }
      let partial = view("Windows","arm64",["agy":"1.0.0","grok":"Unknown"])
      XCTAssertEqual(try item(partial,"agy")["state"] as? String,"manual")
      XCTAssertNil(try item(partial,"agy")["latest"])
      XCTAssertNil(try item(partial,"grok")["latest"])
      XCTAssertEqual(partial["available"] as? Int,0)
      let archives = view("macOS","arm64",["grok":"1.0.40"],fresh:false)
      XCTAssertEqual(try item(archives,"grok")["state"] as? String,"historical")
      XCTAssertFalse(try item(archives,"grok")["canStart"] as? Bool == true)
      let limited = view("macOS","arm64",["grok":"1.0.40"],source:"shared")
      XCTAssertEqual((limited["items"] as? [ObjectMap])?.count,1)
    }
  }

  func testFailedLegacyRefreshCannotChangeOtherChannelsOrDeferrals() throws {
    try FleetFixtures.isolated {
      try HubRole.write(JSONEncoder().encode(ReleaseCatalog(asOf:now-7,versions:fixtures)),ReleaseCatalog.file)
      try UpdateDeferral.change(target:FleetFixtures.south,tool:"grok",version:"1.0.122",restore:false,now:now)
      let prior = try item(view("macOS","arm64",["grok":"1.0.40"]),"grok")
      XCTAssertEqual(prior["deferredUntil"] as? Int,now+86400)
      let fresh = try ReleaseCatalog.check(now:now,only:"grok") { key in
        guard key != "grok-legacy" else {throw ReleaseHTTP.unavailable}
        return Data("2.0.32".utf8)
      }
      let legacy = try item(view("macOS","arm64",["grok":"1.0.40"],using:fresh),"grok")
      XCTAssertEqual(legacy["state"] as? String,"failed")
      XCTAssertEqual(legacy["failedAt"] as? Int,now)
      XCTAssertEqual(legacy["checkedAt"] as? Int,now-7)
      XCTAssertEqual(legacy["latest"] as? String,"1.0.122")
      XCTAssertEqual(legacy["canStart"] as? Bool,false)
      let other = try item(view("Linux","x86_64",["grok":"2.0.30"],using:fresh),"grok")
      XCTAssertEqual(other["state"] as? String,"available")
      XCTAssertNil(other["deferredUntil"])
      XCTAssertNil(other["failedAt"])
      XCTAssertEqual(other["checkedAt"] as? Int,now)
    }
  }

  func testLocalWaitEndsOnTheOriginalBoundaryAndDoesNotAffectRemoteViews() throws {
    try FleetFixtures.isolated {
      try ToolUpdate.reserve("grok",now:now)
      let versions = ["grok":"1.0.40","agy":"1.6.6"]
      let panel = view("macOS","arm64",versions,source:"local",at:now+30)
      XCTAssertEqual(try item(panel,"grok")["retryAt"] as? Int,now+120)
      XCTAssertNil(try item(panel,"agy")["retryAt"])
      XCTAssertTrue(UpdateCenter.text(["host":"This computer","source":"local","updateCenter":panel]).contains("Next review"))
      XCTAssertNil(try item(view("macOS","arm64",versions),"grok")["retryAt"])
      XCTAssertThrowsError(try ToolUpdate.reserve("grok",now:now+119))
      XCTAssertEqual(ToolUpdate.retries(at:now+119)["grok"],now+120)
      XCTAssertTrue(ToolUpdate.retries(at:now+120).isEmpty)
      XCTAssertNil(try item(view("macOS","arm64",versions,source:"local",at:now+120),"grok")["retryAt"])
    }
  }
}
