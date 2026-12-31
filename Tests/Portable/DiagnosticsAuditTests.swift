import Foundation
import XCTest
@testable import AgentMeterEngine

/// Reports and deliberately injected flags only. No live process check.
final class DiagnosticsAuditTests:XCTestCase {
  private let now = 1_800_000_000

  private func health(_ raw:ObjectMap) throws -> ObjectMap {
    var display = DeveloperDiagnostics.render(raw,now:now,catalog:[:])
    var center:ObjectMap = [:]
    DeveloperDiagnostics.decorate(&display,center:&center,raw:raw,scope:"local",historical:false,at:now)
    return try XCTUnwrap(display["health"] as? ObjectMap)
  }

  func testHealthSeparatesUnknownDriverAndStaleResourcesFromWarnings() throws {
    let inventory:ObjectMap = ["platform":"macOS","asOf":now,"version":"0.9.2",
      "system":DeveloperSystem(platform:"macOS").json,"tools":["grok":"Unknown"]]
    let missing = try health(inventory)
    XCTAssertEqual(missing["state"] as? String,"unknown")
    XCTAssertEqual(missing["measured"] as? Int,0)
    XCTAssertEqual(missing["checks"] as? Int,missing["unknown"] as? Int)
    let summary = try XCTUnwrap(DeveloperDiagnostics.display(inventory,now:now)["summary"] as? String)
    XCTAssertTrue(summary.contains("0 with a known version"))
    for age in [90,91] {
      var raw = inventory
      raw["counters"] = ["observed":now-age,"physicalBytes":1_000,"availableBytes":49,
                         "diskCapacity":1_000,"diskAvailable":99]
      let report = try health(raw)
      XCTAssertEqual(report["warnings"] as? Int,age == 90 ? 2 : 1)
      let measured = try XCTUnwrap(report["measured"] as? Int)
      XCTAssertEqual(measured,age == 90 ? 3 : 1)
      XCTAssertEqual(report["checks"] as? Int,measured+(report["unknown"] as? Int ?? 0))
    }
    var raw = inventory
    raw["counters"] = ["observed":now,"physicalBytes":1_000,"availableBytes":50,
                       "diskCapacity":1_000,"diskAvailable":100]
    XCTAssertEqual(try health(raw)["warnings"] as? Int,0)
  }

  func testAttentionUsesDistinctEligibleSessionsAndCounterPairs() throws {
    try FleetFixtures.isolated {
      var meter = History().snapshot().meter
      meter.updated = now
      let flag = AgentReview(failed:2,blocked:0,limited:0,reported:2,longRun:true)
      let current = Agent(review:flag,id:"CX-demo",provider:0,model:"fixture",last:now-10)
      let stale = Agent(review:flag,id:"CX-old",provider:0,model:"fixture",last:now-900)
      var wait = current
      wait.id = "CX-wait"
      meter.recent = [current,wait]
      meter.quietReview = [current,stale]
      meter.waiting = [wait]
      XCTAssertEqual(EngineDiagnostics(meter).attention,1)
      var sample = FleetFixtures.impact(now)
      sample.load.linked = 2
      sample.rows[0].taskIOPartial = true
      let observations = EngineDiagnostics.resources(sample)
      XCTAssertTrue(observations.contains { $0.check == "Process I/O" && $0.reading.contains("0/2 write counters") })
      XCTAssertTrue(observations.contains { $0.reading.contains("Process memory · 1/2") })
    }
  }

  func testFleetHealthRequiresRecentCountersAndExcludesRevokedHosts() throws {
    let empty = FleetTimeline.Host(id:"empty",machineID:nil,timestamp:now,state:"fresh")
    let old = FleetTimeline.Host(id:"old",machineID:nil,timestamp:now,history:[[now-151,50,-1,-1,-1]],state:"fresh")
    let off = FleetTimeline.Host(id:"off",machineID:nil,state:"revoked")
    let good = FleetTimeline.Host(id:"good",machineID:nil,timestamp:now,history:[[now-150,0,-1,-1,-1]],state:"fresh")
    let scan = try DiagnosticsCommand.fleet([empty,old,off,good],period:IncidentPeriod(at:now),
                                             options:IncidentOptions(["--fleet","--details"],now:now))
    XCTAssertEqual(scan.coverage["hosts"] as? Int,3)
    XCTAssertEqual(scan.coverage["freshResources"] as? Int,1)
    let display = IncidentDisplay(["active":2,"assessed":3,"suppressed":2,"rows":[ObjectMap]()])
    XCTAssertTrue(display.empty.contains("cooldown"))
  }

