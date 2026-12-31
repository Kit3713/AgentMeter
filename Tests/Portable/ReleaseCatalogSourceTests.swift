import Foundation
import XCTest
@testable import AgentMeterEngine

/// No HTTP, provider requests or update handoffs. Concurrent callbacks receive
/// an explicit isolated EngineContext before accessing the synthetic cache.
final class ReleaseCatalogSourceTests:XCTestCase {
  private typealias Catalog = ReleaseCatalog
  private let now = 1_800_000_000
  private let app = "agentmeter"
  private let digest = String(repeating:"d",count:64)

  private final class Calls:@unchecked Sendable {
    private let lock = NSLock()
    private var keys = [String]()
    func record(_ key:String) { lock.lock(); keys.append(key); lock.unlock() }
    var sorted:[String] { lock.lock(); defer { lock.unlock() }; return keys.sorted() }
  }

  private func npm(_ id:String,_ version:String) throws -> Data {
    try JSONSerialization.data(withJSONObject:["name":try XCTUnwrap(Catalog.packages[id]),"version":version])
  }
  private func release(_ version:String,digest:String?) throws -> Data {
    let url = "https://github.com/Kit3713/AgentMeter/releases"
    let name = "AgentMeter-\(version)-Linux-x86_64-CLI.tar.gz"
    var asset:ObjectMap = ["name":name,"size":1024,"state":"uploaded",
                           "browser_download_url":"\(url)/download/v\(version)/\(name)"]
    asset["digest"] = digest.map { "sha256:" + $0 }
    let response:ObjectMap = ["html_url":"\(url)/tag/v\(version)","tag_name":"v"+version,
                              "draft":false,"prerelease":false,"assets":[asset]]
    return try JSONSerialization.data(withJSONObject:response)
  }

  func testExplicitSelectedRefreshAndLegacyExpiryAreIndependent() throws {
    try FleetFixtures.isolated {
      let old = now-100, requests = Calls()
      let initial = Catalog(asOf:old,versions:["codex":"1.1.0","claude":"2.0.1"])
      try HubRole.write(JSONEncoder().encode(initial),Catalog.file)
      XCTAssertEqual(Catalog.saved(now:now),initial)
      XCTAssertEqual(initial.checkedAt("claude"),old)
      XCTAssertNil(initial.checkedAt("gemini"))
      let data = try npm("codex","1.2.0")
      let result = try Catalog.check(now:now,only:"codex") { key in requests.record(key); return data }
      XCTAssertEqual(requests.sorted,["codex"])
      XCTAssertEqual(result.versions,["codex":"1.2.0","claude":"2.0.1"])
      XCTAssertEqual(result.checkedAt("codex"),now)
      XCTAssertEqual(result.checkedAt("claude"),old)
      XCTAssertEqual(Catalog.saved(now:now),result)
      let committed = try Data(contentsOf:Catalog.file)
      let older = try XCTUnwrap(Catalog.saved(now:old+Catalog.lifetime))
      XCTAssertEqual(older.versions,["codex":"1.2.0"])
      XCTAssertEqual(older.checkedAt("codex"),now)
      XCTAssertNil(older.checkedAt("claude"))
      XCTAssertNil(Catalog.saved(now:now+Catalog.lifetime))
      XCTAssertEqual(try Data(contentsOf:Catalog.file),committed)
      for id in ["","all","CODEX","custom-tag","codex/1","https://example.invalid"] {
        XCTAssertThrowsError(try Catalog.check(now:now,only:id) { key in requests.record(key); return data })
      }
      XCTAssertThrowsError(try Catalog.check(now:Int.max,only:"codex") { key in requests.record(key); return data })
      XCTAssertEqual(requests.sorted,["codex"])
      XCTAssertEqual(try Data(contentsOf:Catalog.file),committed)
    }
  }

