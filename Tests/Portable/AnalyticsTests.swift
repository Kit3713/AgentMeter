import Foundation
import XCTest
@testable import AgentMeterEngine

final class AnalyticsTests: XCTestCase {
  private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  private var archive: URL { directory.appendingPathComponent("activity.sqlite") }
  private var context: EngineContext {
    EngineContext(home: directory, support: directory, sources: Source.defaults)
  }
  private var views: URL { directory.appendingPathComponent("views", isDirectory: true) }
  private let start = 1_798_761_600  // An exact UTC minute.
  private var end: Int { start + 600 }

  override func setUpWithError() throws {
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws {
    try fm.removeItem(at: directory)
  }

  private func record(_ t: Int, _ amount: Int, _ session: String,
                      model: String = "gpt-4.1", timing: Int? = nil) -> Fact {
    Fact(time: t, source: session.hasPrefix("CC-") ? 1 : 0, model: model, session: session,
         counts: Counts(fresh: amount, cached: 2, output: 3, reasoning: 1, telemetry: timing.map { ["ttft-ms": $0] }))
  }
  private func populate() throws {
    try EngineContext.$active.withValue(context) { try seed() }
  }
  private func seed() throws {
    let db = try Archive(write: true, url: archive)
    let batch: [(String, Fact)] = [
      ("past", record(start - 600, 1, "CX-one", timing: 200)),
      ("previous-only", record(start - 1, 2, "CX-other", model: "Secret Model", timing: 10)),
      ("a", record(start, 10, "CX-one", timing: 0)),
      ("b", record(start + 61, 20, "CX-one")),
      ("c", record(end - 1, 30, "CC-abc", model: "=SUM(\"A\",B)", timing: 500)),
      ("d", record(end, 900, "CC-abc"))
    ]
    for _ in 0..<2 {
      try db.save(batch, changes: [:], samples: [], names: ["CX-one": "Confidential", "CC-abc": "Private"],
                  helperLinks: [(1, "c", "CC-abc", "tiny")])
    }
  }
  private var arguments: [String] { ["--since", String(start), "--until", String(end), "--timezone", "UTC"] }
  private func run(_ args: [String], now: Int? = nil) throws -> [String: Any] {
    let result = try EngineContext.$active.withValue(context) {
      try AnalyticsCommand.run(args, now: now ?? end, archiveURL: archive, directory: views)
    }
    XCTAssertTrue(JSONSerialization.isValidJSONObject(result))
    return result
  }
  private func rows(_ result: [String: Any], _ key: String = "rows") throws -> [[String: Any]] {
    try XCTUnwrap(result[key] as? [[String: Any]])
  }
  private func overall(_ result: [String: Any]) throws -> [String: Any] {
    try XCTUnwrap(result["overall"] as? [String: Any])
  }

  func testWindowComparisonAndCoverage() throws {
    try populate()
    let result = try run(arguments + ["--compare", "--by", "session", "--labels", "--details", "--heatmap"])
    let sessions = try rows(result)
    let sum = try overall(result)
    XCTAssertEqual(sum["records"] as? Int, 3)
    XCTAssertEqual(sum["total"] as? Int, 75)
    XCTAssertEqual(sum["delta"] as? Int, 62)
    XCTAssertEqual(sum["pricedRecords"] as? Int, 2)
    XCTAssertEqual(sum["spanSeconds"] as? Int, 599)
    XCTAssertEqual(sum["longestGapSeconds"] as? Int, 538)
    XCTAssertEqual(sum["ttft-msKnown"] as? Int, 2)
    XCTAssertEqual(sum["ttft-ms"] as? Int, 250)
    let distributions = try XCTUnwrap(sum["distributions"] as? [String: [String: Any]])
    let ttft = try XCTUnwrap(distributions["ttft-ms"])
    XCTAssertEqual(ttft["min"] as? Int, 0)
    XCTAssertEqual(ttft["max"] as? Int, 500)
    XCTAssertEqual(ttft["p50Bin"] as? Int, 0)
    XCTAssertEqual(ttft["p99Bin"] as? Int, 1)
    XCTAssertEqual(sessions.compactMap { $0["key"] as? String }, ["CX-one", "CC-abc", "CX-other"])
    XCTAssertEqual(sessions.first?["spanSeconds"] as? Int, 61)
    XCTAssertEqual(sessions.first?["activeMinutes"] as? Int, 2)
    XCTAssertTrue(sessions[2]["value"] is NSNull)
    XCTAssertTrue(sessions[2]["delta"] is NSNull)
    XCTAssertEqual(try rows(result, "heatmap").compactMap { $0["total"] as? Int }.reduce(0, +), 75)
    let scope = try XCTUnwrap(sessions.first?["drill"] as? [String])
    let selected = try run(arguments + scope + ["--metric", "ttft-ms", "--compare"])
    let matched = try overall(selected)
    XCTAssertEqual(matched["total"] as? Int, 40)
    XCTAssertEqual(matched["value"] as? Int, 0)
    XCTAssertEqual(matched["known"] as? Int, 1)
    XCTAssertEqual(matched["state"] as? String, "partial")
    XCTAssertTrue(matched["delta"] is NSNull)
    let differing = try overall(run(arguments + ["--compare-since", String(start - 1), "--compare-until", String(start)]))
    XCTAssertEqual(differing["delta"] as? Int, 68)
  }

  func testProjectAndHelperAllocationDoesNotReadTitles() throws {
    try populate()
    let facts = ["CC-abc": FinanceAllocation(project: "Beta", task: nil),
                 "CC-abc/tiny": FinanceAllocation(project: "Atlas", task: "Review")]
    let query = try AnalyticsQuery(arguments + ["--by", "project", "--labels"], now: end)
    let report = AnalyticsReport(query)
    try EngineContext.$active.withValue(context) { try report.readLocal(archive, allocations: facts) }
    let breakdown = try rows(report.result())
    XCTAssertEqual(breakdown.compactMap { $0["key"] as? String }, ["Unassigned", "Atlas"])
    XCTAssertEqual(breakdown.compactMap { $0["total"] as? Int }, [40, 35])
    let helpers = try rows(run(arguments + ["--labels", "--by", "helper"]))
    XCTAssertEqual(helpers.compactMap { $0["key"] as? String }, ["Unassigned", "CC-abc/tiny"])
    XCTAssertEqual(helpers.compactMap { $0["total"] as? Int }.reduce(0, +), 75)
    let helper = try XCTUnwrap(helpers[1]["drill"] as? [String])
    XCTAssertEqual(try overall(run(arguments + helper))["total"] as? Int, 35)
    let missing = try overall(run(arguments + ["--session", "unknown"]))
    XCTAssertEqual(missing["records"] as? Int, 0)
    XCTAssertTrue(missing["value"] is NSNull)
    XCTAssertTrue(missing["total"] is NSNull)
  }

  func testPrivateCSVJSONAndPagination() throws {
    try populate()
    for by in ["session", "account", "model", "agent", "helper"] {
      let args = arguments + ["--by", by, "--compare", "--details"]
      let json = try JSONSerialization.data(withJSONObject: run(args + ["--json"]))
      let csv = try XCTUnwrap(run(args + ["--csv"])["csv"] as? String)
      for secret in ["CC-abc", "CX-one", "tiny", "gpt-4.1", "Secret Model", "Confidential", "Private", "SUM("] {
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains(secret))
        XCTAssertFalse(csv.contains(secret))
      }
      XCTAssertTrue(csv.contains("previous.value"))
    }
    let unsafe = try XCTUnwrap(run(arguments + ["--by", "model", "--labels", "--csv"])["csv"] as? String)
    XCTAssertTrue(unsafe.contains("\"'=SUM(\"\"A\"\",B)\""))
    let page = try run(arguments + ["--by", "model", "--limit", "1", "--offset", "1"])
    XCTAssertEqual(try rows(page).count, 1)
    XCTAssertEqual(page["matches"] as? Int, 2)
    XCTAssertEqual(page["truncated"] as? Bool, true)
    XCTAssertEqual(try overall(page)["total"] as? Int, 75)
    XCTAssertEqual(try rows(page)[0]["total"] as? Int, 35)
  }

