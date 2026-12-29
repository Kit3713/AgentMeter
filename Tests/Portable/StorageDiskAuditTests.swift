import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

// All tests inject the capture function or feed synthetic events to the
// portable reducer. No test starts an OS tracing session or observes a user.
final class StorageDiskAuditTests: XCTestCase {
  private let args = ["--start","--seconds","2","--json"]
  private let write = UInt32(AM_DISK_WRITE), start = UInt32(AM_DISK_WRITE_INIT)
  private let direct = Int32(AM_DISK_DIRECT), child = Int32(AM_DISK_CHILD)

  private func outcome(_ totals:AMDiskAuditTotals, _ status:Int = AM_DISK_AUDIT_REPORTED) throws -> ObjectMap {
    let report = try StorageDiskAudit.action(args,now:1_800_000_000) { seconds, _, value in
      XCTAssertEqual(seconds,2)
      value = totals
      return Int32(status)
    }
    XCTAssertTrue(JSONSerialization.isValidJSONObject(report))
    XCTAssertEqual(report["kind"] as? String,"disk-audit")
    XCTAssertEqual(report["source"] as? String,"Windows ETW DiskIo")
    XCTAssertEqual(report["requestedSeconds"] as? Int,2)
    XCTAssertEqual(report["requestedAt"] as? Int,1_800_000_000)
    XCTAssertNil(report["aiSharePct"])
    XCTAssertNil(report["wearPct"])
    return report
  }

  private func finish(_ tracker:OpaquePointer, host:Int64 = 1000, lost:Int64 = 0,
                      dropped:Int64 = 0, incomplete:Int32 = 0) -> AMDiskAuditTotals {
    var totals = AMDiskAuditTotals()
    let quality = AMDiskAuditQuality(eventsLost:lost,buffersLost:dropped,
                                     hostBracketBytes:host,elapsedMs:2000,incomplete:incomplete)
    am_disk_audit_finish(tracker,quality,&totals)
    return totals
  }

  private func event(_ tracker:OpaquePointer, _ tick:UInt64, _ thread:UInt32,
                     _ key:UInt64, bytes:UInt32? = nil) {
    am_disk_audit_event(tracker,AMDiskAuditEvent(tick:tick,request:key,thread:thread,
                                                 bytes:bytes ?? 0,opcode:bytes == nil ? start : write))
  }

  private func collect() throws -> OpaquePointer {
    let t = try XCTUnwrap(am_disk_audit_begin(100,200))
    XCTAssertEqual(am_disk_audit_target(t,41,direct),1)
    XCTAssertEqual(am_disk_audit_target(t,42,child),1)
    am_disk_audit_confirm(t,41)
    am_disk_audit_confirm(t,42)
    return t
  }

  func testSourceAndDurationMustBeExplicit() throws {
    let never:StorageDiskAudit.Capture = { _,_,_ in
      XCTFail("A missing or invalid consent flag reached the native collector.")
      return 0
    }
    for bad in [[],["--start"],["--seconds","1"],["--start","--seconds"],
                args+["--start"],args+["--seconds","1"],args+["--json"],
                args+["--labels","--labels"],args+["--apply"],args+["--follow"]] {
      XCTAssertThrowsError(try StorageDiskAudit.action(bad,now:0,capture:never))
    }
    for value in ["-1","+1","0","31","01","1.5","30s",""," 1","999999999999999"] {
      XCTAssertThrowsError(try StorageDiskAudit.duration(["--seconds",value,"--start"]))
    }
    for n in [1,30] {
      XCTAssertEqual(try StorageDiskAudit.duration(["--seconds",String(n),"--json","--start"]),Int32(n))
    }
    for flag in ["--help","-h"] {
      let guide = try StorageDiskAudit.action([flag],now:0,capture:never)
      XCTAssertTrue((guide["help"] as? String)?.contains("--start") == true)
    }
    let foreground = try StorageDiskAudit.$foregroundCLI.withValue(true) {
      try StorageDiskAudit.action(args,now:0) { _,cli,_ in
        XCTAssertTrue(cli)
        return Int32(AM_DISK_AUDIT_CANCELLED)
      }
    }
    XCTAssertEqual(foreground["state"] as? String,"cancelled")
    XCTAssertFalse(StorageDiskAudit.foregroundCLI)
  }

