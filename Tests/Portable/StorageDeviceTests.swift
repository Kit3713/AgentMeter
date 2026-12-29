import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

final class StorageDeviceTests: XCTestCase {
  typealias Reading = StorageDeviceReading
  private let now = 1_800_000_000

  private func isolated(_ test: () throws -> Void) throws {
    let root = fm.temporaryDirectory.appendingPathComponent("DeviceFixture-"+UUID().uuidString,isDirectory:true)
    try fm.createDirectory(at:root,withIntermediateDirectories:true)
    defer { try? fm.removeItem(at:root) }
    let profile = EngineContext(home:root,support:root.appendingPathComponent("metadata"),
                                sources:Source.defaults,quotasOnly:true)
    try EngineContext.$active.withValue(profile) {
      try StorageDevices.$offline.withValue(true) { try test() }
    }
  }

  private func raw(_ at: Int, _ units: Int = 50, _ alias: String? = "synthetic-a") -> ObjectMap {
    var report: ObjectMap = [
      "json_format_version":[1,0],
      "smartctl":["version":[7,4],"argv":["private-command"],"exit_status":0] as ObjectMap,
      "local_time":["time_t":at],
      "device":["protocol":"NVMe","name":"private-device-name"],
      "model_name":"private-model-label","vendor_metadata":["nested":"private-note"],
      "nvme_smart_health_information_log":[
        "critical_warning":0,"temperature":31,"available_spare":93,"available_spare_threshold":10,
        "percentage_used":7,"data_units_read":80,"data_units_written":units,
        "power_on_hours":1200,"unsafe_shutdowns":4,"media_errors":0],
    ]
    if let alias { report["serial_number"] = alias }
    return report
  }

  private func parse(_ report: ObjectMap, key: [UInt8]? = nil) throws -> Reading {
    try StorageDeviceImport.parse(JSONSerialization.data(withJSONObject:report),now:now,key:key)
  }
  private func store(_ name: String, _ report: ObjectMap) throws -> String {
    let url = home.appendingPathComponent(name)
    try JSONSerialization.data(withJSONObject:report).write(to:url)
    return url.path
  }
  private func run(_ args: [String], _ offset: Int = 0) throws -> ObjectMap {
    let result = try StorageDevices.action(args,now:now+offset)
    XCTAssertTrue(JSONSerialization.isValidJSONObject(result))
    return result
  }
  private func rows(_ value: ObjectMap) throws -> [ObjectMap] {
    try XCTUnwrap(value["devices"] as? [ObjectMap])
  }

  func testCounterPreservesAll128BitsAndExactScaledBytes() throws {
    let maximum = StorageCounter(AMStorageCount(low:.max,high:.max))
    XCTAssertEqual(maximum.text,"340282366920938463463374607431768211455")
    XCTAssertEqual(maximum.bytes,"174224571863520493293247799005065324264960000")
    XCTAssertNil(StorageCounter("340282366920938463463374607431768211456"))
    for value in ["","-1","01","1.0","abc","1e4"] { XCTAssertNil(StorageCounter(value)) }
    let high = StorageCounter(AMStorageCount(low:0,high:1))
    XCTAssertEqual(high.text,"18446744073709551616")
    XCTAssertEqual(high.subtract(StorageCounter(AMStorageCount(low:.max,high:0)))?.text,"1")
    XCTAssertNil(high.subtract(maximum))
    XCTAssertEqual(maximum.subtract(maximum)?.bytes,"0")
    var report = raw(now)
    report["nvme_smart_health_information_log"] = ["data_units_written":9_007_199_254_740_993,
      "data_units_written_s":"9007199254740993"] as ObjectMap
    let json = try parse(report).json(now:now)
    XCTAssertTrue(json["hostBytesWritten"] is NSNull)
    XCTAssertEqual(json["hostBytesWrittenExact"] as? String,"4611686018427388416000")
    report["nvme_smart_health_information_log"] = ["data_units_written":9_007_199_254_740_993]
    XCTAssertThrowsError(try parse(report))
    let entire = Data("""
      {"json_format_version":[1,0],"smartctl":{"version":[7,4],"exit_status":0},
       "local_time":{"time_t":1700000000},"device":{"protocol":"NVMe"},
       "nvme_smart_health_information_log":{"data_units_written":\(maximum.text),
       "data_units_written_s":"\(maximum.text)"}}
      """.utf8)
    XCTAssertEqual(try StorageDeviceImport.parse(entire,now:now).unitsWritten,maximum)
  }