  func testSavedDashboardReevaluatesTimeAndCannotPersistLabelOptIn() throws {
    try populate()
    let config = ["save", "morning", "--since", "10m", "--by", "session", "--labels", "--heatmap"]
    _ = try run(config)
    XCTAssertThrowsError(try run(config))
    XCTAssertEqual(try run(["list"])["dashboards"] as? [String], ["morning"])
    let report = try run(["open", "morning"], now: end - 1)
    XCTAssertEqual(report["from"] as? Int, start)
    XCTAssertEqual(try overall(report)["total"] as? Int, 75)
    XCTAssertNil(try rows(report)[0]["drill"])
    XCTAssertEqual(try run(["open", "morning"], now: end)["from"] as? Int, start + 1)
    _ = try run(config + ["--replace", "--limit", "1"])
    XCTAssertEqual(try rows(run(["open", "morning", "--labels"])).count, 1)
    XCTAssertThrowsError(try run(["remove", "morning"]))
    _ = try run(["remove", "morning", "--apply"])
    XCTAssertThrowsError(try run(["open", "morning"]))
    XCTAssertEqual(try run(["list"])["dashboards"] as? [String], [])
    XCTAssertThrowsError(try run(["save", "../escape"]))
    try Data(#"{"schema":1,"options":["--labels"]}"#.utf8).write(to: views.appendingPathComponent("view-bad.json"))
    XCTAssertThrowsError(try run(["open", "bad"]))
  }

  func testLocalClockDrillIsExactAcrossBothAutumnHours() throws {
    let first = try XCTUnwrap(parseTime("2026-11-01T05:30:00Z"))
    let second = first + 3600
    try EngineContext.$active.withValue(context) {
      try Archive(write: true, url: archive).save(
        [("one", record(first, 10, "CX-day")), ("two", record(second, 20, "CX-day"))], changes: [:], samples: [])
    }
    let range = ["--since", "2026-11-01", "--until", "2026-11-02", "--timezone", "America/New_York"]
    let result = try run(range + ["--by", "hour", "--heatmap"])
    XCTAssertEqual(try XCTUnwrap(result["until"] as? Int) - XCTUnwrap(result["from"] as? Int), 25 * 3600)
    let hours = try rows(result)
    XCTAssertEqual(hours.count, 2)
    XCTAssertNotEqual(hours[0]["key"] as? String, hours[1]["key"] as? String)
    for hour in hours {
      let drilled = try overall(run(try XCTUnwrap(hour["drill"] as? [String])))
      XCTAssertEqual(drilled["total"] as? Int, hour["total"] as? Int)
    }
    let cells = try rows(result, "heatmap")
    XCTAssertEqual(cells.count, 1)
    XCTAssertEqual(cells[0]["weekday"] as? Int, 7)
    XCTAssertEqual(cells[0]["hour"] as? Int, 1)
    XCTAssertEqual(cells[0]["total"] as? Int, 40)
    let filtered = try overall(run(range + ["--weekday", "7", "--hour", "1"]))
    XCTAssertEqual(filtered["total"] as? Int, 40)
    let spring = try AnalyticsQuery(["--since", "2026-03-08", "--until", "2026-03-09",
                                     "--timezone", "America/New_York"], now: end)
    XCTAssertEqual(spring.period.count, 23 * 3600)
  }

  func testValidationAndUnavailableData() throws {
    for flags in [["--since", "all", "--compare"], ["--until", String(end + 2)], ["--by", "unknown"],
                  ["--compare-since", "today"], ["--since", "2026-02-30"], ["--json", "--csv"],
                  ["--timezone", "Missing/Place"], ["--weekday", "0"], ["--hour", "24"],
                  ["--limit", "1", "--limit", "2"], ["--metric", "bad"], ["--fleet", "--by", "project"],
                  ["--fleet", "--metric", "cpu-pct", "--by", "session"], ["--fleet", "--session", "CC-local"],
                  ["--fleet", "--helper", "CC-local/test"], ["--fleet", "--model", "local-secret"],
                  ["--fleet", "--exact-model", "local-secret"], ["--unassigned-model"], ["--unassigned-session"],
                  ["--fleet", "--by", "agent"], ["--fleet", "--agent", "CX-one"], ["--fleet", "--unassigned-agent"],
                  ["--agent", "CX-one", "--unassigned-agent"],
                  ["--fleet", "--metric", "cpu-pct", "--provider", "Claude"], ["--labels", "--labels"]] {
      XCTAssertThrowsError(try AnalyticsQuery(flags, now: end), "\(flags)")
    }
    XCTAssertThrowsError(try run(arguments)) { error in
      XCTAssertEqual((error as? EngineFailure)?.code, 2)
    }
  }
}

extension AnalyticsTests {
  func testFleetSamplesSeparateMeasuredZeroMissingStaleAndRevoked() throws {
    let report = AnalyticsReport(try AnalyticsQuery(arguments + ["--fleet", "--metric", "cpu-pct", "--labels"], now: end))
    let hosts = [
      FleetTimeline.Host(id: "one", machineID: nil, history: [[start, 0, 2, 4, 0], [start+60, 250, 4, 5, 0]], state: "stale"),
      FleetTimeline.Host(id: "two", machineID: nil, history: [[start, -1, 4, 5, 0]], state: "fresh"),
      FleetTimeline.Host(id: "three", machineID: nil, history: [[start, 800, 4, 5, 0]], state: "revoked")
    ]
    try report.readFleet(now: end, hosts: { _, _, _ in hosts }, usage: { _, _, _ in
      XCTFail("Resource queries must not fetch usage.")
      return []
    })
    let doc = report.result()
    let hostsSeen = try rows(doc)
    let metrics = try overall(doc)
    XCTAssertEqual(metrics["value"] as? Double, 12.5)
    XCTAssertEqual(metrics["known"] as? Int, 2)
    XCTAssertEqual(metrics["records"] as? Int, 3)
    XCTAssertEqual(metrics["state"] as? String, "partial")
    XCTAssertNil(metrics["total"])
    XCTAssertEqual(hostsSeen.first?["hostState"] as? String, "stale")
    XCTAssertEqual(hostsSeen.first { $0["key"] as? String == "two" }?["state"] as? String, "unknown")
    XCTAssertEqual(hostsSeen.first { $0["key"] as? String == "three" }?["state"] as? String, "empty")
  }

