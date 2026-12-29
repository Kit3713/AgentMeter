import Foundation
import XCTest
@testable import AgentMeterEngine
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

final class StorageFolderTests:XCTestCase {
  private let now = 1_800_000_000

  private func isolated(_ body:(URL) throws -> Void) throws {
    let home = fm.temporaryDirectory.appendingPathComponent("StorageFixture-"+UUID().uuidString,isDirectory:true)
    try fm.createDirectory(at:home,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:home) }
    let context = EngineContext(home:home,support:home.appendingPathComponent("metadata"),
                                sources:Source.defaults,quotasOnly:true)
    try EngineContext.$active.withValue(context) { try body(home) }
  }

  @discardableResult
  private func write(_ root:URL, _ relative:String, _ bytes:Int) throws -> URL {
    let file = root.appendingPathComponent(relative)
    try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
    try Data(repeating:0x41,count:bytes).write(to:file)
    return file
  }

  private func invoke(_ args:[String], _ seconds:Int = 0) throws -> ObjectMap {
    let data = try StorageFolders.action(args,now:now+seconds)
    XCTAssertTrue(JSONSerialization.isValidJSONObject(data))
    return data
  }

  private func add(_ folder:URL,_ name:String = "Project") throws -> String {
    let answer = try invoke(["add","--path",folder.path,"--alias",name,"--apply","--json"])
    XCTAssertEqual(answer["added"] as? Bool,true)
    XCTAssertEqual(answer["scanned"] as? Bool,false)
    return try XCTUnwrap(answer["id"] as? String)
  }

  private func row(_ result:ObjectMap) throws -> ObjectMap {
    try XCTUnwrap((result["folders"] as? [ObjectMap])?.first)
  }

  private func scan(_ id:String,_ seconds:Int = 0) throws -> ObjectMap {
    try row(invoke(["scan","--id",id,"--labels"],seconds))
  }

  func testPartialInventoryNeverPublishesAnAllocationShare() {
    var scan = StorageFootprint.Record(at:now)
    scan.used = 100
    scan.allocated = 70
    scan.partial = true
    let partial = scan.render(now:now)
    XCTAssertEqual(partial["allocatedBytes"] as? Int,70)
    XCTAssertTrue(partial["sharePct"] is NSNull)
    scan.partial = false
    XCTAssertEqual(scan.render(now:now)["sharePct"] as? Double,70)
  }

  func testAllocationRankingKeepsUnknownBehindMeasuredThenBreaksTiesByLength() throws {
    func size(_ length:Int, _ allocated:Int?) throws -> StorageFolderSize {
      let value:ObjectMap = ["logicalBytes":length,"allocatedBytes":allocated as Any? ?? NSNull(),"files":1]
      return try JSONDecoder().decode(StorageFolderSize.self,from:JSONSerialization.data(withJSONObject:value))
    }
    let missing = try size(9_000_000,nil)
    let hole = try size(5_000_000,4096)
    let full = try size(8192,8192)
    let small = try size(32,4096)
    XCTAssertEqual([missing,hole,full,small].sorted { $0.ranksBefore($1) },[full,hole,small,missing])
  }

  func testNoImplicitWalkOrWritesOnPreviewAndRead() throws {
    try isolated { base in
      let root = base.appendingPathComponent("NotCreatedYet")
      XCTAssertEqual(try invoke(["list"])["count"] as? Int,0)
      let preview = try invoke(["add","--path",root.path])
      XCTAssertEqual(preview["applied"] as? Bool,false)
      XCTAssertNil(preview["id"])
      XCTAssertFalse(fm.fileExists(atPath:support.path))
      let id = try add(root)
      XCTAssertFalse(fm.fileExists(atPath:root.path))
      let first = try row(invoke(["list"]))
      XCTAssertEqual(first["state"] as? String,"unscanned")
      XCTAssertTrue(first["logicalBytes"] is NSNull)
      let missing = try scan(id)
      XCTAssertEqual(missing["scanState"] as? String,"missing")
      XCTAssertTrue(missing["allocatedBytes"] is NSNull)
      XCTAssertTrue(missing["files"] is NSNull)
      let old = try Data(contentsOf:StorageFolders.file)
      let fixture = try write(root,"untouched.data",5)
      let saved = try row(StorageFolders.report(now:now+1,since:0,until:now+2,labels:true))
      XCTAssertEqual(saved["scanState"] as? String,"missing")
      XCTAssertEqual(try Data(contentsOf:StorageFolders.file),old)
      let result = try scan(id,2)
      XCTAssertEqual(result["logicalBytes"] as? Int,5)
      XCTAssertTrue(result["growthBytes"] is NSNull)
      XCTAssertEqual(try invoke(["remove","--id",id])["removed"] as? Bool,false)
      XCTAssertEqual(try invoke(["list"])["count"] as? Int,1)
      XCTAssertEqual(try invoke(["remove","--alias","project","--apply"])["removed"] as? Bool,true)
      XCTAssertEqual(try invoke(["list"])["count"] as? Int,0)
      XCTAssertEqual(try Data(contentsOf:fixture),Data(repeating:0x41,count:5))
      XCTAssertEqual(try fm.contentsOfDirectory(atPath:root.path),["untouched.data"])
    }
  }

  func testBreakdownGrowthAndLabelsStayScoped() throws {
    try isolated { base in
      let root = base.appendingPathComponent("PrivateLeaf")
      try write(root,".build/checkouts/.git/secret-record.bin",11)
      try write(root,"X/DerivedData/state",17)
      try write(root,"target/library",19)
      try write(root,".git/objects/untouched",23)
      try write(root,"UniqueTop/node_modules/lib/output",29)
      let loose = try write(root,"secret-loose-file",31)
      let id = try add(root,"Private alias")
      let first = try scan(id)
      XCTAssertEqual(first["state"] as? String,"ready")
      XCTAssertEqual(first["files"] as? Int,6)
      XCTAssertEqual(first["logicalBytes"] as? Int,130)
      XCTAssertTrue(first["growthBytes"] is NSNull)
      let groups = try XCTUnwrap(first["categories"] as? [ObjectMap])
      let values = Dictionary(uniqueKeysWithValues:groups.map { ($0["name"] as! String,$0["logicalBytes"] as! Int) })
      XCTAssertEqual(values,[".build":11,"DerivedData":17,"target":19,".git":23,"node_modules":29,"Other":31])
      XCTAssertEqual((first["largest"] as? [ObjectMap])?.first?["name"] as? String,"UniqueTop")
      let redacted = try invoke(["history"])
      let raw = String(decoding:try JSONSerialization.data(withJSONObject:redacted),as:UTF8.self)
      for name in ["Private alias","PrivateLeaf","UniqueTop","secret-record","secret-loose",base.lastPathComponent] {
        XCTAssertFalse(raw.contains(name))
      }
      let labeled = String(decoding:try JSONSerialization.data(withJSONObject:first),as:UTF8.self)
      XCTAssertTrue(labeled.contains("Private alias"))
      XCTAssertTrue(labeled.contains("UniqueTop"))
      XCTAssertFalse(labeled.contains("secret-record"))
      XCTAssertFalse(labeled.contains("secret-loose"))
      XCTAssertFalse(labeled.contains(base.lastPathComponent))
      let file = String(decoding:try Data(contentsOf:StorageFolders.file),as:UTF8.self)
      XCTAssertFalse(file.contains("secret-record.bin"))
      XCTAssertFalse(file.contains("secret-loose-file"))
      try write(root,"UniqueTop/node_modules/lib/output",37)
      let growing = try scan(id,30)
      XCTAssertEqual(growing["growthBytes"] as? Int,8)
      XCTAssertEqual(growing["freedBytes"] as? Int,0)
      XCTAssertEqual((growing["largest"] as? [ObjectMap])?.first?["growthBytes"] as? Int,8)
      try fm.removeItem(at:loose)
      let smaller = try scan(id,60)
      XCTAssertEqual(smaller["logicalBytes"] as? Int,107)
      XCTAssertEqual(smaller["growthBytes"] as? Int,-31)
      XCTAssertEqual(smaller["freedBytes"] as? Int,31)
      XCTAssertEqual(smaller["windowGrowthBytes"] as? Int,-23)
      let other = (smaller["categories"] as? [ObjectMap])?.first { $0["name"] as? String == "Other" }
      XCTAssertEqual(other?["growthBytes"] as? Int,-31)
      let inRange = try row(StorageFolders.report(now:now+90,since:now+30,until:now+60,labels:true))
      XCTAssertEqual(inRange["logicalBytes"] as? Int,138)
      XCTAssertEqual((inRange["history"] as? [ObjectMap])?.count,1)
      XCTAssertTrue((inRange["largest"] as? [ObjectMap])?.isEmpty == true)
      let outside = try row(StorageFolders.report(now:now+90,since:0,until:now,labels:true))
      XCTAssertEqual(outside["state"] as? String,"outsideRange")
      XCTAssertTrue(outside["logicalBytes"] is NSNull)
      XCTAssertEqual(try row(invoke(["list"],90_000))["state"] as? String,"stale")
    }
  }

  func testIncompleteAndReplacedRootsNeverInventGrowth() throws {
    try isolated { base in
      let folder = base.appendingPathComponent("tracked")
      let saved = base.appendingPathComponent("saved")
      try write(folder,"fixture",21)
      let id = try add(folder)
      _ = try scan(id)
      try fm.moveItem(at:folder,to:saved)
      let missing = try scan(id,10)
      XCTAssertTrue(missing["growthBytes"] is NSNull)
      try fm.moveItem(at:saved,to:folder)
      try write(folder,"second",4)
      let resumed = try scan(id,20)
      XCTAssertEqual(resumed["growthBytes"] as? Int,4)
      XCTAssertEqual(resumed["baselineAt"] as? Int,now)
      try fm.moveItem(at:folder,to:saved)
      try fm.createDirectory(at:folder,withIntermediateDirectories:false)
      let new = try scan(id,30)
      XCTAssertEqual(new["logicalBytes"] as? Int,0)
      XCTAssertEqual(new["allocatedBytes"] as? Int,0)
      XCTAssertTrue(new["growthBytes"] is NSNull)
      XCTAssertTrue(new["windowGrowthBytes"] is NSNull)
      XCTAssertThrowsError(try scan(id,5))
    }
  }

  func testRejectedSelectorsAndOverlapsDoNotChangeTheRegistry() throws {
    try isolated { base in
      let project = base.appendingPathComponent("A"), other = base.appendingPathComponent("B")
      let id = try add(project)
      let original = try Data(contentsOf:StorageFolders.file)
      for bad in [
        ["add","--path",project.appendingPathComponent("child").path,"--apply"],
        ["add","--path",base.path,"--apply"], ["add","--path",support.path,"--apply"],
        ["add","--path",project.path,"--alias","different","--apply"],
        ["add","--path",other.path,"--alias","PROJECT","--apply"],
        ["add","--path",other.path,"--alias","../private","--apply"],
        ["add","--path",other.path,"--alias","a\nb","--apply"],
        ["add","--path","relative","--apply"],["add","--path","//host/path","--apply"],
        ["scan"],["scan","--all","--id",id],["scan","--all","--budget-ms","0"],
        ["scan","--all","--budget-ms","30001"],["remove","--all","--apply"],
        ["remove","--alias","missing","--apply"],["history","--apply"],["list","--labels","--labels"]
      ] { XCTAssertThrowsError(try invoke(bad)) }
      try IndexLease.withLock(StorageFolders.file) {
        XCTAssertThrowsError(try invoke(["scan","--id",id]))
        XCTAssertEqual(try invoke(["list"])["count"] as? Int,1)
      }
      XCTAssertEqual(try Data(contentsOf:StorageFolders.file),original)
      try Data("not valid".utf8).write(to:StorageFolders.file)
      XCTAssertThrowsError(try invoke(["list"]))
      XCTAssertThrowsError(try invoke(["remove","--id",id,"--apply"]))
      XCTAssertEqual(try Data(contentsOf:StorageFolders.file),Data("not valid".utf8))
    }
  }

  func testBoundsAndSharedActionBudget() throws {
    try isolated { base in
      let folder = base.appendingPathComponent("files")
      for n in 0..<25 { try write(folder,"data\(n)",100) }
      let bounded = StorageFolderWalk(entryLimit:3)
      let first = try bounded.measure(folder.path)
      XCTAssertTrue(first.partial)
      XCTAssertTrue(first.truncated)
      XCTAssertEqual(first.entries,3)
      XCTAssertEqual(first.observedLogicalBytes,300)
      XCTAssertNil(first.logicalBytes)
      let stopped = try bounded.measure(folder.path)
      XCTAssertEqual(stopped.state,"budget")
      XCTAssertNil(stopped.observedLogicalBytes)
      XCTAssertTrue(try StorageFolderWalk(budgetMS:0).measure(folder.path).truncated)
      try write(folder,"two/deeper/inside",5)
      let shallow = try StorageFolderWalk(depthLimit:1).measure(folder.path)
      XCTAssertEqual(shallow.depthLimit,1)
      XCTAssertTrue(shallow.partial)
      XCTAssertNil(shallow.logicalBytes)
      let complete = try StorageFolderWalk().measure(folder.path)
      XCTAssertEqual(complete.logicalBytes,2_505)
      XCTAssertEqual(complete.files,26)
      XCTAssertEqual(complete.directories,2)
    }
  }

  func testPrivateBoundedHistoryOnly() throws {
    try isolated { base in
      let folder = base.appendingPathComponent("many")
      try write(folder,"sample",1)
      let id = try add(folder)
      for i in 0..<67 { _ = try scan(id,i) }
      let result = try row(invoke(["history","--alias","Project"],70))
      let history = try XCTUnwrap(result["history"] as? [ObjectMap])
      XCTAssertEqual(history.count,64)
      XCTAssertEqual(history.first?["at"] as? Int,now+3)
      XCTAssertEqual(history.last?["growthBytes"] as? Int,0)
      XCTAssertLessThan(try Data(contentsOf:StorageFolders.file).count,32_768)
      #if !os(Windows)
      let attributes = try fm.attributesOfItem(atPath:StorageFolders.file.path)
      XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue,0o600)
      #endif
    }
  }

  #if !os(Windows)
  func testSparseChildrenCannotDisplaceTheLargestAllocatedDirectory() throws {
    try isolated { base in
      let root = base.appendingPathComponent("project")
      for index in 0..<12 {
        let sparse = try write(root,"hole-\(index)/sparse",0)
        let handle = try FileHandle(forWritingTo:sparse)
        try handle.truncate(atOffset:2*1024*1024)
        try handle.close()
      }
      try write(root,"target/solid",128*1024)
      let folder = try scan(add(root))
      let children = try XCTUnwrap(folder["largest"] as? [ObjectMap])
      let groups = try XCTUnwrap(folder["categories"] as? [ObjectMap])
      XCTAssertEqual(children.count,12)
      let solid = try XCTUnwrap(groups.first { $0["name"] as? String == "target" }?["allocatedBytes"] as? Int)
      let holes = try XCTUnwrap(groups.first { $0["name"] as? String == "Other" }?["allocatedBytes"] as? Int)
      guard solid > holes else {
        throw XCTSkip("This filesystem did not allocate the sparse fixture as holes.")
      }
      XCTAssertEqual(children.first?["name"] as? String,"target")
      XCTAssertEqual(groups.first?["name"] as? String,"target")
    }
  }

  func testLinksSpecialFilesAndSparseAllocation() throws {
    try isolated { base in
      let root = base.appendingPathComponent("project")
      let outside = base.appendingPathComponent("elsewhere")
      let file = try write(root,"target/left",100)
      let other = try write(root,"node_modules/other",15)
      let duplicate = other.deletingLastPathComponent().appendingPathComponent("right")
      try fm.linkItem(at:file,to:duplicate)
      try write(outside,"unrelated",400)
      try fm.linkItem(at:file,to:outside.appendingPathComponent("cross-link"))
      try fm.createSymbolicLink(at:root.appendingPathComponent("linked"),withDestinationURL:outside)
      try fm.createSymbolicLink(at:root.appendingPathComponent("cycle"),withDestinationURL:root)
      XCTAssertEqual(mkfifo(root.appendingPathComponent("pipe").path,0o600),0)
      let walker = StorageFolderWalk()
      let measured = try walker.measure(root.path)
      XCTAssertEqual(measured.logicalBytes,115)
      XCTAssertEqual(measured.hardLinks,1)
      XCTAssertEqual(measured.files,2)
      XCTAssertEqual(measured.symlinks,2)
      XCTAssertEqual(measured.special,1)
      XCTAssertEqual(measured.categories["Shared links"]?.logicalBytes,100)
      XCTAssertEqual(measured.categories["node_modules"]?.logicalBytes,15)
      let second = try walker.measure(outside.path)
      XCTAssertEqual(second.logicalBytes,500)
      XCTAssertEqual(second.uniqueLogicalBytes,400)
      XCTAssertEqual(second.sharedWithEarlier,1)
      let forbidden = try StorageFolderWalk().measure(root.appendingPathComponent("linked").path)
      XCTAssertEqual(forbidden.state,"blocked")
      XCTAssertNil(forbidden.logicalBytes)
      let nested = try StorageFolderWalk().measure(root.appendingPathComponent("linked/other").path)
      XCTAssertEqual(nested.state,"blocked")
      let sparse = try write(root,"sparse",0)
      let handle = try FileHandle(forWritingTo:sparse)
      try handle.truncate(atOffset:8*1024*1024)
      try handle.close()
      let result = try StorageFolderWalk().measure(root.path)
      XCTAssertEqual(result.logicalBytes,8*1024*1024+115)
      XCTAssertNotNil(result.allocatedBytes)
    }
  }

  func testPermissionFailuresDoNotReplaceCompleteZeroes() throws {
    guard geteuid() != 0 else { throw XCTSkip("Root bypasses these filesystem permission checks.") }
    try isolated { base in
      let root = base.appendingPathComponent("project")
      let hidden = root.appendingPathComponent("private")
      try write(hidden,"denied",17)
      try write(root,"visible",5)
      try fm.setAttributes([.posixPermissions:0],ofItemAtPath:hidden.path)
      defer { try? fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:hidden.path) }
      let measured = try StorageFolderWalk().measure(root.path)
      XCTAssertTrue(measured.partial)
      XCTAssertEqual(measured.denied,1)
      XCTAssertEqual(measured.observedLogicalBytes,5)
      XCTAssertNil(measured.logicalBytes)
      let denied = try StorageFolderWalk().measure(hidden.path)
      XCTAssertEqual(denied.state,"denied")
      XCTAssertNil(denied.observedAllocatedBytes)
    }
  }
  #endif
}

