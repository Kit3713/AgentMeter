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
  func testConnectionMetadataSkipsUsageButPreservesReportsFolderAndProfiles() throws {
    try FleetFixtures.isolated {
      let command: [String:Any] = ["fleetAction":"command","arguments":["list"]]
      XCTAssertTrue(EngineBridge.fleetMetadataOnly(["manage"],payload:command,folder:true))
      XCTAssertTrue(EngineBridge.fleetMetadataOnly(["manage","identity"],payload:[:],folder:true))
      XCTAssertTrue(EngineBridge.fleetMetadataOnly(["manage","list"],payload:[:],folder:false))
      XCTAssertFalse(EngineBridge.fleetMetadataOnly(["manage","list"],payload:[:],folder:true))
      for action in ["watchHistory","report","phone","inventory","recordFolder","poll"] {
        XCTAssertFalse(EngineBridge.fleetMetadataOnly(["manage"],payload:["fleetAction":action],folder:true))
      }
      let dir = home.appendingPathComponent("reports")
      try fm.createDirectory(at:dir,withIntermediateDirectories:true)
      let report=FleetFixtures.report("studio",epoch())
      try JSONEncoder().encode(report).write(to:dir.appendingPathComponent("studio.agentmeter.json"))
      let context:[String:Any] = ["home":home.path, "accounts":[], "storage":support.path, "fleetFolder":dir.path]
      func bridge(_ args:[String], _ payload:[String:Any]) throws -> [String:Any] {
        let request:[String:Any] = ["schema":1,"args":args,"context":context,"payload":payload]
        return try EngineBridge.reply(JSONSerialization.data(withJSONObject:request))
      }
      let peer = FleetPeer(host:"fixture",windows:false,models:false)
      try FleetHub.add(peer)
      try FleetHub.pause(peer,true)
      let reply = try bridge(["manage"], command)
      let result = try XCTUnwrap(reply["result"] as? [String:Any])
      let connections = try XCTUnwrap(result["connections"] as? [[String:Any]])
      XCTAssertEqual(connections.first?["paused"] as? Bool,true)
      let inventory = try bridge(["manage","list"], [:])
      let rows = try XCTUnwrap(inventory["rows"] as? [[String:Any]])
      XCTAssertTrue(rows.contains(where: { ($0["host"] as? String) == "studio" }))
      XCTAssertFalse(fm.fileExists(atPath:Archive.file.path))
    }
  }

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
                                           file:FleetTimeline.file, inventory:.init(), peers:[], policy:nil, replay:true)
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

  func testCachedAndQtReportsRequireCurrentProfileIdentities() throws {
    try FleetFixtures.isolated {
      let now = epoch()
      func context(_ key:String) -> EngineContext {
        let profile = Source(label:"Studio",key:key,kind:0,path:"~/studio/sessions",enabled:true)
        return EngineContext(home:home,support:support,sources:Source.defaults + [profile])
      }
      let first=context("P1"), replacement=context("P2")
      func snapshot() -> Meter {
        let history=History()
        history.tick(now)
        history.record("private",5,"demo","session",now,Counts(fresh:30,output:12))
        return history.snapshot().meter
      }
      let meter = EngineContext.$active.withValue(first) { snapshot() }
      let impact = FleetFixtures.impact(now)
      try JSONEncoder().encode(meter).write(to:cache)
      try JSONEncoder().encode(impact).write(to:Impact.file)
      func report(_ input: Meter, at:Int) throws -> MachineReport {
        let payload:[String:Any] = ["fleetAction":"report","name":"test","timestamp":now,"snapshot":true,
          "cores":8,"sampleSeconds":5.0,"platform":"Linux",
          "impact":try JSONSerialization.jsonObject(with:JSONEncoder().encode(impact)),
          "meter":try JSONSerialization.jsonObject(with:JSONEncoder().encode(input))]
        let document = try FleetBridge.respond(payload,now:at)
        return try JSONDecoder().decode(MachineReport.self,from:JSONSerialization.data(withJSONObject:document))
      }
      try EngineContext.$active.withValue(first) {
        XCTAssertEqual(MachineReport.cachedMeter(now:now)?.profileKeys,keys)
        XCTAssertEqual(try report(meter,at:now).readings?["usage"]?.first?.account,"P1")
        XCTAssertThrowsError(try report(meter,at:now+91))
        var malformed=meter
        malformed.week.removeLast()
        XCTAssertThrowsError(try report(malformed,at:now))
        let noon = midnight(now) + 43_200
        for delta in [-91,-90,5,6] {
          var sample=meter
          sample.updated=noon+delta
          XCTAssertEqual(MachineReport.currentMeter(sample,now:noon),(-90...5).contains(delta))
        }
        var yesterday=meter
        yesterday.updated=midnight(now)-1
        XCTAssertFalse(MachineReport.currentMeter(yesterday,now:midnight(now)))
      }
      try EngineContext.$active.withValue(replacement) {
        XCTAssertEqual(meter.today.count,sources.count)
        XCTAssertNil(MachineReport.cachedMeter(now:now))
        XCTAssertThrowsError(try report(meter,at:now))
        #if os(macOS) || os(Linux)
        try HubRole.set("station",phone:false,share:true)
        let done = DispatchSemaphore(value:0)
        Aggregator.shared.tick(gui:true) { state in
          XCTAssertEqual(state,"Waiting for a local sample")
          done.signal()
        }
        XCTAssertEqual(done.wait(timeout:.now()+5),.success)
        XCTAssertFalse(fm.fileExists(atPath:HubRole.local.path))
        #endif
        XCTAssertEqual(try report(snapshot(),at:now).readings?["usage"]?.first?.account,"P2")
      }
    }
  }
}

