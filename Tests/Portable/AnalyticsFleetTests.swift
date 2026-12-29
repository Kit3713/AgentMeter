import Foundation
import XCTest
@testable import AgentMeterEngine

final class AnalyticsFleetTests: XCTestCase {
  private typealias Row = [String: Any]
  private typealias Options = [String: String]
  private typealias Detail = FleetTimeline.DetailRow
  private let minute = 1_798_761_600
  private let model = String(repeating: "a", count: 32)
  private let session = String(repeating: "b", count: 32)
  private let helper = String(repeating: "c", count: 32)
  private let north = FleetFixtures.north
  private let south = FleetFixtures.south

  private func flags(_ values: Options) -> [String] {
    values.keys.sorted().flatMap { key in values[key]!.isEmpty ? [key] : [key, values[key]!] }
  }

  private func rows(_ data: Row, _ field: String = "rows") throws -> [Row] {
    try XCTUnwrap(data[field] as? [Row])
  }

  private func total(_ data: Row) throws -> Row { try XCTUnwrap(data["overall"] as? Row) }
  private func controls(_ data: Row) throws -> Row { try XCTUnwrap(data["workspace"] as? Row) }
  private func destination(_ row: Row) throws -> Options { try XCTUnwrap(row["destination"] as? Options) }
  private func scope(_ page: Row) throws -> [String: Int] {
    let coverage = try XCTUnwrap(page["coverage"] as? Row)
    return try XCTUnwrap(coverage["usage"] as? [String: Int])
  }

  private func fixture(_ group: String, _ extra: Options = [:]) -> Options {
    ["--since": String(minute), "--until": String(minute + 120), "--timezone": "UTC",
     "--fleet": "", "--by": group].merging(extra) { _, new in new }
  }

  private func item(_ n: Int, modelID: String? = nil, sessionID: String? = nil, helperID: String? = nil,
                    conflict: Bool = false, account: String? = "CC", provider: String = "Claude",
                    authorized: Bool = true, offset: Int = 0) -> Detail {
    let usage = FleetTimeline.Usage(minute: minute + offset, provider: provider, account: account, fresh: n,
                                    cached: 0, output: 0, records: 1, partial: false)
    let detail = FleetTimeline.Dimensions(modelID: modelID, sessionID: sessionID, helperID: helperID,
                                          helperAmbiguous: conflict)
    return Detail(usage: usage, detail: authorized ? detail : nil, expiresAt: authorized ? minute + 600 : nil)
  }

  private func screen(_ options: Options, _ feeds: [String: [Detail]], states: [String: String] = [:]) throws -> Row {
    let now = minute + 180
    let query = try AnalyticsQuery(flags(options) + ["--labels"], now: now, interactive: true)
    let report = AnalyticsReport(query)
    let hosts = feeds.keys.sorted().map { id in
      FleetTimeline.Host(id: id == north ? "north" : "south", machineID: id, state: states[id] ?? "fresh")
    }
    try report.readFleet(now: now, hosts: { _, _, _ in hosts }, usage: { key, _, _ in
      XCTAssertFalse(query.fleetDetails, "Reading both totals and partitions could double-count traffic.")
      return (feeds[key] ?? []).map(\.usage)
    }, details: { key, _, _ in
      XCTAssertTrue(query.fleetDetails)
      XCTAssertNotEqual(states[key], "revoked")
      XCTAssertNotEqual(states[key], "clock-skew")
      return feeds[key] ?? []
    })
    var result = report.result()
    try AnalyticsWorkspace.attach(to: &result, report: report, saved: [])
    return result
  }

  func testScopesKeepAliasesUnlinkedAccountsAndSameOpaqueIDsSeparate() throws {
    let feeds = [north: [item(40, modelID: model, sessionID: session),
                         item(30, modelID: model, sessionID: session, account: nil),
                         item(20, modelID: model, sessionID: session, account: nil, provider: "Codex")],
                 south: [item(15, modelID: model, sessionID: session),
                         item(5, modelID: model, sessionID: session, account: nil)]]
    for by in ["account", "model", "session"] {
      let panel = try screen(fixture(by), feeds)
      XCTAssertEqual(try total(panel)["total"] as? Int, 110)
      XCTAssertEqual(try rows(panel).count, 5)
      XCTAssertEqual(try scope(panel)["unlinkedAccountRecords"], 3)
      for row in try rows(panel) {
        let next = try destination(row)
        XCTAssertNotNil(next["--machine"])
        XCTAssertNotNil(next["--provider"])
        XCTAssertNotEqual(next["--account"] == nil, next["--unassigned-account"] == nil)
        let clicked = try screen(next, feeds)
        XCTAssertEqual(try total(clicked)["total"] as? Int, row["total"] as? Int)
      }
    }
    let account = try screen(fixture("model", ["--account": "CC", "--machine": north]), feeds)
    XCTAssertEqual(try scope(account)["excludedUnlinkedRecords"], 2)
    XCTAssertEqual(try total(account)["state"] as? String, "partial")
    XCTAssertEqual(try total(account)["total"] as? Int, 40)
  }

