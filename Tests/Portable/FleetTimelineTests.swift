import Foundation
import XCTest
@testable import AgentMeterEngine

enum FleetFixtures {
  static let north = String(repeating: "1", count: 32)
  static let south = String(repeating: "2", count: 32)

  static func isolated<T>(_ test: () throws -> T) throws -> T {
    let root = fm.temporaryDirectory.appendingPathComponent("fleet-test-" + FleetID.make(), isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let ctx = EngineContext(home: root, support: EngineContext.location(root), sources: Source.defaults)
    return try EngineContext.$active.withValue(ctx) {
      try ensureSupport()
      return try test()
    }
  }

  static func impact(_ time: Int) -> Impact {
    let load = Load(t: time, seconds: 5, cores: 8, physical: 1234, systemCPU: 40,
                    swap: nil, thermal: "Unknown", diskRead: nil, diskWrite: nil,
                    cpu: 200, memory: 400, written: 150, direct: nil, children: nil,
                    other: nil, visible: 1, sampled: 1)
    let row = ImpactRow(id: 19, parent: 1, root: 19, name: "private-name", provider: "Codex",
                        child: false, cpu: 200, memory: 400, read: nil, written: 150)
    return Impact(load: load, rows: [row], notes: ["private-note"])
  }

  static func report(_ alias: String, _ time: Int, id: String? = north) -> MachineReport {
    var sample = MachineReport(name: alias, platform: "Linux", sample: impact(time))
    sample.machineID = id
    sample.tools = [FleetTool(id: "Codex", input: 4, cached: 5, output: 1, records: 1)]
    return sample
  }
}

final class FleetTimelineTests: XCTestCase {
  func testRoutesDeduplicateIdentityAndRetainLegacyFallback() throws {
    try FleetFixtures.isolated {
      let now = epoch()
      let direct = FleetFixtures.report("desktop", now - 12)
      let folder = FleetFixtures.report("studio", now)
      var inventory = MachineReport.merge(.init(items:[direct]), .init(items:[folder]), now:now)
      XCTAssertEqual(inventory.items.map(\.id), ["desktop"])
      XCTAssertEqual(inventory.connections, ["desktop":"ssh"])
      inventory.insert(folder, via: "hub:lab", now: now)
      XCTAssertEqual(inventory.ignored, 2)
      XCTAssertEqual(FleetSummary(inventory.items, now: now).tokens, 10)
      inventory = MachineReport.merge(.init(items:[direct]), .init(items:[folder]), now:now + 141)
      XCTAssertEqual(inventory.items.map(\.id), ["studio"])
      XCTAssertEqual(inventory.connections, ["studio":"folder"])
      let conflict = FleetFixtures.report("studio", now, id: FleetFixtures.south)
      inventory.insert(conflict, via: "hub:lab", now: now)
      XCTAssertTrue(inventory.unavailable)
      XCTAssertEqual(inventory.items.first?.machineID, FleetFixtures.north)

      let legacy = FleetFixtures.report("studio", now, id:nil)
      let unique = FleetFixtures.report("other", now, id:nil)
      inventory = MachineReport.merge(.init(items:[legacy]), .init(items:[legacy,unique]), now:now)
      XCTAssertEqual(inventory.items.count, 2)
      XCTAssertEqual(inventory.ignored, 1)

      var bad = direct
      bad.machineID = "../path"
      XCTAssertFalse(bad.valid)
      bad.machineID = nil
      bad.agentMeterVersion = "1.2.3\\n"
      XCTAssertFalse(bad.valid)
    }
  }

  func testPersistentHistoryRestartGapsAndReplay() throws {
    try FleetFixtures.isolated {
      let now = epoch() / 60 * 60
      let start = now - 7200
      let first = FleetFixtures.report("one", start)
      var recent = FleetFixtures.report("two", now)
      recent.history = [[now - 120, 0, -1, 0, -1], [now - 60, 800, 200, -1, -1], recent.point]
      let firstBatch = MachineReport.Inventory(items:[first], connections:["one":"ssh"])
      try FleetTimeline.record(firstBatch, now: start)
      let recentBatch = MachineReport.Inventory(items:[recent], connections:["two":"ssh"])
      try FleetTimeline.record(recentBatch, now: now)
      try FleetTimeline.record(recentBatch, now: now)
      try FleetTimeline.record(firstBatch, now: now)
      func load(_ until: Int, at: Int) throws -> FleetTimeline.Host {
        let rows = try FleetTimeline.hosts(now: at, since:start, until:until,
                                           file:FleetTimeline.file, inventory:.init(), peers:[], policy:nil)
        XCTAssertEqual(rows.count, 1)
        return try XCTUnwrap(rows.first)
      }
      let all = try load(now + 1, at:now)
      XCTAssertEqual(all.id, "two")
      XCTAssertEqual(all.timestamp, now)
      XCTAssertEqual(all.history, [first.point] + (recent.history ?? []))
      XCTAssertEqual(all.state, "fresh")
      XCTAssertEqual(try load(now, at:now).timestamp, now - 60)
      XCTAssertEqual(try load(start + 1, at:start).timestamp, start)
      XCTAssertEqual(try load(now + 152, at:now + 151).state, "stale")
      let late = FleetFixtures.report("three", now + FleetTimeline.retention + 60, id:FleetFixtures.south)
      try FleetTimeline.record(.init(items:[late]), now:late.timestamp)
      let after = try FleetTimeline.hosts(now:late.timestamp, since:start, until:late.timestamp+1,
                                          file:FleetTimeline.file, inventory:.init(), peers:[], policy:nil)
      XCTAssertEqual(after.map(\.id), ["three"])
      XCTAssertEqual(after.first?.history, [late.point])
    }
  }

