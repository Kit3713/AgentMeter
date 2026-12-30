import Foundation
import XCTest
@testable import AgentMeterEngine

final class ReleaseCatalogTests:XCTestCase {
  let now = 1_800_000_000
  let next = "9.3.1"
  let digest = String(repeating:"a",count:64)
  private var asset:String { "AgentMeter-\(next)-Linux-x86_64-CLI.tar.gz" }

  private func release(_ edit:(inout ObjectMap) -> Void = { _ in }) throws -> ReleaseCatalog {
    let base = "https://github.com/Kit3713/AgentMeter/releases"
    let file:ObjectMap = ["name":asset,"size":20,"state":"uploaded","digest":"sha256:"+digest,
                          "browser_download_url":"\(base)/download/v\(next)/\(asset)"]
    var info:ObjectMap = ["html_url":"\(base)/tag/v\(next)","tag_name":"v"+next,
                          "draft":false,"prerelease":false,"assets":[file]]
    edit(&info)
    var record = ReleaseCatalog(asOf:now)
    record.accept("agentmeter",data:try JSONSerialization.data(withJSONObject:info))
    return record
  }

  func testOnlyMatchingStableReleaseFilesAreOffered() throws {
    let record = try release()
    XCTAssertEqual(record.assets[asset],digest)
    XCTAssertTrue(record.recent(at:now))
    XCTAssertFalse(record.recent(at:now-6))
    XCTAssertFalse(record.recent(at:now+86400))
    for name in ["draft","prerelease"] {
      XCTAssertNil(try release { $0[name] = true }.versions["agentmeter"])
    }
    XCTAssertNil(try release { $0["tag_name"] = "v9.3.1-alpha.4" }.versions["agentmeter"])
    XCTAssertNil(try release { $0["html_url"] = "https://example.invalid/tag/v9.3.1" }.versions["agentmeter"])
    let wrong = try release { raw in
      var files = raw["assets"] as! [ObjectMap]
      files[0]["browser_download_url"] = "https://example.invalid"
      raw["assets"] = files
    }
    XCTAssertTrue(wrong.assets.isEmpty)
    XCTAssertTrue(try release { raw in
      let files = raw["assets"] as! [ObjectMap]; raw["assets"] = files+files
    }.assets.isEmpty)
    let unsigned = try release { raw in
      var files = raw["assets"] as! [ObjectMap]
      files[0]["digest"] = NSNull()
      raw["assets"] = files
    }
    XCTAssertEqual(unsigned.versions["agentmeter"],next)
    XCTAssertTrue(unsigned.assets.isEmpty)
    XCTAssertFalse(ReleaseHTTP.allowed(version:next,asset:"another.zip"))
    XCTAssertFalse(ReleaseHTTP.allowed(version:"09.3.1",asset:asset))
    XCTAssertFalse(ReleaseHTTP.allowed(version:next,asset:asset+"/extra"))
    XCTAssertTrue(ReleaseHTTP.allowed(version:next,asset:asset))
  }

  func testConservativeVersionEvidenceAndNoCrossToolMatches() throws {
    var record = ReleaseCatalog(asOf:now)
    func payload(_ object:ObjectMap) throws -> Data { try JSONSerialization.data(withJSONObject:object) }
    let release = try payload(["name":"@openai/codex","version":"0.99.0"])
    record.accept("codex",data:release)
    record.accept("claude",data:release)
    record.accept("gemini",data:try payload(["name":"@google/gemini-cli","version":"2.0.0-rc.1"]))
    record.accept("lmstudio",data:Data(#"<a href="/changelog/lmstudio-v0.4.32">Current release</a>"#.utf8))
    record.accept("mlx-lm",data:try payload(["info":["name":"mlx_lm","version":"0.14.0"]]))
    record.accept("vllm",data:try payload(["info":["name":"vllm","version":"0.8.5","yanked":true] as ObjectMap]))
    XCTAssertEqual(record.versions,["codex":"0.99.0","lmstudio":"0.4.32","mlx-lm":"0.14.0"])
    XCTAssertEqual(ReleaseVersion.compare("0.10.0","0.9.0"),1)
    XCTAssertEqual(ReleaseVersion.compare("0.9.0","0.9.0.0"),0)
    XCTAssertEqual(ReleaseVersion.compare("b6500","b6501"),-1)
    XCTAssertNil(ReleaseVersion.compare("6500","1.1.0"))
    XCTAssertNil(ReleaseVersion.compare("0.1.0-beta.1","0.1.0"))
    XCTAssertNil(ReleaseVersion.compare("0.9.0\n","0.9.0"))
  }

  func testUpdatesRequireAReviewableNewerDownloadAndCannotRunFromFixtures() throws {
    try FleetFixtures.isolated {
      try StorageDevices.$offline.withValue(true) {
        let record = try release()
        try HubRole.write(JSONEncoder().encode(record),ReleaseCatalog.file)
        XCTAssertEqual(ReleaseCatalog.saved(now:now),record)
        XCTAssertNil(ReleaseCatalog.saved(now:now+86400))
        XCTAssertThrowsError(try UpdateCommand.run(["--refresh"],now:now))
        XCTAssertThrowsError(try UpdateCommand.run(["--apply"],now:now))
        XCTAssertThrowsError(try UpdateCommand.run(["--version",next,"--sha256",digest,"--apply"],now:now))
        XCTAssertThrowsError(try UpdateCommand.run(["--version",next,"--sha256","abc","--apply"],now:now))
        XCTAssertThrowsError(try UpdateCommand.run(["--version",next,"--sha256",digest],now:now))
        let offline = try DeveloperDiagnostics.run(["--json"],now:now)
        let doc = try XCTUnwrap(offline["doctor"] as? ObjectMap)
        XCTAssertEqual((doc["tools"] as? [String:String])?.count,0)
        XCTAssertEqual(offline["host"] as? String,"This computer")
        XCTAssertFalse(String(describing:offline).contains(home.path))
        try HubRole.write(Data("not a release".utf8),ReleaseCatalog.file)
        XCTAssertNil(ReleaseCatalog.saved(now:now))
      }
    }
  }
}