  func testPartialCoverageAndRevocationDoNotInventIdentityOrDoubleCountMinutes() throws {
    var expired = item(7, modelID: model, sessionID: session, helperID: helper)
    expired.expiresAt = minute + 180
    let feeds = [north: [item(20, modelID: model, sessionID: session, helperID: helper),
                         item(11, modelID: model, sessionID: session, conflict: true),
                         item(13, modelID: model, sessionID: session),
                         item(2), item(3, authorized: false), expired,
                         item(2000, offset: 120), item(4000, offset: -60)],
                 south: [item(5000, modelID: model, sessionID: session, helperID: helper)]]
    for blocked in ["clock-skew", "revoked"] {
      let states = [north: "stale", south: blocked]
      let panel = try screen(fixture("helper"), feeds, states: states)
      let coverage = try scope(panel)
      XCTAssertEqual(coverage["scopeRecords"], 6)
      XCTAssertEqual(coverage["detailRecords"], 4)
      XCTAssertEqual(coverage["aggregateOnlyRecords"], 2)
      XCTAssertEqual(coverage["observedMinutes"], 1)
      XCTAssertEqual(coverage["firstMinute"], minute)
      XCTAssertEqual(coverage["lastMinute"], minute)
      XCTAssertEqual(coverage["missingModelRecords"], 1)
      XCTAssertEqual(coverage["conflictingHelperRecords"], 1)
      XCTAssertEqual(coverage["offlineRecords"], 6)
      XCTAssertEqual(try total(panel)["total"] as? Int, 56)
      XCTAssertEqual(try total(panel)["state"] as? String, "partial")
      let selection = try rows(panel)
      XCTAssertEqual(selection.count, 2)
      let linked = try XCTUnwrap(selection.first { $0["unassigned"] as? Bool == false })
      XCTAssertEqual(linked["total"] as? Int, 20)
      XCTAssertEqual(try destination(linked)["--helper"], session + "/" + helper)
      let other = try XCTUnwrap(selection.first { $0["unassigned"] as? Bool == true })
      XCTAssertEqual(other["total"] as? Int, 36)
      XCTAssertEqual(try destination(other)["--unassigned-helper"], "")
      for row in selection {
        let clicked = try screen(destination(row), feeds, states: states)
        XCTAssertEqual(try total(clicked)["total"] as? Int, row["total"] as? Int)
      }
      let page = try controls(panel)
      for key in ["json", "csv"] {
        let text = try XCTUnwrap(page[key] as? String)
        for forbidden in [north, south, model, session, helper, "north", "south", "--helper"] {
          XCTAssertFalse(text.contains(forbidden))
        }
        XCTAssertTrue(text.contains("aggregateOnlyRecords"))
        XCTAssertTrue(text.contains("unassigned"))
      }
    }
  }

  func testDetailFiltersRequireExactOpaqueKeysAndWholeMinutes() throws {
    for extra in [["--session": session, "--unassigned-session": ""],
                  ["--unassigned-account": "", "--account": "CC"],
                  ["--unassigned-model": "", "--exact-model": model],
                  ["--helper": session + "/" + helper, "--session": north],
                  ["--helper": helper], ["--helper": session + "/" + helper, "--unassigned-session": ""],
                  ["--session": session.uppercased()], ["--exact-model": "local-model"],
                  ["--metric": "memory-bytes", "--session": session]] {
      XCTAssertThrowsError(try AnalyticsQuery(flags(fixture("model", extra)), now: minute + 180))
    }
    let feeds = [north: [item(10, modelID: model), item(30, modelID: model, offset: 60)]]
    let panel = try screen(fixture("model", ["--since": String(minute + 1)]), feeds)
    XCTAssertEqual(try total(panel)["total"] as? Int, 30)
    XCTAssertEqual(try scope(panel)["scopeRecords"], 1)
    XCTAssertEqual(try rows(panel, "heatmap").first?["total"] as? Int, 30)
    let hour = try screen(fixture("model", ["--hour": "16"]), feeds)
    XCTAssertEqual(try scope(hour)["scopeRecords"], 0)
    XCTAssertTrue(try rows(hour).isEmpty)
    XCTAssertNil(try controls(hour)["detailExpiresAt"])
  }

