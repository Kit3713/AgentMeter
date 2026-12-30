import Foundation
import XCTest
@testable import AgentMeterEngine

/// Never contacts GitHub, changes a running installation, invokes an OS
/// verification prompt or opens an installer. The package is three bytes.
final class AppUpdateTests:XCTestCase {
  typealias Target = AppUpdate.Target
  let bytes = Data("abc".utf8)
  let expectedDigest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  let version = "12.34.56"

  private func plan(_ target:Target) throws -> AppUpdate.Plan {
    try AppUpdate.Plan(version:version,asset:"AgentMeter-\(version)-\(target.suffix)",sha256:expectedDigest,
                       target:target,installed:"0.9.0")
  }

  func testAssetNamesAndLocalMacInstallLocations() throws {
    let root = URL(fileURLWithPath:"/Users/Fixture",isDirectory:true)
    func destination(_ path:String,_ cli:Bool = false) -> Target {
      AppUpdate.macTarget(executable:URL(fileURLWithPath:path),home:root,cli:cli)
    }
    XCTAssertEqual(destination("/Applications/AgentMeter.app/Contents/MacOS/AgentMeter"),.macInstaller)
    XCTAssertEqual(destination("/Applications/AgentMeter.app/Contents/Helpers/agentmeter",true),.macInstaller)
    XCTAssertEqual(destination("/Users/Fixture/Applications/AgentMeter.app/Contents/MacOS/AgentMeter"),.macUser)
    XCTAssertEqual(destination("/Users/Fixture/Applications/AgentMeter.app/Contents/Helpers/agentmeter",true),.macUser)
    XCTAssertEqual(destination("/Other/AgentMeter.app/Contents/MacOS/AgentMeter"),.macCustom)
    XCTAssertEqual(destination("/Applications/Renamed.app/Contents/MacOS/AgentMeter"),.macCustom)
    XCTAssertEqual(destination("/usr/local/bin/agentmeter",true),.macCLI)
    XCTAssertEqual(Set(Target.allCases.map(\.suffix)),Set(ReleaseHTTP.assets))
    for target in Target.allCases {
      let candidate = try plan(target)
      let preview = candidate.review
      XCTAssertEqual(preview["asset"] as? String,candidate.asset)
      XCTAssertNil(preview["path"])
      if [.windowsCLI,.windowsInstaller].contains(target) {
        XCTAssertTrue((preview["detail"] as? String)?.contains("unsigned") == true)
      }
      for digest in ["",expectedDigest.uppercased(),String(expectedDigest.dropFirst()),expectedDigest+"/"] {
        XCTAssertThrowsError(try AppUpdate.Plan(version:version,asset:candidate.asset,sha256:digest,target:target))
      }
      for invalid in ["0.8.1","0.9.0","1.0.0-beta","1.0","v1.2.3","002.1.0","1.2.3/other"] {
        let name = "AgentMeter-\(invalid)-\(target.suffix)"
        XCTAssertThrowsError(try AppUpdate.Plan(version:invalid,asset:name,sha256:expectedDigest,target:target,installed:"0.9.0"))
      }
      XCTAssertThrowsError(try AppUpdate.Plan(version:version,asset:"../"+candidate.asset,sha256:expectedDigest,target:target))
      let mismatch:Target = target == .linuxImage ? .windowsInstaller : .linuxImage
      XCTAssertThrowsError(try AppUpdate.Plan(version:version,asset:candidate.asset,sha256:expectedDigest,target:mismatch))
    }
  }