  func testEveryFailureRetainsOnlyItsOwnRecentEvidenceUntilIndependentExpiry() throws {
    try FleetFixtures.isolated {
      let old = now-30, calls = Calls()
      let github = try release("9.3.1",digest:digest)
      let sdk = try npm("codex","0.99.0")
      _ = try Catalog.check(now:old,only:app) { _ in github }
      let batch = try Catalog.check(now:now) { id in
        calls.record(id)
        switch id {
        case "codex","claude": return sdk  // Claude receives another tool's metadata.
        case "ollama": return Data("not-json".utf8)
        default: throw ReleaseHTTP.unavailable
        }
      }
      XCTAssertEqual(calls.sorted,ReleaseHTTP.catalogs.keys.sorted())
      XCTAssertEqual(batch.versions,[app:"9.3.1","codex":"0.99.0"])
      XCTAssertEqual(batch.checkedAt(app),old)
      XCTAssertEqual(batch.failedAt(app),now)
      XCTAssertEqual(batch.assets.values.first,digest)
      XCTAssertNil(batch.failedAt("codex"))
      XCTAssertEqual(batch.failedAt("claude"),now)
      XCTAssertNil(batch.checkedAt("claude"))
      XCTAssertEqual(batch.failedAt("ollama"),now)
      XCTAssertEqual(batch.appReceipt(at:now)?.asOf,old)
      let expired = try XCTUnwrap(Catalog.saved(now:old+Catalog.lifetime))
      XCTAssertEqual(expired.versions,["codex":"0.99.0"])
      XCTAssertTrue(expired.assets.isEmpty)
      XCTAssertNil(expired.appReceipt(at:old+Catalog.lifetime))
      XCTAssertEqual(expired.failedAt(app),now)
      let recovery = try Catalog.check(now:now+2,only:app) { _ in github }
      XCTAssertNil(recovery.failedAt(app))
      XCTAssertEqual(recovery.checkedAt(app),now+2)
      XCTAssertEqual(recovery.failedAt("ollama"),now)
      XCTAssertEqual(recovery.checkedAt("codex"),now)
      let last = try XCTUnwrap(Catalog.saved(now:now+Catalog.lifetime))
      XCTAssertNil(last.failedAt("ollama"))
      XCTAssertEqual(last.versions,[app:"9.3.1"])
    }
  }

  func testFailureOnlyReceiptPersistsAndStrictAppRefreshNeverUsesFallback() throws {
    try FleetFixtures.isolated {
      let failed = try Catalog.check(now:now,only:app) { _ in throw ReleaseHTTP.unavailable }
      XCTAssertEqual(failed.failedAt(app),now)
      XCTAssertNil(failed.checkedAt(app))
      XCTAssertTrue(failed.versions.isEmpty)
      XCTAssertNil(failed.appReceipt(at:now))
      XCTAssertEqual(Catalog.saved(now:now),failed)
      XCTAssertNil(Catalog.saved(now:now+Catalog.lifetime))
      let github = try release("9.4.0",digest:digest)
      let cached = try Catalog.check(now:now+1,only:app) { _ in github }
      XCTAssertNil(cached.failedAt(app))
      let old = try Data(contentsOf:Catalog.file)
      let calls = Calls()
      XCTAssertThrowsError(try Catalog.refresh(now:now+2,agentMeterOnly:true) { key in
        calls.record(key)
        throw ReleaseHTTP.unavailable
      })
      XCTAssertThrowsError(try Catalog.refresh(now:now+3,agentMeterOnly:true) { key in
        calls.record(key)
        return Data("{}".utf8)
      })
      let noDigest = try release("9.4.1",digest:nil)
      let fresh = try Catalog.refresh(now:now+4,agentMeterOnly:true) { key in calls.record(key); return noDigest }
      XCTAssertEqual(calls.sorted,[app,app,app])
      XCTAssertEqual(fresh.versions,[app:"9.4.1"])
      XCTAssertTrue(fresh.assets.isEmpty)
      XCTAssertEqual(try Data(contentsOf:Catalog.file),old)
      let changed = try Catalog.check(now:now+5,only:app) { _ in noDigest }
      XCTAssertTrue(changed.assets.isEmpty)
      XCTAssertTrue(Catalog.saved(now:now+5)?.assets.isEmpty == true)
    }
  }

