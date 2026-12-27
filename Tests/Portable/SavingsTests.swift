import Foundation
import XCTest
@testable import AgentMeterEngine

final class SavingsTests: XCTestCase {
  private let now = 1_797_811_200

  private func profile() throws -> EngineContext {
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root.appendingPathComponent("local"), withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    return try EngineContext(desktop: ["home":root.path, "storage":root.appendingPathComponent("data").path,
                                       "accounts":[] as [ObjectMap], "local":root.appendingPathComponent("local").path])
  }

  private func timestamp(_ value: String) throws -> Int {
    try stamp(XCTUnwrap(ISO8601DateFormatter().date(from: value)))
  }

  func testCalendarAndRollingPeriodsAcrossDSTAndMonthBoundary() throws {
    let tz = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
    let context = try profile()
    try EngineContext.$active.withValue(context) {
      let url = home.appendingPathComponent("ranges.sqlite")
      let october = ["2026-10-25T23:59:59-04:00","2026-10-26T00:00:00-04:00","2026-10-31T23:59:59-04:00"]
      let november = ["2026-11-01T00:00:00-04:00","2026-11-01T01:30:00-04:00","2026-11-01T01:30:00-05:00",
                      "2026-11-01T23:30:00-05:00","2026-11-01T23:30:01-05:00"]
      let times = try (october + november).map(timestamp)
      let facts = times.enumerated().map { i, at in
        (String(i), Fact(time: at, source: 5, model:"local", session:"LOCAL-demo", counts: Counts(fresh: 1)))
      }
      let db = try Archive(write: true, url: url)
      try db.save(facts + facts, changes: [:], samples: [])
      let afterFallBack = try Savings.views(db, times[6], timeZone: tz)
      XCTAssertEqual(afterFallBack.rolling.periods.map(\.records), [4,6,7])
      XCTAssertEqual(afterFallBack.calendar.periods.map(\.records), [4,6,4,7])
      XCTAssertEqual(afterFallBack.calendar.first, times[0])
      let monday = try timestamp("2026-11-02T00:00:00-05:00")
      let next = try Savings.views(db, monday, timeZone: tz)
      XCTAssertEqual(next.rolling.periods.map(\.records), [0,6,8])
      XCTAssertEqual(next.calendar.periods.map(\.records), [0,0,5,8])
      XCTAssertEqual(next.calendar.widget["totals"] as? [Int], [0,0,5,8])
      XCTAssertEqual(next.calendar.widget["periods"] as? [String], ["Today", "Week", "Month", "All"])
    }
  }

