import Foundation
import XCTest
@testable import AgentMeterEngine

/// Synthetic power, two isolated profiles and an in-memory Fleet transport.
/// No sensor, reporting connection or installed archive is accessed.
final class FleetPowerSourceTests:XCTestCase {
  typealias Row = ObjectMap
  typealias Options = FleetControlCommand.Options
  typealias Evidence = FleetInspection.PowerEvidence
  typealias Sensor = PowerSample.SystemSensor
  let now = 1_800_000_000
  private let keys:Set<String> = ["systemSensor","averagingMilliseconds","sensorSeconds","sensorFraction","taskCPUW","taskCPUWh"]

  // Retain the exact previous enum here. A new unsupported raw value would
  // invalidate the entire containing archive row or direct machine report.
  private enum PreviousSource:String,Decodable { case device,battery,modeled,calibrated,mixed }
  private struct PreviousPower:Decodable {
    let source:PreviousSource
    let systemW:Double
  }
  private struct PreviousReading:Decodable {
    let power:PreviousPower?
    let powerEnergy:PreviousEnergy?
  }
  private struct PreviousEnergy:Decodable {
    let sources:[PreviousSource]
    let seconds:Double
    let systemWh:Double
  }
  private struct PreviousInspection:Decodable {
    let data:Data
    let resourceScope:Bool?
  }

  private func sensor(_ platform:String) -> Sensor {
    switch platform {
    case "macOS": return .appleSMC
    case "Windows": return .windowsPMI
    default: return .linuxACPI
    }
  }
  private func direct(_ platform:String) -> PowerSample {
    var power = PowerSample(systemW:72,source:.device,localW:9,clientW:3,localChildW:2,clientChildW:4)
    power.systemSensor = sensor(platform)
    if platform != "macOS" { power.averagingMilliseconds = 2_000 }
    return power
  }
  private func sample(_ watts:PowerSample,_ t:Int,seconds:Double = 10) -> Impact {
    var value = FleetFixtures.impact(t)
    value.load.seconds = seconds
    value.load.power = watts
    return value
  }
  private func evidence(_ row:Row) throws -> Evidence {
    try JSONDecoder().decode(Evidence.self,from:JSONSerialization.data(withJSONObject:row))
  }
  private func legacy(_ page:FleetInspection) throws -> Row {
    let older = try JSONDecoder().decode(PreviousInspection.self,from:JSONEncoder().encode(page))
    XCTAssertEqual(older.resourceScope,true)
    let payload = try XCTUnwrap(JSONSerialization.jsonObject(with:older.data) as? Row)
    XCTAssertTrue(keys.isDisjoint(with:payload.keys))
    for name in ["power","powerEnergy"] {
      if let item = payload[name] as? Row { XCTAssertTrue(keys.isDisjoint(with:item.keys)) }
    }
    // This is the same exact-key check older controllers use on data.
    let projected = try FleetToolReports.checked(page.query,payload,at:page.sampledAt)
    let prior = try JSONDecoder().decode(PreviousReading.self,from:older.data)
    if let p = prior.power { XCTAssertEqual(p.systemW,72); XCTAssertEqual(p.source,.device) }
    if let e = prior.powerEnergy { XCTAssertFalse(e.sources.isEmpty); XCTAssertGreaterThan(e.seconds,0) }
    return projected
  }

