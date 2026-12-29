import Foundation
import XCTest
@testable import AgentMeterEngine

final class StorageLinuxTests:XCTestCase {
  typealias Policy = StorageLinuxAccounting
  typealias Disk = Policy.Disk
  typealias Group = Policy.Group

  func testOnlyUniqueWholeDiskCountersAndUnambiguousUnifiedPaths() throws {
    XCTAssertEqual(try Policy.path("0::/user.slice/service@42.scope\n"),"/user.slice/service@42.scope")
    for value in ["0::/\n","0::/x/../a\n","0::/a/.\n","0::/a//b\n","0::/a (deleted)\n",
                  "1:io:/a\n0::/a\n","0::/a\n0::/a\n","0::/x\n\n","0::/x"] {
      XCTAssertThrowsError(try Policy.path(value))
    }
    for name in ["nvme0n1","mmcblk3","sda","sdaa","hdb"] { XCTAssertTrue(Policy.wholeName(name)) }
    for name in ["nvme0n1p1","sda2","dm-0","md0","zram0","loop1","nvme0c5n1","mmcblk3boot0","sr0"] {
      XCTAssertFalse(Policy.wholeName(name))
    }
    XCTAssertTrue(try Policy.visible("0\n"))
    XCTAssertFalse(try Policy.visible("1\n"))
    for flag in ["","1","0\n1\n","2\n"] { XCTAssertThrowsError(try Policy.visible(flag)) }
    XCTAssertEqual(try Policy.writes("8:16 rbytes=5 wbytes=10\n259:2 wbytes=0 wios=0\n"),["259:2":0,"8:16":10])
    for value in ["", "0:0 wbytes=1\n","8:0 rbytes=1\n","8:0 wbytes=-1\n","8:0 wbytes=2 wbytes=5\n",
                  "8:0 wbytes=1\n8:0 wbytes=1\n","8:01 wbytes=0\n","8:0 wbytes=18446744073709551615\n"] {
      XCTAssertThrowsError(try Policy.writes(value))
    }
    XCTAssertThrowsError(try Policy.members("1\n1\n"))
    XCTAssertThrowsError(try Policy.members("0\n"))
    XCTAssertThrowsError(try Policy.members("12\n-1\n"))
    XCTAssertThrowsError(try Policy.leaf("nr_descendants 0\n"))
    XCTAssertThrowsError(try Policy.leaf("nr_descendants 0\nnr_dying_descendants 1\n"))
  }

  func testDiskIntersectionCounterResetsAndAggregation() throws {
    let disk = ["8:0":Disk(sequence:100,written:1024),"8:16":Disk(sequence:101,written:4096)]
    var final = disk
    final["8:0"]?.written += 2048
    final["8:16"]?.written += 8192
    let a = Group(inode:90,threads:[100],writes:["8:0":1024,"253:0":1024])
    let b = Group(inode:90,threads:[100],writes:["8:0":2048,"253:0":2048])
    let c = Group(inode:91,threads:[200],writes:["8:16":128],peak:1)
    let d = Group(inode:91,threads:[200],writes:["8:16":4224],peak:1)
    func report(_ pairs:[(Group,Group)]) throws -> StorageLinuxAudit.Reading {
      try Policy.total(disk,final,groups:pairs,excluded:0,missing:0,elapsed:5000)
    }
    // The stacked 253:0 row describes overlapping bytes and is excluded.
    let together = try report([(a,b),(c,d)])
    XCTAssertEqual(together.state,"partial")
    XCTAssertEqual(together.groupBytes,5120)
    XCTAssertEqual(together.diskBytes,10240)
    XCTAssertEqual(together.groupsMeasured,2)
    let zero = try report([(c,c)])
    XCTAssertEqual(zero.groupBytes,0)
    XCTAssertEqual(zero.state,"reported")
    XCTAssertThrowsError(try report([(b,a)]))
    XCTAssertThrowsError(try report([(c,d),(c,d)]))
    XCTAssertThrowsError(try report([(a,d)]))
    let other = Group(inode:3,threads:[44],writes:["253:0":11])
    XCTAssertNil(try report([(other,other)]).groupBytes)
    // A discrepancy on 8:0 must not be hidden by unrelated bytes on 8:16.
    final["8:0"]?.written = 1024
    XCTAssertNil(try report([(a,b),(c,d)]).groupBytes)
    final["8:0"]?.written = 1
    XCTAssertThrowsError(try report([(a,b)]))
    final["8:0"] = Disk(sequence:137,written:9999)
    XCTAssertThrowsError(try report([(a,b)]))
    final["8:0"] = disk["8:0"]
    final["8:16"] = nil
    XCTAssertThrowsError(try report([(a,b)]))
  }

