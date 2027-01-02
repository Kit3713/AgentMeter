import Foundation
import XCTest
@testable import AgentMeterEngine

/// Change and coverage calculated from absolute synthetic readings. The
/// reporting calendar is deliberately independent of the test machine's.
final class QuotaHoursTests:XCTestCase {
  private let now = 1_800_000_000
  private func clock(_ zone:String) throws -> Calendar {
    var value = Calendar(identifier:.gregorian)
    value.timeZone = try XCTUnwrap(TimeZone(identifier:zone))
    return value
  }
  private func point(_ t:Int,_ used:Double,_ reset:Int) -> Sample {
    Sample(provider:0,minutes:300,used:used,reset:reset,time:t,profileKey:"CX")
  }
  private func pair(_ t:Int,seconds:Int,rise:Double) -> [Sample] {
    [point(t,10,t+12_000),point(t+seconds,10+rise,t+12_000)]
  }
  private func series() throws -> QuotaDays.Series {
    let calendar = try clock("Asia/Kathmandu")
    let today = stamp(calendar.startOfDay(for:dateAt(now)))
    var series = try XCTUnwrap(QuotaDays.Series(minutes:300,through:today+45_000,pace:nil,calendar:calendar))
    let days = series.starts
    var samples = pair(days[80]+8*3600+2700,seconds:1800,rise:6)
    samples += pair(days[81]+9*3600,seconds:900,rise:0)
    samples += pair(days[82]+12*3600,seconds:899,rise:9)
    samples += pair(today+9*3600,seconds:1800,rise:50)
    series.observe(samples,through:try XCTUnwrap(samples.last),calendar:calendar)
    return series
  }

  func testSplitAtLocalHoursWithoutUsingTodayOrMissingTime() throws {
    try FleetFixtures.isolated {
      let data = try series()
      let hours = try XCTUnwrap(data.hours)
      XCTAssertEqual(hours.count,24)
      // A 6-point rise over 08:45–09:15 gives 3 points on each side.
      // The next date's unchanged reading adds 900 seconds to 09:00 only.
      XCTAssertEqual(hours[8],.init(days:1,coveredSeconds:900,points:3))
      XCTAssertEqual(hours[9],.init(days:2,coveredSeconds:1800,points:3))
      XCTAssertEqual(hours[12],.init())
      XCTAssertEqual(hours.reduce(0) { $0+$1.coveredSeconds },2700)
      XCTAssertEqual(data.points[82],9)
      XCTAssertEqual(data.points[83],50)
      let display = try XCTUnwrap(QuotaDays.display(data.wire))
      let forecast = try XCTUnwrap(display["forecast"] as? ObjectMap)
      let rows = try XCTUnwrap(forecast["hours"] as? [ObjectMap])
      XCTAssertEqual(rows[8]["points"] as? Double,12)
      XCTAssertEqual(rows[9]["points"] as? Double,6)
      XCTAssertNil(rows[12]["points"])
      XCTAssertEqual((forecast["metrics"] as? ObjectMap)?["observedDays"] as? Int,2)
    }
  }

  func testOmitGapsResetCorrectionsAndWholeCrossMidnightPairs() throws {
    try FleetFixtures.isolated {
      let calendar = try clock("UTC")
      var result = try XCTUnwrap(QuotaDays.Series(minutes:300,through:now,pace:nil,calendar:calendar))
      let d = result.starts[82]
      var rows = pair(d-600,seconds:1800,rise:10)
      rows += pair(d+3600,seconds:3601,rise:80)
      rows += [point(d+3*3600,20,d+16000),point(d+4*3600,25,d+18000)]
      var correction = pair(d+5*3600,seconds:1800,rise:12)
      correction[1].beginsPaceInterval = true
      rows += correction
      rows += pair(d+7*3600,seconds:900,rise:0)
      result.observe(rows,through:try XCTUnwrap(rows.last),calendar:calendar)
      let hours = try XCTUnwrap(result.hours)
      XCTAssertEqual(hours.filter { $0.points != nil }.count,1)
      XCTAssertEqual(hours[7],.init(days:1,coveredSeconds:900,points:0))
      XCTAssertTrue(result.valid(at:now))
    }
  }

