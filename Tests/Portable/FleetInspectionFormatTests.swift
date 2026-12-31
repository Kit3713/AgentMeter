import Foundation
import XCTest
@testable import AgentMeterEngine

/// Synthetic readings exercise both standalone reports and the same fields
/// embedded in Storage. No device probe or remote connection is needed.
private enum InspectionFixture {
  static let now = 1_820_000_000
  static let key = [UInt8](repeating:0x3a,count:32)
  static let names:[FleetToolQuery.Name] = [.storage,.writers,.health,.footprint,.folders,
                                           .impact,.disk,.impactLive,.diskLive,.diagnose,.agents,.tree]
  static func query(_ name:FleetToolQuery.Name) -> FleetToolQuery {
    var result = FleetToolQuery(name:name)
    if name.period { result.since = "1h" }
    if name == .agents || name == .tree { result.selections = ["--details":""] }
    return result
  }

  static func input(_ name:FleetToolQuery.Name) -> ObjectMap {
    let from = now-3599, until = now+1
    let sample:ObjectMap = ["from":from,"until":until,"samples":1,"partial":true,"missingProcessSamples":2,
      "hostWriteBytes":100,"aiWriteBytes":10,"lostProcessEndpoints":1,"lostChildEndpoints":1,
      "endpointCoveragePartial":false,"comparison":"matched-intervals"]
    let disk:ObjectMap = ["origin":"native","state":"fresh","health":"warning","source":"Linux NVMe SMART",
      "protocol":"NVMe","driveID":String(repeating:"c",count:32),"sampledAt":now,"percentUsed":11,
      "hostBytesWritten":102_400_000,"hostBytesWrittenExact":"102400000","hostBytesWrittenLowerExact":"102400000",
      "hostBytesPerDataUnit":512_000,"hostBytesRounding":"up","hostWriteCommands":20,"powerCyclesExact":"5",
      "criticalWarning":1,"criticalWarningReasons":["private-marker"],"availableSparePct":9,
      "spareThresholdPct":10,"spareMarginPoints":0,"history":[
        ["sampledAt":now-86_400,"hostBytesWritten":51_200_000],
        ["sampledAt":now-100,"hostBytesWritten":101_888_000,"percentUsed":10]],
      "enduranceWindow":["from":now-100,"firstPercentUsed":10,"samples":2],
      "writeTrend":["from":now-86400,"samples":3,"hostBytesWritten":51_200_000],
      "change":["state":"measured","previousAt":now-100,"hostWriteCommands":3,"powerCycles":2,
                "hostBytesWritten":512000,"hostBytesWrittenExact":"512000",
                "hostBytesWrittenLowerExact":"512000","observed":sample] as ObjectMap]
    let devices:ObjectMap = ["devices":[disk],"sampledAt":now]
    let history:[ObjectMap] = (0..<67).map { i in
      ["at":now-670+i*10,"allocatedBytes":100+i,"usedBytes":400+i,"sameScope":true]
    }
    let scan:ObjectMap = ["at":now-10,"asOf":now,"history":history,"state":"reported","partial":false,
                         "balance":["state":"reported"],"allocatedBytes":166,"usedBytes":466]
    let group:ObjectMap = ["name":"Swift products","files":1,"allocatedBytes":128]
    let analysis:ObjectMap = ["from":now-86400,"until":now-2,"startedAt":now-2,"sampledAt":now,
      "basis":"last-day","state":"reported","resumable":false,"files":1,"entries":1,
      "allocatedBytes":128,"passes":1,"rows":[group]]
    let folder:ObjectMap = ["id":"private-marker","state":"reported","files":1,"allocatedBytes":128,
      "hardLinks":1,"skippedLinks":0,"workingDirectoryEnabled":true,"workingDirectorySupported":true,
      "lastAutomatic":false,"largestComplete":true,"analysis":analysis,"largest":[group]]
    let folders:ObjectMap = ["at":now,"since":from,"until":until,"folders":[folder]]
    var report:ObjectMap = ["from":from,"until":until,"asOf":now,"bucket":"hour","ioKind":"storage",
      "ioSource":"Linux paired task storage counters","diskSource":"Linux whole block devices",
      "series":[sample],"rows":[ObjectMap](),"summary":sample,"private":"private-marker"]
    switch name {
    case .health: return devices
    case .folders: return folders
    case .footprint: return scan
    case .storage:
      report["devices"] = devices
      report["footprint"] = scan
      report["folders"] = folders
    case .impact,.disk:
      report["samples"] = 1
      report["written"] = 10
      report["series"] = [["sampleEnd":now,"samples":1,"writeBps":1]]
    case .impactLive,.diskLive,.diagnose:
      report["impact"] = ["cpuPct":1,"writeBps":20]
      report["linkedProcesses"] = 2
      report["writeBps"] = 20
      report["sampleSource"] = "cache"
    case .agents: report["sessions"] = [["id":"private-marker","state":"busy","tokens":7] as ObjectMap]
    case .tree: report["rows"] = [["id":"private-marker","kind":"session","state":"busy"]]
    default: break
    }
    return report
  }
}