  func testDirectSourcesPreserveLegacyReportsAndRollupUnits() throws {
    try FleetFixtures.isolated {
      let query = FleetToolQuery(name:.impactLive)
      let historical = try FleetToolQuery(Options(["inspect","studio","impact","--since","1h"]),now:now)
      for platform in ["macOS","Windows","Linux"] {
        var power = direct(platform)
        if platform == "macOS" { power.taskCPUW = 15 }
        let instant = sample(power,now)
        let before = try JSONDecoder().decode(PreviousReading.self,from:JSONEncoder().encode(instant.load))
        XCTAssertEqual(before.power?.source,.device)
        var machine = MachineReport(name:"reporter",platform:platform,sample:instant)
        var history = [[Int]]()
        machine.includePowerHistory(&history)
        XCTAssertEqual(history,[[now,72_000,9_000,3_000,6_000]])
        var energy = PowerEnergy(from:now-3_599,until:now+1)
        energy.add(instant.load)
        machine.powerEnergy = energy
        XCTAssertTrue(machine.valid)
        let other = platform == "macOS" ? "Linux":"macOS"
        var mismatch = machine
        mismatch.power = direct(other)
        XCTAssertFalse(mismatch.valid)
        var cross = PowerEnergy(from:energy.from,until:energy.until)
        cross.add(sample(direct(other),now).load)
        mismatch = machine
        mismatch.powerEnergy = cross
        XCTAssertFalse(mismatch.valid)
        let old = try JSONDecoder().decode(PreviousReading.self,from:JSONEncoder().encode(machine))
        XCTAssertEqual(old.power?.systemW,72)
        XCTAssertEqual(old.powerEnergy?.sources,[.device])
        XCTAssertEqual(try XCTUnwrap(old.powerEnergy?.systemWh),0.2,accuracy:1e-8)
        var projected:Row = ["power":power.json,"asOf":now,"sampleSeconds":10]
        let mark = try XCTUnwrap(Evidence.extract(from:&projected,query:query,platform:platform))
        XCTAssertTrue(mark.matches(query,platform:platform))
        XCTAssertFalse(mark.matches(query,platform:platform == "macOS" ? "Linux":"macOS"))
        XCTAssertFalse(mark.matches(historical,platform:platform))
        XCTAssertEqual(mark.systemSensor,sensor(platform))
        XCTAssertEqual(mark.taskCPUW,power.taskCPUW)
        XCTAssertEqual(mark.averagingMilliseconds,power.averagingMilliseconds)
        let previous = try XCTUnwrap(PowerSample.checked(projected["power"]))
        XCTAssertNil(previous.systemSensor)
        XCTAssertNil(previous.taskCPUW)
        XCTAssertEqual(previous.systemW,power.systemW)
        XCTAssertEqual(previous.aiW,power.aiW)
        try Evidence.restore(mark,in:&projected,query:query)
        XCTAssertEqual(PowerSample.checked(projected["power"]),power)
        var interval:Row = ["from":energy.from,"until":energy.until,"powerEnergy":energy.json]
        let summary = try XCTUnwrap(Evidence.extract(from:&interval,query:historical,platform:platform))
        XCTAssertEqual(summary.sensorSeconds,10)
        XCTAssertEqual(summary.taskCPUWh,power.taskCPUW.map { $0*10/3600 })
        XCTAssertEqual(summary.systemSensor,power.systemSensor)
        XCTAssertNil(summary.averagingMilliseconds)
        XCTAssertFalse(summary.matches(query,platform:platform))
        try Evidence.restore(summary,in:&interval,query:historical)
        let restored = try XCTUnwrap(PowerEnergy.checked(interval["powerEnergy"],from:energy.from,until:energy.until))
        XCTAssertEqual(restored,energy)
      }
    }
  }

  func testStrictEvidenceRejectsExtraFieldsWrongTypesWrongPlatformAndMismatchedReadings() throws {
    let live = FleetToolQuery(name:.impactLive)
    for fields:Row in [[:],["systemSensor":"private-sensor"],["systemSensor":true],["systemSensor":NSNull()],
                       ["systemSensor":"appleSMC","serial":"private"],["averagingMilliseconds":2000],
                       ["systemSensor":"appleSMC","averagingMilliseconds":1],
                       ["systemSensor":"linuxACPI","averagingMilliseconds":true],
                       ["systemSensor":"windowsPMI","averagingMilliseconds":0],
                       ["systemSensor":"windowsPMI","averagingMilliseconds":86_400_001],
                       ["systemSensor":"linuxACPI","averagingMilliseconds":1.1],
                       ["systemSensor":"appleSMC","sensorFraction":0.5],
                       ["sensorFraction":1.1],["sensorFraction":-0.1],["sensorFraction":false],
                       ["sensorSeconds":"10"],["sensorSeconds":-1],["sensorSeconds":4,"sensorFraction":0.1]] {
      XCTAssertThrowsError(try evidence(fields))
    }
    let marker = try evidence(["systemSensor":"appleSMC"])
    let compact = try evidence(["sensorFraction":0.25])
    XCTAssertFalse(marker.matches(FleetToolQuery(name:.diskLive),platform:"macOS"))
    XCTAssertFalse(marker.matches(FleetToolQuery(name:.doctor),platform:"macOS"))
    var raw:Row = ["power":direct("macOS").json]
    XCTAssertThrowsError(try Evidence.extract(from:&raw,query:live,platform:"Linux"))
    XCTAssertThrowsError(try Evidence.restore(marker,in:&raw,query:live))
    XCTAssertThrowsError(try Evidence.restore(nil,in:&raw,query:live))
    raw = [:]
    XCTAssertThrowsError(try Evidence.restore(marker,in:&raw,query:live))
    for source:PowerSample.Source in [.battery,.modeled,.calibrated,.mixed] {
      raw = ["power":PowerSample(systemW:40,source:source,partial:true).json]
      XCTAssertThrowsError(try Evidence.restore(marker,in:&raw,query:live))
    }
    var component = PowerSample(systemW:40,source:.device,partial:true)
    component.packageW = 15
    raw = ["power":component.json]
    XCTAssertNil(try Evidence.extract(from:&raw,query:live,platform:"Linux"))
    try Evidence.restore(nil,in:&raw,query:live)
    XCTAssertNil(PowerSample.checked(raw["power"])?.systemSensor)
    XCTAssertThrowsError(try Evidence.restore(compact,in:&raw,query:live))
    let mixed = PowerSample(systemW:40,source:.mixed,partial:true)
    var oldHour = PowerEnergy(from:now-3599,until:now+1)
    oldHour.add(mixed,at:now,seconds:10)
    var legacy = MachineReport(name:"legacy",platform:"Linux",sample:sample(mixed,now))
    legacy.powerEnergy = oldHour
    XCTAssertTrue(legacy.valid)
    XCTAssertNil(legacy.power?.measuredFraction)
    XCTAssertNil(legacy.powerEnergy?.sensorSeconds)
    raw = ["power":mixed.json]
    try Evidence.restore(compact,in:&raw,query:live)
    XCTAssertEqual(PowerSample.checked(raw["power"])?.sensorFraction,0.25)
    let interval = try FleetToolQuery(Options(["inspect","studio","impact","--since","1h"]),now:now)
    var total = PowerEnergy(from:now-3599,until:now+1)
    total.add(component,at:now,seconds:10)
    var prior = total.json
    prior["sensorSeconds"] = nil
    for metadata:Row in [["sensorSeconds":11],["systemSensor":"appleSMC","sensorSeconds":9]] {
      var result:Row = ["powerEnergy":prior,"from":total.from,"until":total.until]
      XCTAssertThrowsError(try Evidence.restore(evidence(metadata),in:&result,query:interval))
    }
  }
}

