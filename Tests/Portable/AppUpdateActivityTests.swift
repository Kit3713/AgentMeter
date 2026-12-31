import Foundation
import XCTest
@testable import AgentMeterEngine

/// The package and extracted app are fixtures containing three bytes. All
/// platform approvals and handoffs are local closures. Even a valid resume
/// through the public CLI is offline and cannot open an installer.
final class AppUpdateActivityTests:XCTestCase {
  typealias Target = AppUpdate.Target
  typealias Row = ObjectMap
  let now = 1_800_000_000
  let bytes = Data("abc".utf8)
  let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  let version = "14.16.7"

  private func isolated(_ action:() throws -> Void) throws {
    try FleetFixtures.isolated {
      try StorageDevices.$offline.withValue(true) { try UpdateCommand.$cli.withValue(true,operation:action) }
    }
  }
  private func plan(_ target:Target,version:String? = nil) throws -> AppUpdate.Plan {
    let v = version ?? self.version
    return try AppUpdate.Plan(version:v,asset:"AgentMeter-\(v)-\(target.suffix)",sha256:digest,target:target)
  }
  private func catalog(_ item:AppUpdate.Plan,at:Int) -> ReleaseCatalog {
    ReleaseCatalog(asOf:at,versions:["agentmeter":item.version],assets:[item.asset:item.sha256])
  }
  private func stage(_ item:AppUpdate.Plan,at:Int? = nil) throws -> Row {
    try AppUpdate.stage(item,root:support,now:at ?? now,download:{ try bytes.write(to:$0) },
      verify:{ plan,source in
        if !plan.target.unpacked { return source }
        let app = source.deletingLastPathComponent().appendingPathComponent("AgentMeter.app",isDirectory:true)
        let child = app.appendingPathComponent("Contents/MacOS")
        try fm.createDirectory(at:child,withIntermediateDirectories:true)
        try bytes.write(to:child.appendingPathComponent("AgentMeter"))
        return app
      },present:{ _,_ in "downloaded" })
  }
  private func package(_ result:Row) throws -> URL {
    let id = try XCTUnwrap(result["id"] as? String)
    let name = try XCTUnwrap(result["asset"] as? String)
    return support.appendingPathComponent("updates").appendingPathComponent(id).appendingPathComponent(name)
  }
  private func denyOpen(_ target:Target,_ destination:URL) throws -> String {
    XCTFail("No rejected package may be presented")
    return "downloaded"
  }

  func testEveryTargetResumesTheSamePackageWithAnExplicitInstallerStep() throws {
    try isolated {
      for target in Target.allCases {
        let item = try plan(target)
        let store = AppUpdateActivity(root:support,target:target)
        let result = try stage(item)
        let saved = try package(result)
        let id = try XCTUnwrap(result["id"] as? String)
        XCTAssertEqual(UUID(uuidString:id)?.uuidString,id)
        XCTAssertEqual(try store.match(item,now:now)?.id,id)
        let publicInfo = catalog(item,at:now)
        let entries = try store.list(now:now,catalog:publicInfo)
        XCTAssertEqual(entries.count,1)
        let row = try XCTUnwrap(entries.first)
        XCTAssertEqual(row["id"] as? String,id)
        XCTAssertEqual(row["source"] as? String,"GitHub")
        XCTAssertEqual(row["sha256"] as? String,digest)
        XCTAssertEqual(row["state"] as? String,"verified")
        XCTAssertEqual(row["at"] as? Int,now)
        XCTAssertEqual(row["canResume"] as? Bool,true)
        XCTAssertEqual(row["canDiscard"] as? Bool,true)
        XCTAssertNil(row["path"])
        let data = try Data(contentsOf:store.file)
        XCTAssertFalse(String(decoding:data,as:UTF8.self).contains(support.path))
        #if !os(Windows)
        let attrs = try fm.attributesOfItem(atPath:store.file.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue,0o600)
        #endif
        var steps = [String]()
        let continued = try store.resume(id,plan:item,now:now+7,verify:{ expected,url in
          steps.append("verified")
          XCTAssertEqual(expected.asset,item.asset)
          XCTAssertEqual(url.standardizedFileURL.path,saved.standardizedFileURL.path)
          XCTAssertEqual(try AppUpdate.checksum(url),digest)
          return target.unpacked ? url.deletingLastPathComponent().appendingPathComponent("AgentMeter.app",isDirectory:true) : url
        },present:{ actual,url in
          steps.append("handoff")
          XCTAssertEqual(target,actual)
          XCTAssertEqual(url.path,result["path"] as? String)
          throw AppUpdate.staging
        })
        XCTAssertEqual(steps,["verified","handoff"])
        XCTAssertEqual(continued["action"] as? String,"downloaded")
        XCTAssertEqual(continued["detail"] as? String,target.instruction)
        XCTAssertEqual(continued["state"] as? String,"verified")
        XCTAssertEqual(continued["at"] as? Int,now+7)
        XCTAssertEqual(continued["downloadedAt"] as? Int,now)
        XCTAssertEqual(continued["id"] as? String,id)
        XCTAssertEqual(try store.list(now:now+7,catalog:nil).count,1)
        let sibling = saved.deletingLastPathComponent().appendingPathComponent("user-note")
        try bytes.write(to:sibling)
        let removed = try store.discard(id,now:now+8)
        XCTAssertEqual(removed["state"] as? String,"discarded")
        XCTAssertEqual(removed["sha256"] as? String,digest)
        XCTAssertFalse(fm.fileExists(atPath:saved.path))
        XCTAssertFalse(fm.fileExists(atPath:try XCTUnwrap(result["path"] as? String)))
        XCTAssertEqual(try Data(contentsOf:sibling),bytes)
        XCTAssertThrowsError(try store.discard(id,now:now+9))
      }
    }
  }