  func testPassiveNVMeDecoderRejectsBlankAndReadsOnlyDocumentedOffsets() throws {
    var raw = AMStorageNVMe()
    var bytes = [UInt8](repeating:0,count:512)
    XCTAssertEqual(am_storage_decode_nvme(bytes,bytes.count,&raw),0)
    XCTAssertEqual(am_storage_decode_nvme([UInt8](repeating:255,count:512),512,&raw),0)
    bytes[18] = 1 // Reserved bytes alone cannot establish a clean report.
    XCTAssertEqual(am_storage_decode_nvme(bytes,bytes.count,&raw),0)
    bytes[0] = 2
    bytes[1] = 44
    bytes[2] = 1
    bytes[3] = 99
    bytes[4] = 10
    bytes[5] = 113
    bytes[48] = 7
    bytes[49] = 1
    bytes[80] = 11
    bytes[88] = 1
    bytes[112] = 7
    bytes[128] = 18
    bytes[144] = 6
    bytes[168] = 1
    bytes[176] = 99 // Error-log entries are distinct from media errors.
    XCTAssertEqual(am_storage_decode_nvme(bytes,511,&raw),0)
    XCTAssertEqual(am_storage_decode_nvme(bytes,512,&raw),1)
    let row = Reading.nvme(raw,source:.apple,now:now)
    XCTAssertTrue(row.valid)
    XCTAssertEqual(row.temperatureC,26.85)
    XCTAssertEqual(row.percentUsed,113)
    XCTAssertEqual(row.availableSparePct,99)
    XCTAssertEqual(row.spareThresholdPct,10)
    XCTAssertEqual(row.unsafeShutdowns?.text,"6")
    XCTAssertEqual(row.powerOnHours?.text,"18")
    XCTAssertEqual(row.hostWriteCommands?.text,"18446744073709551627")
    XCTAssertEqual(row.powerCycles?.text,"7")
    XCTAssertEqual(row.mediaErrors?.text,"18446744073709551616")
    XCTAssertEqual(row.health,"warning")
    let info = row.json(now:now)
    XCTAssertEqual(info["hostBytesWritten"] as? Int,263 * 512_000)
    XCTAssertTrue(info["hostBytesRead"] is NSNull)
    XCTAssertEqual(info["origin"] as? String,"native")
    bytes[0] = 0
    bytes[5] = 0
    bytes[4] = 255
    XCTAssertEqual(am_storage_decode_nvme(bytes,512,&raw),1)
    let clean = Reading.nvme(raw,source:.windows,now:now)
    XCTAssertEqual(clean.percentUsed,0)
    XCTAssertNil(clean.spareThresholdPct)
    XCTAssertEqual(clean.health,"no-warning")
    var used = clean
    used.percentUsed = 255
    XCTAssertEqual(used.json(now:now)["percentUsedAtLeast"] as? Bool,true)
  }