  func testSyncedUsageCountsCompleteMinutesAndStableHostsOnly() throws {
    let id = String(repeating: "a", count: 32)
    let current = FleetTimeline.Host(id: "studio", machineID: id, state: "fresh")
    let copy = FleetTimeline.Host(id: "via-peer", machineID: id, state: "stale")
    let minute = start / 60 * 60
    let samples = [minute - 60, minute, end - 60, end].map { t in
      FleetTimeline.Usage(minute: t, provider: "Claude", account: "CC", fresh: 4, cached: 3,
                          output: 2, records: 2, partial: false)
    }
    let report = AnalyticsReport(try AnalyticsQuery(arguments + ["--fleet", "--by", "account", "--metric", "responses"], now: end))
    var calls = 0
    try report.readFleet(now: end, hosts: { _, _, _ in [current, copy] }, usage: { requested, lower, upper in
      XCTAssertEqual(requested, id)
      XCTAssertEqual(lower, self.start)
      XCTAssertEqual(upper, self.end)
      calls += 1
      return samples
    })
    let result = report.result()
    XCTAssertEqual(calls, 1)
    let summary = try overall(result)
    XCTAssertEqual(summary["value"] as? Int, 4)
    XCTAssertEqual(summary["total"] as? Int, 18)
    XCTAssertNil(summary["estimatedUSD"])
    let redacted = String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
    XCTAssertFalse(redacted.contains(id))
    XCTAssertFalse(redacted.contains("studio"))
    XCTAssertFalse(redacted.contains("CC"))
  }
}

extension AnalyticsTests {
  func testWorkspaceDrillAndExportsUseOneSnapshot() throws {
    try populate()
    let screen = try run(["workspace", "--labels"] + arguments + ["--by", "session", "--compare"])
    let controls = try XCTUnwrap(screen["workspace"] as? [String: Any])
    let timings = try XCTUnwrap(controls["timings"] as? [[String: String]])
    XCTAssertEqual(timings.first?["p50"], "0–250")
    XCTAssertEqual(timings.first?["p99"], "251–500")
    let exports = try XCTUnwrap(controls["json"] as? String)
    let csv = try XCTUnwrap(controls["csv"] as? String)
    XCTAssertFalse(exports.contains("CX-one"))
    XCTAssertFalse(csv.contains("CX-one"))
    XCTAssertFalse(exports.contains("workspace"))
    let exported = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(exports.utf8)) as? [String: Any])
    XCTAssertEqual(try overall(exported)["total"] as? Int, 75)
    for row in try rows(screen) + rows(screen, "heatmap") {
      guard let destination = row["destination"] as? [String: String] else { continue }
      let flags = destination.flatMap { key, value in value.isEmpty ? [key] : [key, value] }
      let next = try overall(run(["workspace", "--labels"] + flags))
      XCTAssertEqual(next["total"] as? Int, row["total"] as? Int)
    }
    XCTAssertThrowsError(try run(["workspace"]))
    XCTAssertThrowsError(try run(["workspace", "remove", "example", "--labels", "--apply"]))
  }

  func testSplitHourSpringTransitionInLordHowe() throws {
    let query = try AnalyticsQuery(["--since", "2026-10-04", "--until", "2026-10-05", "--timezone",
                                     "Australia/Lord_Howe", "--by", "hour"], now: end)
    var clock = AnalyticsClock(query, period: query.period)
    let t = try XCTUnwrap(parseTime("2026-10-03T15:30:00Z"))
    let first = clock.slot(t - 1)
    let second = clock.slot(t)
    XCTAssertEqual(first.interval.upperBound, t)
    XCTAssertEqual(second.interval.lowerBound, t)
    XCTAssertEqual(second.interval.count, 1800)
    XCTAssertEqual(second.hour, 2)
    let starts = AnalyticsClock.recentHours(through:t+3_600,in:query.zone)
    XCTAssertEqual(starts.count,24)
    XCTAssertEqual(Array(starts.suffix(3)),[t-3600,t,t+1800])
    XCTAssertEqual(AnalyticsClock.intraday(containing:t+120,in:query.zone),t..<(t+1800))
    let autumn = try XCTUnwrap(parseTime("2026-04-04T15:00:00Z"))
    XCTAssertEqual(AnalyticsClock.intraday(containing:autumn-1,in:query.zone),(autumn-3600)..<autumn)
    XCTAssertEqual(AnalyticsClock.intraday(containing:autumn,in:query.zone),autumn..<(autumn+1800))
  }

  func testMidnightGapKeepsEachCalendarDayAndExactDrillRange() throws {
    let zone = try XCTUnwrap(TimeZone(identifier:"America/Santiago"))
    var civil = Calendar(identifier:.gregorian)
    civil.timeZone = zone
    let first = try XCTUnwrap(parseTime("2024-09-08T04:00:00Z"))
    let next = try XCTUnwrap(parseTime("2024-09-09T03:00:00Z"))
    let prior = try XCTUnwrap(parseTime("2024-09-07T04:00:00Z"))
    XCTAssertEqual(Report.moment("2024-09-08",end,timeZone:zone),first)
    XCTAssertEqual(Report.moment("yesterday",first+3600,timeZone:zone),prior)
    XCTAssertEqual(Report.moment("7d",first+3600,timeZone:zone),prior-5*86_400)
    XCTAssertEqual(midnight(first,1,using:civil),next)
    XCTAssertEqual(midnight(first,-1,using:civil),prior)
    XCTAssertNil(Report.moment("2024-02-30",end,timeZone:zone))
    XCTAssertNil(Report.moment("2011-12-30",end,timeZone:try XCTUnwrap(TimeZone(identifier:"Pacific/Apia"))))
    try EngineContext.$active.withValue(context) {
      let facts = [("before",record(first-1,100,"CX-day")),("first",record(first,1,"CX-day")),
                   ("last",record(next-1,2,"CX-day")),("second",record(next,4,"CX-day"))]
      try Archive(write:true,url:archive).save(facts,changes:[:],samples:[])
    }
    let flags = ["--since","2024-09-08","--until",String(next+300),"--timezone",zone.identifier]
    let result = try run(flags + ["--by","day","--heatmap"])
    let days = try rows(result)
    XCTAssertEqual(days.compactMap { $0["key"] as? String },["2024-09-08","2024-09-09"])
    XCTAssertEqual(days.compactMap { $0["total"] as? Int },[13,9])
    XCTAssertEqual(try rows(result,"heatmap").compactMap { $0["total"] as? Int }.reduce(0,+),22)
    for day in days {
      let drill = try XCTUnwrap(day["drill"] as? [String])
      XCTAssertEqual(try overall(run(drill))["total"] as? Int,day["total"] as? Int)
    }
    let query = try AnalyticsQuery(flags+["--by","day"],now:end)
    let clock = AnalyticsClock(query,period:query.period)
    XCTAssertEqual(clock.matching(1,group:"day")?.interval,next..<(next+300))
  }
}