extension FleetPowerSourceTests {
  private var noContact:FleetExchange.Transport {
    { _,_ in XCTFail("A cached inspection cannot contact the host"); throw FleetTools.invalid }
  }

  func testPairedLiveCacheExpiryAndRevocationKeepTheMeasurementBoundToItsGrant() throws {
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      let platform = FleetInspection.platformName
      let power = direct(platform)
      let base = ["inspect","studio","impact","live","--expected-id",target]
      let live = try Options(base+["--source","live"])
      let cached = try Options(base+["--source","cached"])
      XCTAssertThrowsError(try FleetTools.inspect(live,now:now,transport:send))
      try EngineContext.$active.withValue(reporter) {
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights",
                                          "--hours","1","--apply"],now:now)
        try JSONEncoder().encode(sample(power,now-10)).write(to:Impact.file)
      }
      let early = try FleetTools.inspect(live,now:now+1) { channel,packet in
        var original = packet
        original.resourceScope = nil
        let reply = try send(channel,original)
        XCTAssertNil(reply.inspection?.powerEvidence)
        return reply
      }
      XCTAssertNil(early["power"])
      let old = try FleetTools.inspect(live,now:now+2) { channel,packet in
        var reply = try send(channel,packet)
        reply.inspection?.powerEvidence = nil
        return reply
      }
      let previous = try XCTUnwrap(PowerSample.checked(old["power"]))
      XCTAssertNil(previous.systemSensor)
      XCTAssertEqual(previous.source,.device)
      XCTAssertEqual(previous.systemW,72)
      XCTAssertEqual(previous.systemMeasured,false)
      let current = try FleetTools.inspect(live,now:now+3) { channel,packet in
        let reply = try send(channel,packet)
        let page = try XCTUnwrap(reply.inspection)
        let payload = try legacy(page)
        XCTAssertEqual(PowerSample.checked(payload["power"])?.aiW,18)
        XCTAssertEqual(page.powerEvidence?.systemSensor,power.systemSensor)
        XCTAssertEqual(page.powerEvidence?.averagingMilliseconds,power.averagingMilliseconds)
        var wrong = page
        wrong.powerEvidence = try evidence(["systemSensor":platform == "macOS" ? "linuxACPI":"appleSMC"])
        XCTAssertFalse(wrong.valid(at:now+3))
        wrong = page
        wrong.resourceScope = nil
        XCTAssertFalse(wrong.valid(at:now+3))
        return reply
      }
      XCTAssertEqual(PowerSample.checked(current["power"]),power)
      XCTAssertEqual((current["fleet"] as? Row)?["permission"] as? String,"insights")
      XCTAssertEqual((current["fleet"] as? Row)?["observedAt"] as? Int,now-10)
      XCTAssertEqual((current["fleet"] as? Row)?["freshUntil"] as? Int,now+81)
      let saved = try FleetTools.inspect(cached,now:now+81,transport:noContact)
      XCTAssertEqual(PowerSample.checked(saved["power"]),power)
      XCTAssertEqual((saved["fleet"] as? Row)?["stale"] as? Bool,true)
      let display = try XCTUnwrap(saved["display"] as? Row)
      XCTAssertEqual((display["activity"] as? Row)?["historical"] as? Bool,true)
      XCTAssertThrowsError(try FleetTools.inspect(cached,now:now+3600,transport:noContact))
      try EngineContext.$active.withValue(reporter) {
        _ = try FleetControlCommand.run(["deny",actor,"--apply"],now:now+82)
      }
      XCTAssertThrowsError(try FleetTools.inspect(live,now:now+82,transport:send))
      XCTAssertThrowsError(try FleetTools.inspect(cached,now:now+82,transport:noContact))
    }
  }

  func testAuthorizedArchiveReadsOneSensorPointAndMixedWattHoursWithoutChangingCoverage() throws {
    try FleetDetailFixture.paired(now:now) { reporter,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      let power = direct(FleetInspection.platformName)
      let generic = PowerSample(systemW:36,source:.modeled,localW:3,clientW:1,localChildW:1,clientChildW:1)
      try EngineContext.$active.withValue(reporter) {
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","insights",
                                          "--hours","1","--apply"],now:now)
        try Archive(write:true).save([],changes:[:],samples:[
          sample(power,now-30).load,sample(generic,now-10,seconds:5).load])
      }
      let base = ["inspect","studio","impact","--expected-id",target]
      let point = try Options(base+["--at",String(now-32),"--source","live"])
      let selected = try FleetTools.inspect(point,now:now+1) { channel,packet in
        let response = try send(channel,packet)
        let page = try XCTUnwrap(response.inspection)
        let payload = try legacy(page)
        XCTAssertEqual(payload["sampleEnd"] as? Int,now-30)
        XCTAssertEqual(page.powerEvidence?.systemSensor,power.systemSensor)
        return response
      }
      XCTAssertEqual(PowerSample.checked(selected["power"]),power)
      let bounds = ["--since",String(now-60),"--until",String(now+1),"--details"]
      let window = try Options(base + bounds + ["--source","live"])
      let result = try FleetTools.inspect(window,now:now+2) { channel,packet in
        let response = try send(channel,packet)
        let page = try XCTUnwrap(response.inspection)
        let payload = try legacy(page)
        let older = try XCTUnwrap(PowerEnergy.checked(payload["powerEnergy"],from:now-60,until:now+1))
        XCTAssertNil(older.sensorSeconds)
        XCTAssertEqual(older.systemWh,0.25)
        XCTAssertNil(page.powerEvidence?.systemSensor)
        XCTAssertEqual(page.powerEvidence?.sensorSeconds,10)
        return response
      }
      let energy = try XCTUnwrap(PowerEnergy.checked(result["powerEnergy"],from:now-60,until:now+1))
      XCTAssertEqual(energy.seconds,15)
      XCTAssertEqual(energy.sensorSeconds,10)
      XCTAssertNil(energy.systemSensor)
      XCTAssertEqual(energy.systemWh,0.25)
      XCTAssertEqual(try XCTUnwrap(energy.meanW),60,accuracy:1e-8)
      XCTAssertEqual(try XCTUnwrap(energy.aiWh),210.0/3600,accuracy:1e-8)
      XCTAssertEqual(energy.sources,[.device,.modeled])
      let cached = try Options(base + bounds + ["--source","cached"])
      let later = try FleetTools.inspect(cached,now:now+180,transport:noContact)
      XCTAssertEqual((later["fleet"] as? Row)?["stale"] as? Bool,true)
      XCTAssertEqual(PowerEnergy.checked(later["powerEnergy"],from:now-60,until:now+1),energy)
    }
  }
}