  func testValidatedSMARTImportAndNoVendorAttributeGuesses() throws {
    var object = raw(now,0,nil)
    let zero = try parse(object)
    XCTAssertNil(zero.unitsWritten)
    XCTAssertEqual(zero.mediaErrors?.text,"0")
    XCTAssertEqual(zero.health,"no-warning")
    XCTAssertEqual(zero.change(from:nil,now:now)["state"] as? String,"unverified")
    object["smart_status"] = ["passed":false]
    XCTAssertEqual(try parse(object).health,"failed")
    object["device"] = ["protocol":"ATA"]
    XCTAssertThrowsError(try parse(object))
    object.removeValue(forKey:"nvme_smart_health_information_log")
    object.removeValue(forKey:"smart_status")
    object["ata_smart_attributes"] = ["table":[["id":241,"raw":["value":900]] as ObjectMap]]
    XCTAssertThrowsError(try parse(object))
    object["endurance_used"] = ["current_percent":103]
    object["smart_status"] = ["passed":true]
    let ata = try parse(object)
    XCTAssertEqual(ata.percentUsed,103)
    XCTAssertNil(ata.unitsWritten)
    XCTAssertEqual(ata.health,"passed")
    object["device"] = ["protocol":"SCSI"]
    XCTAssertEqual(try parse(object).transport,.scsi)
    object["smartctl"] = ["version":[7,5],"exit_status":4] as ObjectMap
    XCTAssertEqual(try parse(object).health,"unknown")
    object["smartctl"] = ["version":[7,5],"exit_status":8] as ObjectMap
    XCTAssertEqual(try parse(object).health,"failed")
    object["smartctl"] = ["version":[7,5],"exit_status":2] as ObjectMap
    XCTAssertThrowsError(try parse(object))
  }

  func testInvalidReportsAreRejectedWithoutCoercingUnknowns() throws {
    for field: ObjectMap in [["percentage_used":true],["percentage_used":300],["available_spare":101],
                             ["temperature":251],["power_on_hours":-1],["data_units_written":"3"],
                             ["data_units_written":2.9],["media_errors":true],
                             ["media_errors":21,"media_errors_s":"20"],["unsafe_shutdowns_s":"-8"]] {
      var report = raw(now)
      report["nvme_smart_health_information_log"] = field
      XCTAssertThrowsError(try parse(report))
    }
    for field: ObjectMap in [["smart_status":["passed":1]],["local_time":["time_t":now+1]],
                             ["json_format_version":[2,0]],["device":["protocol":"unknown"]],
                             ["smartctl":NSNull()],["temperature":["current":32]]] {
      XCTAssertThrowsError(try parse(raw(now).merging(field) { _,latest in latest }))
    }
    for bytes in [Data(),Data("[]".utf8),Data(repeating:32,count:1_048_577)] {
      XCTAssertThrowsError(try StorageDeviceImport.parse(bytes,now:now))
    }
  }