extension AnalyticsTests {
  func testCompactRowsPreserveMissingTimingAndImporterCoverage() throws {
    try populate()
    let brief = try run(arguments + ["--by", "provider", "--metric", "ttft-ms", "--compact"])
    let summary = try overall(brief)
    XCTAssertEqual(summary["value"] as? Int, 250)
    XCTAssertEqual(summary["known"] as? Int, 2)
    XCTAssertEqual(summary["records"] as? Int, 3)
    XCTAssertNil(summary["estimatedUSD"])
    XCTAssertNil(summary["activeMinutes"])
    XCTAssertEqual(try rows(brief).compactMap { $0["total"] as? Int }.reduce(0, +), 75)
    XCTAssertThrowsError(try run(["--details", "--compact"]))
    try EngineContext.$active.withValue(context) {
      try Archive(write: true, url: archive).save([], changes: [:], samples: [],
        index: IndexResult(now: end, files: 4, unreadable: 1))
    }
    let partial = try run(arguments + ["--compare", "--compact"])
    let selected = try overall(partial)
    XCTAssertEqual(selected["state"] as? String, "partial")
    XCTAssertTrue(selected["delta"] is NSNull)
    XCTAssertTrue((partial["warnings"] as? [String])?.isEmpty == false)
  }

  func testEveryLocalDrillPreservesCurrentScopeAndDashboardOptions() throws {
    try populate()
    for group in AnalyticsQuery.groups {
      let args = ["workspace", "--by", group, "--labels"] + arguments
      let panel = try run(args)
      let table = try rows(panel)
      let sum = table.compactMap { $0["total"] as? Int }.reduce(0, +)
      XCTAssertEqual(sum, 75, group)
      for row in table {
        if group == "all" { continue }
        let destination = try XCTUnwrap(row["destination"] as? [String: String], group)
        let flags = destination.flatMap { key, value in value.isEmpty ? [key] : [key, value] }
        let drill = try overall(run(flags))
        XCTAssertEqual(drill["total"] as? Int, row["total"] as? Int, group)
      }
    }
    let saved = ["--by", "model", "--limit", "1", "--metric", "ttft-ms"]
    _ = try run(["save", "daily"] + arguments + saved)
    let opened = try run(["workspace", "open", "daily", "--labels"])
    let state = try XCTUnwrap(opened["workspace"] as? [String: Any])
    let next = try XCTUnwrap(state["nextPage"] as? [String: String])
    XCTAssertEqual(next["--metric"], "ttft-ms")
    XCTAssertEqual(next["--offset"], "1")
    XCTAssertEqual(try rows(opened).count, 1)
  }
}