  func testSkippedAndRepeatedHoursUseActualElapsedTime() throws {
    try FleetFixtures.isolated {
      let calendar = try clock("America/New_York")
      for (month,day) in [(3,8),(11,1)] {
        let start = try XCTUnwrap(calendar.date(from:DateComponents(year:2026,month:month,day:day)))
        let end = try XCTUnwrap(calendar.date(byAdding:.day,value:1,to:start))
        var result = try XCTUnwrap(QuotaDays.Series(minutes:300,through:stamp(end)+60,pace:nil,calendar:calendar))
        let t = stamp(start)+3600, reset = t+12000
        let rows = month == 3 ? pair(t+1800,seconds:3600,rise:8) :
          [point(t,10,reset),point(t+3600,14,reset),point(t+7200,18,reset)]
        result.observe(rows,through:try XCTUnwrap(rows.last),calendar:calendar)
        XCTAssertTrue(result.valid(at:result.asOf))
        let hours = try XCTUnwrap(result.hours)
        if month == 3 {
          XCTAssertEqual(hours[1],.init(days:1,coveredSeconds:1800,points:4))
          XCTAssertEqual(hours[2],.init())
          XCTAssertEqual(hours[3],hours[1])
        } else {
          XCTAssertEqual(hours[1],.init(days:1,coveredSeconds:7200,points:8))
        }
      }
    }
  }

  func testBoundedWireRejectsInvalidCellsAndPreservesLegacyAbsence() throws {
    try FleetFixtures.isolated {
      let data = try series()
      var raw = data.wire
      let cells = try XCTUnwrap(raw["hours"] as? [ObjectMap])
      XCTAssertTrue(cells.allSatisfy { Set($0.keys).isSubset(of:["days","coveredSeconds","points"]) })
      XCTAssertLessThan(try JSONSerialization.data(withJSONObject:raw).count,12_288)
      for change in [["days":0],["days":Int.max],["days":true],["days":1.25],
                     ["coveredSeconds":899],["coveredSeconds":3601],["points":-1],["points":Double.infinity],
                     ["points":4],["label":"private-data"],["stamp":now]] as [ObjectMap] {
        var corrupt = cells
        corrupt[8].merge(change) { _,replacement in replacement }
        raw["hours"] = corrupt
        XCTAssertNil(QuotaDays.project(raw,at:data.asOf))
      }
      for invalid in [NSNull(),Array(cells.dropFirst()),cells+[cells[0]],"invalid"] as [Any] {
        raw["hours"] = invalid
        XCTAssertNil(QuotaDays.project(raw,at:data.asOf))
      }
      raw["hours"] = nil
      let old = try XCTUnwrap(QuotaDays.project(raw,at:data.asOf))
      XCTAssertNil(old["hours"])
      XCTAssertNotNil(QuotaDays.display(old))
    }
  }