  func testLocalCommandsReviewWithoutChangingFilesAndRequireExactArguments() throws {
    try isolated {
      func call(_ args:[String]) throws -> Row { try UpdateCommand.run(args+["--json"],now:now) }
      let empty = try call(["--history"])
      XCTAssertEqual((empty["history"] as? [Row])?.count,0)
      XCTAssertFalse(fm.fileExists(atPath:support.appendingPathComponent("updates").path))
      guard let target = AppUpdate.target(cli:true) else { return }
      let item = try plan(target)
      let result = try stage(item)
      let id = try XCTUnwrap(result["id"] as? String)
      let saved = try package(result)
      let history = try call(["--history"])
      XCTAssertEqual((history["history"] as? [Row])?.first?["id"] as? String,id)
      XCTAssertEqual(UpdateCommand.activity(now:now,asCLI:true).count,1)
      if AppUpdate.target(cli:false) != target { XCTAssertTrue(UpdateCommand.activity(now:now,asCLI:false).isEmpty) }
      XCTAssertTrue(UpdateCommand.text(history).contains("agentmeter update --resume "+id))
      XCTAssertTrue(UpdateCommand.text(history).contains("agentmeter update --discard "+id))
      XCTAssertFalse(UpdateCommand.text(history).contains(support.path))
      try HubRole.write(JSONEncoder().encode(catalog(item,at:now)),UpdateCommand.file)
      let review = try call([])
      XCTAssertEqual(review["resumeID"] as? String,id)
      XCTAssertEqual(review["state"] as? String,"available")
      XCTAssertEqual(review["action"] as? String,target.resumeButton)
      XCTAssertTrue(UpdateCommand.text(review).contains("agentmeter update --resume "+id))
      for operation in ["resume","discard"] {
        let reply = try call(["--"+operation,id.lowercased()])
        XCTAssertEqual(reply["state"] as? String,"preview")
        XCTAssertEqual(reply["operation"] as? String,operation)
        XCTAssertEqual(reply["id"] as? String,id)
        XCTAssertEqual(reply["version"] as? String,item.version)
        XCTAssertEqual(reply["asset"] as? String,item.asset)
        XCTAssertEqual(reply["sha256"] as? String,item.sha256)
        XCTAssertNil(reply["path"])
        XCTAssertTrue(UpdateCommand.text(reply).contains("--"+operation+" "+id+" --apply"))
      }
      for args in [["--history","--refresh"],["--history","--apply"],["--history","--resume",id],
                   ["--resume","../"+id],["--resume",id,"--discard",id],["--discard",saved.path],
                   ["--resume",id,"--apply"],["--resume",id,"--refresh"],["--discard",id,"--version",item.version],
                   ["--discard",UUID().uuidString,"--apply"],["--discard",id,"--apply","--apply"],
                   ["--resume",id,"--sha256",digest],["--discard",id,"--machine","peer","--apply"],
                   ["--resume",id,"--all"],["--resume"],["--history","--history"]] {
        XCTAssertThrowsError(try call(args),args.description)
      }
      XCTAssertEqual(try AppUpdate.checksum(saved),digest)
      let discarded = try call(["--discard",id,"--apply"])
      XCTAssertEqual(discarded["id"] as? String,id)
      XCTAssertEqual(discarded["asset"] as? String,item.asset)
      XCTAssertEqual(discarded["state"] as? String,"discarded")
      XCTAssertFalse(fm.fileExists(atPath:saved.path))
      let row = try XCTUnwrap(UpdateCommand.activity(now:now,asCLI:true).first)
      XCTAssertEqual(row["state"] as? String,"discarded")
      XCTAssertEqual(row["canResume"] as? Bool,false)
      XCTAssertEqual(row["canDiscard"] as? Bool,false)
      XCTAssertNil(try call([])["resumeID"])
    }
  }
}

