import Foundation
import XCTest
import AgentMeterCore
@testable import AgentMeterEngine

/// Synthetic lifetime counters only. No device query or collector is started.
final class StorageDeviceEvidenceTests: XCTestCase {
  typealias Reading = StorageDeviceReading
  let now = 1_800_000_000
  let day = 86_400

  private func sample(_ offset:Int, _ units:Int?, source:Reading.Source = .apple) -> Reading {
    var row = Reading(source:source,transport:.nvme,sampledAt:now-offset)
    row.localTag = Data(repeating:8,count:32)
    row.unitsWritten = units.flatMap { StorageCounter(String($0)) }
    row.criticalWarning = 0
    return row
  }

  private func snapshot(_ newest:Reading, _ prior:[Reading], after:Int = 0) -> ObjectMap {
    let log = StorageDeviceHistory(sampledAt:newest.sampledAt,current:[newest],earlier:prior)
    XCTAssertTrue(log.valid)
    return log.snapshot(newest,now:now+after)
  }

  private func wear(_ offset:Int, _ used:Int?, source:Reading.Source = .apple) -> Reading {
    var row = sample(offset,nil,source:source)
    row.percentUsed = used
    return row
  }

  func testEnduranceComparesRetainedReadingsIndependentlyOfTheWriteRate() throws {
    for source:Reading.Source in [.apple,.windows,.linuxNVMe,.imported] {
      let latest = wear(0,10,source:source)
      let baseline = snapshot(latest,[])
      XCTAssertNil(baseline["enduranceWindow"])
      let firstText = StorageDevices.text(["devices":[baseline]])
      XCTAssertTrue(firstText.contains("Endurance used 10% (lifetime estimate)"))
      XCTAssertTrue(firstText.contains("Endurance change unknown"))
      let earlier = [wear(day,9,source:source),wear(60*day,7,source:source)]
      for age in [0,latest.lifetime+1] {
        let row = snapshot(latest,earlier,after:age)
        let window = try XCTUnwrap(row["enduranceWindow"] as? [String:Int])
        XCTAssertEqual(window,["from":now-60*day,"until":now,"samples":3,
                               "firstPercentUsed":7,"lastPercentUsed":10,"changePoints":3])
        XCTAssertEqual((row["change"] as? ObjectMap)?["percentUsedPoints"] as? Int,1)
        XCTAssertNil(row["writeTrend"])
        XCTAssertTrue(StorageDevices.text(["devices":[row]]).contains("+3 percentage points over 3 checks"))
      }
      XCTAssertNil(snapshot(latest,earlier,after:-1)["enduranceWindow"])
    }
    // The reported integer can be unchanged even if underlying wear moved.
    for used in [0,10,100,254] {
      let unchanged = snapshot(wear(0,used),[wear(1,used)])
      let window = try XCTUnwrap(unchanged["enduranceWindow"] as? [String:Int])
      XCTAssertEqual(window["firstPercentUsed"],used)
      XCTAssertEqual(window["changePoints"],0)
      XCTAssertTrue(StorageDevices.text(["devices":[unchanged]]).contains("0 percentage points reported"))
    }
  }

  func testEnduranceNeverCrossesMissingWearResetsOrAmbiguousIdentity() throws {
    let latest = wear(0,10)
    for prior in [[wear(30,nil),wear(60,5)],[wear(30,11)],[wear(30,255)],
                  [wear(30,8),wear(30,8)],[wear(30,8,source:.windows)]] {
      XCTAssertNil(snapshot(latest,prior)["enduranceWindow"])
    }
    var anonymous = latest
    anonymous.localTag = nil
    XCTAssertNil(snapshot(anonymous,[wear(30,9)])["enduranceWindow"])
    XCTAssertNil(snapshot(wear(0,nil),[wear(30,9)])["enduranceWindow"])
    XCTAssertNil(snapshot(wear(0,255),[wear(30,254)])["enduranceWindow"])
    let duplicate = StorageDeviceHistory(sampledAt:now,current:[latest,latest],earlier:[wear(30,8)])
    XCTAssertNil(duplicate.snapshot(latest,now:now)["enduranceWindow"])
    var replacement = StorageDeviceHistory(sampledAt:now,current:[latest])
    replacement.include(StorageDeviceHistory(sampledAt:now,current:[wear(0,12)],earlier:[wear(day,7)]))
    XCTAssertNil(replacement.snapshot(latest,now:now)["enduranceWindow"])
    let partial = snapshot(latest,[wear(30,9),wear(60,nil),wear(90,1)])
    XCTAssertEqual((partial["enduranceWindow"] as? [String:Int])?["firstPercentUsed"],9)
    var reset = wear(60,8)
    reset.powerCycles = StorageCounter("50")
    var active = latest
    active.powerCycles = StorageCounter("4")
    XCTAssertNil(snapshot(active,[reset])["enduranceWindow"])
    var ata = Reading(source:.imported,transport:.ata,sampledAt:now,percentUsed:10)
    var old = Reading(source:.imported,transport:.ata,sampledAt:now-30,percentUsed:1)
    ata.localTag = latest.localTag
    old.localTag = latest.localTag
    XCTAssertNil(snapshot(ata,[old])["enduranceWindow"])
  }

