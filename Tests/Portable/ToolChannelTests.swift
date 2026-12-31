import Foundation
import XCTest
@testable import AgentMeterEngine

/// Synthetic publisher replies and inert local installations only.
final class ToolChannelTests:XCTestCase {
  private let now = 1_800_000_000

  func testAgyRequiresExactPlatformAndValidatedManifest() throws {
    let targets = [
      ("macOS","arm64","agy-mac-arm64","darwin-arm/cli_mac_arm64.tar.gz"),
      ("macOS","x86_64","agy-mac-x64","darwin-x64/cli_mac_x64.tar.gz"),
      ("Linux","arm64","agy-linux-arm64","linux-arm/cli_linux_arm64.tar.gz"),
      ("Linux","x86_64","agy-linux-x64","linux-x64/cli_linux_x64.tar.gz"),
      ("Windows","x86_64","agy-windows-x64","windows-x64/cli_windows_x64.exe")
    ]
    let sha = String(repeating:"a",count:128)
    let prefix = "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.7-1234567890/"
    XCTAssertEqual(Set(ReleaseCatalog.channelKeys("agy")),Set(targets.map { $0.2 }))
    XCTAssertEqual(Set(ReleaseCatalog.channelKeys(nil)),Set(ReleaseHTTP.catalogs.keys))
    XCTAssertTrue(ReleaseCatalog.channelKeys("unsupported").isEmpty)
    XCTAssertFalse(UpdateCenter.sources.contains("agy-mac-arm64"))
    XCTAssertThrowsError(try DeveloperCheckOptions(["--refresh","--tool","grok-legacy"],updatesOnly:true))
    XCTAssertThrowsError(try DeveloperCheckOptions(["--refresh","--tool","agy-mac-arm64"],updatesOnly:true))

    var packets = [String:Data]()
    for (platform,arch,key,suffix) in targets {
      let system = DeveloperSystem(platform:platform,architecture:arch)
      let raw:ObjectMap = ["system":system.json,"platform":platform,"version":"0.9.3","tools":["agy":"1.6.6"]]
      XCTAssertEqual(ReleaseCatalog.channel("agy",installed:"1.6.6",doctor:raw),key)
      XCTAssertEqual(ReleaseCatalog.channel("agy",installed:"Unknown",doctor:raw),key)
      var response = ["version":"1.6.7","url":prefix+suffix,"sha512":sha]
      let valid = try JSONSerialization.data(withJSONObject:response)
      packets[key] = valid
      for (_,_,other,_) in targets where other != key {
        var sample = ReleaseCatalog(asOf:now)
        sample.accept(other,data:valid)
        XCTAssertNil(sample.versions[other])
      }
      for (field,invalid) in [("url",prefix+suffix+"?other=1"),("url","https://unverified.invalid/"+suffix),
                              ("version","1.6.8"),("sha512",String(sha.dropLast())),("sha512",String(repeating:"q",count:128))] {
        var sample = ReleaseCatalog(asOf:now)
        let previous = response[field]
        response[field] = invalid
        sample.accept(key,data:try JSONSerialization.data(withJSONObject:response))
        XCTAssertNil(sample.versions[key])
        response[field] = previous
      }
      let report = DeveloperDiagnostics.render(raw,now:now,catalog:[key:"1.6.7","agy":"0.1.2"])
      let item = try XCTUnwrap((report["rows"] as? [ObjectMap])?.first { $0["title"] as? String == "Antigravity CLI" })
      XCTAssertEqual(item["state"] as? String,"update")
      XCTAssertTrue((item["note"] as? String)?.contains("1.6.7") == true)
    }
    let windows = DeveloperSystem(platform:"Windows",architecture:"x86_64")
    let mixed:ObjectMap = ["platform":"macOS","system":windows.json]
    XCTAssertNil(ReleaseCatalog.channel("agy",installed:"1.6.6",doctor:mixed))
    XCTAssertNil(ReleaseCatalog.channel("agy",installed:"1.6.6",doctor:["platform":"macOS"]))
    XCTAssertNil(ReleaseCatalog.channel("agy",installed:"1.6.6",platform:"Windows",architecture:"arm64"))
    let fixed = packets
    try FleetFixtures.isolated {
      let record = try ReleaseCatalog.check(now:now,only:"agy") { key in
        guard let packet = fixed[key] else { throw ReleaseHTTP.unavailable }
        return packet
      }
      XCTAssertEqual(record.versions,fixed.mapValues { _ in "1.6.7" })
      XCTAssertFalse(String(decoding:try JSONEncoder().encode(record),as:UTF8.self).contains("googleapis"))
    }
  }