extension AnalyticsTests {
  func testDenseFleetUsesOnePassPerSliceAcrossAllMachines() throws {
    let days = 5
    let last = start + days * 86_400
    let args = ["--fleet", "--since", String(start), "--until", String(last), "--metric", "runtime-cpu-pct"]
    let report = AnalyticsReport(try AnalyticsQuery(args, now: last))
    var reads = 0
    try report.readFleet(now: last, hosts: { _, lower, upper in
      reads += 1
      let dense = upper - lower > 2 * 86_400
      return ["alpha", "beta", "gamma"].map { name in
        FleetTimeline.Host(id: name, machineID: nil, history: [[lower, 0, 0, 0, 123], [upper, 0, 0, 0, 950]],
                           state: "stale", truncated: dense)
      }
    })
    XCTAssertEqual(reads, 4)
    let totals = try overall(report.result())
    XCTAssertEqual(totals["records"] as? Int, 9)
    XCTAssertEqual(try XCTUnwrap(totals["value"] as? Double), 12.3, accuracy: 1e-9)
  }

  func testStableFleetIDWinsBeforeConflictingAlias() throws {
    let id = String(repeating: "b", count: 32)
    let selected = FleetTimeline.Host(id: "desk", machineID: id, history: [[start, 0, 27, 0, 0]], state: "fresh")
    let alias = FleetTimeline.Host(id: id, machineID: nil, history: [[start, 0, 999, 0, 0]], state: "fresh")
    let args = arguments + ["--fleet", "--machine", id, "--metric", "memory-bytes"]
    let report = AnalyticsReport(try AnalyticsQuery(args, now: end))
    try report.readFleet(now: end, hosts: { _, _, _ in [alias, selected] })
    XCTAssertEqual(try overall(report.result())["value"] as? Double, 27)
  }
}

extension AnalyticsTests {
  func testHorizonFollowsLocalMidnightWithoutEndingLiveSessions() {
    EngineContext.$active.withValue(context) {
      let history = History()
      let day = midnight(start)
      history.tick(day + 20)
      history.record("old", 0, "demo", "CX-a", day - 10, Counts(fresh: 10))
      history.record("new", 0, "demo", "CX-b", day + 10, Counts(fresh: 2))
      history.turn("CX-a", 0, day - 5, true)
      _ = history.snapshot()
      history.setRetention(1)
      history.observe(Sample(provider: 0, minutes: 300, used: 25, reset: day + 1800, time: day - 20))
      let current = history.snapshot(reuseTimeline: true)
      XCTAssertEqual(current.meter.week[0].total, 2)
      XCTAssertEqual(current.meter.totalToday, 2)
      XCTAssertTrue(current.meter.recent.contains { $0.id == "CX-a" && $0.running })
      XCTAssertTrue(current.meter.limit(0, 300)?.valid(day + 20) == true)
      history.tick(midnight(day, 1) + 2)
      XCTAssertEqual(history.snapshot(reuseTimeline: true).meter.week[0].total, 0)
      history.setRetention(nil)
      history.record("fresh-backfill", 0, "demo", "CX-a", day + 100, Counts(fresh: 15))
      XCTAssertEqual(history.snapshot().meter.week[0].total, 15)
    }
  }

  func testWorkspaceRetentionPreviewAndGuardedApply() throws {
    try EngineContext.$active.withValue(context) {
      try seed()
      let before = try EngineRouter.query(["analytics", "workspace", "--labels"], now: end)
      let controls = try XCTUnwrap(before["workspace"] as? [String: Any])
      XCTAssertEqual((controls["retention"] as? [String: String])?["days"], "all")
      let cutoff = midnight(end, 1)
      let preview = try EngineRouter.query(["index", "retention", "--days", "1"], now: cutoff)
      XCTAssertEqual(preview["eventsToExpire"] as? Int, 6)
      let token = try XCTUnwrap(preview["revision"] as? String)
      XCTAssertEqual(try Archive().eventCount(0, cutoff, limit: 10), 6)
      let apply = ["index", "retention", "--days", "1", "--backup-first", "--revision", token, "--apply"]
      let outcome = try EngineRouter.query(apply, now: cutoff)
      let backup = try XCTUnwrap(outcome["backup"] as? String)
      XCTAssertTrue(IndexBackup.list(Archive.file).contains(backup))
      XCTAssertThrowsError(try EngineRouter.query(apply, now: cutoff))
      let after = try EngineRouter.query(["analytics", "workspace", "--labels"], now: cutoff)
      let updated = try XCTUnwrap(after["workspace"] as? [String: Any])
      XCTAssertEqual((updated["retention"] as? [String: String])?["days"], "1")
      XCTAssertEqual(try overall(after)["records"] as? Int, 0)
    }
  }
}