final class FleetInspectionFormatTests:XCTestCase {
  private let now = InspectionFixture.now
  private typealias Options = FleetControlCommand.Options

  func testOnlyInspectionCanRequestAnExpandedResponse() throws {
    var old = FleetRequest(kind:.inspect,id:FleetID.make(),actor:FleetFixtures.north,
                           target:FleetFixtures.south,at:now,tool:InspectionFixture.query(.storage))
    let original = try JSONEncoder().encode(old)
    XCTAssertNil((try JSONSerialization.jsonObject(with:original) as? ObjectMap)?["inspectionFormat"])
    XCTAssertEqual(try FleetRequest.read(old.command(),actor:old.actor),old)
    var modern = old
    modern.inspectionFormat = .expanded
    XCTAssertEqual(try FleetRequest.read(modern.command(),actor:modern.actor),modern)
    XCTAssertEqual(old.tool,modern.tool)
    XCTAssertThrowsError(try FleetRequest.read(modern.command(),actor:modern.target))
    var invalid = try XCTUnwrap(JSONSerialization.jsonObject(with:original) as? ObjectMap)
    for value in [0,1,3,"2",true] as [Any] {
      invalid["inspectionFormat"] = value
      XCTAssertThrowsError(try JSONDecoder().decode(FleetRequest.self,from:JSONSerialization.data(withJSONObject:invalid)))
    }
    for kind in [FleetRequest.Kind.status,.apply,.preview,.sync] {
      var request = FleetRequest(kind:kind,id:old.id,actor:old.actor,target:old.target,at:now)
      if kind == .sync { request.since = now/60*60-60; request.until = now/60*60 }
      if kind == .preview { request.recover = FleetID.make() }
      XCTAssertTrue(request.valid)
      request.inspectionFormat = .expanded
      XCTAssertFalse(request.valid)
      XCTAssertThrowsError(try request.command())
    }
    for name in [FleetToolQuery.Name.impact,.disk] {
      var detail = InspectionFixture.query(name)
      detail.selections = ["--details":""]
      old.tool = detail
      modern.tool = detail
      XCTAssertFalse(old.valid)
      XCTAssertTrue(modern.valid)
    }
  }

