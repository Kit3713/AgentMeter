import Dispatch
import Foundation
import XCTest
@testable import AgentMeterEngine

final class WindowsToolUpgradeTests:XCTestCase {
  private typealias Upgrade = WindowsToolUpgrade
  private let official = "Microsoft.Winget.Source_8wekyb3d8bbwe"
  private let manager = URL(fileURLWithPath:"/synthetic/WindowsApps/AppInstaller/winget.exe")

  func testUpdaterEnvironmentUsesOnlyKnownDirectories() {
    let env = Upgrade.environment(system:"C:\\Windows",profile:"D:\\Synthetic",programs:"C:\\Program Files")
    XCTAssertEqual(Set(env.keys),["SystemRoot","WINDIR","PATH","USERPROFILE","PROGRAMFILES",
                                  "LOCALAPPDATA","APPDATA","TEMP","TMP"])
    XCTAssertEqual(env["PATH"],"C:\\Windows\\System32")
    XCTAssertEqual(env["TEMP"],"D:\\Synthetic\\AppData\\Local\\Temp")
    XCTAssertEqual(env["TMP"],env["TEMP"])
    XCTAssertEqual(env["PROGRAMFILES"],"C:\\Program Files")
  }

  private func source(_ changes:ObjectMap = [:]) throws -> Data {
    var row:ObjectMap = ["Name":"winget","Type":"Microsoft.PreIndexed.Package",
      "Arg":"https://cdn.winget.microsoft.com/cache","Identifier":official,"Data":official,
      "TrustLevel":["StoreOrigin","Trusted"],"Explicit":false]
    row.merge(changes) { _,new in new }
    return try JSONSerialization.data(withJSONObject:row)
  }

  func testOnlyFixedPortablePackageArguments() throws {
    let allowed = ["grok":"xAI.GrokBuild","agy":"Google.AntigravityCLI",
      "claude":"Anthropic.ClaudeCode","codex":"OpenAI.Codex","copilot":"GitHub.Copilot"]
    for (id,package) in allowed {
      XCTAssertTrue(Upgrade.known(id))
      let args = try XCTUnwrap(Upgrade.arguments(id))
      XCTAssertEqual(args,["upgrade","--id",package,"--exact","--source","winget",
        "--scope","user","--installer-type","portable","--skip-dependencies","--silent",
        "--disable-interactivity","--authentication-mode","silent"])
      XCTAssertTrue(ToolUpdate.validMethod("winget",tool:id))
    }
    for id in ["","codex-desktop","chatgpt","cursor","claude-desktop","Copilot","grok --all",
               "grok\n","--force","OpenAI.Codex","../bin/winget.exe","codex\u{0}"] {
      XCTAssertFalse(Upgrade.known(id))
      XCTAssertNil(Upgrade.arguments(id))
    }
  }

  func testCatalogNameAloneCannotSelectAnUpgradeSource() throws {
    XCTAssertTrue(Upgrade.officialSource(try source()))
    let newer = ["fullIdentity":official,"deltaIdentity":"Microsoft.Winget.Source.Delta_8wekyb3d8bbwe",
                 "baselineIdentity":"Microsoft.Winget.Source.Baseline_8wekyb3d8bbwe"]
    let encoded = try JSONSerialization.data(withJSONObject:newer)
    XCTAssertTrue(Upgrade.officialSource(try source(["Data":String(decoding:encoded,as:UTF8.self)])))
    for changed:ObjectMap in [["Name":"other"],["Identifier":"other"],["Arg":"https://example.invalid/cache"],
                              ["Type":"Microsoft.Rest"],["Data":"other"],["TrustLevel":["Trusted"]],
                              ["TrustLevel":["Trusted","Trusted"]],["TrustLevel":"Trusted"],
                              ["Data":"{\"fullIdentity\":\"\(official)\",\"extra\":\"other\"}"]] {
      XCTAssertFalse(Upgrade.officialSource(try source(changed)))
    }
    XCTAssertFalse(Upgrade.officialSource(try source()+source()))
    XCTAssertFalse(Upgrade.officialSource(Data(repeating:32,count:8193)))
  }