extension AnalyticsTests {
  func testFilterEditorKeepsOtherScopesAndClearsIncompatibleSelectors() throws {
    try populate()
    let selected = try run(["workspace", "--labels", "--provider", "codex", "--offset", "1",
                            "--model", "gpt", "--by", "model"] + arguments)
    let panel = try XCTUnwrap(selected["workspace"] as? [String: Any])
    let choices = try XCTUnwrap(panel["refinements"] as? [[String: Any]])
    let exact = try XCTUnwrap(choices.first { $0["id"] as? String == "--exact-model" })
    var updated = try XCTUnwrap(exact["options"] as? [String: String])
    XCTAssertNil(updated["--offset"])
    XCTAssertNil(updated["--model"])
    XCTAssertEqual(updated["--provider"], "codex")
    updated["--exact-model"] = "gpt-4.1"
    let args = updated.flatMap { key, value in value.isEmpty ? [key] : [key, value] }
    XCTAssertEqual(try overall(run(args))["total"] as? Int, 40)
    let overlap = try run(arguments + ["--compare-since", String(start - 20), "--compare-until", String(start + 40)])
    let notices = try XCTUnwrap(overlap["warnings"] as? [String])
    XCTAssertTrue(notices.contains { $0.contains("overlap") })
    XCTAssertTrue(notices.contains { $0.contains("length") })
  }

  func testSavedViewFilesDoNotExposeFiltersWithoutConsent() throws {
    try populate()
    _ = try run(["save", "sensitive-dashboard", "--by", "session", "--session", "CX-one", "--labels"] + arguments)
    let masked = try run(["open", "sensitive-dashboard", "--json"])
    XCTAssertNil(masked["dashboard"])
    XCTAssertNil(masked["options"])
    let encoded = String(decoding: try JSONSerialization.data(withJSONObject: masked), as: UTF8.self)
    XCTAssertFalse(encoded.contains("CX-one"))
    XCTAssertFalse(encoded.contains("sensitive-dashboard"))
    let url = views.appendingPathComponent("view-sensitive-dashboard.json")
    #if !os(Windows)
    let attributes = try fm.attributesOfItem(atPath: url.path)
    XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    let link = views.appendingPathComponent("view-link.json")
    try fm.createSymbolicLink(at: link, withDestinationURL: url)
    XCTAssertThrowsError(try run(["open", "link"]))
    XCTAssertThrowsError(try run(["save", "link", "--replace"]))
    XCTAssertThrowsError(try run(["remove", "link", "--apply"]))
    #endif
    let bad = views.appendingPathComponent("view-oversized.json")
    try Data(repeating: 32, count: 32_769).write(to: bad)
    XCTAssertThrowsError(try run(["open", "oversized"]))
    XCTAssertTrue(fm.fileExists(atPath: url.path))
  }
}

extension AnalyticsTests {
  private func openTarget(_ row: [String: Any], field: String = "destination") throws -> [String: Any] {
    let target = try XCTUnwrap(row[field] as? [String: String])
    let flags = target.flatMap { key, value in value.isEmpty ? [key] : [key, value] }
    return try run(["workspace", "--labels"] + flags)
  }

  private func workspace(_ result: [String: Any]) throws -> [String: Any] {
    try XCTUnwrap(result["workspace"] as? [String: Any])
  }

  private func assertReplay(_ result: [String: Any], shell: Bool = true,
                            file: StaticString = #filePath, line: UInt = #line) throws {
    let controls = try workspace(result)
    let replay = try XCTUnwrap(controls["replay"] as? [String: Any])
    let arguments = try XCTUnwrap(replay["arguments"] as? [String])
    XCTAssertEqual(arguments.first, "analytics", file: file, line: line)
    XCTAssertEqual(arguments.last, "--json", file: file, line: line)
    XCTAssertFalse(arguments.contains("--labels"), file: file, line: line)
    XCTAssertTrue(arguments.contains("--until"), file: file, line: line)
    XCTAssertFalse(arguments.contains("--compare"), file: file, line: line)
    XCTAssertEqual(replay["shell"] as? Bool, shell, file: file, line: line)
    if !shell {
      let text = try XCTUnwrap(replay["text"] as? String)
      XCTAssertEqual(try JSONDecoder().decode([String].self, from: Data(text.utf8)), ["agentmeter"] + arguments,
                     file: file, line: line)
    }
    let json = try XCTUnwrap(controls["json"] as? String)
    let rerun = try run(Array(arguments.dropFirst()), now: end + 3600)
    XCTAssertEqual(try JSONSerialization.data(withJSONObject: rerun, options: .sortedKeys), Data(json.utf8),
                   file: file, line: line)
    let csv = try run(Array(arguments.dropFirst().dropLast()) + ["--csv"], now: end + 3600)
    XCTAssertEqual(csv["csv"] as? String, controls["csv"] as? String, file: file, line: line)
    for secret in ["workspace", "replay", "CC-abc", "CX-one", "CX-other", "tiny", "Atlas", "Secret Model", "SUM("] {
      XCTAssertFalse(json.contains(secret), file: file, line: line)
      XCTAssertFalse((csv["csv"] as? String ?? "").contains(secret), file: file, line: line)
    }
  }