  func testStandaloneAppEvidenceCannotBorrowTheTimestampOfAnotherTool() throws {
    try FleetFixtures.isolated {
      let github = try release("9.4.0",digest:digest), codex = try npm("codex","0.99.1")
      _ = try Catalog.check(now:now,only:app) { _ in github }
      _ = try Catalog.check(now:now+20,only:app) { _ in throw ReleaseHTTP.unavailable }
      let combined = try Catalog.check(now:now+30,only:"codex") { _ in codex }
      let newerApp = Catalog(asOf:now+10,versions:[app:"9.4.1","codex":"0.1.0"])
      try HubRole.write(JSONEncoder().encode(newerApp),UpdateCommand.file)
      let selected = try XCTUnwrap(UpdateCommand.latest(now:now+30))
      XCTAssertEqual(selected.versions,[app:"9.4.1"])
      XCTAssertEqual(selected.asOf,now+10)
      XCTAssertTrue(selected.assets.isEmpty)
      XCTAssertNil(UpdateCommand.latest(now:now+10+Catalog.lifetime))
      let merged = combined.includingApp(newerApp,at:now+30)
      XCTAssertEqual(UpdateCenter.catalog(at:now+30),merged)
      XCTAssertEqual(merged.versions,["codex":"0.99.1",app:"9.4.1"])
      XCTAssertEqual(merged.checkedAt("codex"),now+30)
      XCTAssertEqual(merged.failedAt(app),now+20)
      XCTAssertEqual(merged.appReceipt(at:now+30)?.asOf,now+10)
      XCTAssertTrue(merged.assets.isEmpty)
      let preview = try StorageDevices.$offline.withValue(true) {
        try EngineRouter.query(["update","--tool",app,"--json"],now:now+30)
      }
      let center = try XCTUnwrap(preview["updateCenter"] as? ObjectMap)
      let items = try XCTUnwrap(center["items"] as? [ObjectMap])
      XCTAssertEqual(items.count,1)
      XCTAssertEqual(items.first?["state"] as? String,"failed")
      XCTAssertEqual(items.first?["checkedAt"] as? Int,now+10)
      XCTAssertEqual(items.first?["failedAt"] as? Int,now+20)
      XCTAssertEqual(items.first?["latest"] as? String,"9.4.1")
      XCTAssertNil(preview["update"])
      let recovered = merged.includingApp(Catalog(asOf:now+21,versions:[app:"9.4.2"]),at:now+30)
      XCTAssertNil(recovered.failedAt(app))
      XCTAssertEqual(recovered.checkedAt(app),now+21)
      XCTAssertEqual(recovered.includingApp(newerApp,at:now+30),recovered)
      XCTAssertNil(recovered.appReceipt(at:now+21+Catalog.lifetime))
      XCTAssertNotNil(recovered.includingApp(newerApp,at:now+21+Catalog.lifetime).versions["codex"])
    }
  }

  func testSimultaneousSelectedWritersKeepAllIndependentResults() throws {
    try FleetFixtures.isolated {
      let profile = try XCTUnwrap(EngineContext.active)
      let stamp = now, requests = Calls(), ids = ReleaseHTTP.catalogs.keys.sorted()
      let payloads = try Catalog.packages.keys.reduce(into:[String:Data]()) { values,key in
        values[key] = try npm(key,"1.0.0")
      }
      DispatchQueue.concurrentPerform(iterations:ids.count) { i in
        EngineContext.$active.withValue(profile) {
          let id = ids[i]
          do {
            _ = try Catalog.check(now:stamp,only:id) { key in
              guard let payload = payloads[key] else { throw ReleaseHTTP.unavailable }
              return payload
            }
            requests.record(id)
          } catch { requests.record("failed") }
        }
      }
      XCTAssertEqual(requests.sorted,ids)
      let receipt = try XCTUnwrap(Catalog.saved(now:stamp))
      for id in ids {
        if payloads[id] == nil { XCTAssertEqual(receipt.failedAt(id),stamp,id) }
        else { XCTAssertEqual(receipt.checkedAt(id),stamp,id) }
      }
    }
  }