  func testReviewIsBoundToTheInstallationBeforeAndAfterCatalogCheck() throws {
    let item = Upgrade.Candidate(manager:manager,version:"1.2.3")
    var lookups = 0
    let approved = try Upgrade.reviewed("codex",installed:"1.2.3",lookup:{
      lookups += 1
      return item
    },inspect:{ program in
      XCTAssertEqual(program,self.manager)
      return try source()
    })
    XCTAssertEqual(lookups,2)
    XCTAssertEqual(approved.0,manager)
    XCTAssertEqual(approved.1,Upgrade.arguments("codex"))
    for replacement:Upgrade.Candidate? in [nil,.init(manager:manager,version:"1.2.4"),
        .init(manager:URL(fileURLWithPath:"/synthetic/other.exe"),version:"1.2.3")] {
      lookups = 0
      XCTAssertThrowsError(try Upgrade.reviewed("codex",installed:"1.2.3",lookup:{
        lookups += 1
        return lookups == 1 ? item : replacement
      },inspect:{ _ in try source() }))
    }
    for input in ["Unknown","v1.2.3","1.2.2","1.2.3 --all","1.2.3\n"] {
      XCTAssertThrowsError(try Upgrade.reviewed("codex",installed:input,lookup:{ item },inspect:{ _ in
        XCTFail("A mismatched or unverified version cannot reach the source check")
        return Data()
      }))
    }
    XCTAssertThrowsError(try Upgrade.reviewed("codex",installed:"1.2.3",lookup:{ item },
      inspect:{ _ in try source(["Identifier":"other"]) }))
    // The injected review never starts a process, even on Windows.
    try FleetFixtures.isolated {
      XCTAssertFalse(Upgrade.supports("codex",installed:"1.2.3"))
    }
  }

  func testRapidFailureIsBlockedAndCannotReuseTheReview() throws {
    try FleetFixtures.isolated {
      let now = 1_800_000_000
      typealias Review = ToolUpdateCommand
      let inspect:(String) throws -> (String,ToolUpdate.Launch) = { _ in ("1.0.116",ToolUpdate.Launch("winget")) }
      var requests = 0
      let launch:(Review.Receipt) throws -> Void = { _ in
        try ToolUpdate.request { done in
          requests += 1
          done(Int32(bitPattern:0x8a150000))
        }
      }
      let preview = try Review.local(Review.Options(["--start","grok","--json"]),now:now,
                                     inspect:inspect,launch:launch)
      XCTAssertEqual(requests,0)
      let approved = try Review.Options(["--start","grok","--review",preview.id,"--apply","--json"])
      XCTAssertThrowsError(try Review.local(approved,now:now+1,inspect:inspect,launch:launch)) { error in
        XCTAssertEqual((error as? EngineFailure)?.code,2)
        XCTAssertTrue(error.localizedDescription.contains("exited unsuccessfully"))
      }
      XCTAssertEqual(Review.recent(now:now+1).first?.state,.blocked)
      XCTAssertThrowsError(try Review.local(approved,now:now+2,inspect:inspect,launch:launch))
      XCTAssertEqual(requests,1)
    }
  }

  func testLaunchErrorImmediateSuccessAndLateExitRemainDistinct() throws {
    XCTAssertThrowsError(try ToolUpdate.request { _ in throw EngineFailure("private launch detail") }) { error in
      XCTAssertEqual((error as? EngineFailure)?.message,ToolUpdate.unavailable.message)
    }
    XCTAssertNoThrow(try ToolUpdate.request { done in done(0) })
    XCTAssertThrowsError(try ToolUpdate.request { done in done(1) })
    var later:(@Sendable (Int32) -> Void)?
    let started = DispatchTime.now()
    try ToolUpdate.request { later = $0 }
    XCTAssertGreaterThanOrEqual(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds,200_000_000)
    // A delayed result is unconfirmed. It must not change a later request.
    try XCTUnwrap(later)(2)
    XCTAssertNoThrow(try ToolUpdate.request { done in done(0) })
  }
}