  private final class Fixture {
    var tick = 0.0
    let gate = StorageAuditGate()
    var onPause:(() -> Void)?
    var paths = [String:String]()
    var denied = Set<String>()
    var identities = [String:UInt64]()
    var rows = [ImpactRow]()
    var current = [Int:Counter]()
    var calls = 0
    let path = "/private-name.service"
    var group:String { "/sys/fs/cgroup"+path }

    func add(_ name:String, pid:Int, inode:UInt64) {
      let root = "/sys/fs/cgroup"+name
      identities[root] = inode
      paths[root+"/cgroup.type"] = "domain\n"
      paths[root+"/cgroup.stat"] = "nr_descendants 0\nnr_dying_descendants 0\n"
      paths[root+"/cgroup.procs"] = "\(pid)\n\(pid+1)\n"
      paths[root+"/cgroup.threads"] = "\(pid+1)\n\(pid+2)\n\(pid)\n"
      paths[root+"/pids.current"] = "3\n"
      paths[root+"/pids.peak"] = "3\n"
      paths[root+"/io.stat"] = "259:0 rbytes=14 wbytes=1024\n"
      for id in [pid,pid+1] {
        let role = id == pid ? "codex" : "compiler-private"
        let parent = id == pid ? 10 : pid
        paths["/proc/\(id)/cgroup"] = "0::\(name)\n"
        rows.append(ImpactRow(born:500,id:id,parent:parent,root:pid,name:role,provider:"Codex",child:id != pid))
        current[id] = Counter(pid:id,parent:parent,born:500,name:role)
      }
    }
    func execute() -> StorageLinuxAudit.Reading {
      let reader = StorageLinuxReader(
        read:{ path in
          if self.denied.contains(path) { throw Policy.Failure.denied }
          guard let value = self.paths[path] else { throw Policy.Failure.absent }
          return value
        },inode:{ self.identities[$0] ?? 0 },current:{ self.current[$0] },
        disks:{
          self.calls += 1
          return ["259:0":Disk(sequence:346,written:self.calls*8192)]
        },clock:{ self.tick },pause:{ self.tick += $0; self.onPause?() })
      return reader.measure(rows:rows,seconds:1,gate:gate)
    }
    init() {
      add(path,pid:44000,inode:42)
      _ = gate.begin()
    }
  }

  func testVerifiedGroupTotalsAndPrivateOutput() throws {
    let f = Fixture()
    f.onPause = { [unowned f] in f.paths[f.group+"/io.stat"] = "259:0 wbytes=5120\n" }
    let r = f.execute()
    XCTAssertEqual(r.state,"reported")
    XCTAssertEqual(r.groupBytes,4096)
    XCTAssertEqual(r.diskBytes,8192)
    let report = r.json(seconds:1,now:1)
    XCTAssertEqual(report["platform"] as? String,"Linux")
    for key in ["aiWriteBytes","unassignedWriteBytes","directWriteBytes","childWriteBytes"] {
      XCTAssertTrue(report[key] is NSNull)
    }
    let text = try XCTUnwrap(StorageLinuxAudit.text(report))
    XCTAssertTrue(text.contains(StorageLinuxAudit.groupScope))
    let receipt = FleetStorageReceipt.audit(report,now:1,platform:"Linux")
    let managed = FleetDisplay.description(["measurement":receipt.json],action:"status")
    XCTAssertTrue(managed.contains(StorageLinuxAudit.groupScope))
    let document = try JSONSerialization.data(withJSONObject:report)
    let output = text + String(decoding:document,as:UTF8.self)
    for value in ["private-name","compiler-private","259:0","44000","/sys","/proc","codex"] {
      XCTAssertFalse(output.contains(value))
    }
  }

  func testUnrelatedHiddenMigratedOrChangedProcessesExcludeEntireGroup() throws {
    for (name,value) in [
      ("cgroup.type","threaded\n"),("cgroup.threads","44000\n44001\n44002\n44009\n"),
      ("pids.current","4\n"),("cgroup.procs","44000\n44001\n77777\n"),
      ("cgroup.stat","nr_descendants 1\nnr_dying_descendants 0\n"),("io.stat","")
    ] {
      let f = Fixture()
      f.paths[f.group+"/"+name] = value
      let r = f.execute()
      XCTAssertNil(r.groupBytes)
      XCTAssertEqual(f.tick,0)
    }
    let missing = Fixture()
    missing.current[44001] = nil
    XCTAssertNil(missing.execute().groupBytes)
    let changed = Fixture()
    changed.onPause = { [unowned changed] in
      changed.current[44000]?.born = changed.tick < 0.7 ? 999 : 500
    }
    XCTAssertNil(changed.execute().groupBytes)
    let moved = Fixture()
    moved.onPause = { [unowned moved] in moved.paths["/proc/44000/cgroup"] = "0::/other\n" }
    XCTAssertNil(moved.execute().groupBytes)
    let replaced = Fixture()
    replaced.onPause = { [unowned replaced] in replaced.identities[replaced.group] = 72 }
    XCTAssertNil(replaced.execute().groupBytes)
  }