  func testSingleReadingShowsUnknownHoursOnlyOnSelectedDetail() throws {
    try FleetFixtures.isolated {
      let history = History()
      history.tick(now)
      var meter = history.snapshot().meter
      meter.limits = [point(now,40,now+10_800)]
      try HubRole.write(JSONEncoder().encode(meter),cache)
      let flags = ["--account","CX","--window","5h"]
      let payload = try QuotaCommand.run(flags+["--explain"],now:now)
      let days = try XCTUnwrap(payload["days"] as? ObjectMap)
      XCTAssertEqual(days["historical"] as? Bool,false)
      let forecast = try XCTUnwrap(days["forecast"] as? ObjectMap)
      XCTAssertEqual((forecast["metrics"] as? ObjectMap)?["observedDays"] as? Int,0)
      let hours = try XCTUnwrap(forecast["hours"] as? [ObjectMap])
      XCTAssertEqual(hours.count,24)
      XCTAssertTrue(hours.allSatisfy { $0["points"] == nil })
      XCTAssertEqual((forecast["days"] as? [ObjectMap])?.count,0)
      let row = try XCTUnwrap((payload["windows"] as? [ObjectMap])?.first)
      let raw = try XCTUnwrap(row["pace"] as? ObjectMap)
      let pace = try XCTUnwrap(QuotaPace.checked(raw,window:row,at:now))
      let desktop = try XCTUnwrap(QuotaExplanation.display(for:0,pace:pace,at:now)?["days"] as? ObjectMap)
      XCTAssertNotNil(desktop["forecast"])
      XCTAssertNil(try QuotaCommand.run(flags,now:now)["days"])
      XCTAssertNil(try QuotaCommand.run(["--explain"],now:now)["days"])
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
    }
  }