extension FleetPowerSourceTests {
  private func machine(_ name:String,_ id:String,_ stamp:Int,cores:Int = 8,cpu:Double? = 200,
                       input:Int = 4,cost:Double = 0.25) -> MachineReport {
    var impact = FleetFixtures.impact(stamp)
    impact.load.cores = cores
    impact.load.cpu = cpu
    impact.load.power = direct("Linux")
    impact.load.diskWrite = 1500
    var report = MachineReport(name:name,platform:"Linux",sample:impact)
    report.tools = [FleetTool(id:"Codex",agents:1,input:input,cached:5,output:1,records:1,
                             priced:1,estimatedUSD:cost,cacheKnown:1)]
    report.machineID = id
    return report
  }

  func testFleetWeightsByReportingCoresAndRetainsOnlyCurrentMeasuredTotals() throws {
    try FleetFixtures.isolated {
      var one = machine("alpha",FleetFixtures.north,now-150)
      let bucket = ["input":4,"cached":5,"output":1,"records":1,
                    "longInput":0,"longCached":0,"longOutput":0,"longPrompts":0]
      one.localUsage = Array(repeating:bucket,count:3)
      let two = machine("beta",FleetFixtures.south,now,cores:4,input:14,cost:0.5)
      let missing = machine("unknown",FleetID.make(),now,cores:64,cpu:nil)
      let stale = machine("old",FleetID.make(),now-151,input:1000,cost:100)
      let ahead = machine("ahead",FleetID.make(),now+11,input:1000,cost:100)
      let all = [one,two,stale,ahead]
      XCTAssertTrue(all.allSatisfy(\.valid))
      let totals = FleetSummary(all,now:now)
      XCTAssertEqual(totals.hosts,2)
      XCTAssertEqual(totals.stale,2)
      XCTAssertEqual(totals.reporting["cpuPercent"],2)
      XCTAssertEqual(try XCTUnwrap(totals.aiCPUPercent),400.0/12,accuracy:1e-8)
      XCTAssertEqual(totals.memoryBytes,800)
      XCTAssertEqual(totals.writeBps,60)
      XCTAssertEqual(one.diskWriteBytesPerSecond,300)
      XCTAssertEqual(totals.tokens,30)
      XCTAssertEqual(totals.cached,10)
      XCTAssertEqual(totals.cacheKnown,2)
      XCTAssertEqual(totals.estimatedAgents,2)
      XCTAssertEqual(totals.estimatedUSD,0.75)
      let partial = FleetSummary(all+[missing],now:now)
      XCTAssertEqual(partial.hosts,3)
      XCTAssertEqual(partial.reporting["cpuPercent"],2)
      XCTAssertEqual(partial.aiCPUPercent,totals.aiCPUPercent)
      let watts = PowerCommand.combined(all.map { PowerCommand.current($0,now:now,route:"folder",paused:false) },now:now)
      XCTAssertEqual(watts["systemW"] as? Double,144)
      XCTAssertEqual(watts["aiW"] as? Double,36)
      XCTAssertEqual(watts["systemWHosts"] as? Int,2)
      XCTAssertEqual(watts["reporting"] as? Int,2)
      XCTAssertEqual(watts["partial"] as? Bool,true)
      let phone = try XCTUnwrap(JSONSerialization.jsonObject(with:Aggregator.phone(all,now:now)) as? Row)
      XCTAssertEqual((phone["fleet"] as? Row)?["fresh"] as? Int,2)
      XCTAssertEqual((phone["mac"] as? Row)?["tokensToday"] as? Int,30)
      XCTAssertEqual((phone["mac"] as? Row)?["seen"] as? Int,now)
      XCTAssertEqual((phone["savings"] as? Row)?["seen"] as? Int,now-150)
      XCTAssertEqual((phone["savings"] as? Row)?["tokens"] as? [Int],[10,10,10])
      XCTAssertEqual((phone["machines"] as? [Row])?.count,3)
      XCTAssertTrue((phone["machines"] as? [Row] ?? []).allSatisfy { $0["power"] == nil && $0["systemSensor"] == nil })
    }
  }