  func testDenialAndPartialCoverageNeverBecomeZeroOrFullCoverage() {
    let f = Fixture()
    f.denied.insert(f.group+"/io.stat")
    let denied = f.execute()
    XCTAssertEqual(denied.state,"denied")
    XCTAssertNil(denied.groupBytes)
    XCTAssertNil(denied.diskBytes)
    f.add("/other.service",pid:55000,inode:51)
    let partial = f.execute()
    XCTAssertEqual(partial.state,"partial")
    XCTAssertEqual(partial.groupsExcluded,1)
    XCTAssertEqual(partial.groupsMeasured,1)
    XCTAssertEqual(partial.groupBytes,0)
    let noTarget = Fixture()
    noTarget.rows.removeAll()
    XCTAssertEqual(noTarget.execute().state,"no-targets")
    XCTAssertEqual(noTarget.calls,0)
  }

  func testMissingAndEmptyIOStatsExplainLocalAndManagedResults() throws {
    let change = FleetChange(operation:.diskAudit,value:"1")
    for issue in [StorageLinuxAudit.GroupIssue.missing,.empty] {
      let f = Fixture()
      f.paths[f.group+"/io.stat"] = issue == .missing ? nil : " \n"
      for partial in [false,true] {
        if partial { f.add("/available.service",pid:55000,inode:51) }
        let r = f.execute()
        XCTAssertEqual(r.groupIssue,issue)
        XCTAssertEqual(r.groupsExcluded,1)
        XCTAssertEqual(r.state,partial ? "partial":"unavailable")
        XCTAssertEqual(r.groupBytes,partial ? 0:nil)
        let local = r.json(seconds:1,now:9)
        XCTAssertTrue(try XCTUnwrap(StorageLinuxAudit.text(local)).contains(issue.explanation))
        var receipt = FleetStorageReceipt.audit(local,now:9,platform:"Linux")
        XCTAssertEqual(try JSONDecoder().decode(FleetStorageReceipt.self,from:JSONEncoder().encode(receipt)),receipt)
        XCTAssertTrue(receipt.valid(for:change,from:9,until:100))
        let managed = FleetDisplay.description(["measurement":receipt.json],action:"status")
        XCTAssertTrue(managed.contains(issue.explanation))
        XCTAssertFalse(managed.contains("private-name"))
        receipt.platform = "Windows"
        XCTAssertFalse(receipt.valid(for:change,from:9,until:100))
      }
    }
  }

  func testTaskPeakChangesBetweenPollsExcludeGroupAndUnknownPeakIsPartial() {
    let f = Fixture()
    f.onPause = { [unowned f] in f.paths[f.group+"/pids.peak"] = "4\n" }
    XCTAssertNil(f.execute().groupBytes)
    for peak in ["7\n",nil] {
      let f = Fixture()
      f.paths[f.group+"/pids.peak"] = peak
      let partial = f.execute()
      XCTAssertEqual(partial.state,"partial")
      XCTAssertEqual(partial.groupBytes,0)
      XCTAssertTrue(partial.notes.contains { $0.contains("peak") })
    }
  }

  func testCancellationDiscardsAllMeasurementsAndResetsForNextUserAction() {
    let f = Fixture()
    XCTAssertFalse(f.gate.begin())
    f.onPause = { [unowned f] in _ = f.gate.cancel() }
    let r = f.execute()
    XCTAssertEqual(r.state,"cancelled")
    XCTAssertNil(r.groupBytes)
    XCTAssertNil(r.diskBytes)
    XCTAssertTrue(f.gate.cancelled(finish:true))
    XCTAssertEqual(f.gate.cancel(),0)
    XCTAssertTrue(f.gate.begin())
    XCTAssertFalse(f.gate.cancelled())
    XCTAssertFalse(f.gate.cancelled(finish:true))
  }

  func testIsolatedProfileCannotStartRealAudit() {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let profile = EngineContext(home:root,support:root,sources:[],quotasOnly:true)
    let result = EngineContext.$active.withValue(profile) {
      StorageLinuxAudit.run(seconds:1,now:5)
    }
    XCTAssertEqual(result["state"] as? String,"unavailable")
    XCTAssertTrue(result["elapsedMs"] is NSNull)
    XCTAssertTrue(result["groupWriteBytes"] is NSNull)
  }
}