  func testManagedHoursStayAccountScopedAndRenderOnController() throws {
    try FleetFixtures.isolated {
      let sample = try series()
      let time = sample.asOf
      var supplied = try XCTUnwrap(QuotaDays.display(sample.wire))
      supplied["forecast"] = ["title":"private-reporter-text"]
      let source:ObjectMap = ["account":"private-name","provider":"Codex","minutes":300,"state":"not reported"]
      let input:ObjectMap = ["asOf":time,"windows":[source],"days":supplied]
      func project(_ query:FleetToolQuery) throws -> ObjectMap {
        let output = try FleetProjection(query:query,key:[UInt8](repeating:23,count:32),includeQuotaPace:true,
                                         inspectionAt:time).project(input)
        let bytes = try JSONSerialization.data(withJSONObject:output)
        XCTAssertFalse(String(decoding:bytes,as:UTF8.self).contains("private-"))
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? ObjectMap)
        return try FleetToolReports.checked(query,parsed,at:time)
      }
      let summary = try project(FleetToolQuery(name:.quotas))
      XCTAssertNil(summary["days"])
      let account = try XCTUnwrap((summary["windows"] as? [ObjectMap])?.first?["account"] as? String)
      let base = ["inspect","station","quotas","--by","5h","--explain"]
      let multi = try FleetToolQuery(FleetControlCommand.Options(base),now:time)
      XCTAssertNil(try project(multi)["days"])
      let query = try FleetToolQuery(FleetControlCommand.Options(base+["--account",account]),now:time)
      var managed = try project(query)
      var corrupted = managed
      var raw = try XCTUnwrap(managed["days"] as? ObjectMap)
      XCTAssertNil(raw["forecast"])
      XCTAssertEqual((raw["hours"] as? [ObjectMap])?.count,24)
      raw["hours"] = [["days":1,"coveredSeconds":3600,"points":9000]]
      corrupted["days"] = raw
      XCTAssertThrowsError(try FleetToolReports.checked(query,corrupted,at:time))
      var changed = managed
      var windows = try XCTUnwrap(changed["windows"] as? [ObjectMap])
      windows[0]["superseded"] = true
      changed["windows"] = windows
      FleetQuotaPace.presentDays(&changed,query:query,at:time,stale:false,freshUntil:time+151)
      XCTAssertNil(changed["days"])
      FleetQuotaPace.presentDays(&managed,query:query,at:time,stale:true,freshUntil:time+151)
      let history = try XCTUnwrap(managed["days"] as? ObjectMap)
      XCTAssertEqual(history["historical"] as? Bool,true)
      XCTAssertNil(history["validUntil"])
      let forecast = try XCTUnwrap(history["forecast"] as? ObjectMap)
      XCTAssertEqual((forecast["hours"] as? [ObjectMap])?[8]["points"] as? Double,12)
      XCTAssertEqual((forecast["hours"] as? [ObjectMap])?[9]["points"] as? Double,6)
    }
  }

  func testSelectedHourNegotiationForOlderControllersReportersAndRevocation() throws {
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      typealias Options = FleetControlCommand.Options
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      try EngineContext.$active.withValue(reporter) {
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights",
                                         "--hours","1","--apply"],now:now)
        let prior = midnight(now,-2)+9*3600
        let rows = pair(prior,seconds:1800,rise:3) + pair(now-1800,seconds:1800,rise:12)
        let archive = try Archive(write:true)
        try archive.save([],changes:[:],samples:[],quotas:rows)
        try archive.saveCoverage(IndexResult(now:now),changed:true)
      }
      let base = ["inspect","studio","quotas","--latest","--expected-id",target,"--by","5h"]
      let live = ["--source","live"]
      let summary = try FleetTools.inspect(Options(base+live),now:now) { channel,packet in
        XCTAssertNil(packet.quotaHours)
        var unsupported = packet
        unsupported.quotaHours = true
        XCTAssertFalse(unsupported.valid)
        return try send(channel,packet)
      }
      let account = try XCTUnwrap((summary["windows"] as? [ObjectMap])?.first?["account"] as? String)
      let selected = base+["--account",account,"--explain"]
      let legacy = try FleetTools.inspect(Options(selected+live),now:now+1) { channel,packet in
        XCTAssertEqual(packet.quotaHours,true)
        var oldPacket = packet
        oldPacket.quotaHours = nil
        let response = try send(channel,oldPacket)
        let page = try XCTUnwrap(response.inspection)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with:page.data) as? ObjectMap)
        let detail = try XCTUnwrap(object["days"] as? ObjectMap)
        XCTAssertNil(page.quotaHours)
        XCTAssertNil(detail["hours"])
        XCTAssertNil(detail["forecast"])
        XCTAssertTrue(response.matches(packet,now:now+1))
        return response
      }
      XCTAssertNotNil((legacy["days"] as? ObjectMap)?["dates"])
      XCTAssertNil((legacy["days"] as? ObjectMap)?["hours"])
      let current = try FleetTools.inspect(Options(selected+live),now:now+2) { channel,packet in
        var bad = packet
        bad.quotaHours = false
        XCTAssertFalse(bad.valid)
        let response = try send(channel,packet)
        let page = try XCTUnwrap(response.inspection)
        XCTAssertEqual(page.quotaHours,true)
        var previous = packet
        previous.quotaHours = nil
        XCTAssertFalse(response.matches(previous,now:now+2))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with:page.data) as? ObjectMap)
        let detail = try XCTUnwrap(object["days"] as? ObjectMap)
        XCTAssertEqual((detail["hours"] as? [ObjectMap])?.count,24)
        XCTAssertNil(detail["forecast"])
        return response
      }
      let day = try XCTUnwrap(current["days"] as? ObjectMap)
      XCTAssertEqual(day["validUntil"] as? Int,now+153)
      let forecast = try XCTUnwrap(day["forecast"] as? ObjectMap)
      let hours = try XCTUnwrap(forecast["hours"] as? [ObjectMap])
      XCTAssertEqual(hours.compactMap { $0["points"] as? Double },[6])
      let usage = (current["display"] as? ObjectMap)?["usage"] as? ObjectMap
      XCTAssertNotNil((usage?["days"] as? ObjectMap)?["forecast"])
      let noContact:FleetExchange.Transport = { _,_ in XCTFail(); throw FleetTools.invalid }
      let saved = try FleetTools.inspect(Options(selected),now:now+153,transport:noContact)
      XCTAssertEqual((saved["days"] as? ObjectMap)?["historical"] as? Bool,true)
      XCTAssertNil((saved["days"] as? ObjectMap)?["validUntil"])
      let binding = try FleetTools.Binding("studio",expected:target)
      try FleetToolCache.withdraw(binding,permission:.insights,now:now+154)
      XCTAssertThrowsError(try FleetTools.inspect(Options(selected),now:now+155,transport:noContact))
    }
  }
}
