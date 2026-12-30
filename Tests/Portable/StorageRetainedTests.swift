import Foundation
import XCTest
@testable import AgentMeterEngine

/// Synthetic directories and counters only. The reporter never opens an
/// editor database or follows a worktree pointer to discover another path.
final class StorageRetainedTests:XCTestCase {
  private let now = 1_798_760_000
  private let grant = [UInt8](repeating:0x47,count:32)
  private func isolated(_ run:() throws -> Void) throws {
    try StorageDevices.$offline.withValue(true) { try FleetFixtures.isolated(run) }
  }
  @discardableResult
  private func write(_ root:URL,_ path:String,_ count:Int) throws -> URL {
    let file = root.appendingPathComponent(path)
    try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
    try Data(repeating:0x63,count:count).write(to:file)
    return file
  }
  private func item(_ report:ObjectMap,_ label:String) throws -> ObjectMap {
    try XCTUnwrap((report["rows"] as? [ObjectMap])?.first { $0["label"] as? String == label })
  }
  private func group(_ item:ObjectMap,_ name:StorageRetained.Group) throws -> ObjectMap {
    let report = try XCTUnwrap(item["retained"] as? ObjectMap)
    return try XCTUnwrap((report["rows"] as? [ObjectMap])?.first { $0["name"] as? String == name.rawValue })
  }
  private func query(_ names:[String]) throws -> FleetToolQuery {
    try FleetToolQuery(FleetControlCommand.Options(["inspect","studio","storage"]+names),now:now)
  }
  private func bytes(_ object:Any) throws -> Data {
    try JSONSerialization.data(withJSONObject:object,options:[.sortedKeys])
  }
  private func checked(_ query:FleetToolQuery,_ wire:ObjectMap) throws -> ObjectMap {
    let payload = try bytes(wire)
    XCTAssertLessThan(payload.count,FleetInspection.maximum)
    XCTAssertFalse(String(decoding:payload,as:UTF8.self).contains("private-"))
    let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with:payload) as? ObjectMap)
    return try FleetToolReports.checked(query,decoded,at:now)
  }

  func testKnownRootsSubdivideExistingInventoryAndCountLinksOnce() throws {
    try isolated {
      let roots = StorageFootprint.roots.filter { StorageRetained.Scope.known($0.label) != nil }
      XCTAssertEqual(roots.count,5)
      func path(_ label:String) throws -> URL { try XCTUnwrap(roots.first { $0.label == label }?.url) }
      let cursor = try path("Cursor desktop"), work = try path("Codex worktrees")
      let ollama = try path("Ollama"), studio = try path("LM Studio"), hub = try path("Hugging Face")
      try write(cursor,"User/globalStorage/state.vscdb",100)
      try write(cursor,"User/workspaceStorage/private-id/state.vscdb",17)
      try write(cursor,"User/globalStorage/state.vscdb-wal",33)
      try write(cursor,"User/globalStorage/state.vscdb-shm",41)
      try write(cursor,"User/globalStorage/state.vscdb.backup",43)
      try write(cursor,"Cache/private-file",53)
      try write(cursor,"state.vscdb",29)
      try write(work,"private-repo/.git",7)
      try write(work,"private-repo/.build/out",9)
      try write(work,"private-repo/node_modules/pkg",15)
      try write(work,"private-repo/objects/pack/bogus",23)
      try write(work,"nested/.git/objects/pack/private-file.idx",31)
      let blob = try write(ollama,"blobs/private-digest",1234)
      try write(ollama,"manifests/private-model/name",137)
      try write(studio,"private-model/part.GGUF",456)
      try write(studio,"private-model/part.safetensors",78)
      try write(hub,"models--private-repo/snapshots/private-id/file",19)
      try write(hub,"models--private-repo/blobs/other",141)
      try fm.linkItem(at:blob,to:hub.appendingPathComponent("models--private-repo/blobs/duplicate"))
      #if !os(Windows)
      let external = try write(home,"private-external",65_536)
      try fm.createSymbolicLink(at:work.appendingPathComponent("private-link"),withDestinationURL:external)
      try fm.createSymbolicLink(at:hub.appendingPathComponent("models--private-repo/snapshots/linked.gguf"),withDestinationURL:blob)
      #endif
      let scan = try StorageFootprint.scan(roots,now:now-60,prior:nil)
      XCTAssertTrue(scan.valid)
      XCTAssertFalse(scan.partial)
      let report = scan.render(now:now)
      for (name,expected) in [
        ("Cursor desktop",[StorageRetained.Group.database:117,.wal:33,.shm:41,.user:43,.caches:53,.app:29]),
        ("Codex worktrees",[.checkout:30,.output:9,.dependencies:15,.pack:31]),
        ("Ollama",[.blobs:1234,.manifests:137]),("LM Studio",[.gguf:456,.tensors:78]),
        ("Hugging Face",[.blobs:141,.snapshots:19])
      ] {
        let row = try item(report,name)
        let retained = try XCTUnwrap(row["retained"] as? ObjectMap)
        let values = try XCTUnwrap(retained["rows"] as? [ObjectMap])
        XCTAssertEqual(values.count,expected.count)
        XCTAssertEqual(row["logicalBytes"] as? Int,expected.values.reduce(0,+))
        XCTAssertEqual(row["allocatedBytes"] as? Int,measuredSum(values.map { $0["allocatedBytes"] as? Int }))
        for (type,size) in expected {
          let value = try group(row,type)
          XCTAssertEqual(value["logicalBytes"] as? Int,size)
          XCTAssertNil(value["growthBytes"])
        }
      }
      XCTAssertEqual(try item(report,"Hugging Face")["sharedLinks"] as? Int,1)
      try StorageFile.write(scan,to:StorageFootprint.file)
      let stored = try XCTUnwrap(StorageFile.read(StorageFootprint.Record.self,from:StorageFootprint.file))
      let interrupted = try StorageFootprint.scan(roots,now:now-45,prior:stored,entryLimit:1)
      XCTAssertTrue(interrupted.partial)
      try write(cursor,"User/globalStorage/state.vscdb",65536)
      try fm.removeItem(at:cursor.appendingPathComponent("User/globalStorage/state.vscdb-wal"))
      let again = try StorageFootprint.scan(roots,now:now-10,prior:interrupted)
      let latest = again.render(now:now)
      let changed = try item(latest,"Cursor desktop")
      XCTAssertEqual((changed["retained"] as? ObjectMap)?["baselineAt"] as? Int,now-60)
      XCTAssertEqual(try group(changed,.database)["logicalGrowthBytes"] as? Int,65436)
      XCTAssertEqual(try group(changed,.wal)["logicalGrowthBytes"] as? Int,-33)
      XCTAssertEqual(try group(changed,.wal)["files"] as? Int,0)
      XCTAssertEqual(try group(changed,.shm)["growthBytes"] as? Int,0)
      try StorageFile.write(again,to:StorageFootprint.file)
      let q = try query(["footprint"])
      let wire = try FleetToolReports.export(q,now:now,key:grant)
      let received = try checked(q,wire)
      let window = try XCTUnwrap((changed["retained"] as? ObjectMap)?["writers"] as? ObjectMap)
      XCTAssertEqual(window["from"] as? Int,now-59)
      XCTAssertEqual(window["until"] as? Int,now-9)
      XCTAssertEqual(window["wholeSamples"] as? Bool,true)
      let text = try XCTUnwrap(StorageCommand.text(latest))
      XCTAssertTrue(text.contains("Cursor state.vscdb-wal"))
      XCTAssertTrue(text.contains("--since \(now-59) --until \(now-9) --whole-samples"))
      XCTAssertEqual(try bytes(XCTUnwrap(item(received,"Cursor desktop")["retained"])),
                     try bytes(XCTUnwrap(changed["retained"])))
      for field in ["size","name","duplicate","time","path"] {
        var forged = wire
        var entries = try XCTUnwrap(wire["rows"] as? [ObjectMap])
        let index = try XCTUnwrap(entries.firstIndex { $0["label"] as? String == "Cursor desktop" })
        var detail = try XCTUnwrap(entries[index]["retained"] as? ObjectMap)
        var groups = try XCTUnwrap(detail["rows"] as? [ObjectMap])
        switch field {
        case "name": groups[0]["name"] = "GGUF weights"
        case "duplicate": groups.append(groups[0])
        case "time": detail["writers"] = ["from":now-1,"until":now,"wholeSamples":true] as ObjectMap
        case "path": groups[0]["path"] = "/private-folder"
        default: groups[0]["logicalBytes"] = 999_999
        }
        detail["rows"] = groups
        entries[index]["retained"] = detail
        forged["rows"] = entries
        XCTAssertThrowsError(try FleetToolReports.checked(q,forged,at:now),field)
      }
      XCTAssertThrowsError(try FleetToolReports.checked(q,wire,at:now,retainedStorage:false))
      for format:FleetRequest.InspectionFormat? in [nil,.expanded] {
        let legacy = try FleetToolReports.export(q,now:now,key:grant,inspectionFormat:format,retainedStorage:false)
        XCTAssertNil(try item(checked(q,legacy),"Cursor desktop")["retained"])
      }
      var legacy = again
      for i in legacy.rows.indices { legacy.rows[i].retained = nil }
      let upgraded = try StorageFootprint.scan(roots,now:now-9,prior:legacy).render(now:now)
      XCTAssertNil(try group(item(upgraded,"Cursor desktop"),.database)["growthBytes"])
      try fm.moveItem(at:cursor,to:home.appendingPathComponent("private-previous"))
      try write(cursor,"User/globalStorage/state.vscdb",100)
      let replaced = try StorageFootprint.scan(roots,now:now,prior:again).render(now:now)
      XCTAssertNil(try group(item(replaced,"Cursor desktop"),.database)["growthBytes"])
    }
  }

  func testInterruptedProjectRestoresSharedCreditsAndSuppressesPartialGrowth() throws {
    try isolated {
      let root = home.appendingPathComponent("private-project")
      let linked = try write(root,".git/objects/pack/private-blob",71)
      for i in 0..<10 {
        let path = ".git/objects/\(i)"
        for n in 0..<5 { try write(root,path + "/private-\(n)",97) }
        try fm.linkItem(at:linked,to:root.appendingPathComponent(path + "/shared"))
      }
      let expected = try StorageFolderWalk().measure(root.path,retained:.project)
      let id = UUID().uuidString, stamp = epoch()
      let window = StorageBuildEvidence.Window(from:stamp-600,until:stamp+1,basis:.previous)
      var prior = StorageFolderMeasurement()
      var pages = [StorageFolderProgress.Page]()
      defer { for page in pages { page.discard() } }
      for i in 0..<16 {
        let diagnostic = StorageFolderWalk.Diagnostic(folder:id,now:stamp+2+i,window:window,earlier:prior.analysis,pages:pages)
        prior = try StorageFolderWalk(entryLimit:28).measure(root.path,diagnostic:diagnostic,retained:.project)
        guard let saved = prior.progress else { break }
        pages = saved
        let fragment = try XCTUnwrap(prior.retained?.render(at:stamp+2+i,baselineAt:stamp,partial:true,now:stamp+2+i))
        XCTAssertTrue(fragment["baselineAt"] is NSNull)
        XCTAssertNil(fragment["writers"])
        let data = try Data(contentsOf:XCTUnwrap(saved.last).url)
        XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("private-"))
      }
      XCTAssertFalse(pages.isEmpty)
      XCTAssertEqual(prior.state,"ready","\(prior.issues)")
      XCTAssertEqual(prior.files,51)
      XCTAssertEqual(prior.hardLinks,10)
      XCTAssertEqual(prior.retained?.groups,expected.retained?.groups)
      XCTAssertEqual(prior.retained?.groups[.shared]?.logicalBytes,71)
      XCTAssertEqual(prior.retained?.groups[.objects]?.logicalBytes,50*97)
      XCTAssertNil(prior.retained?.groups[.pack])
    }
  }

  func testGitDetailsRetainComparableScansAndFollowNoPointers() throws {
    try isolated {
      let root = home.appendingPathComponent("private-repo")
      let pack = try write(root,".git/objects/pack/private-file.pack",16_384)
      let loose = try write(root,".git/objects/af/private-object",4_096)
      try write(root,".git/logs/objects/pack/unrelated",39)
      try write(root,"objects/pack/unrelated",61)
      try write(root,"alternate/.git",11)
      let linked = try write(root,".git/objects/pack/shared.idx",45)
      try fm.linkItem(at:linked,to:root.appendingPathComponent("shared"))
      let added = try StorageFolders.action(["add","--path",root.path,"--alias","private-name","--apply"],now:now-100)
      XCTAssertEqual(added["scanned"] as? Bool,false)
      func scan(_ stamp:Int) throws -> ObjectMap {
        let report = try StorageFolders.action(["scan","--alias","private-name"],now:stamp)
        return try XCTUnwrap((report["folders"] as? [ObjectMap])?.first)
      }
      let first = try scan(now-90)
      XCTAssertEqual(try group(first,.pack)["logicalBytes"] as? Int,16_384)
      XCTAssertEqual(try group(first,.objects)["logicalBytes"] as? Int,4096)
      XCTAssertEqual(try group(first,.shared)["logicalBytes"] as? Int,45)
      XCTAssertEqual(first["logicalBytes"] as? Int,20_636)
      XCTAssertEqual(first["hardLinks"] as? Int,1)
      let direct = try StorageFolderWalk().measure(pack.deletingLastPathComponent().path,retained:.project)
      XCTAssertEqual(direct.retained?.groups[.pack]?.logicalBytes,16_429)
      try Data(repeating:0x2A,count:16_384).write(to:pack)
      let overwritten = try scan(now-50)
      XCTAssertEqual(try group(overwritten,.pack)["logicalGrowthBytes"] as? Int,0)
      try Data(repeating:0x2B,count:32_768).write(to:pack)
      try fm.removeItem(at:loose)
      let last = try scan(now-5)
      let current = try group(last,.pack)
      XCTAssertEqual(current["logicalGrowthBytes"] as? Int,16_384)
      XCTAssertEqual(try group(last,.objects)["logicalGrowthBytes"] as? Int,-4096)
      let oldBytes = try XCTUnwrap(group(overwritten,.pack)["allocatedBytes"] as? Int)
      XCTAssertEqual(current["growthBytes"] as? Int,try XCTUnwrap(current["allocatedBytes"] as? Int)-oldBytes)
      let old = try StorageFolders.report(now:now,since:now-100,until:now-30,labels:false)
      XCTAssertNil((old["folders"] as? [ObjectMap])?.first?["retained"])
      for route in [[],["folders"]] {
        let q = try query(route + ["--since","7d"])
        let wire = try FleetToolReports.export(q,now:now,key:grant)
        let checked = try checked(q,wire)
        let result = try route.isEmpty ? XCTUnwrap(checked["folders"] as? ObjectMap) : checked
        let folder = try XCTUnwrap((result["folders"] as? [ObjectMap])?.first)
        XCTAssertEqual(try bytes(XCTUnwrap(last["retained"])),try bytes(XCTUnwrap(folder["retained"])))
        let legacy = try FleetToolReports.export(q,now:now,key:grant,retainedStorage:false)
        XCTAssertFalse(String(decoding:try bytes(legacy),as:UTF8.self).contains("\"retained\""))
      }
    }
  }

  func testScheduledSubtotalsAppearWithoutManualCreationAnalysis() throws {
    try isolated {
      let root = home.appendingPathComponent("private-scheduled")
      try write(root,".git/objects/pack/private-file.pack",7123)
      _ = try StorageFolders.action(["add","--path",root.path,"--every-hours","6","--apply"],now:now-21600)
      XCTAssertTrue(try StorageFolders.runDue(now:now))
      let report = try StorageCommand.run(["--json"],now:now+1)
      let folder = try XCTUnwrap(((report["folders"] as? ObjectMap)?["folders"] as? [ObjectMap])?.first)
      XCTAssertNil(folder["analysis"])
      XCTAssertEqual(try group(folder,.pack)["logicalBytes"] as? Int,7123)
      let text = try XCTUnwrap(StorageCommand.text(report))
      XCTAssertTrue(text.contains("Git object packs"))
      XCTAssertFalse(text.contains("private-"))
    }
  }
}
