import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

final class StorageCapacityTests:XCTestCase {
  private typealias Point = StorageFootprint.Point
  private let now = 1_800_000_000

  private func reading(total:Int64,free:Int64,available:Int64,basis:Int32 = 0) -> AMStorageVolume {
    var volume = AMStorageVolume()
    volume.totalBytes = total
    volume.freeBytes = free
    volume.availableBytes = available
    volume.callerBasis = basis
    return volume
  }

  private func managed(_ report:ObjectMap) throws -> ObjectMap {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let profile = EngineContext(home:root,support:root,sources:Source.defaults,quotasOnly:true)
    return try EngineContext.$active.withValue(profile) {
      let query = FleetToolQuery(name:.footprint)
      let projection = FleetProjection(query:query,key:[UInt8](repeating:0x19,count:32))
      let wire = try JSONSerialization.data(withJSONObject:projection.project(report))
      let text = String(decoding:wire,as:UTF8.self)
      XCTAssertFalse(text.contains("\"volume\":"))
      XCTAssertFalse(text.contains("\"capacity\":"))
      let received = try XCTUnwrap(JSONSerialization.jsonObject(with:wire) as? ObjectMap)
      return try FleetToolReports.checked(query,received,at:now)
    }
  }

  func testActualVolumeUsageAndCallerAvailabilityRemainDistinct() {
    var record = StorageFootprint.Record(at:now)
    record.captureCapacity(reading(total:1000,free:600,available:10))
    XCTAssertEqual(record.capacity,1000)
    XCTAssertEqual(record.used,400)
    record.captureCapacity(reading(total:1000,free:1000,available:0))
    XCTAssertEqual(record.used,0)
    record.captureCapacity(reading(total:1000,free:0,available:-1))
    XCTAssertEqual(record.used,1000)
    for invalid in [reading(total:0,free:0,available:0),reading(total:100,free:101,available:50),
                    reading(total:100,free:-1,available:0),reading(total:100,free:60,available:60,basis:1)] {
      record.captureCapacity(invalid)
      XCTAssertNil(record.capacity)
      XCTAssertNil(record.used)
    }
  }

  func testWindowsCallerQuotaNeverSuppliesAHomeUsedEstimateOrRise() throws {
    var record = StorageFootprint.Record(at:now)
    record.volume = 17
    record.allocated = 8
    record.history = [Point(at:now-60,allocated:7,used:30,volume:17,capacity:100)]
    record.comparedAt = now-60
    record.growth = 1
    // The caller's 100-unit quota minus 60 free on the whole disk would
    // appear to show 40 in use and an invented increase of 10.
    record.captureCapacity(reading(total:100,free:60,available:5,basis:1))
    let local = record.render(now:now)
    for doc in [local,try managed(local)] {
      XCTAssertEqual(doc["allocatedBytes"] as? Int,8)
      XCTAssertEqual(doc["growthBytes"] as? Int,1)
      XCTAssertTrue(doc["usedBytes"] is NSNull)
      XCTAssertTrue(doc["sharePct"] is NSNull)
      XCTAssertNil(doc["homeUsedChangeBytes"])
      XCTAssertEqual((doc["balance"] as? ObjectMap)?["state"] as? String,"unavailable")
    }
  }

  func testMissingMetadataCannotBridgeAChangedVolumeOrCapacity() throws {
    let first = Point(at:now-180,allocated:100,used:400,volume:17,capacity:1000)
    for (volume,capacity) in [(UInt64(21),1000),(UInt64(17),2000)] {
      var record = StorageFootprint.Record(at:now)
      record.history = [first,Point(at:now-120,allocated:110,used:nil),
                        Point(at:now-60,allocated:115,used:410)]
      record.volume = volume
      record.allocated = 120
      record.capacity = capacity
      record.used = 600
      // Older files could retain an endpoint comparison despite a known
      // scope change separated from the last reading by missing metadata.
      record.comparedAt = now-60
      record.growth = 5
      record.rows = [.init(label:"Codex sessions",category:"Session history",state:"reported",files:1,
                           logical:120,allocated:120,growth:5,skippedLinks:0,shared:0,placeholders:0)]
      let local = record.render(now:now)
      for doc in [local,try managed(local)] {
        let history = try XCTUnwrap(doc["history"] as? [ObjectMap])
        XCTAssertNil(history[1]["sameScope"])
        XCTAssertNil(history[2]["sameScope"])
        XCTAssertEqual(history[3]["sameScope"] as? Bool,false)
        XCTAssertTrue(doc["baselineAt"] is NSNull)
        XCTAssertTrue(doc["growthBytes"] is NSNull)
        XCTAssertNil(doc["largestIncrease"])
        let row = try XCTUnwrap((doc["rows"] as? [ObjectMap])?.first)
        XCTAssertEqual(row["allocatedBytes"] as? Int,120)
        XCTAssertTrue(row["growthBytes"] is NSNull)
        let balance = try XCTUnwrap(doc["balance"] as? ObjectMap)
        XCTAssertEqual(balance["state"] as? String,"unavailable")
        XCTAssertNil(balance["peak"])
      }
    }
  }

  func testLegacyGapStaysUnverifiedAndAConfirmedChangeResetsTheBaseline() {
    let points = [
      Point(at:now-240,allocated:1,used:10,volume:17,capacity:100),
      Point(at:now-180,allocated:2,used:12,volume:nil,capacity:100),
      Point(at:now-120,allocated:3,used:14,volume:17,capacity:100),
      Point(at:now-60,allocated:4,used:20,volume:21,capacity:150),
      Point(at:now,allocated:5,used:30,volume:21,capacity:150)
    ]
    let history = StorageBalance.history(points)
    XCTAssertNil(history[1]["sameScope"])
    XCTAssertNil(history[2]["sameScope"])
    XCTAssertEqual(history[3]["sameScope"] as? Bool,false)
    XCTAssertEqual(history[4]["sameScope"] as? Bool,true)
    let legacy = StorageBalance.report(history,period:now-240..<now-60,now:now,partial:false)
    XCTAssertEqual(legacy["scopeVerified"] as? Bool,false)
    let recent = StorageBalance.report(history,period:now-60..<now+1,now:now,partial:false)
    XCTAssertEqual(recent["scopeVerified"] as? Bool,true)
    XCTAssertEqual(recent["gapBytes"] as? Int,9)
  }
}
