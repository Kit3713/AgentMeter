import Foundation
import XCTest
@testable import AgentMeterEngine

final class StorageQueryTests:XCTestCase {
  let now = 1_805_123_200

  private func isolated(_ body:(Archive) throws -> Void) throws {
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    try fm.createDirectory(at:dir,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:dir) }
    let context = EngineContext(home:dir,support:dir,sources:Source.defaults,quotasOnly:true)
    try EngineContext.$active.withValue(context) {
      try StorageDevices.$offline.withValue(true) {
        try body(Archive(write:true,resolveSessions:false))
      }
    }
  }

  private func load(_ t:Int, tool:String = "rustc", bytes:Int = 60, host:Int = 100) -> Load {
    var row = Load(t:t,seconds:30.125,cores:6,physical:1000,systemCPU:nil,swap:nil,thermal:"Nominal",
                   diskRead:0,diskWrite:host,read:0,written:bytes,direct:0,children:bytes,other:nil,visible:4,sampled:3)
    let id = StorageWork.Identity(provider:"Codex",chain:["codex",tool],run:"1234567890abcdef",anchor:1)
    var e = StorageEvidence()
    e.linuxTaskIO = true
    e.sampled = 3
    e.host = row.seconds
    e.observed = row.seconds
    e.matched = row.seconds
    e.matchedHost = host
    e.matchedProcess = bytes
    e.peak = 2.125
    e.peakAt = t
    e.available = 9_007_199_254_740_993
    e.capacity = 9_007_199_254_740_997
    e.writers = [.init(.init("Codex",tool,true),write:bytes,read:nil)]
    e.work = [.init(id:id,first:t-20,last:t,write:bytes,read:nil,count:1,peak:2.125,peakAt:t)]
    row.storage = e
    return row
  }

  func testProjectionRetainsExactTotalsAndOnlyLoadsRequestedDetail() throws {
    try isolated { db in
      var old = load(now-4000)
      old.storage = nil
      let earlier = load(now-2000)
      var latest = load(now-10,bytes:9_007_199_254_740_993,host:9_007_199_254_740_997)
      latest.storage?.workLimited = true
      latest.storage?.missing = 1
      latest.storage?.truncated = true
      try db.save([],changes:[:],samples:[old,earlier,latest])
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      for mode in [StorageEvidence.Detail.all,.work,.totals] {
        var rows = [Load]()
        try db.visitLoads(now-4100,now,storage:mode,detailIn:now-60..<now) { rows.append($0) }
        XCTAssertEqual(rows.count,3)
        XCTAssertNil(rows.first?.storage)
        let hidden = try XCTUnwrap(rows.dropFirst().first?.storage)
        XCTAssertTrue(hidden.writers.isEmpty)
        XCTAssertNil(hidden.work)
        var expected = latest
        if mode != .all { expected.storage?.writers = [] }
        if mode == .totals { expected.storage?.work = nil }
        XCTAssertEqual(try encoder.encode(rows.last),try encoder.encode(expected))
      }
      let normal = try db.loads(now-4100,now)
      XCTAssertEqual(try encoder.encode(normal),try encoder.encode([old,earlier,latest]))
      let args = ["--since","1m"]
      let all = try StorageReport.read(StorageRange(args,now:now),budget:1000,now:now)
      let compact = try StorageReport.read(StorageRange(args+["--compact"],now:now),budget:1000,now:now)
      for key in ["summary","budget"] {
        let a = try XCTUnwrap(all[key] as? ObjectMap), b = try XCTUnwrap(compact[key] as? ObjectMap)
        XCTAssertEqual(try JSONSerialization.data(withJSONObject:a,options:.sortedKeys),
                       try JSONSerialization.data(withJSONObject:b,options:.sortedKeys))
      }
      let csv = try StorageCommand.run(args+["--csv"],now:now)
      XCTAssertEqual(csv["csv"] as? String,StorageReport.csv(all))
      XCTAssertEqual((all["writers"] as? [ObjectMap])?.first?["writeBytes"] as? Int,latest.written)
      XCTAssertEqual((all["summary"] as? ObjectMap)?["endAvailableBytes"] as? Int,latest.storage?.available)
      XCTAssertEqual((all["budget"] as? ObjectMap)?["aiBytes"] as? Int,9_007_199_254_741_113)
    }
  }

  func testLargestRiseLinksOnlyCompleteSamplesToTheSameWritersLocallyAndInFleet() throws {
    try isolated { db in
      let start = now-600, end = now-120
      var record = StorageFootprint.Record(at:now-30)
      record.allocated = 471
      record.used = 5_000
      record.history = [
        .init(at:start-120,allocated:410,used:8_500),
        .init(at:start,allocated:420,used:4_000),
        .init(at:end,allocated:470,used:9_000)]
      try StorageFile.write(record,to:StorageFootprint.file)
      // The opening reading predates the increase, the next straddles
      // it, the one at the end belongs, and a later burst does not.
      try db.save([],changes:[:],samples:[
        load(start,bytes:130,host:160),load(start+20,bytes:120,host:170),
        load(start+100,bytes:40,host:70),load(end,bytes:50,host:90),
        load(end+80,bytes:9000,host:10_000)])
      func peak(_ raw:ObjectMap) throws -> ObjectMap {
        let balance = try XCTUnwrap(raw["balance"] as? ObjectMap)
        XCTAssertEqual(balance["gapBytes"] as? Int,-3561)
        let rise = try XCTUnwrap(balance["peak"] as? ObjectMap)
        XCTAssertEqual(rise["gapBytes"] as? Int,4950)
        XCTAssertEqual(rise["from"] as? Int,start)
        XCTAssertEqual(rise["until"] as? Int,end)
        return rise
      }
      let overview = try StorageCommand.run(["--since","7d","--json"],now:now)
      let standalone = try StorageCommand.run(["footprint","--json"],now:now)
      let expected = try XCTUnwrap(peak(standalone)["observed"] as? ObjectMap)
      XCTAssertEqual(expected["hostWriteBytes"] as? Int,160)
      XCTAssertEqual(expected["aiWriteBytes"] as? Int,90)
      XCTAssertEqual(expected["childWriteBytes"] as? Int,90)
      XCTAssertEqual(expected["directWriteBytes"] as? Int,0)
      XCTAssertEqual(expected["observerSeconds"] as? Int,60)
      XCTAssertEqual(expected["observerCoveragePct"] as? Double,12.5)
      XCTAssertEqual(expected["from"] as? Int,start+1)
      XCTAssertEqual(expected["wholeSamples"] as? Bool,true)
      XCTAssertEqual(expected["until"] as? Int,end+1)
      XCTAssertEqual(expected["scope"] as? String,"whole-machine")
      XCTAssertEqual(expected["samples"] as? Int,2)
      XCTAssertEqual(expected["partial"] as? Bool,true)
      let display = try XCTUnwrap(StorageCommand.text(standalone))
      XCTAssertTrue(display.contains("storage writers --since \(start+1) --until \(end+1) --whole-samples"))
      let flags = ["writers","--since",String(start+1),"--until",String(end+1),"--by","chain"]
      let replay = flags + ["--whole-samples"]
      let writers = try StorageCommand.run(replay + ["--json"],now:now)
      let broad = try StorageCommand.run(flags + ["--json"],now:now)
      XCTAssertNil(broad["wholeSamples"])
      XCTAssertEqual((broad["summary"] as? ObjectMap)?["aiWriteBytes"] as? Int,210)
      XCTAssertThrowsError(try StorageCommand.run(replay + ["--whole-samples"],now:now))
      XCTAssertThrowsError(try StorageCommand.run(["--whole-samples"],now:now))
      let key = [UInt8](repeating:0x37,count:32)
      let query = try FleetToolQuery(FleetControlCommand.Options(["inspect","studio","storage"]+replay),now:now)
      let exported = try FleetToolReports.export(query,now:now,key:key)
      let remote = try FleetToolReports.checked(query,exported,at:now)
      for item in [writers,remote] {
        let summary = try XCTUnwrap(item["summary"] as? ObjectMap)
        XCTAssertEqual(item["wholeSamples"] as? Bool,true)
        for key in ["samples","firstSample","lastSample","hostWriteBytes","aiWriteBytes","childWriteBytes",
                    "measuredSeconds","observerSeconds","from","until"] {
          XCTAssertEqual(summary[key] as? Int,expected[key] as? Int,key)
        }
        XCTAssertEqual(summary["observerCoveragePct"] as? Double,12.5)
        XCTAssertEqual(summary["coveragePct"] as? Double,12.5)
      }
      var older = exported
      older["wholeSamples"] = nil
      XCTAssertThrowsError(try FleetToolReports.checked(query,older,at:now))
      for embedded in [false,true] {
        let raw = embedded ? overview : standalone
        let args = ["inspect","studio","storage"] + (embedded ? ["--since","7d"] : ["footprint"])
        let query = try FleetToolQuery(FleetControlCommand.Options(args),now:now)
        let projected = try FleetProjection(query:query,key:key).project(raw)
        let wire = try JSONSerialization.data(withJSONObject:projected)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with:wire) as? ObjectMap)
        let checked = try FleetToolReports.checked(query,object,at:now)
        for source in [raw,checked] {
          let doc = try embedded ? XCTUnwrap(source["footprint"] as? ObjectMap) : source
          let result = try XCTUnwrap(peak(doc)["observed"] as? ObjectMap)
          XCTAssertEqual(try JSONSerialization.data(withJSONObject:result,options:.sortedKeys),
                         try JSONSerialization.data(withJSONObject:expected,options:.sortedKeys))
        }
        let old = try FleetProjection(query:query,key:key,inspectionFormat:nil).project(raw)
        XCTAssertFalse(String(decoding:try JSONSerialization.data(withJSONObject:old),as:UTF8.self).contains("\"balance\""))
      }

      var tampered = try FleetProjection(query:FleetToolQuery(name:.footprint),key:key).project(standalone)
      var changed = expected
      changed["from"] = start-3600
      var span = try peak(tampered)
      span["observed"] = changed
      var balance = try XCTUnwrap(tampered["balance"] as? ObjectMap)
      balance["peak"] = span
      tampered["balance"] = balance
      XCTAssertThrowsError(try FleetToolReports.checked(FleetToolQuery(name:.footprint),tampered,at:now))
    }
  }

  func testEmptyOrOutOfRangeRiseCannotInventAnActivityReading() throws {
    try isolated { db in
      var record = StorageFootprint.Record(at:now)
      record.used = 4000
      record.allocated = 700
      record.history = [.init(at:now-3600,allocated:400,used:1600)]
      try StorageFile.write(record,to:StorageFootprint.file)
      try db.save([],changes:[:],samples:[load(now-3600)])
      let empty = try StorageCommand.run(["footprint","--json"],now:now)
      let first = try XCTUnwrap((empty["balance"] as? ObjectMap)?["peak"] as? ObjectMap)
      XCTAssertNil(first["observed"])
      try db.save([],changes:[:],samples:[load(now,bytes:0,host:0)])
      let measured = try StorageCommand.run(["footprint","--json"],now:now)
      let latest = try XCTUnwrap((measured["balance"] as? ObjectMap)?["peak"] as? ObjectMap)
      let sample = try XCTUnwrap(latest["observed"] as? ObjectMap)
      XCTAssertEqual(sample["from"] as? Int,now-3599)
      XCTAssertEqual(sample["until"] as? Int,now+1)
      XCTAssertEqual(sample["aiWriteBytes"] as? Int,0)
      XCTAssertEqual(sample["hostWriteBytes"] as? Int,0)
      let narrow = try StorageCommand.run(["--since","15m","--json"],now:now)
      XCTAssertNil(((narrow["footprint"] as? ObjectMap)?["balance"] as? ObjectMap)?["peak"])
      let compact = try StorageCommand.run(["--compact","--json"],now:now)
      XCTAssertNil(compact["footprint"])
      XCTAssertNil(StorageRiseActivity.range(["from":now-91*86_400,"until":now,"gapBytes":1],now:now))
    }
  }

  func testRuntimeAndIDEAreNotEvidenceOfABuildLocallyOrOverFleet() throws {
    XCTAssertEqual(StorageTool.anchor(["codex","devenv.exe","dotnet","MSBuild.exe","csc"]),3)
    XCTAssertFalse(StorageWork.Identity.safe("file/\u{301}name"))
    XCTAssertFalse(StorageWork.Identity.safe("file\u{2028}name"))
    XCTAssertFalse(StorageWork.Identity.safe("file\u{7f}name"))
    XCTAssertTrue(StorageWork.Identity.safe("éditeur"))
    try isolated { db in
      let inputs = [load(now-180,tool:"DOTNET.EXE"),load(now-120,tool:"Devenv.exe"),load(now-60,tool:"devenv.com")]
      for item in inputs {
        var findings = StorageWorkFindings()
        var sample = try XCTUnwrap(item.storage?.work?.first)
        findings.add(sample)
        sample.id.run = "aaaaaaaaaaaaaaaa"
        findings.add(sample)
        let first = try XCTUnwrap(findings.render(labels:true,total:120).first)
        XCTAssertTrue((first["detail"] as? String)?.hasPrefix("Largest child chain") == true)
      }
      try db.save([],changes:[:],samples:inputs)
      var query = FleetToolQuery(name:.writers)
      query.by = "category"
      let key = [UInt8](repeating:0x4c,count:32)
      let remote = try FleetToolReports.checked(query,FleetToolReports.export(query,now:now,key:key),at:now)
      let local = try StorageWriterReport.read(["--by","category","--compact"],now:now)
      for report in [local,remote] {
        let rows = try XCTUnwrap(report["rows"] as? [ObjectMap])
        XCTAssertEqual(rows.compactMap { $0["category"] as? String },["IDEs","Runtimes"])
        XCTAssertEqual(rows.compactMap { $0["writeBytes"] as? Int },[120,60])
      }
    }
  }

  func testOldFleetPercentagesAreRemovedAfterStrictPayloadValidation() throws {
    let token = "1234567890abcdef"
    let hint:ObjectMap = ["key":token,"title":"Codex → rustc","writeBytes":900,
                          "detail":"Largest child chain · 90.0% of AI process writes"]
    let row:ObjectMap = ["key":token,"title":"codex → rustc","chain":["codex","rustc"],
                         "role":"child","provider":"Codex","category":"Compilers","writeBytes":900,"sharePct":90]
    for name in [FleetToolQuery.Name.storage,.writers] {
      var query = FleetToolQuery(name:name)
      if name == .writers { query.by = "chain" }
      let range = try XCTUnwrap(query.interval(at:now))
      let summary:ObjectMap = ["comparison":"inclusive-children","partial":true,"aiWriteBytes":1000,
                                "aiSharePct":80,"breakdownPct":90,"indirectPct":90]
      for host in [40,85,105] {
        let budget:ObjectMap = ["from":range.lowerBound,"until":range.upperBound,"aiPct":100,
                                "hostPct":host,"over":true,"warning":true]
        let old:ObjectMap = ["from":range.lowerBound,"until":range.upperBound,"bucket":"day","ioKind":"storage",
                             "summary":summary,"series":[["aiSharePct":80]],"budget":budget,"writerFinding":hint,
                             "rows":[row],"findings":[hint]]
        var wire = try FleetProjection(query:query,key:nil).project(old)
        XCTAssertNil(wire["legacyProcessIO"])
        let report = try FleetToolReports.checked(query,wire,at:now)
        XCTAssertEqual(report["legacyProcessIO"] as? Bool,true)
        let totals = try XCTUnwrap(report["summary"] as? ObjectMap)
        XCTAssertEqual(totals["aiWriteBytes"] as? Int,1000)
        for key in ["aiSharePct","breakdownPct","indirectPct"] { XCTAssertTrue(totals[key] is NSNull) }
        if name == .storage {
          let weekly = try XCTUnwrap(report["budget"] as? ObjectMap)
          XCTAssertTrue(weekly["aiPct"] is NSNull)
          XCTAssertEqual(weekly["warning"] as? Bool,host >= 80)
          XCTAssertEqual(weekly["over"] as? Bool,host >= 100)
          XCTAssertNil(report["writerFinding"])
          XCTAssertNil((report["series"] as? [ObjectMap])?.first?["aiSharePct"] as? NSNumber)
        } else {
          XCTAssertEqual((report["findings"] as? [ObjectMap])?.count,0)
          XCTAssertTrue((report["rows"] as? [ObjectMap])?.first?["sharePct"] is NSNull)
        }
        wire["unexpected"] = "invalid"
        XCTAssertThrowsError(try FleetToolReports.checked(query,wire,at:now))
      }
    }
  }

  #if os(Linux)
  func testInclusiveLinuxHistoryWithholdsPercentagesAndOnlyHostCanWarn() throws {
    try isolated { db in
      var earlier = load(now-4000,bytes:900,host:7)
      earlier.storage?.linuxTaskIO = nil
      try db.save([],changes:[:],samples:[earlier,load(now-10,bytes:20,host:30)])
      for args in [[],["--compact"]] {
        let all = try StorageReport.read(StorageRange(args,now:now),budget:1000,now:now)
        let summary = try XCTUnwrap(all["summary"] as? ObjectMap)
        let budget = try XCTUnwrap(all["budget"] as? ObjectMap)
        XCTAssertEqual(all["ioSource"] as? String,"Linux process counters including legacy inclusive I/O")
        XCTAssertEqual(all["legacyProcessIO"] as? Bool,true)
        XCTAssertEqual(summary["comparison"] as? String,"inclusive-children")
        XCTAssertTrue(summary["aiSharePct"] is NSNull)
        XCTAssertTrue(summary["indirectPct"] is NSNull)
        XCTAssertNil(all["writerFinding"])
        XCTAssertEqual(budget["aiBytes"] as? Int,920)
        XCTAssertTrue(budget["aiPct"] is NSNull)
        XCTAssertEqual(budget["warning"] as? Bool,false)
        let recent = try StorageReport.read(StorageRange(args+["--since","1m"],now:now),budget:1000,now:now)
        XCTAssertEqual(recent["ioSource"] as? String,ResourceSource.io)
        XCTAssertEqual(recent["comparable"] as? Bool,true)
        XCTAssertTrue((recent["budget"] as? ObjectMap)?["aiPct"] is NSNull)
      }
      let writers = try StorageWriterReport.read([],now:now)
      XCTAssertTrue((writers["summary"] as? ObjectMap)?["breakdownPct"] is NSNull)
      XCTAssertTrue((writers["rows"] as? [ObjectMap])?.first?["sharePct"] is NSNull)
      XCTAssertEqual((writers["findings"] as? [ObjectMap])?.count,0)
      earlier.diskWrite = 1000
      earlier.storage?.matchedHost = 1000
      try db.save([],changes:[:],samples:[earlier])
      let host = try StorageReport.read(StorageRange([],now:now),budget:1000,now:now)
      XCTAssertEqual((host["budget"] as? ObjectMap)?["over"] as? Bool,true)
      XCTAssertTrue((host["summary"] as? ObjectMap)?["aiSharePct"] is NSNull)
    }
  }
  #endif
}