  func testChecksDigestBeforeHandoffAndRetainsOnlyVerifiedPackages() throws {
    try FleetFixtures.isolated {
      for target in Target.allCases {
        let request = try plan(target)
        var order = [String]()
        let handoff = try AppUpdate.stage(request,root:support,download:{ partial in
          order.append("download")
          XCTAssertFalse(fm.fileExists(atPath:partial.path))
          XCTAssertEqual(partial.pathExtension,"download")
          try bytes.write(to:partial,options:.withoutOverwriting)
        },verify:{ item,url in
          order.append("verify")
          XCTAssertEqual(url.lastPathComponent,item.asset)
          XCTAssertEqual(try AppUpdate.checksum(url),expectedDigest)
          if item.asset.hasSuffix("macOS-arm64.zip") {
            let app = url.deletingLastPathComponent().appendingPathComponent("AgentMeter.app",isDirectory:true)
            try fm.createDirectory(at:app,withIntermediateDirectories:false)
            return app
          }
          if target == .windowsInstaller {
            try fm.setAttributes([.modificationDate:Date(timeIntervalSince1970:1_700_000_000)],ofItemAtPath:url.path)
          }
          return url
        },present:{ active,verified in
          order.append("handoff")
          XCTAssertEqual(active,target)
          XCTAssertTrue(fm.fileExists(atPath:verified.path))
          if target == .macInstaller { throw AppUpdate.staging }
          return "revealed"
        })
        XCTAssertEqual(order,["download","verify","handoff"])
        XCTAssertEqual(handoff["verified"] as? Bool,true)
        XCTAssertEqual(handoff["action"] as? String,target == .macInstaller ? "downloaded":"revealed")
        let path = try XCTUnwrap(handoff["path"] as? String)
        XCTAssertTrue(path.hasPrefix(support.path+"/updates/") && fm.fileExists(atPath:path))
        #if !os(Windows)
        if !path.hasSuffix(".app") { XCTAssertFalse(fm.isExecutableFile(atPath:path)) }
        #endif
      }
    }
  }