extension AppUpdateActivityTests {
  func testCenterShowsReceiptOnlyForTheLocalInstallation() throws {
    try isolated {
      guard let target = AppUpdate.target(cli:true) else { return }
      let item = try plan(target)
      let result = try stage(item)
      let id = try XCTUnwrap(result["id"] as? String)
      let release = catalog(item,at:now)
      try HubRole.write(JSONEncoder().encode(release),UpdateCommand.file)
      let local = try EngineRouter.query(["update","--all","--json"],now:now)
      let center = try XCTUnwrap(local["updateCenter"] as? Row)
      XCTAssertEqual((center["history"] as? [Row])?.first?["id"] as? String,id)
      XCTAssertEqual((local["update"] as? Row)?["resumeID"] as? String,id)
      for source in ["shared","cached","live"] {
        let remote:Row = ["source":source,"machineID":FleetID.make(),"fresh":source != "cached",
                          "doctor":["version":"0.9.0","platform":"Linux"]]
        let selected = UpdateCenter.Context(remote,catalog:release,now:now)
        XCTAssertNil(selected.review)
        let panel = selected.render(now:now)
        XCTAssertEqual((panel["history"] as? [Row])?.count,0)
        let json = String(decoding:try JSONSerialization.data(withJSONObject:panel),as:UTF8.self)
        XCTAssertFalse(json.contains(id) || json.contains(support.path) || json.contains(digest))
      }
    }
  }

  #if os(Windows)
  func testResumeChecksAnExistingInternetMarkWithoutCreatingANewOne() throws {
    try isolated {
      let item = try plan(.windowsInstaller)
      let package = support.appendingPathComponent(item.asset)
      try bytes.write(to:package)
      XCTAssertThrowsError(try AppUpdate.verifySaved(item,package))
      XCTAssertEqual(try AppUpdate.verifyPlatform(item,package),package)
      XCTAssertEqual(try AppUpdate.verifySaved(item,package),package)
      XCTAssertEqual(try AppUpdate.checksum(package),digest)
    }
  }
  #endif

  func testChangedStagingDirectoryIsNeverPublishedOrDeleted() throws {
    try isolated {
      let item = try plan(.linuxCLI)
      let saved = support.appendingPathComponent("previous-attempt")
      var replacement:URL?
      XCTAssertThrowsError(try AppUpdate.stage(item,root:support,now:now,download:{ try bytes.write(to:$0) },
        verify:{ _,file in
          let folder = file.deletingLastPathComponent()
          try fm.moveItem(at:folder,to:saved)
          try fm.createDirectory(at:folder,withIntermediateDirectories:false)
          try bytes.write(to:file)
          replacement = file
          return file
        },present:denyOpen))
      XCTAssertEqual(try Data(contentsOf:XCTUnwrap(replacement)),bytes)
      XCTAssertEqual(try Data(contentsOf:saved.appendingPathComponent(item.asset)),bytes)
      let store = AppUpdateActivity(root:support,target:.linuxCLI)
      XCTAssertTrue(try store.list(now:now,catalog:nil).isEmpty)
    }
  }