  private func sync(_ transport: @escaping FleetExchange.Transport, now: Int, end: Int) throws {
    let options = try FleetControlCommand.Options(["sync", "studio", "--sync", "details",
                                                   "--since", String(end - 1200), "--until", String(end)])
    let reply = try FleetSync.run(options, now: now, transport: transport)
    XCTAssertEqual(reply["detailCoverage"] as? String, "complete")
  }

  private func seed(_ remote: EngineContext, end: Int) throws {
    try EngineContext.$active.withValue(remote) {
      try ensureSupport()
      let db = try Archive(write: true)
      func response(_ time: Int, _ total: Int, other: Bool = false) -> Fact {
        Fact(time: time, source: 1, model: other ? "private-second" : "private-first",
             session: other ? "CC-another" : "CC-confidential",
             counts: Counts(fresh: total - 3, cached: 1, output: 2))
      }
      let events = [("prior", response(end-710, 5)), ("prior-child", response(end-709, 7)),
                    ("direct", response(end-110, 20)), ("child", response(end-109, 30)),
                    ("other", response(end-108, 10, other: true)), ("later", response(end, 1000))]
      try db.save(events, changes: [:], samples: [], names: ["CC-confidential": "private-title"],
                  helperLinks: [(1, "prior-child", "CC-confidential", "private-helper"),
                                (1, "child", "CC-confidential", "private-helper")])
      try db.saveCoverage(IndexResult(now: end-60), changed: true)
    }
  }

  private func livePage(_ selection: Options, now: Int) throws -> Row {
    try EngineRouter.query(["analytics", "workspace", "--labels"] + flags(selection), now: now)
  }