  func testNonReportedStatesNeverReturnResidualCounts() throws {
    let states = [(AM_DISK_AUDIT_UNAVAILABLE,"unavailable"),(AM_DISK_AUDIT_DENIED,"denied"),
                  (AM_DISK_AUDIT_BUSY,"busy"),(AM_DISK_AUDIT_CANCELLED,"cancelled"),
                  (AM_DISK_AUDIT_NO_TARGETS,"no-targets"),(AM_DISK_AUDIT_ERROR,"error"),
                  (AM_DISK_AUDIT_STOP_FAILED,"error"),(302,"error")]
    let t = try collect()
    event(t,105,41,1)
    event(t,110,41,1,bytes:500)
    let totals = finish(t)
    for (code,state) in states {
      let report = try outcome(totals,code)
      XCTAssertEqual(report["state"] as? String,state)
      XCTAssertEqual(report["partial"] as? Bool,true)
      for key in ["observedWriteBytes","directWriteBytes","aiWriteBytes","hostBracketBytes",
                  "elapsedMs","eventsLost","completedWrites"] { XCTAssertTrue(report[key] is NSNull) }
      XCTAssertFalse(try XCTUnwrap(StorageDiskAudit.text(report)).contains("500"))
    }
  }

  func testCompletedWritesConserveBytesAndExcludeUnrelatedWork() throws {
    let t = try collect()
    event(t,99,42,1,bytes:300)
    event(t,100,41,103)
    event(t,120,41,103,bytes:320)
    // Reusing the same request key after completion is normal.
    event(t,130,42,103)
    event(t,160,42,103,bytes:80)
    event(t,161,27,700)
    event(t,170,27,700,bytes:150)
    event(t,180,42,800) // an in-flight start is never itself a write
    event(t,200,42,800,bytes:750)
    am_disk_audit_event(t,AMDiskAuditEvent(tick:172,request:12,thread:41,bytes:500,opcode:10))
    let result = try outcome(finish(t,host:600))
    XCTAssertEqual(result["state"] as? String,"reported")
    XCTAssertEqual(result["completedWrites"] as? Int,3)
    XCTAssertEqual(result["observedWriteBytes"] as? Int,550)
    XCTAssertEqual(result["directWriteBytes"] as? Int,320)
    XCTAssertEqual(result["childWriteBytes"] as? Int,80)
    XCTAssertEqual(result["aiWriteBytes"] as? Int,400)
    XCTAssertEqual(result["unassignedWriteBytes"] as? Int,150)
    XCTAssertEqual(result["hostBracketBytes"] as? Int,600)
    XCTAssertTrue(try XCTUnwrap(StorageDiskAudit.text(result)).contains("AI-linked 400 B"))
  }

  func testReleasedThreadsConflictingRequestsAndUnsuitablePairs() throws {
    let t = try collect()
    XCTAssertEqual(am_disk_audit_target(t,45,child),1)
    event(t,100,45,1)
    event(t,102,45,1,bytes:20) // no confirmation at the end
    event(t,103,41,2)
    event(t,104,42,2,bytes:30) // issuer changed
    event(t,105,41,3)
    event(t,106,41,3)
    event(t,107,41,3,bytes:40) // duplicate start
    event(t,109,41,4)
    event(t,108,41,4,bytes:50) // completion predates start
    event(t,110,42,5,bytes:60) // no start
    event(t,111,41,6)
    event(t,112,41,6,bytes:70)
    let result = try outcome(finish(t))
    XCTAssertEqual(result["state"] as? String,"partial")
    XCTAssertEqual(result["unmatchedWrites"] as? Int,4)
    XCTAssertEqual(result["aiWriteBytes"] as? Int,70)
    XCTAssertEqual(result["unassignedWriteBytes"] as? Int,200)

    let reused = try collect()
    XCTAssertEqual(am_disk_audit_target(reused,41,child),0)
    event(reused,120,41,1)
    event(reused,122,41,1,bytes:250)
    let ambiguous = try outcome(finish(reused))
    XCTAssertEqual(ambiguous["state"] as? String,"partial")
    XCTAssertEqual(ambiguous["unassignedWriteBytes"] as? Int,250)
  }