  func testEarlierRequestFinishingLastPreservesIndependentAndNewerSuccesses() throws {
    try FleetFixtures.isolated {
      let context = try XCTUnwrap(EngineContext.active)
      let stamp = now
      let old = try npm("codex","1.1.0"), current = try npm("codex","1.2.0"), second = try npm("claude","2.1.0")
      // The first reader has started but its response has not arrived. Other
      // refreshes must be able to publish without waiting for that response.
      _ = try Catalog.check(now:stamp,only:"codex") { _ in
        try EngineContext.$active.withValue(context) {
          _ = try Catalog.check(now:stamp+6,only:"claude") { _ in second }
          _ = try Catalog.check(now:stamp+7,only:"codex") { _ in current }
        }
        return old
      }
      let result = try XCTUnwrap(Catalog.saved(now:now+7))
      XCTAssertEqual(result.versions,["codex":"1.2.0","claude":"2.1.0"])
      XCTAssertEqual(result.checkedAt("codex"),now+7)
      XCTAssertEqual(result.checkedAt("claude"),now+6)
      XCTAssertNil(result.failedAt("codex"))
    }
  }

  func testLateFailureDoesNotInvalidateNewerEvidenceAndLateSuccessCannotHideFailure() throws {
    try FleetFixtures.isolated {
      let context = try XCTUnwrap(EngineContext.active)
      let stamp = now, sdk = try npm("codex","1.2.3")
      _ = try Catalog.check(now:stamp,only:"codex") { _ in
        try EngineContext.$active.withValue(context) {
          _ = try Catalog.check(now:stamp+1,only:"codex") { _ in sdk }
        }
        throw ReleaseHTTP.unavailable
      }
      XCTAssertNil(Catalog.saved(now:now+1)?.failedAt("codex"))
      let latest = try Catalog.check(now:stamp+2,only:"codex") { _ in
        try EngineContext.$active.withValue(context) {
          _ = try Catalog.check(now:stamp+3,only:"codex") { _ in throw ReleaseHTTP.unavailable }
        }
        return sdk
      }
      XCTAssertEqual(latest.checkedAt("codex"),now+2)
      XCTAssertEqual(latest.failedAt("codex"),now+3)
      XCTAssertEqual(Catalog.saved(now:now+3),latest)
    }
  }

  func testInvalidPerSourceMetadataCannotFreshenReceipts() throws {
    try FleetFixtures.isolated {
      let base:ObjectMap = ["asOf":now,"versions":["codex":"1.0.0"],"assets":[String:String]()]
      for fields:ObjectMap in [
        ["checked":["unknown":now]], ["checked":["codex":now+1]], ["checked":["codex":now-10]],
        ["checked":["codex":true]], ["checked":["codex":now],"failed":["codex":now-1]],
        ["checked":["codex":now],"failed":["arbitrary":now]], ["failed":["codex":now]],
        ["assets":["AgentMeter-1.0.0-macOS-arm64.pkg":digest]]
      ] {
        let raw = base.merging(fields,uniquingKeysWith:{ _,new in new })
        try HubRole.write(JSONSerialization.data(withJSONObject:raw),Catalog.file)
        XCTAssertNil(Catalog.saved(now:now))
      }
      try HubRole.write(Data(repeating:65,count:16385),Catalog.file)
      XCTAssertNil(Catalog.saved(now:now))
      try StorageDevices.$offline.withValue(true) {
        XCTAssertThrowsError(try Catalog.check(now:now,only:app))
        XCTAssertThrowsError(try Catalog.refresh(now:now,agentMeterOnly:true))
      }
    }
  }
}