  private func serialized(_ data: Row) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: data, options: .sortedKeys), as: UTF8.self)
  }

  /// Exercise both the SwiftUI request and the same serialized request used
  /// by Qt. The CLI and exports must never carry the visible opaque IDs.
  private func checkBothClients(_ page: Row, selection: Options, now: Int, target: String) throws {
    let local = try controls(page)
    let args = ["analytics", "workspace", "--labels"] + flags(selection)
    let context: Row = ["home": home.path, "storage": support.path, "accounts": []]
    let packet: Row = ["schema": 1, "context": context, "args": args]
    let qt = try EngineBridge.reply(JSONSerialization.data(withJSONObject: packet))
    XCTAssertEqual(try serialized(page), try serialized(qt))
    let replay = try XCTUnwrap(local["replay"] as? Row)
    let command = try XCTUnwrap(replay["arguments"] as? [String])
    let json = try XCTUnwrap(local["json"] as? String)
    let csv = try XCTUnwrap(local["csv"] as? String)
    XCTAssertEqual(try serialized(EngineRouter.query(command, now: now)), json)
    XCTAssertEqual(try EngineRouter.command(Array(command.dropLast()) + ["--csv"], now: now).0, csv)
    XCTAssertFalse(try serialized(page).contains("private-"))
    XCTAssertFalse(try serialized(page).contains("CC-confidential"))
    for hidden in [target, "studio", "CC-confidential", "private-", "--exact-model", "--session", "--helper"] {
      XCTAssertFalse((csv + json).contains(hidden))
    }
    for token in command + (try rows(page)).flatMap({ $0["drill"] as? [String] ?? [] }) {
      for component in token.components(separatedBy: "/") where FleetID.valid(component) {
        XCTAssertFalse((csv + json).contains(component))
      }
    }
  }

  func testPairedSyncFullDrillReplayOfflineReconnectAndExpiry() throws {
    let now = epoch(), end = now / 60 * 60
    try FleetDetailFixture.paired(now: now) { remote, _, target, transport in
      try seed(remote, end: end)
      try sync(transport, now: now, end: end)
      var current = ["--fleet": "", "--by": "machine", "--timezone": "UTC", "--compare": "",
                     "--since": String(end - 600), "--until": String(end)]
      let baseline = current
      var modelScope = Options()
      for (group, expected) in [("machine",60), ("provider",60), ("account",60),
                                ("model",60), ("session",50), ("helper",50), ("hour",30)] {
        let page = try livePage(current, now: now)
        XCTAssertEqual(page["by"] as? String, group)
        XCTAssertEqual(try total(page)["total"] as? Int, expected)
        let previous = try XCTUnwrap(total(page)["previous"] as? Row)
        XCTAssertEqual(previous["total"] as? Int, group == "hour" ? 7 : 12)
        let first = try XCTUnwrap(rows(page).first)
        if group == "model" {
          XCTAssertEqual(try rows(page).count, 2)
          let destination = try destination(first)
          XCTAssertEqual(destination["--machine"], target)
          XCTAssertEqual(destination["--provider"], "Claude")
          XCTAssertEqual(destination["--account"], "CC")
          XCTAssertTrue(FleetID.valid(destination["--exact-model"] ?? ""))
          modelScope = destination
          let fallback = try XCTUnwrap(controls(page)["detailFallback"] as? Options)
          XCTAssertEqual(fallback["--by"], "account")
          XCTAssertEqual(try controls(page)["detailExpiresAt"] as? Int, now + 3600)
        }
        if group == "helper" {
          let cell = try XCTUnwrap(rows(page, "heatmap").first { $0["total"] as? Int == 50 })
          let narrowed = try livePage(destination(cell), now: now)
          XCTAssertEqual(try total(narrowed)["total"] as? Int, 50)
          XCTAssertEqual(try rows(page).compactMap { $0["total"] as? Int }, [30, 20])
          let key = try XCTUnwrap(destination(first)["--helper"])
          XCTAssertEqual(key.components(separatedBy: "/").first, current["--session"])
        }
        try checkBothClients(page, selection: current, now: now, target: target)
        current = try destination(first)
      }
      let opaque = try XCTUnwrap(modelScope["--exact-model"])
      _ = try EngineRouter.query(["analytics", "save", "specific"] + flags(modelScope), now: now)
      let offline = now + 181
      let stale = try livePage(modelScope, now: offline)
      XCTAssertEqual(try total(stale)["total"] as? Int, 50)
      XCTAssertEqual(try scope(stale)["offlineRecords"], 3)
      XCTAssertTrue((stale["warnings"] as? [String] ?? []).contains { $0.contains("stale") })
      let cached = try livePage(baseline, now: offline)
      XCTAssertEqual(try rows(cached).first?["hostState"] as? String, "stale")
      let peer = FleetPeer(host: "studio", windows: false, models: false)
      let lastReport = try XCTUnwrap(MachineReport.read(FleetHub.file(peer)))
      XCTAssertEqual(FleetSummary([lastReport], now: offline).tokens, 0)
      let back = offline + 60
      try FleetHub.save(FleetFixtures.report("studio", back, id: target), for: peer)
      try sync(transport, now: back, end: end)
      let restored = try livePage(modelScope, now: back)
      XCTAssertEqual(try scope(restored)["offlineRecords"], 0)
      XCTAssertEqual(try total(restored)["total"] as? Int, 50)
      XCTAssertEqual(try total(livePage(baseline, now: back))["total"] as? Int, 60)
      let expired = now + 3600
      var allModels = baseline
      allModels["--by"] = "model"
      let redacted = try livePage(allModels, now: expired)
      XCTAssertEqual(try total(redacted)["total"] as? Int, 60)
      XCTAssertEqual(try scope(redacted)["aggregateOnlyRecords"], 3)
      XCTAssertEqual(try rows(redacted).first?["unassigned"] as? Bool, true)
      XCTAssertNil(try controls(redacted)["detailExpiresAt"])
      XCTAssertFalse(try serialized(redacted).contains(opaque))
      let saved = try EngineRouter.query(["analytics", "open", "specific", "--labels"], now: expired)
      XCTAssertNil(saved["options"])
      XCTAssertFalse(try serialized(saved).contains(opaque))
      XCTAssertThrowsError(try livePage(modelScope, now: expired))
    }
  }

  func testRevokedEnrollmentExcludesDetailedAndAggregateRowsBeforeGrantExpiry() throws {
    let now = epoch(), end = now / 60 * 60
    try FleetDetailFixture.paired(now: now) { remote, _, _, transport in
      try seed(remote, end: end)
      try sync(transport, now: now, end: end)
      var options = ["--fleet": "", "--by": "model", "--since": String(end - 600), "--until": String(end)]
      let first = try XCTUnwrap(rows(livePage(options, now: now)).first)
      let detail = try destination(first)
      _ = try FleetControlCommand.run(["revoke", "studio", "--apply"], now: now + 1)
      for group in ["provider", "account", "model", "session", "helper"] {
        options["--by"] = group
        let page = try livePage(options, now: now + 1)
        XCTAssertTrue(try rows(page).isEmpty)
        XCTAssertEqual(try total(page)["records"] as? Int, 0)
        XCTAssertTrue(try rows(page, "heatmap").isEmpty)
      }
      XCTAssertThrowsError(try livePage(detail, now: now + 1))
    }
  }
}
