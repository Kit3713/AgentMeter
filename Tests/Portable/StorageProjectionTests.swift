import Foundation
import XCTest
@testable import AgentMeterEngine

/// Validate both sides of the storage wire. All readings are synthetic and no
/// test starts a probe, contacts a peer or uses the current user's folders.
final class StorageProjectionTests: XCTestCase {
  private let now = 1_798_761_900
  private let grant = [UInt8](repeating:0x64,count:32)

  private func selection(_ name:[String]) throws -> FleetToolQuery {
    try FleetToolQuery(FleetControlCommand.Options(["inspect","studio","storage"] + name),now:now)
  }

  private func checked(_ query:FleetToolQuery, _ raw:ObjectMap) throws -> ObjectMap {
    let data = try JSONSerialization.data(withJSONObject:raw, options:.sortedKeys)
    XCTAssertLessThanOrEqual(data.count,FleetInspection.maximum)
    let response = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? ObjectMap)
    return try FleetToolReports.checked(query,response,at:now)
  }

  func testRankedSubfoldersKeepMeasurementsAndExcludeNamesAndPaths() throws {
    let largest:[ObjectMap] = [
      ["name":"synthetic-private-folder","path":"/synthetic-private-root/build","files":43,
       "allocatedBytes":71_000_000_000,"allocatedGrowthBytes":28_000_000_000],
      ["name":"synthetic-private-output","logicalBytes":8_000,"allocatedBytes":0,"allocatedGrowthBytes":-4096]
    ]
    let entry:ObjectMap = ["id":"synthetic-private-identifier","alias":"synthetic-private-alias",
                           "largest":largest,"largestComplete":true,"state":"reported"]
    for route in [[],["folders"]] {
      let query = try selection(route+["--since","7d"])
      let interval = try XCTUnwrap(query.interval(at:now))
      let folders:ObjectMap = ["since":interval.lowerBound,"until":interval.upperBound,"folders":[entry]]
      let overview:ObjectMap = ["from":interval.lowerBound,"until":interval.upperBound,"bucket":"day",
                                "ioKind":"transfer","summary":ObjectMap(),"series":[ObjectMap](),"folders":folders]
      let wire = try FleetProjection(query:query,key:grant).project(route.isEmpty ? overview : folders)
      let json = String(decoding:try JSONSerialization.data(withJSONObject:wire),as:UTF8.self)
      XCTAssertFalse(json.contains("synthetic-private"))
      let received = try checked(query,wire)
      var scan = route.isEmpty ? try XCTUnwrap(received["folders"] as? ObjectMap) : received
      var folder = try XCTUnwrap((scan["folders"] as? [ObjectMap])?.first)
      XCTAssertEqual(folder["largestComplete"] as? Bool,true)
      var rows = try XCTUnwrap(folder["largest"] as? [ObjectMap])
      XCTAssertEqual(rows.count,2)
      XCTAssertEqual(rows.first?["allocatedBytes"] as? Int,71_000_000_000)
      XCTAssertEqual(rows.first?["allocatedGrowthBytes"] as? Int,28_000_000_000)
      XCTAssertEqual(rows.last?["allocatedBytes"] as? Int,0)
      XCTAssertEqual(rows.last?["allocatedGrowthBytes"] as? Int,-4096)
      XCTAssertTrue(rows.allSatisfy { $0["name"] == nil && $0["path"] == nil })
      rows[0]["path"] = "/synthetic-private-root"
      folder["largest"] = rows
      scan["folders"] = [folder]
      var invalid = received
      if route.isEmpty { invalid["folders"] = scan } else { invalid = scan }
      XCTAssertThrowsError(try checked(query,invalid))
    }
  }

  func testToolAndVolumeChangesUseTheSameTwoCompleteScans() throws {
    let query = try selection(["footprint"])
    for delta in [-800,0,5000] {
      var record = StorageFootprint.Record(at:now)
      record.used = 1000 + delta
      record.allocated = 90
      record.growth = 40
      record.comparedAt = now-60
      record.history = [.init(at:now-60,allocated:50,used:1000)]
      var report = record.render(now:now)
      XCTAssertEqual(report["homeUsedChangeBytes"] as? Int,delta)
      XCTAssertTrue(StorageCommand.text(report)?.contains("Between complete scans · AI folders +40 B") == true)
      let projected = try FleetProjection(query:query,key:grant).project(report)
      let received = try checked(query,projected)
      XCTAssertEqual(received["homeUsedChangeBytes"] as? Int,delta)
      var wrong = received
      wrong["homeUsedChangeBytes"] = 854
      XCTAssertThrowsError(try checked(query,wrong))
      for field in ["baselineAt","at","history","growthBytes","allocatedBytes","usedBytes"] {
        var missing = report
        missing.removeValue(forKey:field)
        XCTAssertNil(StorageFootprint.usedChange(missing),field)
      }
      report["partial"] = true
      XCTAssertNil(StorageFootprint.usedChange(report))
      report["partial"] = false
      report["baselineAt"] = now-61
      XCTAssertNil(StorageFootprint.usedChange(report))
      record.history = [.init(at:now-60,allocated:50,used:nil)]
      XCTAssertNil(record.render(now:now)["homeUsedChangeBytes"])
    }
  }

  func testLargestIncreaseDoesNotConfuseSizeGrowthAndUnreportedRoots() throws {
    let query = try selection(["footprint"])
    let rows:[ObjectMap] = [
      ["state":"reported","label":"LM Studio","allocatedBytes":900,"growthBytes":-800],
      ["state":"reported","label":"Codex cache","allocatedBytes":90,"growthBytes":75],
      ["state":"reported","label":"Ollama","allocatedBytes":110,"growthBytes":50],
      ["state":"partial","label":"Claude Code","allocatedBytes":400,"growthBytes":300]
    ]
    var report:ObjectMap = ["at":now,"baselineAt":now-86_400,"growthBytes":-675,
                            "partial":false,"state":"reported","rows":rows,"note":"Measured"]
    let local = try XCTUnwrap(StorageFootprint.largestIncrease(report))
    XCTAssertEqual(local["label"] as? String,"Codex cache")
    XCTAssertEqual(local["growthBytes"] as? Int,75)
    report["largestIncrease"] = local
    XCTAssertTrue(StorageCommand.text(report)?.contains("Codex cache · +75 B") == true)
    let projected = try FleetProjection(query:query,key:grant).project(report)
    let result = try checked(query,projected)
    let winner = try XCTUnwrap(result["largestIncrease"] as? ObjectMap)
    XCTAssertEqual(winner["label"] as? String,"Codex cache")
    XCTAssertEqual(winner["growthBytes"] as? Int,75)
    var forged = result
    forged["largestIncrease"] = ["label":"private project","growthBytes":90] as ObjectMap
    XCTAssertThrowsError(try checked(query,forged))
    report["partial"] = true
    XCTAssertNil(StorageFootprint.largestIncrease(report))
    report["partial"] = false
    report["baselineAt"] = nil
    XCTAssertNil(StorageFootprint.largestIncrease(report))
  }

  func testDriveLabelIsPerSourceAndPerGrantWithNoFallbackToRowOrLocalTag() throws {
    let query = try selection(["health"])
    func display(_ source:StorageDeviceReading.Source, tag:UInt8?) -> ObjectMap {
      var sample = StorageDeviceReading(source:source,transport:.nvme,sampledAt:now)
      sample.localTag = tag.map { Data(repeating:$0,count:32) }
      sample.percentUsed = 10
      return StorageDeviceHistory(sampledAt:now,current:[sample]).snapshot(sample,now:now)
    }
    let local = display(.windows,tag:4)
    let id = try XCTUnwrap(local["driveID"] as? String)
    XCTAssertNil(display(.windows,tag:nil)["driveID"])
    XCTAssertNotEqual(display(.imported,tag:4)["driveID"] as? String,id)
    XCTAssertEqual(display(.windows,tag:4)["driveID"] as? String,id)
    func managed(_ key:[UInt8]) throws -> String {
      let row = try FleetProjection(query:query,key:key).project(["devices":[local]])
      let visible = try checked(query,row)
      XCTAssertNil(visible["localTag"])
      return try XCTUnwrap((visible["devices"] as? [ObjectMap])?.first?["driveID"] as? String)
    }
    let first = try managed(grant)
    XCTAssertTrue(FleetID.valid(first))
    XCTAssertNotEqual(id,first)
    XCTAssertEqual(first,try managed(grant))
    XCTAssertNotEqual(first,try managed([UInt8](repeating:0x29,count:32)))
    var forged = try FleetProjection(query:query,key:grant).project(["devices":[local]])
    var malformed = try XCTUnwrap((forged["devices"] as? [ObjectMap])?.first)
    malformed["driveID"] = "private drive"
    forged["devices"] = [malformed]
    XCTAssertThrowsError(try checked(query,forged))
  }

  func testAlertsAndReadOnlySchedulesSurviveStorageAndStandaloneReports() throws {
    try FleetFixtures.isolated {
      try StorageDevices.$offline.withValue(true) {
        typealias Reading = StorageDeviceReading
        func device(_ status:Int, _ stamp:Int) -> Reading {
          var row = Reading(source:.apple,transport:.nvme,sampledAt:stamp)
          row.criticalWarning = status
          row.unitsWritten = StorageCounter("20")
          return row
        }
        // The active warning is beyond the two rows visible on the overview.
        let readings = [device(0,now),device(0,now),device(2,now)]
        try StorageDeviceStore.save(.init(sampledAt:now,current:readings),imported:false)
        var old = Reading(source:.imported,transport:.nvme,sampledAt:now-90_000)
        old.criticalWarning = 1
        try StorageDeviceStore.save(.init(sampledAt:old.sampledAt,current:[old]),imported:true)
        _ = try StorageSchedule.command(.health,["--every-hours","6","--apply"],now:now)
        _ = try StorageSchedule.command(.footprint,["--every-hours","24","--apply"],now:now)
        for tool in [[],["health"],["footprint"]] {
          let query = try selection(tool)
          let result = try checked(query,FleetToolReports.export(query,now:now,key:grant))
          if tool != ["footprint"] {
            let health = try XCTUnwrap(tool.isEmpty ? result["devices"] as? ObjectMap : result)
            let alerts = try XCTUnwrap(health["alerts"] as? [String:Int])
            XCTAssertEqual(alerts,["current":1,"historical":1])
            let rule = try XCTUnwrap(health["schedule"] as? ObjectMap)
            XCTAssertEqual(rule["state"] as? String,"enabled")
            XCTAssertEqual(rule["everyHours"] as? Int,6)
            XCTAssertEqual(rule["nextAt"] as? Int,now + 21_600)
            XCTAssertTrue(rule["lastAttempt"] is NSNull)
          }
          if tool != ["health"] {
            let footprint = try XCTUnwrap(tool.isEmpty ? result["footprint"] as? ObjectMap : result)
            XCTAssertEqual(footprint["state"] as? String,"not-scanned")
            let rule = try XCTUnwrap(footprint["schedule"] as? ObjectMap)
            XCTAssertEqual(rule["everyHours"] as? Int,24)
            XCTAssertEqual(rule["nextAt"] as? Int,now + 86_400)
          }
        }
        XCTAssertFalse(fm.fileExists(atPath:StorageFootprint.file.path))
      }
    }
  }

  func testNoPrivateFieldsOrInvalidScheduleDataAndOldRecordsStayReadable() throws {
    let query = try selection(["health"])
    let projection = FleetProjection(query:query,key:grant)
    let rule:ObjectMap = ["state":"enabled","everyHours":6,"lastAttempt":now,"nextAt":now+21_600,
                          "path":"private-path","action":"private-action"]
    let row:ObjectMap = ["state":"fresh","health":"warning","origin":"native","serial":"private-drive"]
    let raw:ObjectMap = ["alerts":["current":1,"historical":0,"detail":"private-note"] as ObjectMap,
                         "devices":[row],"schedule":rule,"observationState":"unavailable"]
    let result = try checked(query,projection.project(raw))
    let output = String(decoding:try JSONSerialization.data(withJSONObject:result),as:UTF8.self)
    XCTAssertFalse(output.contains("private-"))
    XCTAssertEqual(result["observationState"] as? String,"unavailable")
    XCTAssertEqual((result["schedule"] as? ObjectMap)?["lastAttempt"] as? Int,now)
    var inconsistent = result
    inconsistent["alerts"] = ["current":0,"historical":0]
    XCTAssertThrowsError(try checked(query,inconsistent))
    for bad in [["state":"enabled","everyHours":5,"nextAt":now+1],
                ["state":"enabled","everyHours":6,"nextAt":false],
                ["state":"manual","everyHours":6],
                ["state":"unavailable","path":"private-path"]] as [ObjectMap] {
      inconsistent = result
      inconsistent["schedule"] = bad
      XCTAssertThrowsError(try checked(query,inconsistent))
    }
    var old = result
    old["alerts"] = nil
    old["schedule"] = nil
    let legacy = try checked(query,old)
    XCTAssertNil(legacy["alerts"])
    XCTAssertNil(legacy["schedule"])
  }

  func testIntervalCoverageAndCallerChosenTimeZone() throws {
    try FleetFixtures.isolated {
      for tool in [[],["writers"]] {
        let query = try selection(tool + ["--since","1h","--bucket","hour","--timezone","UTC"])
        let period = try XCTUnwrap(query.interval(at:now))
        let source:ObjectMap = ["from":period.lowerBound,"until":period.upperBound,
                                "coveragePct":10,"observerCoveragePct":87.25,"filename":"private-filename",
                                "measuredSeconds":360,"observerSeconds":3141,"monitorWriteBytes":0,
                                "matchedSeconds":20,"matchedHostWriteBytes":50,"matchedAIWriteBytes":12,
                                "aiSharePct":24,"otherWriteBytes":38,"spaceChangeBytes":-3]
        var raw:ObjectMap = ["summary":source,"series":[source],"from":period.lowerBound,"until":period.upperBound,
                             "timeZone":TimeZone(identifier:"UTC")!.identifier,
                             "bucket":"hour","ioKind":"storage","rows":[ObjectMap]()]
        let projection = FleetProjection(query:query,key:grant)
        let result = try checked(query,projection.project(raw))
        let point = try XCTUnwrap((result["series"] as? [ObjectMap])?.first)
        XCTAssertEqual(point["coveragePct"] as? Int,10)
        XCTAssertEqual(point["monitorWriteBytes"] as? Int,0)
        XCTAssertEqual(point["observerCoveragePct"] as? Double,87.25)
        XCTAssertNil(point["filename"])
        if tool.isEmpty {
          XCTAssertEqual(point["matchedSeconds"] as? Int,20)
          XCTAssertEqual(point["matchedHostWriteBytes"] as? Int,50)
          XCTAssertEqual(point["matchedAIWriteBytes"] as? Int,12)
          XCTAssertEqual(point["aiSharePct"] as? Int,24)
          XCTAssertEqual(point["spaceChangeBytes"] as? Int,-3)
        }
        XCTAssertEqual(result["timeZone"] as? String,"UTC")
        XCTAssertEqual((result["selections"] as? [String:String])?["--timezone"],"UTC")
        if tool.isEmpty {
          var windows = raw
          windows["ioKind"] = "transfer"
          let output = try checked(query,projection.project(windows))
          let transfer = try XCTUnwrap((output["series"] as? [ObjectMap])?.first)
          XCTAssertNil(transfer["aiSharePct"])
          let summary = try XCTUnwrap(output["summary"] as? ObjectMap)
          XCTAssertNil(summary["aiSharePct"])
          XCTAssertNil(summary["otherWriteBytes"])
          for (key,falseValue) in [("aiSharePct",25),("otherWriteBytes",39),("coveragePct",11)] {
            var broken = result
            var altered = try XCTUnwrap(result["summary"] as? ObjectMap)
            altered[key] = falseValue
            broken["summary"] = altered
            XCTAssertThrowsError(try checked(query,broken),key)
          }
        }
        var invalid = result
        invalid["timeZone"] = "private-host"
        XCTAssertThrowsError(try checked(query,invalid))
        for value in [-1,101,true,"private"] as [Any] {
          var bad = point
          bad["observerCoveragePct"] = value
          invalid = result
          invalid["series"] = [bad]
          XCTAssertThrowsError(try checked(query,invalid))
        }
        raw["timeZone"] = "America/New_York"
        let unspecified = try selection(tool + ["--since","1h","--bucket","hour"])
        let redacted = try checked(unspecified,FleetProjection(query:unspecified,key:grant).project(raw))
        XCTAssertNil(redacted["timeZone"])
      }
    }
  }
}