  func testFailedDownloadTamperingOrOSRefusalRemovesOnlyThisAttempt() throws {
    try FleetFixtures.isolated {
      let plan = try plan(.windowsInstaller)
      let root = support.appendingPathComponent("updates")
      try fm.createDirectory(at:root,withIntermediateDirectories:true)
      let prior = root.appendingPathComponent("retained")
      try bytes.write(to:prior)
      for problem in ["empty","wrong","partial","verification","changed","same-length","other-file"] {
        var checked = false
        XCTAssertThrowsError(try AppUpdate.stage(plan,root:support,download:{ url in
          if problem == "empty" { try Data().write(to:url) }
          else if problem == "wrong" { try Data("different".utf8).write(to:url) }
          else { try bytes.write(to:url) }
          if problem == "partial" { throw AppUpdate.staging }
        },verify:{ _,url in
          checked = true
          if problem == "verification" { throw AppUpdate.integrity }
          if problem == "changed" { try Data("new file".utf8).write(to:url) }
          if problem == "same-length" {
            try Data("def".utf8).write(to:url)
            try fm.setAttributes([.modificationDate:Date(timeIntervalSince1970:1_700_000_000)],ofItemAtPath:url.path)
          }
          if problem == "other-file" { return prior }
          return url
        },present:{ _,_ in XCTFail("Opened a rejected package."); return "" }))
        XCTAssertEqual(checked,["verification","changed","same-length","other-file"].contains(problem),problem)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath:root.path),["retained"])
        XCTAssertEqual(try Data(contentsOf:prior),bytes)
      }
      #if !os(Windows)
      let link = support.appendingPathComponent("symlink")
      try fm.createSymbolicLink(at:link,withDestinationURL:prior)
      XCTAssertThrowsError(try AppUpdate.checksum(link))
      let alias = support.appendingPathComponent("hardlink")
      try fm.linkItem(at:prior,to:alias)
      XCTAssertThrowsError(try AppUpdate.checksum(alias))
      #endif
    }
  }

  func testSignerAndZipValidationRejectUnrelatedIdentitiesLinksAndOversizedEntries() {
    let signed = "Package\n Certificate Chain:\n   1. Developer ID Installer: Publisher (GLJ8P67KD7)\n   2. Apple CA"
    XCTAssertTrue(AppUpdate.verifiedInstallerLeaf(signed))
    for wrong in [signed.replacingOccurrences(of:"Installer:",with:"Application:"),
                  signed.replacingOccurrences(of:"GLJ8P67KD7",with:"TEAM000000"),
                  "1. Different signer\n2. Developer ID Installer: Publisher (GLJ8P67KD7)"] {
      XCTAssertFalse(AppUpdate.verifiedInstallerLeaf(wrong))
    }
    let archive = """
    Archive: package.zip
    Zip file size: 3200 bytes, number of entries: 4
    drwxr-xr-x  2.1 unx   0 bx  0 stor 26-Dec-29 21:51 AgentMeter.app/
    -rw-r--r--  2.1 unx 650 bX 44 defN 26-Dec-29 21:51 AgentMeter.app/Contents/Info.plist
    -rwxr-xr-x  2.1 unx 512 bX 65 defN 26-Dec-29 21:51 AgentMeter.app/Contents/MacOS/AgentMeter
    -rwxr-xr-x  2.1 unx 481 bX 44 defN 26-Dec-29 21:51 AgentMeter.app/Contents/Helpers/agentmeter
    4 files, 1643 bytes uncompressed
    """
    XCTAssertTrue(AppUpdate.checkedArchive(archive))
    for (old,replacement) in [("650","900000000"),("-rw-","lrw-"),("Helpers/","../"),
                              ("Info.plist","../../other"),("entries: 4","entries: 5"),
                              ("AgentMeter.app/Contents/Info","/outside/Info")] {
      XCTAssertFalse(AppUpdate.checkedArchive(archive.replacingOccurrences(of:old,with:replacement)),old)
    }
  }

  func testPublicHandoffRequiresNewerReleaseAndIsolatedModeBlocksAllNetworkAndUI() throws {
    try FleetFixtures.isolated {
      try StorageDevices.$offline.withValue(true) {
        guard let asset = AppUpdate.asset(version:version,cli:true) else { return }
        let preview = try AppUpdate.review(version:version,asset:asset,sha256:expectedDigest)
        XCTAssertEqual(preview["asset"] as? String,asset)
        XCTAssertThrowsError(try AppUpdate.handoff(version:version,asset:asset,sha256:expectedDigest))
        XCTAssertFalse(fm.fileExists(atPath:support.appendingPathComponent("updates").path))
      }
    }
  }

  #if os(macOS)
  func testMacInventoryAcceptsTheReleaseArchiveLayoutBeforeAnyExtraction() throws {
    try FleetFixtures.isolated {
      let app = support.appendingPathComponent("AgentMeter.app")
      for file in ["Info.plist","Helpers/agentmeter","MacOS/AgentMeter","_CodeSignature/CodeResources"] {
        let url = app.appendingPathComponent("Contents").appendingPathComponent(file)
        try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try bytes.write(to:url)
      }
      func archive(_ name:String) throws -> URL {
        let output = support.appendingPathComponent(name)
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath:"/usr/bin/ditto")
        tool.arguments = ["-c","-k","--keepParent",app.path,output.path]
        try tool.run()
        tool.waitUntilExit()
        XCTAssertEqual(tool.terminationStatus,0)
        return output
      }
      try AppUpdate.preflightZip(archive("release fixture.zip"))
      try fm.createSymbolicLink(atPath:app.appendingPathComponent("link").path,withDestinationPath:"Contents/Helpers")
      let linked = try archive("unsupported links.zip")
      XCTAssertThrowsError(try AppUpdate.preflightZip(linked))
    }
  }
  #elseif os(Windows)
  func testInternetSourceIsPreservedOnSyntheticSetupWithoutExecutingIt() throws {
    try FleetFixtures.isolated {
      let candidate = try plan(.windowsInstaller)
      let path = support.appendingPathComponent(candidate.asset)
      try bytes.write(to:path)
      XCTAssertEqual(try AppUpdate.verifyPlatform(candidate,path),path)
      XCTAssertEqual(try AppUpdate.checksum(path),expectedDigest)
    }
  }
  #endif
}