extension StorageFolderTests {
  func testFixturePathGuardChecksComponentBoundariesBeforeOpeningAnything() throws {
    try isolated { base in
      let inside = base.appendingPathComponent("inside/allowed").path
      let prefix = base.path + "-not-this-profile/project"
      XCTAssertEqual(try StorageFolderPath.checked(inside,fixture:base.path),
                     try StorageFolderPath.normalized(inside))
      XCTAssertEqual(try StorageFolderPath.checked(base.path,fixture:base.path),
                     try StorageFolderPath.normalized(base.path))
      XCTAssertThrowsError(try StorageFolderPath.checked(prefix,fixture:base.path))
      XCTAssertThrowsError(try StorageFolderPath.checked(base.path+"/../other",fixture:base.path))
      XCTAssertThrowsError(try StorageFolderPath.checked(base.deletingLastPathComponent().path,fixture:base.path))
      XCTAssertThrowsError(try StorageFolderPath.checked(inside,fixture:""))
    }
  }

  func testRegistryLimitGeneratedAliasesAndSameSecondReplacement() throws {
    try isolated { base in
      let first = base.appendingPathComponent("one/sample")
      let second = base.appendingPathComponent("two/sample")
      try write(first,"tiny",10)
      try write(second,"other",11)
      let a = try invoke(["add","--path",first.path,"--apply"])
      let b = try invoke(["add","--path",second.path,"--apply"])
      XCTAssertNil(a["alias"])
      XCTAssertNil(b["alias"])
      let both = try invoke(["scan","--all","--labels"])
      let rows = try XCTUnwrap(both["folders"] as? [ObjectMap])
      XCTAssertEqual(rows.count,2)
      XCTAssertEqual(Set(rows.compactMap { $0["alias"] as? String }).count,2)
      let old = base.appendingPathComponent("old")
      try fm.moveItem(at:first,to:old)
      try write(first,"replacement",12)
      let replaced = try scan(try XCTUnwrap(a["id"] as? String))
      XCTAssertTrue(replaced["growthBytes"] is NSNull)
      XCTAssertTrue(replaced["windowGrowthBytes"] is NSNull)
      for i in 3...8 { _ = try add(base.appendingPathComponent("more\(i)"),"Item \(i)") }
      XCTAssertThrowsError(try add(base.appendingPathComponent("ninth"),"Ninth"))
      XCTAssertEqual(try invoke(["list"])["count"] as? Int,8)
    }
  }