  func testOfflineMachineAndNoWritesOnQueries() throws {
    try FleetFixtures.isolated {
      let now = epoch()
      let peer = FleetPeer(host: "demo", windows: false, models: false)
      try FleetHub.add(peer)
      XCTAssertFalse(fm.fileExists(atPath:FleetTimeline.file.path))
      let list = try FleetControlCommand.run([], now:now)
      let rows = try XCTUnwrap(list["rows"] as? [[String:Any]])
      XCTAssertEqual(rows.first?["state"] as? String, "missing")
      XCTAssertEqual(rows.first?["controlRoute"] as? Bool, false)
      XCTAssertFalse(fm.fileExists(atPath:FleetTimeline.file.path))
      XCTAssertFalse(fm.fileExists(atPath:FleetPolicy.file.path))
      var sample = FleetFixtures.report("demo", now)
      sample.tools = nil
      try FleetHub.save(sample, for: peer)
      let hosts = try FleetTimeline.hosts(now:now, since:now - 60, until:now + 1)
      XCTAssertEqual(hosts.first?.state, "partial")
      XCTAssertEqual(hosts.first?.history, [sample.point])
      let future = FleetFixtures.report("demo", now + 20)
      let skew = try FleetTimeline.hosts(now:now, since:now - 60, until:now + 1, file:FleetTimeline.file,
                                         inventory:.init(items:[future]), peers:[peer], policy:nil)
      XCTAssertEqual(skew.first?.state, "clock-skew")
      XCTAssertFalse(skew.first?.history.contains(future.point) ?? true)
      XCTAssertEqual(try FleetTimeline.usage(key:"legacy:demo",since:0,until:now).count, 0)
    }
  }

  func testBackoffPausingAndRevocationPrecedeTransport() throws {
    try FleetFixtures.isolated {
      let peer = FleetPeer(host:"demo", windows:false, models:false)
      try FleetHub.add(peer)
      let now = epoch()
      var retry: FleetRetry?
      for delay in [60, 120, 240, 480, 900, 900, 900] {
        retry = FleetRetry.next(previous:retry, success:false, now:now, cadence:60)
        XCTAssertEqual(retry?.next, now + delay)
        XCTAssertTrue(retry?.delayed(at:now + delay - 1) ?? false)
        XCTAssertFalse(retry?.delayed(at:now + delay) ?? true)
      }
      let ok = FleetRetry.next(previous:retry, success:true, now:now, cadence:180)
      XCTAssertEqual(ok.failures, 0)
      XCTAssertEqual(ok.next, now + 180)
      try FleetRetry.record(peer, success:false, now:now, cadence:60)
      XCTAssertTrue(FleetRetry.load(peer)?.delayed(at:now) ?? false)
      try FleetHub.pause(peer, true)
      XCTAssertNil(FleetRetry.load(peer))
      try FleetHub.pause(peer, false)
      var policy = FleetPolicy()
      let device = FleetDevice(machineID:FleetFixtures.north, role:.observer, channel:"demo",
                               revision:FleetID.make(), tags:["test"], revoked:true)
      policy.devices[peer.id] = device
      try policy.save()
      let blocked = FleetFixtures.report(peer.id, now)
      XCTAssertFalse(policy.accepts(blocked))
      XCTAssertFalse(policy.accepts(FleetFixtures.report("alias", now)))
      XCTAssertThrowsError(try FleetHub.save(blocked, for:peer))
      XCTAssertFalse(fm.fileExists(atPath:FleetHub.file(peer).path))
      let host = try FleetTimeline.hosts(now:now,since:now-60,until:now+1).first
      XCTAssertEqual(host?.state, "revoked")
      XCTAssertTrue(host?.history.isEmpty ?? false)
    }
  }

  func testQtReportUsesSameMeterAndFiltersPrivateFields() throws {
    try FleetFixtures.isolated {
      let now = epoch()
      let impact = FleetFixtures.impact(now)
      let history = History()
      history.tick(now)
      history.record("secret-id",0,"private-model","CX-private-session",now,Counts(fresh:3,cached:8,output:9))
      let meter = history.snapshot().meter
      let payload: [String:Any] = ["fleetAction":"report", "name":"test", "timestamp":now,
        "cores":8, "sampleSeconds":5.0, "platform":"Linux", "models":false, "snapshot":true,
        "impact":try JSONSerialization.jsonObject(with:JSONEncoder().encode(impact)),
        "meter":try JSONSerialization.jsonObject(with:JSONEncoder().encode(meter))]
      let result = try FleetControlCommand.run([], now:now, payload:payload)
      let data = try JSONSerialization.data(withJSONObject: result)
      let text = String(decoding:data,as:UTF8.self)
      XCTAssertFalse(text.contains("private-"))
      XCTAssertFalse(text.contains("secret-id"))
      let row = try JSONDecoder().decode(MachineReport.self, from:data)
      XCTAssertNil(row.machineID)
      XCTAssertNotNil(row.agentMeterVersion)
      XCTAssertEqual(row.aiCPUPercent,25)
      XCTAssertEqual(row.tools?.first?.total,20)
      XCTAssertEqual(row.readings?["usage"]?.first?.values["cached"],8)
      var additional = result
      additional["private-note"] = "drop"
      let filtered = try FleetBridge.respond(["fleetAction":"decode","report":additional], now:now)
      XCTAssertNil((filtered["report"] as? [String: Any])?["private-note"])
      XCTAssertNil((filtered["report"] as? [String: Any])?["readings"])
      XCTAssertEqual(filtered["tokens"] as? Int,20)
    }
  }
}