  func testLowConfidenceAndZeroAreSeparate() throws {
    for (lost,dropped,invalid,host) in [(1,0,false,800),(0,1,false,800),
                                       (0,0,true,800),(0,0,false,399)] {
      let t = try collect()
      event(t,119,42,12)
      event(t,120,42,12,bytes:400)
      if invalid { am_disk_audit_invalid(t) }
      let report = try outcome(finish(t,host:Int64(host),lost:Int64(lost),dropped:Int64(dropped)))
      XCTAssertEqual(report["state"] as? String,"partial")
      XCTAssertEqual(report["observedWriteBytes"] as? Int,400)
      XCTAssertEqual(report["unassignedWriteBytes"] as? Int,400)
      XCTAssertTrue(report["aiWriteBytes"] is NSNull)
      XCTAssertTrue(report["directWriteBytes"] is NSNull)
    }
    let empty = try outcome(finish(collect(),host:0))
    XCTAssertTrue(empty["observedWriteBytes"] is NSNull)
    XCTAssertTrue(empty["aiWriteBytes"] is NSNull)
    XCTAssertEqual(empty["hostBracketBytes"] as? Int,0)
    let missingStart = try collect()
    event(missingStart,111,41,501,bytes:120)
    let missing = try outcome(finish(missingStart))
    XCTAssertEqual(missing["unassignedWriteBytes"] as? Int,120)
    XCTAssertTrue(missing["aiWriteBytes"] is NSNull)
    let masked = try collect()
    event(masked,110,0,0)
    event(masked,111,0,0,bytes:120)
    XCTAssertTrue(try outcome(finish(masked))["aiWriteBytes"] is NSNull)
    let unrelated = try collect()
    event(unrelated,118,901,808)
    event(unrelated,119,901,808,bytes:200)
    let zero = try outcome(finish(unrelated,host:-1))
    XCTAssertTrue(zero["hostBracketBytes"] is NSNull)
    XCTAssertEqual(zero["aiWriteBytes"] as? Int,0)
    XCTAssertEqual(zero["state"] as? String,"partial")
  }

  func testPendingTableDropsCollisionsWithoutInventingLinks() throws {
    let t = try collect()
    // Five simultaneous keys whose low hash bits select the same 4-way set.
    for n in 1...5 { event(t,110,41,UInt64(n)<<44) }
    for n in 1...5 { event(t,120,41,UInt64(n)<<44,bytes:100) }
    event(t,130,42,6<<44)
    event(t,140,42,6<<44,bytes:60)
    let report = try outcome(finish(t))
    XCTAssertEqual(report["state"] as? String,"partial")
    XCTAssertEqual(report["unmatchedWrites"] as? Int,1)
    XCTAssertEqual(report["aiWriteBytes"] as? Int,460)
    XCTAssertEqual(report["unassignedWriteBytes"] as? Int,100)
  }

  func testMaskedCompletionsCannotTurnIntoAMeasuredZero() throws {
    let identities:[(UInt32,UInt64)] = [(0,80),(.max,81),(901,0)]
    for (thread,key) in identities {
      let t = try collect()
      event(t,110,901,72)
      event(t,111,901,72,bytes:200) // unrelated, fully identified write
      event(t,115,thread,key,bytes:300)
      let result = try outcome(finish(t))
      XCTAssertEqual(result["state"] as? String,"partial")
      XCTAssertEqual(result["unmatchedWrites"] as? Int,1)
      XCTAssertEqual(result["observedWriteBytes"] as? Int,500)
      XCTAssertEqual(result["unassignedWriteBytes"] as? Int,500)
      XCTAssertTrue(result["aiWriteBytes"] is NSNull)
      XCTAssertTrue(result["directWriteBytes"] is NSNull)
      XCTAssertTrue(result["childWriteBytes"] is NSNull)

      let at = 1_800_000_000
      let change = FleetChange(operation:.diskAudit,value:"2")
      let receipt = FleetStorageReceipt.audit(result,now:at,platform:"Windows")
      let encoded = try JSONEncoder().encode(receipt)
      let remote = try JSONDecoder().decode(FleetStorageReceipt.self,from:encoded)
      XCTAssertTrue(remote.valid(for:change,from:at,until:at+120))
      XCTAssertFalse(remote.valid(for:change,from:at+30,until:at+120))
      XCTAssertEqual(remote.json["state"] as? String,"partial")
      XCTAssertEqual(remote.json["unmatchedWrites"] as? Int,1)
      XCTAssertEqual(remote.json["unassignedWriteBytes"] as? Int,500)
      XCTAssertTrue(remote.json["aiWriteBytes"] is NSNull)
      XCTAssertTrue(remote.json["directWriteBytes"] is NSNull)
      XCTAssertTrue(remote.json["childWriteBytes"] is NSNull)
    }
  }