  func testWindowsReliabilityKeepsUnreportedWearDistinctFromZero() throws {
    let data = Data(#"[{"Wear":null,"PowerOnHours":31},{"Temperature":33,"Wear":0,"ReadErrorsUncorrected":0,"WriteErrorsUncorrected":8},{"Wear":null}]"#.utf8)
    let samples = try StorageDeviceImport.reliability(data,now:now)
    XCTAssertEqual(samples.count,2)
    XCTAssertNil(samples[0].percentUsed)
    XCTAssertEqual(samples[0].powerOnHours?.text,"31")
    XCTAssertEqual(samples[1].percentUsed,0)
    XCTAssertEqual(samples[1].health,"unknown")
    XCTAssertEqual(samples[1].readErrorsUncorrected?.text,"0")
    XCTAssertEqual(samples[1].writeErrorsUncorrected?.text,"8")
    XCTAssertNil(samples[1].unitsWritten)
    XCTAssertThrowsError(try StorageDeviceImport.reliability(Data(#"[{"Wear":"100"}]"#.utf8),now:now))
  }

  func testSmartdNVMeRecordUsesLogTimeAndRequiresWholeRecognizedLine() throws {
    let zone = try XCTUnwrap(TimeZone(secondsFromGMT:0))
    let line = "2026-01-01 00:00:00;\tcritical-warning;0;\ttemperature;33;\tavailable-spare;100;" +
      "\tavailable-spare-threshold;10;\tpercentage-used;8;\tdata-units-read;100;\tdata-units-written;511;" +
      "\thost-reads;77;\thost-writes;4;\tcontroller-busy-time;42;\tpower-cycles;2;\tpower-on-hours;411;" +
      "\tunsafe-shutdowns;0;\tmedia-errors;0;\tnum-err-log-entries;22;"
    let at = 1_767_225_600
    let sample = try XCTUnwrap(StorageDeviceDaemon.parse(line,now:at+100,zone:zone))
    XCTAssertEqual(sample.sampledAt,at)
    XCTAssertEqual(sample.percentUsed,8)
    XCTAssertEqual(sample.unitsWritten?.bytes,"261632000")
    XCTAssertEqual(sample.hostWriteCommands?.text,"4")
    XCTAssertEqual(sample.powerCycles?.text,"2")
    XCTAssertEqual(sample.mediaErrors?.text,"0")
    XCTAssertNil(sample.localTag)
    XCTAssertFalse(sample.fresh(at+3601))
    XCTAssertNil(StorageDeviceDaemon.parse(line,now:at-1,zone:zone))
    XCTAssertNil(StorageDeviceDaemon.parse(String(line.dropLast()),now:at,zone:zone))
    XCTAssertNil(StorageDeviceDaemon.parse(line.replacingOccurrences(of:"percentage-used",with:"other"),now:at,zone:zone))
  }

  func testLinuxSensorFallbackDoesNotClaimHealthOrInferWear() throws {
    try isolated {
      for (id,name) in ["nvme","coretemp","nvme"].enumerated() {
        let folder = home.appendingPathComponent("hwmon\(id)")
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        let values = ["name":name,"temp1_label":id == 2 ? "Sensor 2" : "Composite",
                      "temp1_input":"34750\n","temp1_alarm":"1"]
        for (file,text) in values { try Data(text.utf8).write(to:folder.appendingPathComponent(file)) }
      }
      var snapshot = StorageDeviceHistory(sampledAt:now,current:[])
      StorageDevices.sensors(root:home,into:&snapshot)
      XCTAssertEqual(snapshot.current.count,1)
      let row = try XCTUnwrap(snapshot.current.first)
      XCTAssertEqual(row.temperatureC,34.75)
      XCTAssertEqual(row.health,"warning")
      XCTAssertNil(row.percentUsed)
      XCTAssertNil(row.unitsWritten)
    }
  }
}

extension StorageDeviceTests {
  func testOrdinaryReportsNeverProbeOrInitializeHealthStorage() throws {
    try isolated {
      let result = try run(["--json"])
      XCTAssertTrue(StorageDevices.text(result).contains("storage health --refresh"))
      XCTAssertEqual((result["native"] as? ObjectMap)?["state"] as? String,"not-checked")
      XCTAssertEqual((result["import"] as? ObjectMap)?["state"] as? String,"missing")
      XCTAssertEqual(try rows(result).count,0)
      XCTAssertNil(StorageDevices.systemCapacity())
      let volumes = try XCTUnwrap(result["volumes"] as? [ObjectMap])
      XCTAssertEqual(volumes.compactMap { $0["role"] as? String },["system","data"])
      XCTAssertTrue(volumes.allSatisfy { $0["availableBytes"] is NSNull })
      for invalid in [["--refresh"],["--import"],["--import","--clear"],["--import","--refresh"],
                      ["--json","--json"],["--refresh","--clear"],["--clear","stray"]] {
        XCTAssertThrowsError(try run(invalid))
      }
      _ = try run(["--clear"])
      XCTAssertFalse(fm.fileExists(atPath:StorageDeviceStore.directory.path))
    }
  }

  func testPlainSummaryDistinguishesMeasuredWearStaleAndMissing() throws {
    try isolated {
      let one = try store("drive.json",raw(now,2_000_000,nil))
      let result = try run(["--import",one])
      let summary = StorageDevices.text(result)
      XCTAssertTrue(summary.contains("Endurance used 7%"))
      XCTAssertTrue(summary.contains("Lifetime host writes 1.024 TB"))
      XCTAssertFalse(summary.contains("private-"))
      XCTAssertFalse(summary.contains("synthetic-"))
      let stale = StorageDevices.text(try run([],90_000))
      XCTAssertTrue(stale.contains("stale"))
      XCTAssertFalse(stale.contains("no-warning"))
      var sensor = Reading(source:.linux,transport:.nvme,sampledAt:now)
      sensor.temperatureC = 37
      let text = StorageDevices.text(["devices":[sensor.json(now:now)]])
      XCTAssertTrue(text.contains("Endurance used unknown"))
      XCTAssertTrue(text.contains("Lifetime host writes unknown"))
    }
  }

  func testWindowsOldSystemReadingSurvivesNewDriveDiscoveryAndPartialChecks() throws {
    try isolated {
      func drive(_ index:UInt8, _ at:Int, _ units:String) -> Reading {
        var sample = Reading(source:.windows,transport:.nvme,sampledAt:at)
        sample.localTag = Data(repeating:index,count:32)
        sample.unitsWritten = StorageCounter(units)
        return sample
      }
      try StorageDeviceStore.save(.init(sampledAt:now-200,current:[drive(1,now-200,"180")]),imported:false)
      try StorageDeviceStore.save(.init(sampledAt:now-100,current:[
        drive(2,now-100,"900"),drive(1,now-100,"200")]),imported:false)
      let first = try rows(run([]))
      XCTAssertEqual(first.count,2)
      let ids = first.compactMap { $0["driveID"] as? String }
      XCTAssertEqual(Set(ids).count,2)
      XCTAssertTrue(ids.allSatisfy(FleetID.valid))
      XCTAssertTrue(first.allSatisfy { $0["scope"] as? String == "physical device" })
      XCTAssertNil((first.first?["change"] as? ObjectMap)?["hostBytesWritten"])
      XCTAssertEqual((first.last?["change"] as? ObjectMap)?["hostBytesWritten"] as? Int,20*512_000)

      // Preserve the readable disk and the other disk's comparison history
      // through a timeout. A missing observation must not become zero.
      try StorageDeviceStore.save(.init(sampledAt:now,current:[drive(2,now,"903")],
                                        truncated:true,timedOut:true),imported:false)
      let partial = try run([])
      let status = try XCTUnwrap(partial["native"] as? ObjectMap)
      XCTAssertEqual(status["state"] as? String,"partial")
      XCTAssertEqual(status["timedOut"] as? Bool,true)
      XCTAssertEqual(status["readings"] as? Int,1)
      let available = try XCTUnwrap(rows(partial).first)
      XCTAssertEqual(available["driveID"] as? String,ids.first)
      XCTAssertEqual((available["change"] as? ObjectMap)?["hostBytesWritten"] as? Int,3*512_000)

      try StorageDeviceStore.save(.init(sampledAt:now+100,current:[
        drive(1,now+100,"206"),drive(2,now+100,"904")]),imported:false)
      let recovered = try rows(run([],100))
      XCTAssertEqual(recovered.compactMap { $0["driveID"] as? String },Array(ids.reversed()))
      let changes = recovered.compactMap { $0["change"] as? ObjectMap }
      XCTAssertEqual(changes.compactMap { $0["seconds"] as? Int },[200,100])
      XCTAssertEqual(changes.compactMap { $0["hostBytesWritten"] as? Int },[6*512_000,512_000])
      let json = String(decoding:try JSONSerialization.data(withJSONObject:recovered),as:UTF8.self)
      for field in ["localTag","serial","deviceNumber","PhysicalDrive","system volume NVMe device"] {
        XCTAssertFalse(json.contains(field))
      }
    }
  }

  func testScheduledChecksKeepCompletedIntervalButExpireCurrentHealth() throws {
    try isolated {
      func point(_ at:Int, _ units:String, tag:UInt8 = 1, warning:Int = 0) -> Reading {
        var sample = Reading(source:.apple,transport:.nvme,sampledAt:at)
        sample.localTag = Data(repeating:tag,count:32)
        sample.unitsWritten = StorageCounter(units)
        sample.criticalWarning = warning
        return sample
      }
      let old = point(now-21600,"100")
      let new = point(now,"150",warning:1)
      try StorageDeviceStore.save(.init(sampledAt:old.sampledAt,current:[old]),imported:false)
      try StorageDeviceStore.save(.init(sampledAt:now,current:[
        point(now,"21",tag:2),point(now,"22",tag:3),new]),imported:false)
      let recent = try run([],900)
      XCTAssertEqual((recent["alerts"] as? [String:Int])?["current"],1)
      let expired = try run([],901)
      XCTAssertEqual((expired["alerts"] as? [String:Int])?["current"],0)
      XCTAssertEqual((expired["alerts"] as? [String:Int])?["historical"],1)
      let sample = try XCTUnwrap(rows(expired).last)
      XCTAssertEqual(sample["state"] as? String,"stale")
      XCTAssertEqual(sample["health"] as? String,"unknown")
      XCTAssertEqual(sample["observedHealth"] as? String,"warning")
      let delta = try XCTUnwrap(sample["change"] as? ObjectMap)
      XCTAssertEqual(delta["state"] as? String,"historical")
      XCTAssertEqual(delta["previousAt"] as? Int,old.sampledAt)
      XCTAssertEqual(delta["seconds"] as? Int,21600)
      XCTAssertEqual(delta["hostBytesWritten"] as? Int,50*512_000)
      let text = StorageDevices.text(expired)
      XCTAssertTrue(text.contains("current health unknown"))
      XCTAssertTrue(text.contains("last observed warning"))
      XCTAssertTrue(text.contains("Historical interval ending"))
      XCTAssertTrue(text.contains("25.600 MB host writes"))
      XCTAssertEqual(new.change(from:old,now:now-1)["state"] as? String,"stale")
      XCTAssertNil(new.change(from:old,now:now-1)["hostBytesWritten"])
      for invalid in [point(now,"1"),point(now,"120",tag:2)] {
        XCTAssertNil(invalid.change(from:old,now:now+901)["hostBytesWritten"])
      }
    }
  }

  func testSnapshotMergeAndClearShareALeaseAndLateChecksCannotRewindHistory() throws {
    try isolated {
      let url = StorageDeviceStore.file(imported:true)
      let original = try store("one.json",raw(now,10))
      let replacement = try store("two.json",raw(now+1,20))
      _ = try run(["--import",original])
      let cached = try Data(contentsOf:url)
      try IndexLease.withLock(url) {
        XCTAssertThrowsError(try run(["--clear"]))
        XCTAssertThrowsError(try run(["--import",replacement],1))
        XCTAssertEqual(try Data(contentsOf:url),cached)
      }
      _ = try run(["--import",replacement],1)
      XCTAssertNotEqual(try Data(contentsOf:url),cached)
      _ = try run(["--clear"])
      XCTAssertFalse(fm.fileExists(atPath:url.path))
      var native = Reading(source:.apple,transport:.nvme,sampledAt:now)
      native.percentUsed = 3
      try StorageDeviceStore.save(.init(sampledAt:now,current:[native]),imported:false)
      native = Reading(source:.apple,transport:.nvme,sampledAt:now-20)
      native.percentUsed = 1
      XCTAssertThrowsError(try StorageDeviceStore.save(.init(sampledAt:now-20,current:[native]),imported:false))
      XCTAssertEqual(try StorageDeviceStore.read(imported:false)?.current.first?.percentUsed,3)
    }
  }

  func testBatchImportIsAtomicAndDoesNotExposeNamesOrCorrelationTags() throws {
    try isolated {
      let one = try store("private-first.json",raw(now-10,24))
      let two = try store("private-second.json",raw(now-200_000,70,"synthetic-b"))
      let broken = try store("private-third.json",["unrelated":"private-note"])
      XCTAssertThrowsError(try run(["--import",one,"--import",broken]))
      XCTAssertFalse(fm.fileExists(atPath:StorageDeviceStore.directory.path))
      XCTAssertThrowsError(try run(["--import",one,"--import",one]))
      let result = try run(["--import",one,"--import",two,"--json"])
      let batch = try rows(result)
      XCTAssertEqual(batch.count,2)
      XCTAssertEqual(batch.compactMap { $0["sampledAt"] as? Int },[now-10,now-200_000])
      XCTAssertEqual(batch.compactMap { $0["state"] as? String },["fresh","stale"])
      XCTAssertEqual(batch[1]["health"] as? String,"unknown")
      XCTAssertEqual(batch[1]["observedHealth"] as? String,"no-warning")
      XCTAssertEqual((result["import"] as? ObjectMap)?["state"] as? String,"partial")
      XCTAssertTrue(batch.allSatisfy { $0["origin"] as? String == "imported" })
      let cache = StorageDeviceStore.file(imported:true)
      let retained = try Data(contentsOf:cache)
      let payload = String(decoding:try JSONSerialization.data(withJSONObject:result),as:UTF8.self)
      let stored = String(decoding:retained,as:UTF8.self)
      for forbidden in ["private-","synthetic-","serial_number","model_name","argv","vendor_metadata"] {
        XCTAssertFalse(payload.contains(forbidden))
        XCTAssertFalse(stored.contains(forbidden))
      }
      XCTAssertFalse(payload.contains("localTag"))
      let tags = try XCTUnwrap(StorageDeviceStore.read(imported:true)).current.compactMap(\.localTag)
      for tag in tags { XCTAssertFalse(payload.contains(tag.base64EncodedString())) }
      let key = try XCTUnwrap(StorageDeviceStore.key())
      XCTAssertEqual(key.count,32)
      XCTAssertEqual(StorageDeviceStore.key(),key)
      XCTAssertFalse(stored.contains(Data(key).base64EncodedString()))
      XCTAssertThrowsError(try run(["--import",two,"--import",broken]))
      XCTAssertEqual(try Data(contentsOf:cache),retained)
      XCTAssertEqual(try rows(run([])).count,2)
      var native = Reading(source:.apple,transport:.nvme,sampledAt:now)
      native.percentUsed = 3
      try StorageDeviceStore.save(.init(sampledAt:now,current:[native]),imported:false)
      let mixed = try rows(run([]))
      XCTAssertEqual(mixed.count,3)
      XCTAssertEqual(mixed.first?["origin"] as? String,"native")
      XCTAssertEqual(try rows(run(["--clear"])).count,1)
      XCTAssertFalse(fm.fileExists(atPath:cache.path))
      XCTAssertTrue(fm.fileExists(atPath:one))
      XCTAssertTrue(fm.fileExists(atPath:two))
    }
  }

  func testHistoryTracksSameDriveAcrossReorderedBatchAndStopsAtResets() throws {
    try isolated {
      let a = try store("sample-a.json",raw(now-3_600,123))
      let b = try store("sample-b.json",raw(now-3_500,500,"synthetic-b"))
      _ = try run(["--import",a,"--import",b])
      let c = try store("sample-c.json",raw(now-4,610,"synthetic-b"))
      let d = try store("sample-d.json",raw(now-10,223))
      let rows = try rows(run(["--import",c,"--import",d]))
      let first = try XCTUnwrap(rows[0]["change"] as? ObjectMap)
      let second = try XCTUnwrap(rows[1]["change"] as? ObjectMap)
      if first["state"] as? String == "unverified" {
        #if os(Linux)
        // On Linux the OpenSSL 3 provider is optional.
        XCTAssertThrowsError(try FleetPrivacy.mac(key:[1],input:[2]))
        return
        #endif
      }
      XCTAssertEqual(first["hostBytesWritten"] as? Int,110 * 512_000)
      XCTAssertEqual(second["hostBytesWritten"] as? Int,100 * 512_000)
      XCTAssertEqual(second["seconds"] as? Int,3590)
      XCTAssertEqual((rows[0]["history"] as? [ObjectMap])?.count,1)
      XCTAssertThrowsError(try run(["--import",a,"--import",b]))
      let reset = try store("reset.json",raw(now,1))
      let restarted = try XCTUnwrap(self.rows(run(["--import",reset])).first)
      XCTAssertEqual((restarted["change"] as? ObjectMap)?["state"] as? String,"counter-reset")
      XCTAssertEqual((restarted["history"] as? [ObjectMap])?.count,0)
      let third = try store("other.json",raw(now+10,600,"synthetic-c"))
      let replaced = try XCTUnwrap(self.rows(run(["--import",third],10)).first)
      XCTAssertEqual((replaced["change"] as? ObjectMap)?["state"] as? String,"different-device")
      let expired = try XCTUnwrap(self.rows(run([],90_000)).first)
      XCTAssertEqual((expired["change"] as? ObjectMap)?["state"] as? String,"stale")
    }
  }

  func testDuplicateTagsDoNotProduceAnAttributionAndNoIdentityIsNeverGuessed() throws {
    var sample = try parse(raw(now,45,nil))
    XCTAssertNil(sample.localTag)
    sample.localTag = Data(repeating:3,count:32)
    var log = StorageDeviceHistory(sampledAt:now,current:[sample,sample])
    log.include(nil)
    XCTAssertTrue(log.current.allSatisfy { $0.localTag == nil })
    var old = Reading(source:.apple,transport:.nvme,sampledAt:now-100)
    old.localTag = sample.localTag
    old.unitsWritten = StorageCounter("1")
    XCTAssertEqual(sample.change(from:old,now:now)["state"] as? String,"different-device")
    XCTAssertEqual(sample.change(from:sample,now:now)["state"] as? String,"unavailable")
    let key = [UInt8](repeating:8,count:32)
    for placeholder in ["unknown","000000000","not available",""] {
      XCTAssertNil(try parse(raw(now,5,placeholder),key:key).localTag)
    }
    try isolated {
      let path = try store("anonymous.json",raw(now,100,nil))
      let report = try rows(run(["--import",path]))
      XCTAssertEqual((report.first?["change"] as? ObjectMap)?["state"] as? String,"unverified")
      XCTAssertFalse(fm.fileExists(atPath:StorageDeviceStore.keyFile.path))
    }
  }

  func testImportBoundaryAndUntrustedCacheCannotPublishAHealthPass() throws {
    try isolated {
      let path = try store("safe.json",raw(now))
      let huge = home.appendingPathComponent("oversize.json")
      try Data(repeating:0,count:StorageDeviceImport.maximum+1).write(to:huge)
      for candidate in [home.path,huge.path,"https://invalid/report","//invalid/share","\\\\invalid\\share",
                        home.deletingLastPathComponent().appendingPathComponent("escape").path] {
        XCTAssertThrowsError(try StorageDeviceImport.read(candidate))
      }
      #if !os(Windows)
      let link = home.appendingPathComponent("link.json")
      try fm.createSymbolicLink(at:link,withDestinationURL:URL(fileURLWithPath:path))
      XCTAssertThrowsError(try StorageDeviceImport.read(link.path))
      #endif
      _ = try run(["--import",path])
      let file = StorageDeviceStore.file(imported:true)
      var object = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:file)) as? ObjectMap)
      object["unknownString"] = "private-note"
      try HubRole.write(JSONSerialization.data(withJSONObject:object),file)
      let reply = try run([])
      XCTAssertEqual((reply["import"] as? ObjectMap)?["state"] as? String,"unavailable")
      XCTAssertTrue(try rows(reply).isEmpty)
      #if !os(Windows)
      _ = try run(["--import",path])
      try fm.setAttributes([.posixPermissions:0o644],ofItemAtPath:file.path)
      XCTAssertTrue(try rows(run([])).isEmpty)
      #endif
    }
  }
}