  func testAgentLifetimePartitionsDirectLinkedAndConflictingResponses() throws {
    try EngineContext.$active.withValue(context) {
      let db = try Archive(write: true, url: archive)
      try db.save([("old", record(start - 300, 2, "CC-abc", model: "Old")),
                   ("main", record(start, 10, "CC-abc")),
                   ("other", record(start + 61, 20, "CC-abc", model: "Other")),
                   ("child", record(start + 62, 30, "CC-abc")),
                   ("conflict", record(start + 63, 40, "CC-abc"))], changes: [:], samples: [],
                  helperLinks: [(1, "child", "CC-abc", "tiny"), (1, "conflict", "CC-abc", "tiny"),
                                (1, "conflict", "CC-abc", "alternate")])
    }
    let panel = try run(["workspace", "--labels", "--by", "agent"] + arguments)
    try assertReplay(panel)
    let agents = try rows(panel)
    XCTAssertEqual(agents.compactMap { $0["key"] as? String }, ["Unassigned", "CC-abc", "CC-abc/tiny"])
    XCTAssertEqual(agents.compactMap { $0["agentKind"] as? String }, ["unassigned", "direct", "helper"])
    XCTAssertEqual(agents.compactMap { $0["total"] as? Int }, [45, 40, 35])
    XCTAssertEqual(try overall(panel)["total"] as? Int, 120)
    XCTAssertEqual(try overall(run(arguments + ["--session", "CC-abc"]))["total"] as? Int, 120)
    XCTAssertEqual(try overall(run(arguments + ["--unassigned-helper"]))["total"] as? Int, 85)
    XCTAssertEqual(agents[1]["spanSeconds"] as? Int, 61)
    XCTAssertEqual(agents[1]["activeMinutes"] as? Int, 2)
    XCTAssertTrue((agents[1]["hint"] as? String ?? "").contains("First"))
    let exported = try XCTUnwrap(workspace(panel)["csv"] as? String)
    XCTAssertTrue(exported.contains("agentKind"))
    XCTAssertTrue(exported.contains("cacheKnown"))
    for row in agents {
      let model = try openTarget(row)
      XCTAssertEqual(model["by"] as? String, "model")
      XCTAssertEqual(try overall(model)["total"] as? Int, row["total"] as? Int)
      if row["agentKind"] as? String == "unassigned" { XCTAssertNil(try workspace(model)["lifetimes"]) }
      try assertReplay(model)
    }
    let direct = try run(["workspace", "--labels", "--agent", "CC-abc", "--exact-model", "gpt-4.1", "--compare"] + arguments)
    XCTAssertEqual(try overall(direct)["total"] as? Int, 15)
    let action = try XCTUnwrap(workspace(direct)["lifetimes"] as? [String: Any])
    let lifetime = try openTarget(action, field: "options")
    XCTAssertEqual(lifetime["from"] as? Int, 0)
    XCTAssertNil(lifetime["comparison"])
    XCTAssertEqual(try workspace(lifetime)["canCompare"] as? Bool, false)
    XCTAssertEqual(try overall(lifetime)["total"] as? Int, 47)
    XCTAssertEqual(try overall(lifetime)["spanSeconds"] as? Int, 361)
    XCTAssertEqual(try rows(lifetime).count, 1)
    try assertReplay(lifetime)
  }

  func testAllocatedProjectToTaskToSessionAndHelperWithRetainedLifetimes() throws {
    try EngineContext.$active.withValue(context) {
      try seed()
      let settings = FinanceSettings(allocations: [
        "CC-abc": FinanceAllocation(project: "Atlas", task: "Build"),
        "CC-abc/tiny": FinanceAllocation(project: nil, task: "Review"),
      ])
      let file = FinanceSettings.file
      try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(settings).write(to: file)
    }
    var page = try run(["workspace", "--labels", "--by", "project", "--compare"] + arguments)
    for (selected, next) in [("Atlas", "task"), ("Review", "session"), ("CC-abc", "helper"), ("CC-abc/tiny", "hour")] {
      let row = try XCTUnwrap(rows(page).first { $0["key"] as? String == selected })
      page = try openTarget(row)
      XCTAssertEqual(page["by"] as? String, next)
      XCTAssertEqual(try overall(page)["total"] as? Int, 35)
      try assertReplay(page)
      let action = try XCTUnwrap(workspace(page)["lifetimes"] as? [String: Any])
      let lifetime = try openTarget(action, field: "options")
      XCTAssertEqual(lifetime["by"] as? String, "agent")
      let sum = next == "task" || next == "helper" ? 940 : 35
      XCTAssertEqual(try overall(lifetime)["total"] as? Int, sum)
      try assertReplay(lifetime)
    }
    let model = try run(["workspace", "--labels", "--by", "agent", "--exact-model", "=SUM(\"A\",B)"] + arguments)
    try assertReplay(model, shell: false)
    XCTAssertEqual(try overall(model)["total"] as? Int, 35)
  }

  func testEarlierOnlyAndSparseTimeRowsDrillWithExactBoundaries() throws {
    try populate()
    let compared = try run(["workspace", "--labels", "--compare", "--by", "session"] + arguments)
    let old = try XCTUnwrap(rows(compared).first { $0["key"] as? String == "CX-other" })
    let target = try openTarget(old)
    let current = try overall(target)
    XCTAssertEqual(current["records"] as? Int, 0)
    XCTAssertEqual((current["previous"] as? [String: Any])?["total"] as? Int, 7)
    XCTAssertTrue((old["detail"] as? String ?? "").contains("Earlier only"))
    try assertReplay(target)
    for by in ["day", "hour"] {
      let query = ["workspace", "--labels", "--compare", "--by", by, "--session", "CX-other"] + arguments
      let group = try XCTUnwrap(rows(run(query)).first)
      let drilled = try openTarget(group)
      XCTAssertEqual(drilled["from"] as? Int, start)
      XCTAssertEqual(drilled["until"] as? Int, end)
      let prior = try XCTUnwrap(drilled["comparison"] as? [String: Any])
      XCTAssertEqual(prior["from"] as? Int, start - 600)
      XCTAssertEqual(prior["until"] as? Int, start)
      let totals = try overall(drilled)
      XCTAssertEqual(totals["records"] as? Int, 0)
      XCTAssertEqual((totals["previous"] as? [String: Any])?["total"] as? Int, 7)
      try assertReplay(drilled)
    }
    let extra = try run(["workspace", "--labels", "--by", "hour", "--session", "CX-other",
                         "--compare-since", String(start - 7200), "--compare-until", String(start)] + arguments)
    let row = try XCTUnwrap(rows(extra).first)
    XCTAssertEqual(row["drillPeriod"] as? String, "previous")
    let single = try openTarget(row)
    XCTAssertNil(single["comparison"])
    XCTAssertEqual(try overall(single)["total"] as? Int, 7)
    try assertReplay(single)
  }