  func testAmbiguousCompletionsLeaveVerifiedCompilerWritesIntact() throws {
    let t = try collect()
    event(t,110,41,12)
    event(t,110,41,12,bytes:80) // a timestamp tie cannot establish ordering
    event(t,111,41,12)
    event(t,112,0,12,bytes:90) // a masked issuer with a candidate key
    event(t,113,0,0,bytes:40)  // no key and no issuer
    event(t,120,42,12)
    event(t,121,42,12,bytes:200)
    let result = try outcome(finish(t))
    XCTAssertEqual(result["state"] as? String,"partial")
    XCTAssertEqual(result["unmatchedWrites"] as? Int,3)
    XCTAssertEqual(result["observedWriteBytes"] as? Int,410)
    XCTAssertEqual(result["childWriteBytes"] as? Int,200)
    XCTAssertEqual(result["aiWriteBytes"] as? Int,200)
    XCTAssertEqual(result["unassignedWriteBytes"] as? Int,210)
  }

  func testWindowsV3DiskIoPayload32And64Bit() throws {
    for width in [4,8] {
      let t = try collect()
      // Include nonzero filler between the wanted fields to detect offsets
      // that accidentally read flags, a file object or a completion time.
      var begin = [UInt8](repeating:0xAA,count:width+4)
      var end = [UInt8](repeating:0xBB,count:36+2*width)
      let irp = [UInt8]([10,87,16,53,4,32,1,8].prefix(width))
      begin.replaceSubrange(0..<width,with:irp)
      end.replaceSubrange((24+width)..<(24+width*2),with:irp)
      begin.replaceSubrange(width...,with:[41,0,0,0])
      end.replaceSubrange((32+2*width)...,with:[41,0,0,0])
      end.replaceSubrange(8..<12,with:[0,2,0,0])
      am_disk_audit_payload(t,120,start,3,UInt32(width),begin,UInt32(begin.count))
      am_disk_audit_payload(t,125,write,3,UInt32(width),end,UInt32(end.count))
      let report = try outcome(finish(t))
      XCTAssertEqual(report["aiWriteBytes"] as? Int,512)
      XCTAssertEqual(report["invalidEvents"] as? Int,0)

      let padded = try collect()
      if !begin.count.isMultiple(of:8) { begin += [0,0,0,0] }
      end += [0,0,0,0]
      am_disk_audit_payload(padded,120,start,3,UInt32(width),begin,UInt32(begin.count))
      am_disk_audit_payload(padded,125,write,3,UInt32(width),end,UInt32(end.count))
      XCTAssertEqual(try outcome(finish(padded))["aiWriteBytes"] as? Int,512)
    }
    let t = try collect()
    let bad = [UInt8](repeating:0,count:64)
    am_disk_audit_payload(t,110,start,3,4,bad,7)
    am_disk_audit_payload(t,110,write,3,8,bad,51)
    am_disk_audit_payload(t,111,write,2,8,bad,52)
    am_disk_audit_payload(t,111,write,3,0,bad,52)
    am_disk_audit_payload(t,112,write,3,8,nil,52)
    am_disk_audit_payload(t,113,start,3,8,bad,13)
    am_disk_audit_payload(t,113,start,3,4,bad,12)
    am_disk_audit_payload(t,114,write,3,4,bad,46)
    am_disk_audit_payload(t,114,write,3,8,bad,55)
    am_disk_audit_payload(t,99,write,3,8,nil,52)
    am_disk_audit_payload(t,115,10,3,8,nil,52)
    let report = try outcome(finish(t))
    XCTAssertEqual(report["invalidEvents"] as? Int,9)
    XCTAssertTrue(report["aiWriteBytes"] is NSNull)
  }