  func testSupersededAndChangedReleaseEvidenceCannotContinueAnOldDownload() throws {
    try isolated {
      let store = AppUpdateActivity(root:support,target:.linuxCLI)
      let first = try plan(.linuxCLI)
      let later = try plan(.linuxCLI,version:"14.17.0")
      let receipt = try stage(first)
      let id = try XCTUnwrap(receipt["id"] as? String)
      let known = catalog(first,at:now)
      XCTAssertNoThrow(try UpdateCommand.requireCurrent(first,catalog:known,now:now))
      XCTAssertThrowsError(try UpdateCommand.requireCurrent(first,catalog:known,now:now+1))
      var replacement = known
      replacement.assets[first.asset] = String(repeating:"0",count:64)
      var unsupported = known
      unsupported.assets = [:]
      for next in [catalog(later,at:now),replacement,unsupported] {
        XCTAssertThrowsError(try UpdateCommand.requireCurrent(first,catalog:next,now:now))
        let row = try XCTUnwrap(store.list(now:now,catalog:next).first)
        XCTAssertEqual(row["state"] as? String,"superseded")
        XCTAssertEqual(row["canResume"] as? Bool,false)
        XCTAssertEqual(row["canDiscard"] as? Bool,true)
        XCTAssertThrowsError(try store.preview(id,discard:false,now:now,catalog:next))
      }
      let upgraded = AppUpdateActivity(root:support,target:.linuxCLI,installed:version)
      XCTAssertEqual(try upgraded.list(now:now,catalog:nil).first?["state"] as? String,"superseded")
      let different = AppUpdateActivity(root:support,target:.linuxImage)
      XCTAssertTrue(try different.list(now:now,catalog:nil).isEmpty)
      XCTAssertThrowsError(try different.discard(id,now:now))
      let newID = try XCTUnwrap(stage(later,at:now+3)["id"] as? String)
      let items = try store.list(now:now+4,catalog:nil)
      XCTAssertEqual(items.compactMap { $0["id"] as? String },[newID,id])
      XCTAssertEqual(items.compactMap { $0["canResume"] as? Bool },[true,false])
      XCTAssertThrowsError(try store.resume(id,plan:first,now:now+5,verify:{ _,url in url },present:denyOpen))
      XCTAssertThrowsError(try store.resume(newID,plan:first,now:now+5,verify:{ _,url in url },present:denyOpen))
    }
  }

  func testChangedBytesWrongObjectOrRefusedPlatformApprovalCannotBePresented() throws {
    for effect in ["tampered","changed-during-check","wrong-object","platform-denied","moved"] {
      try isolated {
        let store = AppUpdateActivity(root:support,target:.windowsInstaller)
        let item = try plan(.windowsInstaller)
        let receipt = try stage(item)
        let id = try XCTUnwrap(receipt["id"] as? String)
        let source = try package(receipt)
        let other = support.appendingPathComponent("other")
        try bytes.write(to:other)
        if effect == "moved" { try fm.moveItem(at:source,to:support.appendingPathComponent("moved")) }
        if effect == "tampered" { try Data("def".utf8).write(to:source) }
        XCTAssertThrowsError(try store.resume(id,plan:item,now:now,verify:{ _,url in
          if effect == "wrong-object" { return other }
          if effect == "platform-denied" { throw AppUpdate.integrity }
          if effect == "changed-during-check" { try Data("def".utf8).write(to:url) }
          return url
        },present:denyOpen),effect)
        if ["tampered","changed-during-check","moved"].contains(effect) {
          XCTAssertThrowsError(try store.discard(id,now:now))
        }
        if effect == "moved" {
          XCTAssertEqual(try store.list(now:now,catalog:nil).first?["state"] as? String,"missing")
          XCTAssertEqual(try Data(contentsOf:support.appendingPathComponent("moved")),bytes)
        }
        XCTAssertEqual(try Data(contentsOf:other),bytes)
      }
    }
  }