  func testCacheCoverageDistinguishesMissingMeasuredZeroAndPartialTotals() throws {
    try EngineContext.$active.withValue(context) {
      let db = try Archive(write: true, url: archive)
      var missing = record(start, 10, "CX-missing")
      missing.counts.cached = 0
      var zero = record(start + 1, 20, "CX-zero")
      zero.counts.cached = 0
      zero.counts.telemetry = ["cache-observed": 1]
      try db.save([("missing", missing), ("zero", zero), ("hit", record(start + 2, 1, "CX-read"))],
                  changes: [:], samples: [])
      for (metric, reads) in [("cached", 2), ("cache-reads", 1)] {
        let selected = ["--metric", metric, "--by", "session"]
        let query = try EngineRouter.query(["query", "--since", "all", "--json"] + selected, now: end)
        let panel = try run(["workspace", "--labels"] + arguments + selected)
        try assertReplay(panel)
        for group in [try rows(query), try rows(panel)] {
          XCTAssertEqual(group.compactMap { $0["key"] as? String }, ["CX-read", "CX-zero", "CX-missing"])
          XCTAssertEqual(group.compactMap { $0["known"] as? Int }, [1, 1, 0])
          XCTAssertEqual(group[0]["value"] as? Int, reads)
          XCTAssertEqual(group[1]["value"] as? Int, 0)
          XCTAssertTrue(group[2]["value"] is NSNull)
        }
        let total = try overall(panel)
        XCTAssertEqual(total["state"] as? String, "partial")
        XCTAssertEqual(total["value"] as? Int, reads)
        XCTAssertEqual(total["known"] as? Int, 2)
        XCTAssertEqual(total["records"] as? Int, 3)
      }
    }
  }

  func testFleetAccountDrillKeepsMachineAndProviderWithoutAssumingRemoteDetails() throws {
    let id = String(repeating: "e", count: 32)
    let host = FleetTimeline.Host(id: "studio", machineID: id, state: "fresh")
    let sample = FleetTimeline.Usage(minute: start, provider: "Claude", account: "CC", fresh: 9, cached: 3,
                                    output: 4, records: 2, partial: false)
    var flags = arguments + ["--fleet", "--metric", "cached"]
    for group in ["machine", "provider", "account", "model", "session", "helper", "hour"] {
      let query = try AnalyticsQuery(flags + ["--labels"], now: end, interactive: true)
      let report = AnalyticsReport(query)
      try report.readFleet(now: end, hosts: { _, _, _ in [host] }, usage: { _, _, _ in [sample] },
                           details: { _, _, _ in [.init(usage: sample, detail: nil)] })
      var result = report.result()
      try AnalyticsWorkspace.attach(to: &result, report: report, saved: [])
      let panel = try workspace(result)
      XCTAssertEqual(result["by"] as? String, group)
      XCTAssertEqual(try overall(result)["value"] as? Int, 3)
      XCTAssertNil(panel["lifetimes"])
      let row = try XCTUnwrap(rows(result).first)
      let target = try XCTUnwrap(row["destination"] as? [String: String])
      if group == "account" {
        XCTAssertEqual(target["--machine"], id)
        XCTAssertEqual(target["--provider"], "Claude")
        XCTAssertEqual(target["--account"], "CC")
        XCTAssertTrue((panel["scopeNote"] as? String ?? "").contains("reporting machine"))
      }
      if AnalyticsQuery.fleetDetailGroups.contains(group) {
        XCTAssertEqual(row["unassigned"] as? Bool, true)
        XCTAssertEqual(target["--unassigned-" + group], "")
        XCTAssertEqual(row["state"] as? String, "partial")
      }
      flags = target.flatMap { key, value in value.isEmpty ? [key] : [key, value] }
    }
  }

  func testSparseComparisonMapsCalendarDaysThroughSpringTransition() throws {
    let first = try XCTUnwrap(parseTime("2026-03-08T16:00:00Z"))
    try EngineContext.$active.withValue(context) {
      try Archive(write: true, url: archive).save([("earlier", record(first, 5, "CX-old"))], changes: [:], samples: [])
    }
    let panel = try run(["workspace", "--labels", "--timezone", "America/New_York", "--by", "day",
                         "--since", "2026-03-10T14:04:12Z", "--until", "2026-03-12T13:07:08Z",
                         "--compare-since", "2026-03-07", "--compare-until", "2026-03-09"])
    let row = try XCTUnwrap(rows(panel).first)
    XCTAssertEqual(row["key"] as? String, "2026-03-11")
    XCTAssertEqual(try XCTUnwrap(row["until"] as? Int) - XCTUnwrap(row["from"] as? Int), 24 * 3600)
    XCTAssertEqual(try XCTUnwrap(row["previousUntil"] as? Int) - XCTUnwrap(row["previousFrom"] as? Int), 23 * 3600)
    let drilled = try openTarget(row)
    XCTAssertEqual((try overall(drilled)["previous"] as? [String: Any])?["total"] as? Int, 10)
    try assertReplay(drilled)
  }

  func testPagingKeepsBothResolvedWindowsWhileNewDataArrives() throws {
    try populate()
    let first = try run(["workspace", "--labels", "--since", "10m", "--compare", "--by", "agent", "--limit", "1"],
                        now: end - 1)
    let controls = try workspace(first)
    let next = try openTarget(controls, field: "nextPage")
    let prior = try XCTUnwrap(next["comparison"] as? [String: Any])
    XCTAssertEqual(next["from"] as? Int, start)
    XCTAssertEqual(next["until"] as? Int, end)
    XCTAssertEqual(prior["from"] as? Int, start - 600)
    XCTAssertEqual(prior["until"] as? Int, start)
    XCTAssertEqual(try overall(next)["total"] as? Int, 75)
    XCTAssertEqual(try rows(next).first?["total"] as? Int, 35)
    let back = try openTarget(workspace(next), field: "previousPage")
    XCTAssertEqual(try rows(back).first?["total"] as? Int, 40)
    try assertReplay(next)
    try assertReplay(back)
  }
}