  func testPausingDirectRoutePreservesItsActualObservationOutsideLiveTotalsAndExports() throws {
    try FleetFixtures.isolated {
      let clock = epoch()
      let peer = FleetPeer(host:"studio",windows:false,models:false)
      try FleetHub.add(peer)
      let original = machine(peer.id,FleetFixtures.north,clock-2)
      try FleetHub.save(original,for:peer)
      let role = HubRole(name:"local",share:true,key:"")
      try HubRole.write(JSONEncoder().encode(role),HubRole.file)
      let active = try FleetHub.response([],now:clock)
      XCTAssertEqual(active["tokens"] as? Int,10)
      XCTAssertEqual(active["aiCPUPercent"] as? Double,25)
      let raw = try Data(contentsOf:FleetHub.file(peer))
      try FleetHub.pause(peer,true)
      let inventory = MachineReport.combined(nil,now:clock)
      let historical = try XCTUnwrap(inventory.items.first)
      XCTAssertTrue(historical.routePaused)
      XCTAssertFalse(historical.fresh(clock))
      XCTAssertEqual(historical.timestamp,clock-2)
      XCTAssertEqual(historical.observedSummary.tokens,10)
      XCTAssertEqual(try Data(contentsOf:FleetHub.file(peer)),raw)
      let encoded = try JSONEncoder().encode(historical)
      let wire = try XCTUnwrap(JSONSerialization.jsonObject(with:encoded) as? Row)
      XCTAssertNil(wire["routeState"])
      XCTAssertNil(wire["paused"])
      XCTAssertTrue(try JSONDecoder().decode(MachineReport.self,from:encoded).fresh(clock))
      let totals = FleetSummary(inventory.items,now:clock)
      XCTAssertEqual(totals.hosts,0)
      XCTAssertEqual(totals.stale,1)
      XCTAssertEqual(totals.tokens,0)
      XCTAssertNil(totals.aiCPUPercent)
      XCTAssertNil(totals.memoryBytes)
      XCTAssertNil(totals.writeBps)
      XCTAssertNil(totals.estimatedUSD)
      let host = try FleetHub.response([],now:clock)
      XCTAssertEqual(host["fresh"] as? Int,0)
      let entry = try XCTUnwrap((host["rows"] as? [Row])?.first)
      XCTAssertEqual(entry["paused"] as? Bool,true)
      XCTAssertEqual(entry["fresh"] as? Bool,false)
      XCTAssertEqual(entry["tokens"] as? Int,10)
      XCTAssertEqual(entry["ageSeconds"] as? Int,2)
      XCTAssertEqual(try FleetHub.response(["--by","providers"],now:clock)["matches"] as? Int,0)
      let diagnostics = try FleetHub.response(["--by","diagnostics"],now:clock)
      XCTAssertEqual((diagnostics["rows"] as? [Row])?.first?["state"] as? String,"paused")
      let desktop = try FleetBridge.summary(inventory,now:clock,decorated:true)
      XCTAssertEqual(desktop["hosts"] as? Int,0)
      let card = try XCTUnwrap((desktop["machines"] as? [Row])?.first)
      XCTAssertEqual(card["fresh"] as? Bool,false)
      XCTAssertEqual(card["freshUntil"] as? Int,clock)
      XCTAssertEqual(card["ageSeconds"] as? Int,2)
      let list = try FleetControlCommand.run(["list","--dashboard","--host",peer.id],now:clock)
      let selected = try XCTUnwrap((list["dashboard"] as? [Row])?.first { $0["host"] as? String == peer.id })
      XCTAssertEqual(selected["paused"] as? Bool,true)
      XCTAssertEqual(selected["freshUntil"] as? Int,clock)
      let saved = try XCTUnwrap(selected["sharedReport"] as? Row)
      XCTAssertEqual(saved["fresh"] as? Bool,false)
      XCTAssertEqual(saved["freshUntil"] as? Int,clock)
      XCTAssertEqual(saved["totalTokens"] as? Int,10)
      let export = try HubRole.response(["export"],folder:nil)
      XCTAssertEqual((export["machines"] as? [Row])?.count,0)
      XCTAssertTrue(role.inventory(linked:true).isEmpty)
      #if !os(Windows)
      let h = History()
      h.tick(clock)
      let relay = PhoneFeed.document(h.snapshot().meter,impact:nil,savings:nil,machines:inventory.items,
                                     names:[:],titles:false,now:clock)
      XCTAssertEqual((relay["machines"] as? [Row])?.count,0)
      #endif
      try FleetHub.pause(peer,false)
      let resumed = try FleetHub.response([],now:clock)
      XCTAssertEqual(resumed["fresh"] as? Int,1)
      XCTAssertEqual(resumed["tokens"] as? Int,10)
      XCTAssertFalse(try XCTUnwrap(MachineReport.combined(nil,now:clock).items.first).routePaused)
      XCTAssertEqual(try Data(contentsOf:FleetHub.file(peer)),raw)
    }
  }