  func testAnEmptyRootIsDifferentFromMissingDataAndDeniedAncestors() throws {
    try isolated { base in
      let root = base.appendingPathComponent("chosen")
      try fm.createDirectory(at:root,withIntermediateDirectories:true)
      let observed = try StorageFolderWalk().measure(root.path)
      XCTAssertEqual(observed.logicalBytes,0)
      XCTAssertEqual(observed.allocatedBytes,0)
      let selected = try XCTUnwrap(observed.identity)
      let child = root.appendingPathComponent("child")
      try write(child,"nested",99)
      let blocked = try StorageFolderWalk().measure(child.path,excluding:[selected])
      XCTAssertEqual(blocked.state,"blocked")
      XCTAssertEqual(blocked.entries,0)
      XCTAssertNil(blocked.logicalBytes)
      XCTAssertThrowsError(try StorageFolderWalk().measure(root.path+"/../not-selected"))
      XCTAssertThrowsError(try StorageFolderWalk().measure("//network/share"))
    }
  }

  #if os(macOS)
  func testCloudStubCannotBeCountedAsDownloadedData() throws {
    try isolated { base in
      let root = base.appendingPathComponent("project")
      try write(root,"real",9)
      try write(root,".remote.icloud",40)
      let measured = try StorageFolderWalk().measure(root.path)
      XCTAssertEqual(measured.placeholders,1)
      XCTAssertTrue(measured.partial)
      XCTAssertNil(measured.logicalBytes)
      XCTAssertEqual(measured.observedLogicalBytes,9)
      XCTAssertEqual(measured.files,1)
    }
  }
  #endif
}