  func testExtractedBundleChangesAreRefusedAndMovedCopySurvivesRemoval() throws {
    for change in ["extra","altered","moved"] {
      try isolated {
        let item = try plan(.macUser)
        let store = AppUpdateActivity(root:support,target:.macUser)
        let reply = try stage(item)
        let id = try XCTUnwrap(reply["id"] as? String)
        let app = URL(fileURLWithPath:try XCTUnwrap(reply["path"] as? String),isDirectory:true)
        let file = app.appendingPathComponent("Contents/MacOS/AgentMeter")
        let saved = try package(reply)
        let outside = support.appendingPathComponent("Moved.app")
        if change == "extra" { try bytes.write(to:app.appendingPathComponent("private-file")) }
        if change == "altered" { try Data("xyz".utf8).write(to:file) }
        if change == "moved" { try fm.moveItem(at:app,to:outside) }
        XCTAssertThrowsError(try store.resume(id,plan:item,now:now,verify:{ _,_ in app },present:denyOpen))
        if change == "moved" {
          let row = try XCTUnwrap(store.list(now:now,catalog:nil).first)
          XCTAssertEqual(row["canResume"] as? Bool,false)
          XCTAssertEqual(row["canDiscard"] as? Bool,true)
          _ = try store.discard(id,now:now)
          XCTAssertEqual(try Data(contentsOf:outside.appendingPathComponent("Contents/MacOS/AgentMeter")),bytes)
          XCTAssertFalse(fm.fileExists(atPath:saved.path))
        } else {
          XCTAssertThrowsError(try store.discard(id,now:now))
          XCTAssertTrue(fm.fileExists(atPath:file.path))
          XCTAssertEqual(try Data(contentsOf:saved),bytes)
        }
      }
    }
  }

  func testInvalidHistoryAndLinksAreNeverTreatedAsOwnedDownloads() throws {
    try isolated {
      guard let target = AppUpdate.target(cli:true) else { return }
      let store = AppUpdateActivity(root:support,target:target)
      let result = try stage(plan(target))
      let id = try XCTUnwrap(result["id"] as? String)
      let file = try package(result)
      let valid = try Data(contentsOf:store.file)
      let ledger = try XCTUnwrap(JSONSerialization.jsonObject(with:valid) as? Row)
      let row = try XCTUnwrap((ledger["entries"] as? [Row])?.first)
      for (field,value) in [("id",".."),("asset","../../other"),("version","1.0"),("sha256","0"),("target","other")] {
        var changed = row
        changed[field] = value
        try JSONSerialization.data(withJSONObject:["schema":1,"entries":[changed]]).write(to:store.file)
        XCTAssertTrue(UpdateCommand.activity(now:now,asCLI:true).isEmpty)
        XCTAssertThrowsError(try store.discard(id,now:now),field)
      }
      for bad in [Data(),Data(repeating:65,count:131_073),try JSONSerialization.data(withJSONObject:["schema":1,"entries":[row,row]])] {
        try bad.write(to:store.file)
        XCTAssertTrue(UpdateCommand.activity(now:now,asCLI:true).isEmpty)
        XCTAssertThrowsError(try store.preview(id,discard:false,now:now,catalog:nil))
      }
      try valid.write(to:store.file)
      XCTAssertEqual(try Data(contentsOf:file),bytes)
      #if !os(Windows)
      let other = support.appendingPathComponent("other")
      try fm.linkItem(at:file,to:other)
      XCTAssertThrowsError(try store.discard(id,now:now))
      try fm.removeItem(at:file)
      try fm.createSymbolicLink(at:file,withDestinationURL:other)
      XCTAssertThrowsError(try store.discard(id,now:now))
      XCTAssertEqual(try Data(contentsOf:other),bytes)
      #endif
    }
  }

  func testBoundedLedgerKeepsOwnedPackagesUntilReviewedRemoval() throws {
    try isolated {
      let store = AppUpdateActivity(root:support,target:.linuxCLI)
      var receipts = [Row]()
      for number in 0..<10 {
        let request = try plan(.linuxCLI,version:"14.17.\(number)")
        receipts.append(try stage(request,at:now+number))
      }
      let next = try plan(.linuxCLI,version:"14.17.10")
      let latest = try XCTUnwrap(receipts.last)
      let previous = try plan(.linuxCLI,version:"14.17.9")
      XCTAssertEqual(try store.match(previous,now:now+10)?.id,latest["id"] as? String)
      XCTAssertThrowsError(try store.match(next,now:now+10))
      XCTAssertThrowsError(try stage(next,at:now+10))
      for old in receipts { XCTAssertEqual(try Data(contentsOf:package(old)),bytes) }
      _ = try store.discard(XCTUnwrap(receipts[0]["id"] as? String),now:now+11)
      _ = try stage(next,at:now+12)
      let list = try store.list(now:now+12,catalog:nil)
      XCTAssertEqual(list.count,10)
      XCTAssertEqual(list.first?["version"] as? String,next.version)
      XCTAssertEqual(list.filter { $0["canResume"] as? Bool == true }.count,1)
    }
  }
}