  func testFixedLimitsAndCancellationBeforeAnyTargets() throws {
    XCTAssertNil(am_disk_audit_begin(0,200))
    XCTAssertNil(am_disk_audit_begin(100,100))
    let t = try XCTUnwrap(am_disk_audit_begin(100,200))
    XCTAssertEqual(am_disk_audit_target(t,0,child),0)
    XCTAssertEqual(am_disk_audit_target(t,.max,child),0)
    XCTAssertEqual(am_disk_audit_target(t,15,0),0)
    for id in 1...AM_DISK_AUDIT_MAX_THREADS {
      XCTAssertEqual(am_disk_audit_target(t,UInt32(id),direct),1)
    }
    XCTAssertEqual(am_disk_audit_target(t,60_000,child),0)
    event(t,120,1,295,bytes:100)
    let report = try outcome(finish(t))
    XCTAssertTrue(report["aiWriteBytes"] is NSNull)
    XCTAssertEqual(report["unassignedWriteBytes"] as? Int,100)
    XCTAssertEqual(am_disk_audit_cancel(),0)
  }

  func testVerifiedCompilerRequestsAcrossThreadsAndLabelConsent() throws {
    let t = try XCTUnwrap(am_disk_audit_begin(100,200))
    for (id,amount) in [(11,100),(12,250),(13,320),(14,30)] {
      let tid = UInt32(id)
      XCTAssertEqual(am_disk_audit_target(t,tid,id == 11 ? direct : child),1)
      event(t,110,tid,UInt64(tid))
      event(t,120,tid,UInt64(tid),bytes:UInt32(amount))
      // Both compiler threads report into a single process. The fourth
      // process did not survive the window and cannot enter the ranking.
      if id != 14 { am_disk_audit_confirm_writer(t,tid,id == 11 ? 0 : 1) }
    }
    event(t,130,99,45,bytes:25)
    var totals = AMDiskAuditTotals()
    var counts = [AMDiskAuditCount](repeating:AMDiskAuditCount(),count:3)
    let quality = AMDiskAuditQuality(eventsLost:0,buffersLost:0,hostBracketBytes:900,elapsedMs:2000,incomplete:0)
    am_disk_audit_finish_writers(t,quality,&totals,&counts,3)
    XCTAssertEqual(counts[0].bytes,100)
    XCTAssertEqual(counts[1].bytes,570)
    XCTAssertEqual(counts[1].completed,2)
    XCTAssertEqual(counts[2].bytes,0)
    let writers = StorageAuditWriters()
    let ctx = Unmanaged.passUnretained(writers).toOpaque()
    "codex.exe".withCString { owner in
      "powershell.exe".withCString { shell in
        "rustc.exe".withCString { compiler in
          let chain:[UnsafePointer<CChar>?] = [owner,shell,compiler]
          chain.withUnsafeBufferPointer {
            StorageDiskAudit.receiveWriter(ctx,"Codex",$0.baseAddress,1,direct,counts[0].bytes,counts[0].completed)
            StorageDiskAudit.receiveWriter(ctx,"Codex",$0.baseAddress,3,child,counts[1].bytes,counts[1].completed)
          }
        }
      }
    }
    for labels in [false,true] {
      let result = try StorageDiskAudit.action(args+(labels ? ["--labels"] : []),now:1,
                                               writers:writers) { _,_,value in
        value = totals
        return Int32(AM_DISK_AUDIT_REPORTED)
      }
      XCTAssertEqual(result["state"] as? String,"partial")
      XCTAssertEqual(result["observedWriteBytes"] as? Int,725)
      XCTAssertEqual(result["aiWriteBytes"] as? Int,670)
      XCTAssertEqual(result["unassignedWriteBytes"] as? Int,55)
      XCTAssertEqual(result["otherWriterBytes"] as? Int,0)
      XCTAssertEqual(result["writersTruncated"] as? Bool,false)
      let rows = try XCTUnwrap(result["writers"] as? [ObjectMap])
      XCTAssertEqual(rows.count,2)
      let top = try XCTUnwrap(rows.first)
      let names = labels ? ["codex.exe","powershell.exe","rustc.exe"] : ["Tool 1","Tool 2","Tool 3"]
      XCTAssertEqual(top["chain"] as? [String],names)
      XCTAssertEqual(top["name"] as? String,names.last)
      XCTAssertEqual(top["provider"] as? String,labels ? "Codex" : "Provider 1")
      XCTAssertEqual(top["role"] as? String,"child")
      XCTAssertEqual(top["completedWrites"] as? Int,2)
      XCTAssertEqual(top["writeBytes"] as? Int,570)
      XCTAssertEqual(rows.last?["role"] as? String,"direct")
      XCTAssertEqual(rows.last?["writeBytes"] as? Int,100)
      let text = try XCTUnwrap(StorageDiskAudit.text(result))
      XCTAssertTrue(text.contains(names.joined(separator:" → ")))
      let json = String(decoding:try JSONSerialization.data(withJSONObject:result),as:UTF8.self)
      for needle in ["Codex","powershell.exe","rustc.exe"] {
        XCTAssertEqual(text.contains(needle),labels)
        XCTAssertEqual(json.contains(needle),labels)
      }
    }
  }