extension StorageFolderTests {
  func testScheduleIsExplicitAndReportsNeverStartDueWork() throws {
    try isolated { base in
      XCTAssertFalse(try StorageFolders.runDue(now:now))
      XCTAssertFalse(fm.fileExists(atPath:support.path))
      let folder = base.appendingPathComponent("scheduled")
      try write(folder,"one",7)
      let id = try add(folder)
      XCTAssertFalse(try StorageFolders.runDue(now:now+7*86_400))
      let options = ["schedule","--id",id,"--every-hours","6"]
      let preview = try invoke(options)
      XCTAssertEqual(preview["applied"] as? Bool,false)
      XCTAssertFalse(try StorageFolders.runDue(now:now+7*86_400))
      let saved = try invoke(options+["--apply"])
      XCTAssertEqual(saved["scheduled"] as? Bool,true)
      XCTAssertEqual(saved["everyHours"] as? Int,6)
      XCTAssertEqual(saved["nextScan"] as? Int,now+21_600)
      XCTAssertFalse(try StorageFolders.runDue(now:now+21_599))
      let before = try Data(contentsOf:StorageFolders.file)
      let card = try row(StorageFolders.report(now:now+22_000,since:0,until:now+22_001,labels:true))
      XCTAssertEqual(card["state"] as? String,"unscanned")
      XCTAssertEqual(card["scheduled"] as? Bool,true)
      XCTAssertEqual(try row(invoke(["history"],23_000))["state"] as? String,"unscanned")
      XCTAssertEqual(try Data(contentsOf:StorageFolders.file),before)
      XCTAssertTrue(try StorageFolders.runDue(now:now+21_600))
      XCTAssertFalse(try StorageFolders.runDue(now:now+21_600))
      let measured = try row(invoke(["list"],21_600))
      XCTAssertEqual(measured["logicalBytes"] as? Int,7)
      XCTAssertEqual(measured["lastAutomatic"] as? Bool,true)
      XCTAssertEqual(measured["nextScan"] as? Int,now+43_200)
      try write(folder,"second",5)
      let manual = try scan(id,30_000)
      XCTAssertEqual(manual["lastAutomatic"] as? Bool,false)
      XCTAssertEqual(manual["growthBytes"] as? Int,5)
      XCTAssertEqual(manual["nextScan"] as? Int,now+51_600)
      XCTAssertFalse(try StorageFolders.runDue(now:now+43_200))
      _ = try invoke(["schedule","--alias","project","--every-hours","off","--apply"],43_200)
      XCTAssertFalse(try StorageFolders.runDue(now:now+100_000))
      let disabled = try row(invoke(["list"],100_000))
      XCTAssertEqual(disabled["scheduled"] as? Bool,false)
      XCTAssertTrue(disabled["everyHours"] is NSNull)
      XCTAssertTrue(disabled["nextScan"] is NSNull)
    }
  }

