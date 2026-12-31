import Foundation
import XCTest
@testable import AgentMeterEngine

/// Integer-second fixtures let us check coverage by independently counting
/// the observed instants, without using the rollup's offset arithmetic.
final class StorageTimingTests:XCTestCase {
  private let now = 1_800_000_000

  private func point(_ i:Int, process:Bool, host:Bool) -> Load {
    var item = Load(t:now-50+10*i,seconds:10,cores:4,physical:8_000,systemCPU:nil,swap:nil,thermal:"Unknown",
                    diskRead:host ? 500:nil,diskWrite:host ? 2_000:nil,
                    read:process ? 40:nil,written:process ? 1_000:nil,
                    direct:process ? 100:nil,children:process ? 900:nil,other:nil,visible:4,sampled:2)
    item.monitorWrites = i == 0 ? 60:nil
    return Impact(load:item,rows:[],notes:[],ioSource:ResourceSource.io).storageReading()
  }

  func testKnownRateOnMixedMinuteSurvivesArchiveAndFleet() throws {
    let items = (0..<6).map { point($0,process:$0 == 0,host:$0 == 5) }
    let decoded = try JSONDecoder().decode(Load.self,from:JSONEncoder().encode(Load.rollup(items)))
    let nested = Load.rollup([Load.rollup(Array(items.prefix(2))),Load.rollup(Array(items.suffix(4)))])
    for load in [decoded,nested] {
      XCTAssertEqual(load.seconds,60)
      XCTAssertEqual(load.storageSeconds(\.written),10)
      XCTAssertEqual(load.storageRate(\.written),100)
      XCTAssertEqual(load.storageRate(\.read),4)
      XCTAssertEqual(load.storageRate(\.direct),10)
      XCTAssertEqual(load.storageRate(\.children),90)
      XCTAssertEqual(load.storageRate(\.diskWrite),200)
      XCTAssertEqual(load.storageRate(\.diskRead),50)
      XCTAssertEqual(load.storageRate(\.monitorWrites),6)
      XCTAssertNil(load.storageRate(\.other))
      var series = ResourceSeries((now-9)..<(now+1))
      series.append(load)
      let point = try XCTUnwrap(series.rows.first)
      XCTAssertEqual(point["readBps"] as? Double,4)
      XCTAssertEqual(point["writeBps"] as? Double,100)
      XCTAssertEqual(point["directWriteBps"] as? Double,10)
      XCTAssertEqual(point["childWriteBps"] as? Double,90)
      var totals = StorageTotals((now-9)..<(now+1))
      XCTAssertTrue(try totals.append(load))
      XCTAssertEqual(totals.app.count,0)
      XCTAssertEqual(totals.host.count,10)
      XCTAssertEqual(totals.written,1000) // Ordinary reports select whole deltas by end.
      XCTAssertFalse(totals.containsWholeSample(load))
      XCTAssertNil(totals.ratio)
      try FleetFixtures.isolated {
        let report = MachineReport(name:"fixture",platform:"Linux",sample:Impact(load:load,rows:[],notes:[]))
        XCTAssertEqual(report.writeBytesPerSecond,100)
        XCTAssertEqual(report.diskWriteBytesPerSecond,200)
        XCTAssertEqual(report.childWriteBytesPerSecond,90)
      }
    }
  }

  func testAllSixPollCoveragePatternsAgainstIndependentPerSecondCounts() throws {
    for bits in 0..<64 {
      let polls = (0..<6).map { i in
        point(i,process:bits & (1 << i) != 0,host:bits & (1 << (5-i)) != 0)
      }
      let minute = Load.rollup(polls)
      var process = 0, host = 0, matched = 0
      for width in 1...60 {
        let poll = polls[5-(width-1)/10]
        if poll.written != nil { process += 1 }
        if poll.diskWrite != nil { host += 1 }
        if poll.storage?.matched == poll.seconds { matched += 1 }
        var totals = StorageTotals((now+1-width)..<(now+1))
        XCTAssertTrue(try totals.append(minute))
        XCTAssertEqual(totals.app.count,process)
        XCTAssertEqual(totals.host.count,host)
        XCTAssertEqual(totals.matched.count,matched)
      }
    }
  }

  func testZeroGapLegacyDurationAndInvalidClock() throws {
    var first = point(0,process:true,host:true)
    first.written = 0
    first.direct = 0
    first.children = 0
    first.storage?.matchedProcess = 0
    let next = point(1,process:true,host:true)
    var gap = point(2,process:false,host:false)
    gap.seconds = 40
    gap.t = now
    let mixed = Load.rollup([first,next,gap])
    XCTAssertEqual(mixed.storageRate(\.written),50)
    XCTAssertEqual(mixed.storageRate(\.children),45)
    var legacy = mixed
    legacy.ioTiming = nil
    XCTAssertEqual(legacy.storageRate(\.written),50)
    var tail = StorageTotals((now-14)..<(now+1))
    XCTAssertTrue(try tail.append(legacy))
    XCTAssertEqual(tail.app.count,0)
    XCTAssertEqual(tail.host.count,0)
    for invalid in [0.0,-1,61,.infinity,.nan] {
      legacy.storage?.observed = invalid
      XCTAssertNil(legacy.storageRate(\.written))
      XCTAssertNil(legacy.storageRateBytes(\.written))
    }
    var whole = first
    whole.monitorWrites = nil
    XCTAssertNil(Load.rollup([whole,next]).ioTiming)
  }
}
