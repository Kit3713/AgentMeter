import Foundation
import XCTest
@testable import AgentMeterEngine
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

final class StorageWorkFolderTests:XCTestCase {
  private let now = 1_800_000_000
  private func isolated(_ body:(URL,String) throws -> Void) throws {
    let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    let project = temp.appendingPathComponent("compiler work",isDirectory:true)
    try fm.createDirectory(at:project,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:temp) }
    let context = EngineContext(home:temp,support:temp.appendingPathComponent("metadata"),sources:Source.defaults,
                                quotasOnly:true)
    try EngineContext.$active.withValue(context) {
      let added = try StorageFolders.action(["add","--path",project.path,"--alias","Private","--apply"],now:now)
      try body(project,try XCTUnwrap(added["id"] as? String))
    }
  }
  private func request(_ args:[String]) throws -> ObjectMap {
    let result = try StorageCommand.run(["folders"]+args+["--json"],now:now)
    XCTAssertTrue(JSONSerialization.isValidJSONObject(result))
    return result
  }
  private func enabled() throws -> Bool {
    let response = try request(["list"])
    let row = try XCTUnwrap((response["folders"] as? [ObjectMap])?.first)
    XCTAssertEqual(row["workingDirectorySupported"] as? Bool,StorageWorkFolder.supported)
    XCTAssertEqual((row["history"] as? [ObjectMap])?.count,0)
    return try XCTUnwrap(row["workingDirectoryEnabled"] as? Bool)
  }

  func testExplicitConsentAndOptOutWithNoRetrospectiveLabels() throws {
    try isolated { project,id in
      let on = ["context","--id",id,"--working-directory","on"]
      XCTAssertFalse(try enabled())
      XCTAssertTrue(StorageWorkFolder.labels().isEmpty)
      for bad in [
        ["context","--working-directory","on"],["context","--id",id],on+["--all"],
        on+["--working-directory","off"],on+["--alias","Private"],
        ["context","--id",id,"--working-directory","yes"],["list","--working-directory","on"],
        ["scan","--id",id,"--working-directory","on"],["schedule","--id",id,"--working-directory","on"]
      ] { XCTAssertThrowsError(try request(bad)) }
      #if os(macOS) || os(Linux)
      XCTAssertEqual(try request(on)["applied"] as? Bool,false)
      XCTAssertFalse(try enabled())
      XCTAssertEqual(try request(on+["--apply"])["applied"] as? Bool,true)
      XCTAssertTrue(try enabled())
      let first = try XCTUnwrap(StorageWorkFolder.labels().first)
      XCTAssertEqual(first.value,"Private")
      XCTAssertNotEqual(first.key,id)
      XCTAssertNotNil(UUID(uuidString:first.key))
      _ = try request(on+["--apply"])
      XCTAssertEqual(StorageWorkFolder.labels()[first.key],"Private")
      let json = String(decoding:try JSONSerialization.data(withJSONObject:request(["list"])),as:UTF8.self)
      for hidden in [first.key,project.lastPathComponent,"Private"] { XCTAssertFalse(json.contains(hidden)) }
      _ = try request(["context","--alias","Private","--working-directory","off","--apply"])
      XCTAssertFalse(try enabled())
      XCTAssertTrue(StorageWorkFolder.labels().isEmpty)
      _ = try request(on+["--apply"])
      XCTAssertTrue(try enabled())
      XCTAssertNil(StorageWorkFolder.labels()[first.key])
      XCTAssertEqual(StorageWorkFolder.labels().count,1)
      _ = try request(["remove","--id",id,"--apply"])
      XCTAssertTrue(StorageWorkFolder.labels().isEmpty)
      XCTAssertTrue(fm.fileExists(atPath:project.path))
      #else
      XCTAssertThrowsError(try request(on+["--apply"]))
      XCTAssertFalse(try enabled())
      #endif
    }
  }

  #if os(macOS) || os(Linux)
  /// Inspect only our own disposable, blocked child. Closing its stdin
  /// gracefully exits it, without changing a real process or user's profile.
  private func withChild(_ directory:URL,_ body:(ImpactRow) throws -> Void) throws {
    let pipe = Pipe(), proc = Process()
    proc.executableURL = URL(fileURLWithPath:"/bin/cat")
    proc.currentDirectoryURL = directory
    proc.standardInput = pipe
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice
    try proc.run()
    defer { try? pipe.fileHandleForWriting.close(); proc.waitUntilExit() }
    let id = Int(proc.processIdentifier)
    #if os(macOS)
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout.size(ofValue:info))
    let code = proc_pidinfo(proc.processIdentifier,PROC_PIDTBSDINFO,0,&info,size)
    XCTAssertEqual(code,size)
    let born = info.pbi_start_tvsec*1_000_000 + info.pbi_start_tvusec
    #else
    let born = try XCTUnwrap(LinuxProbe().current(id)?.born)
    #endif
    let row = ImpactRow(born:born,id:id,parent:Int(getpid()),root:Int(getpid()),name:"cat",provider:"Test",
                        child:true,written:1024)
    try body(row)
  }

  func testPinnedOwnerAndRootMatchAndImmediateOptOut() throws {
    try isolated { project,id in
      let nested = project.appendingPathComponent("do-not-persist-this",isDirectory:true)
      try fm.createDirectory(at:nested,withIntermediateDirectories:true)
      let sibling = project.deletingLastPathComponent().appendingPathComponent("compiler work sibling",isDirectory:true)
      try fm.createDirectory(at:sibling,withIntermediateDirectories:true)
      var observer = StorageWorkFolder()
      try withChild(nested) { row in
        observer.refreshSelections()
        XCTAssertNil(observer.match(row))
        _ = try request(["context","--id",id,"--working-directory","on","--apply"])
        let token = try XCTUnwrap(StorageWorkFolder.labels().keys.first)
        // A normal synthetic collector is not allowed to inspect processes.
        observer.refresh(now:now)
        XCTAssertNil(observer.match(row))
        // Check the adapter explicitly for this known test child.
        observer.refreshSelections()
        XCTAssertEqual(observer.match(row),token)
        var reused = row
        reused.born = (row.born ?? 0) + 1
        XCTAssertNil(observer.match(reused))
        reused = row
        reused.parent += 1
        XCTAssertNil(observer.match(reused))
        reused = row
        reused.name = "not-the-same-executable"
        XCTAssertNil(observer.match(reused))
        for _ in 0..<StorageWorkFolder.maxChecks { _ = observer.match(row) }
        XCTAssertNil(observer.match(row))
        observer.refreshSelections()
        XCTAssertEqual(observer.match(row),token)
        let cache = try String(contentsOf:StorageFolders.file,encoding:.utf8)
        XCTAssertFalse(cache.contains(nested.lastPathComponent))
        try withChild(sibling) { other in
          observer.refreshSelections()
          XCTAssertNil(observer.match(other))
        }
        _ = try request(["context","--id",id,"--working-directory","off","--apply"])
        observer.refreshSelections()
        XCTAssertNil(observer.match(row))
      }
    }
  }

  func testDirectoryReplacementAndSymlinkDoNotInheritEnrollment() throws {
    try isolated { project,id in
      let on = ["context","--id",id,"--working-directory","on","--apply"]
      _ = try request(on)
      let moved = project.deletingLastPathComponent().appendingPathComponent("previous")
      try fm.moveItem(at:project,to:moved)
      try fm.createDirectory(at:project,withIntermediateDirectories:true)
      try withChild(project) { child in
        var observer = StorageWorkFolder()
        observer.refreshSelections()
        XCTAssertNil(observer.match(child))
        XCTAssertThrowsError(try request(on))
        _ = try request(["context","--id",id,"--working-directory","off","--apply"])
        _ = try request(on)
        observer.refreshSelections()
        XCTAssertNotNil(observer.match(child))
      }
      let link = project.deletingLastPathComponent().appendingPathComponent("symlink")
      try fm.createSymbolicLink(at:link,withDestinationURL:moved)
      let added = try request(["add","--path",link.path,"--apply"])
      let linkID = try XCTUnwrap(added["id"] as? String)
      XCTAssertThrowsError(try request(["context","--id",linkID,"--working-directory","on","--apply"]))
    }
  }
  #endif
}