  func testFleetKeepsEnduranceBaselineBeyondTheVisibleHistoryAndChecksTheArithmetic() throws {
    let query = try FleetToolQuery(FleetControlCommand.Options(["inspect","studio","storage","health"]),now:now)
    let projection = FleetProjection(query:query,key:[UInt8](repeating:5,count:32))
    for count in [1,32,33,64,128] {
      let readings = (1...count).map { wear($0*day,9 - $0/16) }
      let local = snapshot(wear(0,10),readings,after:901)
      let projected = try projection.project(["devices":[local]])
      let data = try JSONSerialization.data(withJSONObject:projected)
      let copy = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? ObjectMap)
      let checked = try FleetToolReports.checked(query,copy,at:now)
      var managed = try XCTUnwrap((checked["devices"] as? [ObjectMap])?.first)
      XCTAssertEqual(managed["state"] as? String,"stale")
      XCTAssertEqual((managed["history"] as? [ObjectMap])?.count,min(32,count))
      var window = try XCTUnwrap(managed["enduranceWindow"] as? [String:Int])
      XCTAssertEqual(window,local["enduranceWindow"] as? [String:Int])
      XCTAssertEqual(window["from"],now-count*day)
      XCTAssertEqual(window["samples"],count+1)
      window["changePoints"] = 50
      managed["enduranceWindow"] = window
      var forged = copy
      forged["devices"] = [managed]
      XCTAssertThrowsError(try FleetToolReports.checked(query,forged,at:now))
    }
  }

  func testRoundingBoundsIncludeBothEndpointsWithoutCountingMissingData() throws {
    let one = sample(0,1).json(now:now)
    XCTAssertEqual(one["hostBytesWrittenLower"] as? Int,512)
    XCTAssertEqual(one["hostBytesWrittenUpper"] as? Int,512_000)
    for change in [0,1,10,100,1_000,10_000,123_456] {
      let delta = sample(0,80+change).change(from:sample(10,80),now:now)
      let bytes = change * 512_000
      XCTAssertEqual(delta["hostBytesWritten"] as? Int,bytes)
      XCTAssertEqual(delta["hostBytesWrittenLower"] as? Int,max(0,bytes - 511_488))
      XCTAssertEqual(delta["hostBytesWrittenUpper"] as? Int,bytes + 511_488)
      XCTAssertEqual(delta["hostBytesWrittenUpperExact"] as? String,String(bytes + 511_488))
    }
    for second in [sample(0,79),sample(0,nil),sample(10,80)] {
      let delta = second.change(from:sample(10,80),now:now)
      XCTAssertNil(delta["hostBytesWrittenLower"])
      XCTAssertNil(delta["hostBytesWrittenUpperExact"])
    }
    let maximum = StorageCounter(AMStorageCount(low:.max,high:.max))
    XCTAssertEqual(StorageCounter(dataUnitBytes:maximum.bytes),maximum)
    let bounds = maximum.writeBounds(interval:false)
    XCTAssertTrue(bounds["hostBytesWrittenLower"] is NSNull)
    XCTAssertEqual(bounds["hostBytesWrittenLowerExact"] as? String,
                   "174224571863520493293247799005065324264448512")
    XCTAssertEqual(bounds["hostBytesWrittenUpperExact"] as? String,maximum.bytes)
    for invalid in ["","1","00","-512000","512000.0","512001",String(repeating:"9",count:46)] {
      XCTAssertNil(StorageCounter(dataUnitBytes:invalid))
    }
  }

  func testRoundingBoundsEncloseAllPossibleUnderlyingSectorPairs() throws {
    // Reconstruct actual cumulative sectors from every possible position
    // within both thousand-sector units, independent of the bound formula.
    for change in [0,1,100] {
      let delta = sample(0,80+change).change(from:sample(10,80),now:now)
      let low = try XCTUnwrap(delta["hostBytesWrittenLower"] as? Int)
      let high = try XCTUnwrap(delta["hostBytesWrittenUpper"] as? Int)
      var minimum = Int.max, maximum = 0
      for before in 79_001...80_000 {
        for offset in 1...1_000 {
          let after = (79+change)*1_000 + offset
          guard after >= before else { continue }
          let actual = (after-before)*512
          minimum = min(minimum,actual)
          maximum = max(maximum,actual)
        }
      }
      XCTAssertEqual(low,minimum)
      XCTAssertEqual(high,maximum)
    }
  }

  func testManagedTrendVerifiesHistoryAcrossChartLimitAndLargeCounters() throws {
    let query = try FleetToolQuery(FleetControlCommand.Options(["inspect","studio","storage","health"]),now:now)
    let projection = FleetProjection(query:query,key:[UInt8](repeating:8,count:32))
    for count in [2,31,32,33,128] {
      let step = min(day/2,30*day/count)
      let older = (1...count).map { sample($0*step,20_000-$0*100) }
      let row = snapshot(sample(0,20_000),older)
      let payload = try projection.project(["devices":[row]])
      let checked = try FleetToolReports.checked(query,payload,at:now)
      var managed = try XCTUnwrap((checked["devices"] as? [ObjectMap])?.first)
      let trend = try XCTUnwrap(managed["writeTrend"] as? ObjectMap)
      XCTAssertEqual(trend["samples"] as? Int,count+1)
      var history = try XCTUnwrap(managed["history"] as? [ObjectMap])
      XCTAssertEqual(history.count,min(32,count))
      history[0]["hostBytesWritten"] = 512_000 // lower than the purported earlier baseline
      managed["history"] = history
      var broken = payload
      broken["devices"] = [managed]
      XCTAssertThrowsError(try FleetToolReports.checked(query,broken,at:now))
    }
    let base = Int.max / 512_000 + 1
    let row = snapshot(sample(0,base+200),[sample(day/2,base+100),sample(day,base)])
    let payload = try projection.project(["devices":[row]])
    let checked = try FleetToolReports.checked(query,payload,at:now)
    let large = try XCTUnwrap((checked["devices"] as? [ObjectMap])?.first)
    XCTAssertTrue(large["hostBytesWritten"] is NSNull)
    XCTAssertEqual((large["writeTrend"] as? ObjectMap)?["hostBytesWritten"] as? Int,102_400_000)
  }

  func testCommandsPowerCyclesAndWearCanBreakContinuity() throws {
    let before = sample(day,100)
    var middle = sample(day/2,150)
    var latest = sample(0,220)
    middle.hostWriteCommands = StorageCounter("111")
    latest.hostWriteCommands = StorageCounter("110")
    let reset = snapshot(latest,[middle,before])
    XCTAssertEqual((reset["change"] as? ObjectMap)?["state"] as? String,"counter-reset")
    XCTAssertNil(reset["writeTrend"])
    latest.hostWriteCommands = StorageCounter("112")
    latest.powerCycles = StorageCounter("3")
    middle.powerCycles = StorageCounter("4")
    XCTAssertEqual(latest.change(from:middle,now:now)["state"] as? String,"counter-reset")
    middle.powerCycles = StorageCounter("2")
    let change = latest.change(from:middle,now:now)
    XCTAssertEqual(change["powerCycles"] as? Int,1)
    XCTAssertEqual(change["hostWriteCommands"] as? Int,1)
    // Older cache entries omit power cycles. A second gap must not hide a
    // drop between the nearest two readings where the counter is present.
    var earlier = before
    earlier.powerCycles = StorageCounter("5")
    middle.powerCycles = nil
    let uncertain = snapshot(latest,[middle,earlier])
    XCTAssertNil(uncertain["writeTrend"])
    XCTAssertEqual((uncertain["history"] as? [ObjectMap])?.count,1)
    XCTAssertTrue((uncertain["change"] as? ObjectMap)?["powerCycles"] is NSNull)
    middle.percentUsed = 255
    latest.percentUsed = 255
    XCTAssertNil(latest.change(from:middle,now:now)["percentUsedPoints"])
  }

  func testSameSecondReplacementCannotEraseEvidenceOfDeviceReset() {
    for source:Reading.Source in [.apple,.windows,.linuxNVMe,.imported] {
      var old = sample(day,100,source:source)
      old.powerCycles = StorageCounter("4")
      var first = sample(0,300,source:source)
      first.powerCycles = StorageCounter("3")
      let previous = StorageDeviceHistory(sampledAt:now,current:[first],earlier:[old])
      // Losing a field and overtaking an old counter are distinct ways
      // the first check could disappear from a one-row-per-second log.
      for cycles in [nil,"5"] as [String?] {
        var newest = sample(0,310,source:source)
        newest.powerCycles = cycles.flatMap { StorageCounter($0) }
        var log = StorageDeviceHistory(sampledAt:now,current:[newest])
        log.include(previous)
        let change = log.snapshot(newest,now:now)["change"] as? ObjectMap
        XCTAssertEqual(change?["state"] as? String,"baseline")
        XCTAssertNil(change?["hostBytesWritten"])
        XCTAssertTrue(log.earlier.isEmpty)
      }
      // A monotone complete replacement remains comparable.
      first.powerCycles = StorageCounter("5")
      var newest = first
      newest.unitsWritten = StorageCounter("310")
      var log = StorageDeviceHistory(sampledAt:now,current:[newest])
      log.include(StorageDeviceHistory(sampledAt:now,current:[first],earlier:[old]))
      let change = log.snapshot(newest,now:now)["change"] as? ObjectMap
      XCTAssertEqual(change?["hostBytesWritten"] as? Int,210*512_000)
    }
  }

  func testTrendUsesElapsedTimeAndNeverForecastsAfterAStaleSample() throws {
    for source:Reading.Source in [.apple,.windows,.linuxNVMe,.imported] {
      let latest = sample(0,500,source:source)
      let prior = [sample(2*day,100,source:source),sample(60,499,source:source)]
      let report = snapshot(latest,prior)
      let trend = try XCTUnwrap(report["writeTrend"] as? ObjectMap)
      XCTAssertEqual(trend["state"] as? String,"measured")
      XCTAssertEqual(trend["from"] as? Int,now-2*day)
      XCTAssertEqual(trend["until"] as? Int,now)
      XCTAssertEqual(trend["samples"] as? Int,3)
      XCTAssertEqual(trend["averageHostWriteBytesPerDay"] as? Int,200 * 512_000)
      let historical = snapshot(latest,prior,after:latest.lifetime+1)
      let expired = try XCTUnwrap(historical["writeTrend"] as? ObjectMap)
      XCTAssertEqual(expired["state"] as? String,"historical")
      XCTAssertEqual(expired["until"] as? Int,now)
      XCTAssertEqual(expired["averageHostWriteBytesPerDay"] as? Int,200 * 512_000)
      XCTAssertNil(snapshot(latest,prior,after:-1)["writeTrend"])
    }
    let latest = sample(0,500)
    for prior in [[sample(day,100)], [sample(day-1,100),sample(60,200)],
                  [sample(day,401),sample(60,402)], [sample(day,100),sample(60,nil)],
                  [sample(30*day+1,100),sample(60,200)], [sample(day,100),sample(60,99)]] {
      XCTAssertNil(snapshot(latest,prior)["writeTrend"])
    }
    let threshold = snapshot(latest,[sample(day,400),sample(60,401)])
    XCTAssertEqual((threshold["writeTrend"] as? ObjectMap)?["averageHostWriteBytesPerDay"] as? Int,51_200_000)
    let large = Int.max / 512_000 * 512_000
    let result = StorageDeviceHistory.writeTrend(from:now-day,until:now,samples:3,bytes:large,fresh:true)
    XCTAssertEqual(result?["averageHostWriteBytesPerDay"] as? Int,large)
  }

  func testFirstDayScheduleKeepsTheActualIntervalBeforeTheDailyAverage() throws {
    for interval in [day/4,day] {
      var log:StorageDeviceHistory?
      let firstDaily = interval == day ? 2 : 4
      for i in 0...firstDaily {
        let at = now - (firstDaily-i) * interval
        let current = sample(now-at,100+i*100)
        var next = StorageDeviceHistory(sampledAt:at,current:[current])
        next.include(log)
        let row = next.snapshot(current,now:at)
        let change = try XCTUnwrap(row["change"] as? ObjectMap)
        if i == 0 {
          XCTAssertEqual(change["state"] as? String,"baseline")
        } else {
          XCTAssertEqual(change["hostBytesWritten"] as? Int,51_200_000)
          XCTAssertEqual(change["seconds"] as? Int,interval)
        }
        if i < firstDaily {
          XCTAssertNil(row["writeTrend"])
        } else {
          let trend = try XCTUnwrap(row["writeTrend"] as? ObjectMap)
          XCTAssertEqual(trend["seconds"] as? Int,interval * firstDaily)
          XCTAssertEqual(trend["samples"] as? Int,firstDaily+1)
          XCTAssertEqual(trend["averageHostWriteBytesPerDay"] as? Int,51_200_000 * (day / interval))
        }
        log = next
      }
    }
  }

  func testImportedSMARTChecksCommandUnitsAndDuplicateCycleFields() throws {
    func parse(cycles:Int) throws -> Reading {
      let report:ObjectMap = [
        "json_format_version":[1,0],"smartctl":["version":[7,4],"exit_status":0] as ObjectMap,
        "device":["protocol":"NVMe"],"local_time":["time_t":now],"power_cycle_count":cycles,
        "nvme_smart_health_information_log":["power_cycles":13,"host_writes":51,"data_units_written":0]
      ]
      return try StorageDeviceImport.parse(JSONSerialization.data(withJSONObject:report),now:now)
    }
    let sample = try parse(cycles:13)
    XCTAssertEqual(sample.powerCycles?.text,"13")
    XCTAssertEqual(sample.hostWriteCommands?.text,"51")
    XCTAssertNil(sample.unitsWritten)
    XCTAssertThrowsError(try parse(cycles:14))
  }

  func testManagedHealthRetainsBoundedEvidenceAndRejectsForgedExplanations() throws {
    let query = try FleetToolQuery(FleetControlCommand.Options(["inspect","studio","storage","health"]),now:now)
    let projection = FleetProjection(query:query,key:[UInt8](repeating:5,count:32))
    var latest = sample(0,501)
    latest.availableSparePct = 4
    latest.spareThresholdPct = 10
    latest.criticalWarning = 0b1010_1011
    latest.powerCycles = StorageCounter("11")
    latest.hostWriteCommands = StorageCounter("20000")
    let row = snapshot(latest,[sample(10,501),sample(day,150)])
    let summary = StorageDevices.text(["devices":[row]])
    XCTAssertTrue(summary.contains("0 to 511488 B"))
    XCTAssertTrue(summary.contains("No change in rounded host write counter"))
    XCTAssertTrue(summary.contains("Observed average"))
    XCTAssertTrue(summary.contains("Media is read-only"))
    let raw = try projection.project(["devices":[row]])
    func received(_ object:ObjectMap) throws -> ObjectMap {
      let bytes = try JSONSerialization.data(withJSONObject:object)
      let copy = try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? ObjectMap)
      let checked = try FleetToolReports.checked(query,copy,at:now)
      return try XCTUnwrap((checked["devices"] as? [ObjectMap])?.first)
    }
    let managed = try received(raw)
    XCTAssertEqual(managed["spareMarginPoints"] as? Int,-6)
    XCTAssertEqual(managed["criticalWarningReasons"] as? [String],row["criticalWarningReasons"] as? [String])
    XCTAssertEqual((managed["criticalWarningReasons"] as? [String])?.count,5)
    XCTAssertEqual(managed["hostWriteCommands"] as? Int,20_000)
    XCTAssertEqual(managed["powerCycles"] as? Int,11)
    XCTAssertEqual((managed["change"] as? ObjectMap)?["hostBytesWrittenUpper"] as? Int,511_488)
    XCTAssertEqual((managed["writeTrend"] as? ObjectMap)?["averageHostWriteBytesPerDay"] as? Int,351*512_000)
    var altered = managed
    // The supplied average and difference agree with one another. The
    // cumulative readings still prove that 351 units, not 350, were added.
    altered["writeTrend"] = StorageDeviceHistory.writeTrend(from:now-day,until:now,samples:3,
                                                            bytes:350*512_000,fresh:true)
    var payload = raw
    payload["devices"] = [altered]
    XCTAssertThrowsError(try received(payload))
    for (key,forgery) in ["spareMarginPoints":85,"criticalWarningReasons":["private note"],
                          "writeTrend":["seconds":1],"hostBytesWrittenLower":0] as ObjectMap {
      var changed = managed
      changed[key] = forgery
      var body = raw
      body["devices"] = [changed]
      XCTAssertThrowsError(try received(body),key)
    }
    let old:ObjectMap = ["state":"fresh","source":Reading.Source.apple.rawValue,"criticalWarning":1,
                         "hostBytesWritten":512_000,"hostBytesWrittenExact":"512000"]
    let legacy = try received(projection.project(["devices":[old]]))
    XCTAssertNil(legacy["criticalWarningReasons"])
    XCTAssertNil(legacy["writeTrend"])
    XCTAssertNil(legacy["hostBytesWrittenLower"])
  }
}