  func testSchedulesBoundEachAttemptIncludingUnavailableRoots() throws {
    try isolated { base in
      let absent = base.appendingPathComponent("absent")
      let project = base.appendingPathComponent("project")
      try write(project,"example",3)
      for url in [absent,project] {
        _ = try invoke(["add","--path",url.path,"--every-hours","24","--apply"])
      }
      let time = now + 7*86_400
      XCTAssertTrue(try StorageFolders.runDue(now:time))
      let first = try XCTUnwrap(try invoke(["list"],7*86_400)["folders"] as? [ObjectMap])
      XCTAssertEqual(first.filter { $0["lastAutomatic"] as? Bool == true }.count,1)
      XCTAssertTrue(try StorageFolders.runDue(now:time))
      XCTAssertFalse(try StorageFolders.runDue(now:time))
      XCTAssertFalse(try StorageFolders.runDue(now:time+86_399))
      let rows = try XCTUnwrap(try invoke(["list"],7*86_400)["folders"] as? [ObjectMap])
      XCTAssertEqual(rows.compactMap { $0["nextScan"] as? Int },[time+86_400,time+86_400])
      XCTAssertEqual(Set(rows.compactMap { $0["scanState"] as? String }),["ready","missing"])
      XCTAssertTrue(rows.allSatisfy { ($0["history"] as? [ObjectMap])?.count == 1 })
      for flags in [
        ["schedule","--all","--every-hours","6","--apply"],
        ["schedule","--alias","absent","--every-hours","3","--apply"],
        ["schedule","--alias","absent","--every-hours","off","--every-hours","6","--apply"],
        ["list","--every-hours","6"],["history","--alias","absent","--apply"],
        ["scan","--all","--every-hours","6"]
      ] { XCTAssertThrowsError(try invoke(flags)) }
    }
  }