extension FleetTimelineTests {
  func testReportClockToleranceResolutionAndArchiveAliasCollision() throws {
    try FleetFixtures.isolated {
      let now = epoch()
      let old = FleetFixtures.report("retired",now-60)
      try FleetTimeline.record(.init(items:[old]),now:now)
      let peer = FleetPeer(host:old.id,windows:false,models:false)
      func hosts(_ t: Int, replay: Bool = false) throws -> [FleetTimeline.Host] {
        var inventory = MachineReport.Inventory()
        inventory.insert(FleetFixtures.report("active",t),via:"folder",now:now)
        return try FleetTimeline.hosts(now:now,since:now-500,until:now+1,file:FleetTimeline.file,
                                       inventory:inventory,peers:[peer],policy:nil,replay:replay)
      }
      for offset in [1,10] {
        let list = try hosts(now+offset)
        XCTAssertEqual(list.map(\.id),["active"])
        XCTAssertEqual(list.first?.state,"fresh")
        XCTAssertEqual(list.first?.timestamp,now+offset)
        XCTAssertEqual(list.first?.history,[old.point])
      }
      XCTAssertEqual(try hosts(now+11).first?.state,"clock-skew")
      XCTAssertEqual(try hosts(now+11,replay:true).first?.timestamp,now-60)
      let records = [FleetFixtures.report("one",now),FleetFixtures.report("two",now)]
      for row in records {
        let registration = FleetPeer(host:row.id,windows:false,models:false)
        try FleetHub.add(registration)
        try FleetHub.save(row,for:registration)
      }
      let result = try FleetHub.response(["--host","two"],now:now)
      XCTAssertEqual(result["fresh"] as? Int,1)
      XCTAssertEqual(result["missing"] as? [String],[])
      XCTAssertEqual(try FleetTimeline.hosts(now:now,since:now-600,until:now+1).count,1)
    }
  }

  func testOutOfRangeCPUStaysLocalAndLeavesOtherReadingsUsable() throws {
    try FleetFixtures.isolated {
      var impact = FleetFixtures.impact(epoch())
      impact.load.cpu = 1200
      impact.rows[0].cpu = 1200
      impact.load.systemCPU = 101
      impact.rows[0].provider = "Ollama"
      let meter = History().snapshot().meter
      var row = MachineReport(name:"worker",platform:"Linux",sample:impact)
      row.enrich(impact,meter:meter)
      row.capture(impact,meter,false)
      XCTAssertEqual(impact.load.machineShare,150)
      XCTAssertTrue(row.valid)
      XCTAssertEqual(row.aiMemoryBytes,400)
      XCTAssertNil(row.aiCPUPercent)
      XCTAssertNil(row.systemCPUPercent)
      XCTAssertNil(row.runtimeCPUPercent)
      XCTAssertNil(row.tools?.first?.cpuPercent)
      XCTAssertNil(row.readings?["processes"]?.first?.values["cpuPct"])
      XCTAssertEqual(row.point,[impact.load.t,-1,400,30,-1])
      XCTAssertTrue(FleetID.validVersion("0.7.0-alpha.1"))
      XCTAssertTrue(FleetID.validVersion("0.7.0+beta.4"))
      XCTAssertFalse(FleetID.validVersion("0.7.0-alpha/slot"))
      XCTAssertFalse(FleetID.validVersion("0.7.0.."))
    }
  }
}