  func testPhoneCountsUseTheCurrentContributorsAndPreserveUnknownVersusZero() throws {
    try FleetFixtures.isolated {
      func feed(_ reports:[MachineReport]) throws -> Row {
        XCTAssertTrue(reports.allSatisfy(\.valid))
        let json = Aggregator.phone(reports,now:now)
        return try XCTUnwrap(JSONSerialization.jsonObject(with:json) as? Row)
      }
      var resources = machine("counter",FleetFixtures.north,now)
      resources.tools = nil
      let only = try feed([resources])
      XCTAssertNil(only["mac"])
      XCTAssertEqual((only["fleet"] as? Row)?["fresh"] as? Int,1)
      XCTAssertEqual((only["machines"] as? [Row])?.first?["seen"] as? Int,now)
      var zero = machine("tokens",FleetFixtures.south,now-21)
      zero.tools = nil
      zero.tokens = [TokenTotal(provider:"Codex",input:0,cached:0,output:0)]
      zero.tokensSince = now-500
      let observed = try XCTUnwrap(feed([resources,zero])["mac"] as? Row)
      XCTAssertEqual(observed["seen"] as? Int,now-21)
      XCTAssertEqual(observed["tokensToday"] as? Int,0)
      XCTAssertNil(observed["activeAgents"])
      zero.tokens = nil
      zero.tokensSince = nil
      zero.tools = [FleetTool(id:"Codex",agents:0)]
      let idle = try XCTUnwrap(feed([zero,resources])["mac"] as? Row)
      XCTAssertEqual(idle["activeAgents"] as? Int,0)
      XCTAssertEqual(idle["seen"] as? Int,now-21)
      zero.tools = nil
      zero.readings = ["quotas":[FleetReading(tool:"Codex",values:["sourceIndex":0,"minutes":300,
        "usedPct":30,"remainingPct":70,"observed":Double(now-30),"reset":Double(now+300)])]]
      let limits = try feed([resources,zero])
      XCTAssertEqual((limits["limits"] as? [Row])?.count,1)
      let fallback = try XCTUnwrap(limits["mac"] as? Row)
      XCTAssertEqual(fallback["seen"] as? Int,now-21)
      XCTAssertNil(fallback["activeAgents"])
      XCTAssertNil(fallback["tokensToday"])
    }
  }