  func testOnlyStrictPublisherVersionsWithinTheInstalledLine() {
    func lookup(_ id:String,_ version:String?,_ platform:String) -> String? {
      ReleaseCatalog.channel(id,installed:version,platform:platform)
    }
    XCTAssertEqual(lookup("grok","1.0.122","macOS"),"grok-legacy")
    XCTAssertEqual(lookup("grok","2.0.31","Linux"),"grok-unified")
    XCTAssertEqual(lookup("grok","2.0.31.0","Windows"),"grok-unified-windows")
    for version in [nil,"Unknown","2.0","3.1.4","0.1.2","2.0.31-beta","1.2.3.4","1.2.3/project"] {
      XCTAssertNil(lookup("grok",version,"macOS"))
    }
    for id in ["antigravity","antigravity-ide"] {
      XCTAssertEqual(lookup(id,"1.0.122","macOS"),id)
    }
    for channel in ReleaseCatalog.GrokChannel.allCases {
      let key = channel.rawValue
      let version = channel == .legacy ? "1.0.122" : "2.0.31"
      let wrong = channel == .legacy ? "2.0.31" : "1.0.122"
      for text in ["",wrong,"v"+version,version+"-alpha",version+".0",version+" ",version+"\n\n",
                   version+"\n"+wrong,"2.0.001","3.1.0","2.0.0\u{0}","<a>"+version+"</a>"] {
        var bad = ReleaseCatalog(asOf:now)
        bad.accept(key,data:Data(text.utf8))
        XCTAssertNil(bad.versions[key],text)
      }
      for suffix in ["","\n","\r\n"] {
        var good = ReleaseCatalog(asOf:now)
        good.accept(key,data:Data((version+suffix).utf8))
        XCTAssertEqual(good.versions[key],version)
      }
      XCTAssertFalse(ReleaseCatalog(asOf:now,versions:[key:wrong]).recent(at:now))
    }
  }

  func testIndependentChecksExcludeObsoleteCaskAndCrossedFeed() throws {
    try FleetFixtures.isolated {
      let old = ReleaseCatalog(asOf:now-30,versions:["grok":"2.0.31","claude":"2.0.3"])
      try HubRole.write(JSONEncoder().encode(old),ReleaseCatalog.file)
      XCTAssertEqual(ReleaseCatalog.saved(now:now)?.versions["claude"],"2.0.3")
      let record = try ReleaseCatalog.check(now:now,only:"grok") { id in
        switch id {
        case "grok-legacy": return Data("1.0.122".utf8)
        case "grok-unified": return Data("2.0.31\n".utf8)
        case "grok-unified-windows": return Data("2.0.25\n".utf8)
        default: throw ReleaseHTTP.unavailable
        }
      }
      let retry = try ReleaseCatalog.check(now:now+5,only:"grok") { id in
        Data((id == "grok-legacy" ? "2.0.45" : "2.0.32").utf8)
      }
      XCTAssertEqual(retry.failedAt("grok-legacy"),now+5)
      XCTAssertEqual(retry.checkedAt("grok-legacy"),now)
      XCTAssertEqual(retry.versions["grok-legacy"],"1.0.122")
      XCTAssertEqual(retry.checkedAt("grok-unified"),now+5)
      XCTAssertNil(retry.failedAt("grok-unified"))
      XCTAssertEqual(retry.checkedAt("claude"),now-30)

      func diagnostic(_ installed:String,_ host:String,_ latest:[String:String]) throws -> ObjectMap {
        let raw:ObjectMap = ["version":"0.9.3","platform":host,"tools":["grok":installed]]
        let result = DeveloperDiagnostics.render(raw,now:now,catalog:latest)
        let rows = try XCTUnwrap(result["rows"] as? [ObjectMap])
        return try XCTUnwrap(rows.first { $0["title"] as? String == "Grok CLI" })
      }
      XCTAssertEqual(try diagnostic("1.0.40","macOS",record.versions)["state"] as? String,"update")
      XCTAssertEqual(try diagnostic("1.0.122","macOS",record.versions)["state"] as? String,"ok")
      XCTAssertEqual(try diagnostic("1.0.122","macOS",old.versions)["state"] as? String,"unknown")
      XCTAssertEqual(try diagnostic("1.0.122","macOS",["grok-legacy":"2.0.31"])["state"] as? String,"unknown")
      XCTAssertEqual(try diagnostic("2.0.30","Linux",record.versions)["state"] as? String,"update")
      XCTAssertEqual(try diagnostic("2.0.30","Windows",record.versions)["state"] as? String,"ok")
      XCTAssertEqual(try diagnostic("Unknown","macOS",record.versions)["state"] as? String,"unknown")
    }
  }

