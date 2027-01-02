import Foundation
import XCTest
@testable import AgentMeterEngine

/// Synthetic dates only. Use the platform's published time-zone rules,
/// never a real profile, live activity or a machine's clock.
final class ActivityClockTests:XCTestCase {
  func testReportingClockUsesActualOffsetAndSupportsICUAliases() throws {
    let epoch = dateAt(1_767_225_600)
    if let alias = TimeZone(identifier:"America/Godthab"),let modern = TimeZone(identifier:"America/Nuuk") {
      let old = ReportClock(zone:alias,format:"yyyy-MM-dd HH:mm",offset:true)
      let current = ReportClock(zone:modern,format:"yyyy-MM-dd HH:mm",offset:true)
      XCTAssertEqual(old.string(from:epoch),current.string(from:epoch))
    }
    let kathmandu = ReportClock(zone:try XCTUnwrap(TimeZone(identifier:"Asia/Kathmandu")),
      format:"yyyy-MM-dd HH:mm",offset:true)
    XCTAssertEqual(kathmandu.string(from:epoch),"2026-01-01 05:45 +0545")
    let clock = ReportClock(zone:try XCTUnwrap(TimeZone(identifier:"America/New_York")),
      format:"yyyy-MM-dd HH:mm",offset:true)
    XCTAssertEqual(clock.string(from:dateAt(1_730_611_800)),"2024-11-03 01:30 -0400")
    XCTAssertEqual(clock.string(from:dateAt(1_730_615_400)),"2024-11-03 01:30 -0500")
  }

  func testEveryInstalledTransitionKeepsAnExactDrillRange() throws {
    let begin = dateAt(1_577_836_800), end = dateAt(1_924_992_000)
    var checks = 0
    for id in TimeZone.knownTimeZoneIdentifiers {
      guard let zone = TimeZone(identifier:id) else { continue }
      let query = try AnalyticsQuery(["--timezone",id,"--by","day","--since","all"],now:stamp(end))
      var calendar = Calendar(identifier:.gregorian)
      calendar.timeZone = zone
      var date = begin
      while let transition = zone.nextDaylightSavingTimeTransition(after:date), transition > date, transition < end {
        date = transition
        let t = stamp(transition)
        var clock = AnalyticsClock(query,period:(t-86_400)..<(t+172_800))
        var labels = [Int:String]()
        for offset in [-3_600,-1_800,-1,0,1,1_800,3_600,7_200,43_200,86_400] {
          let time = t+offset
          let slot = clock.slot(time)
          let key = clock.key(slot,group:"day")
          guard let ordinal = key.order, slot.interval.contains(time),
                calendar.component(.hour,from:dateAt(slot.interval.lowerBound)) == slot.hour,
                calendar.component(.hour,from:dateAt(slot.interval.upperBound-1)) == slot.hour,
                key.interval?.contains(time) == true,
                clock.matching(ordinal,group:"day")?.interval == key.interval,
                labels[ordinal] == nil || labels[ordinal] == key.label else {
            return XCTFail("Inconsistent calendar grouping in \(id) at \(time) around \(t)")
          }
          labels[ordinal] = key.label
          checks += 1
        }
      }
    }
    XCTAssertGreaterThan(checks,0)
  }

  func testSkippedDateDoesNotInventAMatchingPeriod() throws {
    let query = try AnalyticsQuery(["--timezone","Pacific/Apia","--by","day",
      "--since","2011-12-29","--until","2012-01-01"],now:1_577_836_800)
    let clock = AnalyticsClock(query,period:query.period)
    XCTAssertEqual(query.period.count,2*86_400)
    XCTAssertEqual(clock.matching(0,group:"day")?.label,"2011-12-29")
    XCTAssertNil(clock.matching(1,group:"day"))
    XCTAssertEqual(clock.matching(2,group:"day")?.label,"2011-12-31")
  }

  func testSelectingAnotherMachineKeepsTheSameWindowWithinEachTool() throws {
    let now = try XCTUnwrap(parseTime("2026-03-08T16:00:00Z"))
    let zone = "America/New_York"
    let flags = ["--since","7d","--timezone",zone,"--by","day"]
    let local = try AnalyticsQuery(flags,now:now)
    // Monday midnight to Sunday noon, minus one skipped spring hour.
    XCTAssertEqual(local.period.count,155*3_600+1)
    for target in ["first","second"] {
      let synced = try AnalyticsQuery(flags+["--fleet","--machine",target],now:now)
      XCTAssertEqual(synced.period,local.period)
      XCTAssertEqual(synced.zone,local.zone)
    }
    // A managed inspection uses elapsed durations. Pin both Unix boundaries
    // to repeat a calendar selection, even at a later collection time.
    var inspection = FleetToolQuery(name:.analytics)
    inspection.since = "7d"
    inspection.selections = ["--timezone":zone]
    let rolling = try XCTUnwrap(inspection.interval(at:now))
    XCTAssertEqual(rolling.count,168*3_600)
    XCTAssertEqual(rolling,try StorageRange(["--since","7d"],now:now).period)
    inspection.until = local.period.upperBound
    XCTAssertEqual(inspection.interval(at:now+120),rolling)
    inspection.since = String(local.period.lowerBound)
    XCTAssertTrue(inspection.valid(at:now+120))
    XCTAssertEqual(inspection.interval(at:now+120),local.period)
  }
}