  func testAlternateFreshRoutesBeatPausedDuplicatesWithoutCombiningFields() throws {
    try FleetFixtures.isolated {
      let clock = epoch()
      let direct = FleetPeer(host:"studio",windows:false,models:false)
      let linked = FleetPeer(host:"relay",windows:false,models:false,hub:true)
      try FleetHub.add(direct)
      try FleetHub.add(linked)
      let id = FleetFixtures.north
      try FleetHub.save(machine(direct.id,id,clock),for:direct)
      let copy = machine("builder",id,clock-5,input:94,cost:2)
      let bundle = FleetBundle(generated:clock,machines:[copy])
      try HubRole.write(JSONEncoder().encode(bundle),HubRole.bundle(linked))
      try FleetHub.pause(direct,true)
      let viaHub = MachineReport.combined(nil,now:clock)
      XCTAssertEqual(viaHub.items.count,1)
      XCTAssertEqual(viaHub.connections["builder"],"hub:relay")
      XCTAssertEqual(FleetSummary(viaHub.items,now:clock).tokens,100)
      try FleetHub.pause(linked,true)
      let both = MachineReport.combined(nil,now:clock)
      XCTAssertEqual(both.items.count,1)
      XCTAssertEqual(FleetSummary(both.items,now:clock).hosts,0)
      let folder = home.appendingPathComponent("Shared")
      try fm.createDirectory(at:folder,withIntermediateDirectories:true)
      let destination = folder.appendingPathComponent("studio"+MachineReport.suffix)
      let alternate = machine("studio",id,clock-12,input:34,cost:0.75)
      try JSONEncoder().encode(alternate).write(to:destination)
      let active = MachineReport.combined(folder,now:clock)
      XCTAssertEqual(active.connections["studio"],"folder")
      XCTAssertEqual(active.items.count,1)
      XCTAssertEqual(FleetSummary(active.items,now:clock).tokens,40)
      XCTAssertEqual(FleetSummary(active.items,now:clock).estimatedUSD,0.75)
      XCTAssertEqual(active.items.first?.timestamp,clock-12)
      XCTAssertEqual(try FleetHub.response([],now:clock,folder:folder)["tokens"] as? Int,40)
      let stale = MachineReport.combined(folder,now:clock+151)
      XCTAssertEqual(FleetSummary(stale.items,now:clock+151).hosts,0)
      try FleetHub.pause(direct,false)
      let again = MachineReport.combined(folder,now:clock)
      XCTAssertEqual(again.connections["studio"],"ssh")
      XCTAssertEqual(FleetSummary(again.items,now:clock).tokens,10)
    }
  }

  func testSmallClockLeadNeverExportsNegativeAgeOrChangesTheTimestamp() throws {
    try FleetFixtures.isolated {
      let folder = home.appendingPathComponent("Shared")
      try fm.createDirectory(at:folder,withIntermediateDirectories:true)
      let future = machine("studio",FleetFixtures.north,now+10)
      try JSONEncoder().encode(future).write(to:folder.appendingPathComponent("studio"+MachineReport.suffix))
      let inventory = MachineReport.combined(folder,now:now)
      let bridge = try FleetBridge.summary(inventory,now:now)
      let options = try MachineCommand.Options(["machines","--folder",folder.path,"--json"])
      let json = try MachineCommand.inventory(options,now:now)
      let report = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(json.utf8)) as? Row)
      for output in [bridge,report] {
        let row = try XCTUnwrap((output["machines"] as? [Row])?.first)
        XCTAssertEqual(row["ageSeconds"] as? Int,0)
        XCTAssertEqual(row["timestamp"] as? Int,now+10)
        XCTAssertEqual(row["fresh"] as? Bool,true)
      }
      let text = try MachineCommand.inventory(MachineCommand.Options(["machines","--folder",folder.path]),now:now)
      XCTAssertTrue(text.contains("age=0s"))
      XCTAssertFalse(text.contains("age=-"))
      let skew = machine("skew",FleetFixtures.south,now+11)
      try JSONEncoder().encode(skew).write(to:folder.appendingPathComponent("skew"+MachineReport.suffix))
      let hub = HubRole(name:"local",share:true,key:"")
      let publicRows = hub.inventory(linked:false,folder:folder,now:now)
      XCTAssertEqual(publicRows.map(\.id),["studio"])
      let packet = FleetBundle(generated:now,machines:publicRows)
      XCTAssertNotNil(FleetBundle.read(try JSONEncoder().encode(packet),now:now,live:true))
    }
  }
}