  func testMalformedStoredSelectionDoesNotInitiateCollectionOrExposePaths() throws {
    try isolated { base in
      let folder = base.appendingPathComponent("fixture")
      try write(folder,"tiny",1)
      let id = try add(folder)
      _ = try scan(id)
      var stored = try XCTUnwrap(try JSONSerialization.jsonObject(with:Data(contentsOf:StorageFolders.file)) as? ObjectMap)
      var items = try XCTUnwrap(stored["folders"] as? [ObjectMap])
      items[0]["schedule"] = ["hours":1,"enabledAt":now,"next":now+3600]
      items[0]["alias"] = base.path
      stored["folders"] = items
      let bad = try JSONSerialization.data(withJSONObject:stored)
      try bad.write(to:StorageFolders.file)
      XCTAssertThrowsError(try invoke(["list","--labels"])) { error in
        XCTAssertFalse(error.localizedDescription.contains(base.path))
      }
      XCTAssertThrowsError(try StorageFolders.report(now:now+86_400,since:0,until:now+86_401,labels:false))
      XCTAssertThrowsError(try StorageFolders.runDue(now:now+86_400))
      XCTAssertEqual(try Data(contentsOf:StorageFolders.file),bad)
    }
  }

  func testObserverIsEphemeralAndCountsEachDistinctIdentityOnce() throws {
    try isolated { base in
      let folder = base.appendingPathComponent("measured")
      let one = try write(folder,"private-name.data",13)
      try write(folder,"node_modules/secret.bin",4)
      #if !os(Windows)
      try fm.linkItem(at:one,to:folder.appendingPathComponent("alias.data"))
      #else
      _ = one
      #endif
      var observations = [StorageFolderFile]()
      let walker = StorageFolderWalk()
      let result = try walker.measure(folder.path) { observations.append($0) }
      XCTAssertEqual(result.logicalBytes,17)
      XCTAssertEqual(Set(observations.map(\.identity)).count,2)
      XCTAssertEqual(observations.compactMap(\.logicalBytes).sorted(),[4,13])
      XCTAssertTrue(observations.allSatisfy { $0.unique && $0.identity.volume == result.volume })
      let repeated = try walker.measure(folder.path)
      XCTAssertEqual(repeated.uniqueLogicalBytes,0)
      XCTAssertEqual(observations.count,2)
      XCTAssertFalse(fm.fileExists(atPath:support.path))
    }
  }
}