  func testLocalCommandColdStartAppendPartialAndCachedReplay() throws {
    let context = try profile()
    let file = context.home.appendingPathComponent("local/usage.jsonl")
    try EngineContext.$active.withValue(context) {
      func call(_ flags: [String]) throws -> ObjectMap {
        try EngineRouter.query(["savings"] + flags, now: now)
      }
      func first(_ result: ObjectMap) throws -> ObjectMap {
        try XCTUnwrap((result["periods"] as? [ObjectMap])?.first)
      }
      func record(_ id: String, cached: Int) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["id":id, "model":"local", "input":90000, "cached":cached,
                                                   "output":1000, "created":now, "prompt":"omitted"])
      }
      let left = try record("one", cached: 10000), right = try record("two", cached: 10001)
      let newline = Data([10])
      var bytes = left + newline + left + newline + right.prefix(12)
      try bytes.write(to: file)
      XCTAssertThrowsError(try call(["--cached"])) { XCTAssertEqual(($0 as? EngineFailure)?.code, 2) }
      XCTAssertFalse(fm.fileExists(atPath: Archive.file.path))
      let cold = try call([])
      XCTAssertEqual(try first(cold)["records"] as? Int, 1)
      XCTAssertEqual(cold["partial"] as? Bool, true)
      bytes.append(right.dropFirst(12))
      bytes.append(newline)
      try bytes.write(to: file)
      XCTAssertEqual(try first(call(["--cached"]))["records"] as? Int, 1)
      let updated = try call(["--scan","--json"])
      let calendar = try call(["--cached","--calendar","--json"])
      let columns = try XCTUnwrap(calendar["periods"] as? [ObjectMap])
      XCTAssertEqual(columns.compactMap { $0["period"] as? String }, ["Today","Week","Month","All"])
      XCTAssertEqual(columns.last?["total"] as? Int, 202001)
      let period = try first(updated)
      XCTAssertEqual(period["total"] as? Int, 202001)
      XCTAssertEqual(period["longPrompts"] as? Int, 1)
      XCTAssertEqual(updated["partial"] as? Bool, false)
      let costs = try XCTUnwrap(period["cost"] as? [String:Double])
      XCTAssertEqual(try XCTUnwrap(costs["Claude Haiku 5.5"]), 0.05760005, accuracy: 1e-10)
      XCTAssertFalse(try EngineRouter.output(["savings","--json"], result: updated).contains("omitted"))
      let text = try EngineRouter.output(["savings"], result: updated)
      XCTAssertTrue(text.contains("Claude Haiku 5.5\t$0.06"))
      XCTAssertTrue(text.contains("Today\t7 days\tAll recorded"))
      try fm.removeItem(at: file)
      XCTAssertEqual(try first(call(["--cached"]))["records"] as? Int, 2)
      for bad in [["--cached","--scan"], ["--fleet","--scan"], ["--fleet","--calendar"], ["--json","--json"], ["--bogus"]] {
        XCTAssertThrowsError(try call(bad)) { XCTAssertEqual(($0 as? EngineFailure)?.code, 1) }
      }
    }
  }

  func testFleetExcludesStaleAndPartialAndNeverExportsPresentation() throws {
    let context = try profile()
    try EngineContext.$active.withValue(context) {
      try fm.createDirectory(at: MachineReport.direct, withIntermediateDirectories: true)
      let bucket = ["input":180000,"cached":20001,"output":2000,"records":2,
                    "longInput":90000,"longCached":10001,"longOutput":1000,"longPrompts":1]
      let usage = Array(repeating: bucket, count: 3)
      func add(_ name: String, age: Int = 0, partial: Bool = false) throws {
        let data = try JSONSerialization.data(withJSONObject: [
          "id":name, "version":1, "timestamp":now-age, "platform":"Linux", "cores":4,
          "sampleSeconds":1, "linked":0, "measured":0, "runtimes":[] as [String],
          "localUsage":usage, "tokensPartial":partial] as ObjectMap)
        try data.write(to: MachineReport.direct.appendingPathComponent(name + MachineReport.suffix))
      }
      try add("one")
      try add("other")
      try add("late", age: 151)
      try add("partial", partial: true)
      let result = try EngineRouter.query(["savings","--fleet","--json"], now: now)
      XCTAssertEqual(result["hosts"] as? Int, 3)
      XCTAssertEqual(result["reporting"] as? Int, 2)
      XCTAssertEqual(result["partial"] as? Bool, true)
      let row = try XCTUnwrap((result["periods"] as? [ObjectMap])?.first)
      XCTAssertEqual(row["total"] as? Int, 404002)
      let costs = try XCTUnwrap(row["cost"] as? [String:Double])
      XCTAssertEqual(try XCTUnwrap(costs["Claude Haiku 5.5"]), 0.1152001, accuracy: 1e-9)
      let inventory = MachineReport.combined(nil, now: now)
      let raw = try FleetBridge.summary(inventory, now: now)
      XCTAssertNil(raw["localComparison"])
      let decorated = try FleetBridge.summary(inventory, now: now, decorated: true)
      let hosts = try XCTUnwrap(decorated["machines"] as? [ObjectMap])
      XCTAssertEqual(hosts.filter { $0["localComparison"] != nil }.count, 2)
      let display = try XCTUnwrap(decorated["localComparison"] as? ObjectMap)
      let view = try XCTUnwrap((display["periods"] as? [ObjectMap])?.first)
      XCTAssertEqual(view["cost"] as? [String:Double], costs)
      XCTAssertEqual((view["labels"] as? [String:String])?["Claude Haiku 5.5"], "$0.12")
      var invalid = usage
      invalid[1]["output"] = 500
      XCTAssertNil(Savings(reported: invalid))
      XCTAssertNil(Savings(reported: [bucket]))
    }
  }
}

extension SavingsTests {
  func testReaderReusesSealedMinutesAndReconcilesOutOfOrderActivity() throws {
    let context = try profile()
    try EngineContext.$active.withValue(context) {
      let db = try Archive(write: true, url: home.appendingPathComponent("live.sqlite"))
      let clock = now + 3650
      let minute = clock - clock % 60
      let reader = Savings.Reader()
      func save(_ id: String, time: Int, source: Int = 5) throws {
        let fact = Fact(time: time, source: source, model:"local", session:"LOCAL-fixture",
                        counts: Counts(fresh: 90000, cached: 10001, output: 1000))
        try db.save([(id,fact)], changes: [:], samples: [])
      }
      func check(_ time: Int, from: Int, records: Int, for selected: [Int] = [5]) throws {
        let cached = try reader.read(db, time, selected)
        let full = try Savings.views(db, time, selected)
        XCTAssertEqual(cached.scannedFrom, from)
        XCTAssertEqual(cached.rolling.numeric, full.rolling.numeric)
        XCTAssertEqual(cached.calendar.numeric, full.calendar.numeric)
        XCTAssertEqual(cached.rolling.first, full.rolling.first)
        XCTAssertEqual(cached.rolling.periods.last?.records, records)
      }
      try save("earlier", time: clock - 2000)
      try save("today", time: clock)
      try save("future", time: clock + 90)
      try check(clock, from: 0, records: 2)
      try save("same-second", time: clock)
      try check(clock, from: minute, records: 3)
      try check(clock + 90, from: minute, records: 4)
      try check(clock + 91, from: clock + 90 - (clock + 90) % 60, records: 4)
      try save("backfill", time: clock - 25 * 3600)
      try check(clock + 92, from: 0, records: 5)
      try check(clock - 3600, from: 0, records: 1)
      try check(clock + 86400, from: 0, records: 5)
      try check(clock + 86400, from: 0, records: 0, for: [1])
    }
  }
}