  func testUsageTotalsOmitPartialCacheAndKeepConfirmedZero() throws {
    try FleetFixtures.isolated {
      var meter = History().snapshot().meter
      meter.updated = now
      meter.today[2] = Counts(fresh:50,cached:0,output:4,cacheCoverage:CacheCoverage(known:1,records:1))
      meter.today[3] = Counts(fresh:25,cached:6,output:5,cacheCoverage:CacheCoverage(known:1,records:2))
      var activity = AIPrivacyEvidence()
      activity.addUsage(meter)
      XCTAssertEqual(activity.activity["antigravity"]?.input,75)
      XCTAssertEqual(activity.activity["antigravity"]?.output,9)
      XCTAssertNil(activity.activity["antigravity"]?.cached)
      meter.today[3] = Counts()
      var zero = AIPrivacyEvidence()
      zero.addUsage(meter)
      XCTAssertEqual(zero.activity["antigravity"]?.cached,0)
      var shared = FleetFixtures.report("fixture",now)
      shared.tools = [FleetTool(id:"Codex",input:20,cached:5,output:10,records:2,cacheKnown:1)]
      XCTAssertNil(AIPrivacyEvidence.shared(shared).activity["codex"]?.cached)
      XCTAssertEqual(AIPrivacyEvidence.rate(1,seconds:2),perSecond(1,2))
    }
  }

  func testPartialConnectionCheckAndSeparateObservationClocks() throws {
    var sample = FleetFixtures.impact(now-10)
    sample.rows[0].born = 3
    var facts = AIPrivacyEvidence()
    facts.add(sample,at:now,network:false)
    facts.checkConnections([("codex",sample.rows[0])],now:now,completeInventory:false) { values in
      values[0].coverage = 1
    }
    XCTAssertTrue(facts.activity["codex"]?.tcpPartial == true)
    XCTAssertTrue(facts.valid(platform:"macOS",now:now))
    let current = AIPrivacyReport(evidence:facts,platform:"macOS",scope:"live",asOf:now,now:now,
                                  historical:false,detailed:true,tools:[:])
    let activity = try XCTUnwrap(current.activity("codex")["rows"] as? [ObjectMap])
    XCTAssertTrue(activity.contains { $0["value"] as? String == "Inconclusive" })
    let delayed = AIPrivacyReport(evidence:facts,platform:"macOS",scope:"cached",asOf:now,now:now+81,
                                  historical:false,detailed:true,tools:[:])
    let older = try XCTUnwrap((delayed.json["apps"] as? [ObjectMap])?.first)
    XCTAssertNil(older["active"])
    XCTAssertEqual(older["status"] as? String,"Last seen")
    facts.networkAt = now-30
    XCTAssertFalse(facts.valid(platform:"macOS",now:now))
    sample.rows += sample.rows
    var ambiguous = AIPrivacyEvidence()
    ambiguous.add(sample,at:now,network:false)
    XCTAssertNil(ambiguous.activity["codex"])
  }

  func testAppFamiliesAreDistinctAndUsageAloneDoesNotMeanRunning() throws {
    var evidence = AIPrivacyEvidence()
    evidence.activity["api"] = .init(input:1,output:2)
    evidence.activity["grok"] = .init(processes:0,input:3,output:4)
    evidence.usageAt = now
    evidence.observedAt = now
    let summary = AIPrivacyReport(evidence:evidence,platform:"Linux",scope:"live",asOf:now,now:now,
      historical:false,detailed:false,tools:["codex-desktop":"2.0","claude":"1.0","claude-desktop":"3.0"])
    let apps = try XCTUnwrap(summary.json["apps"] as? [ObjectMap])
    XCTAssertEqual(apps.compactMap { $0["id"] as? String }.sorted(),["api","claude","codex","grok"])
    XCTAssertTrue(apps.allSatisfy { $0["active"] == nil })
    XCTAssertNil(apps.first { $0["id"] as? String == "codex" }?["version"])
    XCTAssertTrue((summary.json["summary"] as? String)?.contains("AI sources") == true)
  }

  func testSharedIORateDoesNotEstablishFullProcessCoverage() throws {
    try FleetFixtures.isolated {
      var host = FleetFixtures.report("demo",now)
      host.tools = [FleetTool(id:"Codex",processes:2,children:1,readBps:300,writeBps:0)]
      XCTAssertFalse(host.partial)
      let usage = AIPrivacyEvidence.shared(host)
      XCTAssertNil(usage.activity["codex"]?.partialIO)
      let report = AIPrivacyReport(evidence:usage,platform:"Linux",scope:"shared",asOf:now,now:now,
                                   historical:false,detailed:true,tools:[:])
      let rows = try XCTUnwrap(report.activity("codex")["rows"] as? [ObjectMap])
      let io = try XCTUnwrap(rows.first { $0["title"] as? String == "Storage activity" })
      XCTAssertTrue((io["note"] as? String)?.contains("coverage is unknown") == true)
      XCTAssertTrue((io["value"] as? String)?.contains("300 B/s") == true)
      let app = try XCTUnwrap((report.json["apps"] as? [ObjectMap])?.first)
      let values = try XCTUnwrap(app["observations"] as? ObjectMap)
      XCTAssertNil(values["partialIO"])
      XCTAssertNil(values["tcp"])
      host.truncated = true
      XCTAssertEqual(AIPrivacyEvidence.shared(host).activity["codex"]?.partialIO,true)
    }
  }
}