  #if os(macOS) || os(Linux)
  func testActiveCaskLaunchersRequireMatchingInstallationReceipts() throws {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:root) }
    func write(_ name:String,_ value:String = "inert") throws {
      let file = root.appendingPathComponent(name)
      try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
      try Data(value.utf8).write(to:file)
      try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:file.path)
    }
    func link(_ name:String,_ path:String) throws {
      let url = root.appendingPathComponent("bin/"+name)
      try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
      try fm.createSymbolicLink(atPath:url.path,withDestinationPath:"../"+path)
    }
    let cli = "Caskroom/antigravity-cli/"
    let wrapper = cli+"1.6.7,12345678/.homebrew-command-wrappers/agy"
    try write(wrapper)
    try link("agy",wrapper)
    let receipt = cli+".metadata/INSTALL_RECEIPT.json"
    try write(receipt,#"{"source":{"tap":"homebrew/cask","version":"1.6.7,12345678"}}"#)
    XCTAssertNil(DeveloperTools.linkedCask("agy",under:root))
    try write(cli+"1.6.7,12345678/antigravity")
    XCTAssertEqual(DeveloperTools.linkedCask("agy",under:root),"1.6.7")
    try write(receipt,#"{"source":{"tap":"homebrew/cask","version":"1.6.7,88888888"}}"#)
    XCTAssertNil(DeveloperTools.linkedCask("agy",under:root))
    #if os(macOS)
    let platform = "macos"
    #else
    let platform = "linux"
    #endif
    let grok = "Caskroom/grok-build/"
    let active = grok+"2.0.31/agent-host-2.0.31-"+platform+"-aarch64"
    try write(active)
    try link("grok",active)
    XCTAssertNil(DeveloperTools.linkedCask("grok",under:root))
    try write(grok+".metadata/INSTALL_RECEIPT.json",#"{"source":{"tap":"homebrew/cask","version":"2.0.31"}}"#)
    XCTAssertEqual(DeveloperTools.linkedCask("grok",under:root),"2.0.31")
    XCTAssertNil(DeveloperTools.linkedCask("../grok",under:root))
  }
  #endif

  #if os(macOS)
  func testVersionProbeIsBoundToExplicitLocalRecheck() throws {
    func eligible(_ flags:[String],updates:Bool = false) throws -> Bool {
      AppleAgyVersion.requested(try DeveloperCheckOptions(flags,updatesOnly:updates))
    }
    XCTAssertTrue(try eligible(["--inspect"]))
    XCTAssertTrue(try eligible(["--all","--inspect"],updates:true))
    XCTAssertTrue(try eligible(["--tool","agy","--inspect"],updates:true))
    XCTAssertFalse(try eligible([]))
    XCTAssertFalse(try eligible(["--refresh"]))
    XCTAssertFalse(try eligible(["--privacy","--inspect"]))
    XCTAssertFalse(try eligible(["--machine","studio","--inspect"]))
    XCTAssertFalse(try eligible(["--machine","studio","--tool","agy","--inspect"],updates:true))
    XCTAssertFalse(try eligible(["--tool","grok","--inspect"],updates:true))
    XCTAssertFalse(try eligible(["--tool","agy","--refresh"],updates:true))
  }

  func testUnifiedLayoutRequiresActiveLinksAndNeverGrantsAnUpdater() throws {
    try FleetFixtures.isolated {
      let base = home.appendingPathComponent(".grok",isDirectory:true)
      let bin = base.appendingPathComponent("bin",isDirectory:true)
      let downloads = base.appendingPathComponent("downloads",isDirectory:true)
      try fm.createDirectory(at:bin,withIntermediateDirectories:true)
      try fm.createDirectory(at:downloads,withIntermediateDirectories:true)
      let agent = bin.appendingPathComponent("agent-host")
      let key = "grok-unified"
      let leaf = "agent-host-2.0.31-macos-aarch64"
      let file = downloads.appendingPathComponent(leaf)
      try Data("inert".utf8).write(to:file)
      try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:file.path)
      try fm.createSymbolicLink(atPath:agent.path,withDestinationPath:"../downloads/"+leaf)
      XCTAssertNil(AppleToolInventory.nativeCandidate(key,home:home))
      try fm.createSymbolicLink(atPath:bin.appendingPathComponent("grok").path,withDestinationPath:"agent-host")
      let candidate = try XCTUnwrap(AppleToolInventory.nativeCandidate(key,home:home))
      XCTAssertEqual(candidate.release,"2.0.31")
      XCTAssertEqual(candidate.identifier,leaf)
      XCTAssertNil(AppleToolInventory.signedCandidate(key,home:home))
      XCTAssertNil(AppleToolInventory.verifiedUpdater(key,home:home,installed:"2.0.31"))
      XCTAssertNil(AppleToolInventory.nativeCandidate("grok",home:home))
      try fm.removeItem(at:agent)
      let other = "agent-host-1.0.122-macos-aarch64"
      try fm.moveItem(at:file,to:downloads.appendingPathComponent(other))
      try fm.createSymbolicLink(atPath:agent.path,withDestinationPath:"../downloads/"+other)
      XCTAssertNil(AppleToolInventory.nativeCandidate(key,home:home))
    }
  }

  func testOnlyExactAgyOutputAndSameFileCanRefineTheDisplayedVersion() throws {
    for raw in ["1.6.7","1.6.7\n","1.6.7\r\n"] {
      XCTAssertEqual(AppleAgyVersion.parse(Data(raw.utf8)),"1.6.7")
    }
    for raw in ["# Antigravity CLI Changelog\n\n## 1.6.6","Go 1.26.1","1.2.3\nprivate","agy v1.6.7",
                "v1.6.7","1.6.7\u{0}","1.6.7,12345","1.06.7","1.6.7-rc1","1.6.7\n\n"] {
      XCTAssertNil(AppleAgyVersion.parse(Data(raw.utf8)),raw)
    }
    var metadata = stat()
    metadata.st_ino = 100
    metadata.st_size = 100000
    let file = AppleAgyVersion.Identity(metadata)
    let record = AppleAgyVersion.Receipt(file:file,version:"1.6.7",checked:now)
    XCTAssertEqual(record.value(for:file,at:now),"1.6.7")
    XCTAssertNil(record.value(for:file,at:now+86400))
    XCTAssertNil(record.value(for:file,at:now-20))
    metadata.st_ino += 1
    XCTAssertNil(record.value(for:AppleAgyVersion.Identity(metadata),at:now))
    metadata.st_ino -= 1
    metadata.st_ctimespec.tv_nsec += 1
    XCTAssertNil(record.value(for:AppleAgyVersion.Identity(metadata),at:now))
    try FleetFixtures.isolated {
      AppleAgyVersion.recheck()
      XCTAssertFalse(fm.fileExists(atPath:support.appendingPathComponent("agy-version.json").path))
    }
  }
  #endif
}