extension FleetPowerSourceTests {
  func testLabSensorsCarryOnlyFixedScopesAlignedWithAuthorizedReadings() throws {
    typealias Scope = FleetInspection.DevicePowerScope
    try FleetDetailFixture.paired(now:now) { _,actor,target,_ in
      let query = FleetToolQuery(name:.devices)
      let binding = try FleetTools.Binding("studio",expected:target)
      let list:[Row] = [
        ["source":"NVML","powerW":0,"powerScope":Scope.gpu.label,"id":"private-nvidia"],
        ["source":"amdgpu sysfs","powerW":18.25,"powerScope":Scope.averageSoC.label,"id":"private-amd"],
        ["source":"amdgpu sysfs","powerW":20,"powerScope":Scope.instantaneousSoC.label],
        ["source":"amdgpu sysfs","powerW":NSNull(),"powerScope":"private-scope"]]
      let raw:Row = ["sampledAt":now,"devices":list]
      let scopes = try XCTUnwrap(Scope.extract(from:raw,limit:query.limit))
      XCTAssertEqual(scopes,[.gpu,.averageSoC,.instantaneousSoC,nil])
      XCTAssertEqual(Scope.extract(from:raw,limit:1),[.gpu])
      let payload = try FleetProjection(query:query,key:[UInt8](repeating:3,count:32)).project(raw)
      let data = try JSONSerialization.data(withJSONObject:payload)
      XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("powerScope"))
      _ = try FleetToolReports.checked(query,payload,at:now)
      let page = FleetInspection(actor:actor,target:target,query:query,grant:FleetID.make(),sampledAt:now,
        expiresAt:now+300,platform:"Linux",version:"0.9.3",data:data,devicePowerScopes:scopes)
      let wire = try JSONEncoder().encode(page)
      XCTAssertFalse(String(decoding:wire,as:UTF8.self).contains("private-"))
      XCTAssertEqual(try JSONDecoder().decode(PreviousInspection.self,from:wire).data,data)
      let live = try FleetTools.inspect(binding,query:query,source:"live",now:now) { _,packet in
        XCTAssertNil(packet.resourceScope)
        var response = FleetResponse(packet,now:now)
        response.inspection = try JSONDecoder().decode(FleetInspection.self,from:wire)
        return response
      }
      let cached = try FleetTools.inspect(binding,query:query,source:"cached",now:now+152,transport:noContact)
      XCTAssertEqual((cached["fleet"] as? Row)?["stale"] as? Bool,true)
      for result in [live,cached] {
        let devices = try XCTUnwrap(result["devices"] as? [Row])
        XCTAssertEqual(devices.map { $0["powerScope"] as? String },scopes.map { $0?.label })
        XCTAssertEqual(devices.first?["powerW"] as? Int,0)
        XCTAssertNil(result["power"])
        XCTAssertEqual((result["fleet"] as? Row)?["observedAt"] as? Int,now)
        let display = try XCTUnwrap(result["display"] as? Row)
        for view in ["rows","system"] {
          let text = String(decoding:try JSONSerialization.data(withJSONObject:XCTUnwrap(display[view])),as:UTF8.self)
          XCTAssertTrue(text.contains(Scope.averageSoC.label))
          XCTAssertTrue(text.contains(Scope.instantaneousSoC.label))
          XCTAssertFalse(text.contains("private-"))
        }
      }
      var old = page
      old.devicePowerScopes = nil
      let older = try old.result(binding:binding,source:"live",now:now)
      let devices = try XCTUnwrap(older["devices"] as? [Row])
      XCTAssertTrue(devices.prefix(3).allSatisfy { ($0["powerScope"] as? String)?.contains("averaging unknown") == true })
      XCTAssertNil(devices.last?["powerScope"])
      XCTAssertThrowsError(try FleetTools.inspect(binding,query:query,source:"cached",now:now+300,transport:noContact))
    }
  }

  func testLabDeviceProvenanceRejectsInvalidScopesAndBoundaries() throws {
    typealias Scope = FleetInspection.DevicePowerScope
    let raw:Row = ["sampledAt":now,"devices":[["powerW":21.5,"source":"amdgpu sysfs"] as Row]]
    for (scopes,os,time):([Scope?],String,Int) in [([.gpu],"Linux",now),([.averageSoC],"Windows",now),
      ([.averageSoC],"macOS",now),([.instantaneousSoC],"Linux",now+1),([.averageSoC,nil],"Linux",now)] {
      var changed = raw
      XCTAssertThrowsError(try Scope.restore(scopes,in:&changed,platform:os,at:time))
    }
    for watts:Any in [NSNull(),-1,PowerSample.maximum + 1,true] {
      var changed:Row = ["sampledAt":now,"devices":[["source":"NVML","powerW":watts] as Row]]
      XCTAssertThrowsError(try Scope.restore([.gpu],in:&changed,platform:"Windows",at:now))
    }
    XCTAssertThrowsError(try JSONDecoder().decode(Scope.self,from:Data("\"private-value\"".utf8)))
  }
}