  func testOriginalAndExpandedFieldsRoundTripThroughStrictValidation() throws {
    try FleetFixtures.isolated {
      for name in InspectionFixture.names {
        let q = InspectionFixture.query(name)
        let input = InspectionFixture.input(name)
        let old = try FleetProjection(query:q,key:InspectionFixture.key,inspectionFormat:nil).project(input)
        let modern = try FleetProjection(query:q,key:InspectionFixture.key).project(input)
        for wire in [old,modern] {
          let data = try JSONSerialization.data(withJSONObject:wire)
          XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("private-marker"))
          let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? ObjectMap)
          XCTAssertNoThrow(try FleetToolReports.checked(q,decoded,at:now),name.rawValue)
          var altered = decoded
          altered["unauthorized"] = "private-marker"
          XCTAssertThrowsError(try FleetToolReports.checked(q,altered,at:now),name.rawValue)
        }
        if [.storage,.writers].contains(name) {
          let summary = try XCTUnwrap(old["summary"] as? ObjectMap)
          XCTAssertEqual(summary["missingProcessSamples"] as? Int,2)
          XCTAssertNil(summary["lostChildEndpoints"])
          XCTAssertNil(summary["lostProcessEndpoints"])
          XCTAssertNil(summary["endpointCoveragePartial"])
          XCTAssertEqual((modern["summary"] as? ObjectMap)?["lostChildEndpoints"] as? Int,1)
          XCTAssertNil(old["ioSource"])
          XCTAssertNil(old["diskSource"])
          XCTAssertNotNil(modern["ioSource"])
          XCTAssertNotNil(modern["diskSource"])
        }
        if [.storage,.health].contains(name) {
          let health = try XCTUnwrap(name == .health ? old : old["devices"] as? ObjectMap)
          let device = try XCTUnwrap((health["devices"] as? [ObjectMap])?.first)
          XCTAssertEqual(device["hostBytesWrittenExact"] as? String,"102400000")
          for field in ["hostBytesRounding","hostBytesWrittenLowerExact","hostWriteCommands","powerCyclesExact",
                        "writeTrend","enduranceWindow","criticalWarningReasons","spareMarginPoints"] {
            XCTAssertNil(device[field],field)
          }
          let delta = try XCTUnwrap(device["change"] as? ObjectMap)
          XCTAssertNil(delta["hostWriteCommands"])
          XCTAssertNil(delta["hostBytesWrittenUpperExact"])
          XCTAssertNil((delta["observed"] as? ObjectMap)?["lostProcessEndpoints"])
          let extended = try XCTUnwrap(name == .health ? modern : modern["devices"] as? ObjectMap)
          let drive = try XCTUnwrap((extended["devices"] as? [ObjectMap])?.first)
          XCTAssertNotNil(drive["enduranceWindow"])
          XCTAssertNotNil(drive["writeTrend"])
          XCTAssertEqual(drive["driveID"] as? String,device["driveID"] as? String)
        }
        if [.storage,.footprint].contains(name) {
          let footprint = try XCTUnwrap(name == .footprint ? old : old["footprint"] as? ObjectMap)
          XCTAssertNil(footprint["asOf"])
          XCTAssertNil(footprint["balance"])
          let history = try XCTUnwrap(footprint["history"] as? [ObjectMap])
          XCTAssertEqual(history.count,64)
          XCTAssertTrue(history.allSatisfy { $0["sameScope"] == nil })
          let current = try XCTUnwrap(name == .footprint ? modern : modern["footprint"] as? ObjectMap)
          XCTAssertEqual((current["history"] as? [ObjectMap])?.count,67)
          XCTAssertNotNil(current["balance"])
        }
        if [.storage,.folders].contains(name) {
          let folders = try XCTUnwrap(name == .folders ? old : old["folders"] as? ObjectMap)
          let folder = try XCTUnwrap((folders["folders"] as? [ObjectMap])?.first)
          XCTAssertEqual(Set(folder.keys),["id","state","files","allocatedBytes","categories"])
          let updated = try XCTUnwrap(name == .folders ? modern : modern["folders"] as? ObjectMap)
          let selected = try XCTUnwrap((updated["folders"] as? [ObjectMap])?.first)
          XCTAssertEqual(selected["id"] as? String,folder["id"] as? String)
          XCTAssertNotNil(selected["analysis"])
          XCTAssertNotNil(selected["largest"])
        }
        if q.permission != .storage {
          XCTAssertEqual(try JSONSerialization.data(withJSONObject:old,options:.sortedKeys),
                         try JSONSerialization.data(withJSONObject:modern,options:.sortedKeys))
        }
      }
    }
  }

  func testBothFormatsRequireTheSameGrantAndRespectWithdrawal() throws {
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      try StorageDevices.$offline.withValue(true) {
        let options = try Options(["inspect","studio","storage","--source","live"])
        let cached = try Options(["inspect","studio","storage","--source","cached"])
        let query = FleetToolQuery(name:.storage)
        let old = FleetRequest(kind:.inspect,id:FleetID.make(),actor:actor,target:target,at:now,tool:query)
        XCTAssertTrue(try send("restricted",old).refusedTool(old,now:now))
        XCTAssertThrowsError(try FleetTools.inspect(options,now:now,transport:send))
        try EngineContext.$active.withValue(reporter) {
          _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","storage","--apply"],now:now)
        }
        let oldReply = try send("restricted",old)
        XCTAssertTrue(oldReply.matches(old,now:now))
        let data = try XCTUnwrap(oldReply.inspection?.data)
        let legacy = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? ObjectMap)
        XCTAssertNil(legacy["ioSource"])
        XCTAssertNoThrow(try FleetToolReports.checked(query,legacy,at:now))
        let current = try FleetTools.inspect(options,now:now+1) { channel,request in
          XCTAssertEqual(request.inspectionFormat,.expanded)
          XCTAssertEqual(request.retainedStorage,true)
          return try send(channel,request)
        }
        XCTAssertEqual(current["ioSource"] as? String,ResourceSource.io)
        // A 0.8.0 reporter ignores both unknown fields when decoding a request.
        let prior = try FleetTools.inspect(options,now:now+2) { channel,request in
          var decoded = request
          decoded.inspectionFormat = nil
          decoded.retainedStorage = nil
          return try send(channel,decoded)
        }
        XCTAssertNil(prior["ioSource"])
        let offline:FleetExchange.Transport = { _,_ in
          XCTFail("Cached report contacted a peer")
          throw FleetTools.invalid
        }
        let stored = try FleetTools.inspect(cached,now:now+180,transport:offline)
        XCTAssertNil(stored["ioSource"])
        XCTAssertEqual((stored["fleet"] as? ObjectMap)?["stale"] as? Bool,true)
        try FleetDetailFixture.matchReporterPlatform(target,now:now+181)
        try EngineContext.$active.withValue(reporter) {
          _ = try FleetControlCommand.run(["deny",actor,"--apply"],now:now+181)
        }
        XCTAssertThrowsError(try FleetTools.inspect(options,now:now+181,transport:send))
        XCTAssertThrowsError(try FleetTools.inspect(cached,now:now+181,transport:offline))
      }
    }
  }

  func testArchiveChartRequiresACurrentReporterWithoutBlockingOrdinaryTotals() throws {
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      let peer = try XCTUnwrap(FleetHub.list().first { $0.id == "studio" })
      var machine = MachineReport(name:peer.id,platform:FleetInspection.platformName,sample:FleetFixtures.impact(now))
      machine.machineID = target
      try EngineContext.$active.withValue(reporter) {
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights,storage","--apply"],now:now)
        try Archive(write:true).save([],changes:[:],samples:[FleetFixtures.impact(now-10).storageReading()])
      }
      for version in ["0.8.0","0.8.1"] {
        machine.agentMeterVersion = version
        try FleetHub.save(machine,for:peer)
        let catalog = try FleetControlCommand.run(["tools",peer.id,"--json"],now:now)
        let tools = try XCTUnwrap(catalog["tools"] as? [ObjectMap])
        let writer = try XCTUnwrap(tools.first { $0["name"] as? String == "storage writers" })
        let blocked = try XCTUnwrap(writer["unavailableSwitches"] as? [String:String])
        XCTAssertEqual(blocked["--whole-samples"] != nil,version == "0.8.0")
        let strict = try Options(["inspect",peer.id,"storage","writers","--whole-samples","--source","live"])
        if version == "0.8.0" {
          XCTAssertThrowsError(try FleetTools.inspect(strict,now:now) { _,_ in
            XCTFail("Old reporters must not receive new filters")
            throw FleetTools.invalid
          }) { error in XCTAssertEqual((error as? EngineFailure)?.message,FleetTools.wholeSamplesRequirement) }
        } else {
          let report = try FleetTools.inspect(strict,now:now,transport:send)
          XCTAssertEqual(report["wholeSamples"] as? Bool,true)
        }
        for name in ["impact","disk"] {
          let entry = try XCTUnwrap(tools.first { $0["name"] as? String == name })
          let unavailable = try XCTUnwrap(entry["unavailableSwitches"] as? [String:String])
          XCTAssertEqual(unavailable["--details"] != nil,version == "0.8.0")
          let args = ["inspect",peer.id,name,"--source","live","--since","1h"]
          let totals = try FleetTools.inspect(Options(args),now:now,transport:send)
          XCTAssertEqual(totals["samples"] as? Int,1)
          XCTAssertNil(totals["series"])
          let detail = try Options(args+["--details"])
          if version == "0.8.0" {
            XCTAssertThrowsError(try FleetTools.inspect(detail,now:now) { _,_ in
              XCTFail("Unsupported query should not contact an old reporter")
              throw FleetTools.invalid
            }) { error in XCTAssertEqual((error as? EngineFailure)?.message,FleetTools.seriesRequirement) }
          } else {
            let report = try FleetTools.inspect(detail,now:now,transport:send)
            XCTAssertEqual((report["series"] as? [ObjectMap])?.first?["sampleEnd"] as? Int,now-10)
          }
        }
      }
    }
  }
}