  func testRankingsAreWithheldOnLossOrCancellation() throws {
    let t = try XCTUnwrap(am_disk_audit_begin(100,200))
    XCTAssertEqual(am_disk_audit_target(t,17,child),1)
    event(t,110,17,404)
    event(t,120,17,404,bytes:440)
    am_disk_audit_confirm_writer(t,17,0)
    var totals = AMDiskAuditTotals()
    var count = AMDiskAuditCount(bytes:9,completed:4)
    let quality = AMDiskAuditQuality(eventsLost:0,buffersLost:1,hostBracketBytes:450,elapsedMs:2000,incomplete:0)
    am_disk_audit_finish_writers(t,quality,&totals,&count,1)
    XCTAssertEqual(count.bytes,0)
    XCTAssertEqual(count.completed,0)
    let writers = StorageAuditWriters()
    writers.add(provider:"Claude",chain:["claude.exe","compiler.exe"],child:true,bytes:440,count:1)
    for code in [AM_DISK_AUDIT_REPORTED, AM_DISK_AUDIT_CANCELLED, AM_DISK_AUDIT_DENIED] {
      let report = try StorageDiskAudit.action(args+["--labels"],now:0,writers:writers) { _,_,value in
        value = totals
        return Int32(code)
      }
      XCTAssertTrue(report["aiWriteBytes"] is NSNull)
      XCTAssertTrue(report["otherWriterBytes"] is NSNull)
      XCTAssertEqual((report["writers"] as? [ObjectMap])?.count,0)
      let json = String(decoding:try JSONSerialization.data(withJSONObject:report),as:UTF8.self)
      XCTAssertFalse(json.contains("compiler"))
    }
  }

  func testBoundedChainsReconcileWithUnrankedWriters() throws {
    let writers = StorageAuditWriters()
    var report = ObjectMap()
    for i in 1...15 {
      writers.add(provider:"Claude",chain:["claude","swiftc","compiler\(i)"],child:true,bytes:i,count:1)
    }
    writers.add(provider:"Claude",chain:["claude","swiftc","compiler15"],child:true,bytes:10,count:1)
    for invalid in [[],["claude"],["claude","C:\\private.exe"],["claude","/private"],
                    ["claude","private\nvalue"],["claude","private:stream"],["claude",".."],
                    Array(repeating:"private",count:51)] {
      writers.add(provider:"Claude",chain:invalid,child:true,bytes:5,count:1)
    }
    writers.render(into:&report,direct:0,children:170,countKey:"samples",labels:true)
    let rows = try XCTUnwrap(report["writers"] as? [ObjectMap])
    XCTAssertEqual(rows.count,12)
    XCTAssertEqual(rows.first?["name"] as? String,"compiler15")
    XCTAssertEqual(rows.first?["writeBytes"] as? Int,25)
    XCTAssertEqual(rows.first?["samples"] as? Int,2)
    XCTAssertEqual(report["otherWriterBytes"] as? Int,46)
    XCTAssertEqual(report["writersTruncated"] as? Bool,true)
    let json = String(decoding:try JSONSerialization.data(withJSONObject:report),as:UTF8.self)
    XCTAssertFalse(json.contains("private"))
    // The same byte count with conflicting role totals must be rejected.
    writers.render(into:&report,direct:170,children:0,countKey:"completedWrites",labels:true)
    XCTAssertEqual((report["writers"] as? [ObjectMap])?.count,0)
    XCTAssertEqual(report["otherWriterBytes"] as? Int,170)
  }
}
