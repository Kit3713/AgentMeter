import Foundation
import XCTest
@testable import AgentMeterEngine

/// Disposable profile pairs, synthetic quota receipts and an in-process
/// transport. No OS notifications, network, providers or installed profiles.
final class QuotaLeftWatchTests:XCTestCase {
  private let now = 1_811_123_400
  private let flags = ["--watch","quota-left","--provider","codex","--window","5h","--above","15"]

  private func timer(window:String = "5h",duration:Int = 0,threshold:Double = 15,inclusive:Bool = false) -> WatchdogTimer {
    let rule = TimerWatch(metric:"quota-left-"+window,above:threshold,provider:"CX",atLeast:inclusive)
    return WatchdogTimer(id:FleetID.make(),mode:"condition",watch:rule,createdAt:now-500,
                         checkedAt:now-500,durationSeconds:duration,generation:1,state:"active")
  }

  private func sample(_ used:Double,_ at:Int,reset:Int? = nil,minutes:Int = 300) -> Sample {
    Sample(provider:0,minutes:minutes,used:used,reset:reset ?? now+3600,time:at,profileKey:"CX")
  }

  private func observe(_ timer:WatchdogTimer,_ samples:[Sample],at:Int? = nil) throws -> TimerObservation {
    let when = at ?? now
    let history = History()
    history.tick(when)
    for sample in samples { history.observe(sample) }
    let evidence = try TimerEvidence.withReadings(meter:history.snapshot().meter,impact:nil) {
      try TimerEvidence.evaluate([timer],now:when)
    }
    return try XCTUnwrap(evidence[timer.id])
  }

  func testThresholdAndDecimalComplementBoundaries() throws {
    try FleetFixtures.isolated {
      for (used,threshold) in [(85.0,15.0),(90.9,9.1),(84.876544,15.123456),(99.999999,0.000001),(0,100),(100,0)] {
        XCTAssertEqual(TimerWatch.remaining(used:used),threshold)
        let strict = timer(threshold:threshold)
        let inclusive = timer(threshold:threshold,inclusive:true)
        XCTAssertEqual(try observe(strict,[sample(used,now)]).state,"clear")
        XCTAssertEqual(try observe(inclusive,[sample(used,now)]).state,"triggered")
        if used > 0 { XCTAssertGreaterThan(TimerWatch.remaining(used:used.nextDown),threshold) }
        if used < 100 { XCTAssertLessThan(TimerWatch.remaining(used:used.nextUp),threshold) }
      }
      // Sample complementary thresholds across the six-place grid, including
      // cases where ordinary subtraction loses the last bit around 100%.
      for point in stride(from:0,through:100_000_000,by:7919) {
        let used = Double(point)/1_000_000
        let left = Double(100_000_000-point)/1_000_000
        XCTAssertEqual(TimerWatch.remaining(used:used),left)
        if point > 0 { XCTAssertGreaterThan(TimerWatch.remaining(used:used.nextDown),left) }
        XCTAssertLessThan(TimerWatch.remaining(used:used.nextUp),left)
      }
      XCTAssertEqual(try observe(timer(),[sample(84.99999,now)]).state,"triggered")
      XCTAssertEqual(try observe(timer(inclusive:true),[sample(85.00001,now)]).state,"clear")
    }
  }

  func testOnlyTheChosenObservedWindowCanReopen() throws {
    try FleetFixtures.isolated {
      let rule = timer()
      let short = sample(95,now-100,reset:now)
      let week = sample(10,now,minutes:10080)
      XCTAssertEqual(try observe(rule,[short,week]).state,"stale")
      XCTAssertEqual(try observe(timer(window:"7d"),[short,week]).value,90)
      XCTAssertNil(try observe(rule,[week]).triggeredAt)
      XCTAssertNil(try observe(rule,[sample(2,now+1)]).triggeredAt)
      XCTAssertNil(try observe(rule,[sample(2,now-501)]).triggeredAt)
      XCTAssertEqual(try observe(rule,[short,sample(5,now)]).triggeredAt,now)
      let db = try Archive(write:true)
      try db.save([],changes:[:],samples:[],quotas:[short,week],index:IndexResult(now:now))
      let headless = timer(window:"7d")
      let result = try TimerEvidence.evaluate([rule,headless],now:now)
      XCTAssertNil(result[rule.id]?.triggeredAt)
      XCTAssertEqual(result[headless.id]?.triggeredAt,now)
    }
  }

  func testSustainedRunResetsOnRefillCorrectionOrMissingEvidence() throws {
    try FleetFixtures.isolated {
      var rule = timer(duration:120)
      let first = sample(70,now-120)
      let initial = try observe(rule,[first],at:now-120)
      rule.observation = initial
      XCTAssertEqual(try observe(rule,[first]),initial)
      XCTAssertEqual(try observe(rule,[first,sample(80,now)]).triggeredAt,now)
      var boundary = sample(80,now)
      boundary.beginsPaceInterval = true
      for changed in [sample(65,now),sample(80,now,reset:now+5000),boundary] {
        let latest = try observe(rule,[changed])
        XCTAssertEqual(latest.since,now)
        XCTAssertNil(latest.triggeredAt)
      }
      XCTAssertNil(try observe(rule,[sample(90,now)]).since)
      XCTAssertEqual(try observe(rule,[sample(80,now+241)],at:now+241).since,now+241)
      rule.observation = try observe(rule,[],at:now-60)
      XCTAssertEqual(rule.observation?.state,"unavailable")
      XCTAssertEqual(try observe(rule,[sample(80,now)]).since,now)
    }
  }

  func testCommandCatalogAndDurableRule() throws {
    try FleetFixtures.isolated {
      for platform in ["macOS","Linux","Windows"] {
        let rows = TimerCommand.catalog(on:platform)
        let names = rows.compactMap { $0["metric"] as? String }
        XCTAssertTrue(names.contains("quota-left-5h") && names.contains("quota-left-7d"))
        XCTAssertFalse(TimerCommand.catalog(on:platform,includeRemaining:false).contains {
          ($0["metric"] as? String)?.hasPrefix("quota-left-") == true
        })
      }
      for bad in [nil,"1h","5d"] as [String?] {
        XCTAssertNil(TimerCommand.watch(metric:"quota-left",above:"15",provider:"codex",window:bad))
      }
      for bad in ["LOCAL","GR","unknown",""] {
        XCTAssertNil(TimerCommand.watch(metric:"quota-left",above:"15",provider:bad,window:"7d"))
      }
      let result = try TimerCommand.run(["set"]+flags,now:now)
      let id = try XCTUnwrap(result["id"] as? String)
      let saved = try TimerStore.status(id,now:now)
      XCTAssertEqual(saved.watch,timer().watch)
      let db = try Archive(write:true)
      try db.save([],changes:[:],samples:[],quotas:[sample(85,now)],index:IndexResult(now:now))
      XCTAssertEqual(try TimerStore.status(id,now:now).state,"active")
      let updated = sample(84,now+1)
      try db.save([],changes:[:],samples:[],quotas:[updated],index:IndexResult(now:now+1))
      let fired = try TimerStore.status(id,now:now+1)
      XCTAssertEqual(fired.state,"expired")
      XCTAssertEqual(fired.observation?.value,16)
      XCTAssertEqual(WatchdogTimer.checked(fired.json(at:now+1),at:now+1),fired)
    }
  }

  func testRefillBetweenTwoArchiveReadsInterruptsHoldEvenIfAlreadySpent() throws {
    try FleetFixtures.isolated {
      let db = try Archive(write:true)
      var rule = timer(duration:120)
      let initial = sample(60,now-120)
      rule.observation = try observe(rule,[initial],at:now-120)
      let series = [initial,sample(94,now-90),sample(55,now-60),sample(70,now)]
      try db.save([],changes:[:],samples:[],quotas:series,index:IndexResult(now:now))
      let value = try XCTUnwrap(TimerEvidence.evaluate([rule],now:now)[rule.id])
      XCTAssertEqual(value.value,30)
      XCTAssertEqual(value.state,"observing")
      XCTAssertEqual(value.since,now)
    }
  }

  func testManagedPreviewRequiresNewReporterAndAllGrants() throws {
    try FleetDetailFixture.paired(now:now) { remote,controller,device,send in
      try FleetDetailFixture.matchReporterPlatform(device,now:now)
      _ = try FleetControlCommand.run(["enroll","studio","--id",device,"--channel","restricted",
                                       "--role","operator","--apply"],now:now)
      let alias = try XCTUnwrap(FleetHub.list().first { $0.id == "studio" })
      var report = try XCTUnwrap(MachineReport.read(FleetHub.file(alias)))
      report.tools = FleetFixtures.report(alias.id,now,id:device).tools
      let preview = try FleetControlCommand.Options(["preview","studio","timer-set"]+flags)
      let reject:FleetExchange.Transport = { _,_ in
        XCTFail("An unsupported request reached the reporter.")
        throw FleetOperator.denied
      }
      report.agentMeterVersion = "0.9.6"
      try FleetHub.save(report,for:alias)
      XCTAssertThrowsError(try FleetExchange.execute(preview,now:now,transport:reject)) {
        XCTAssertEqual(($0 as? EngineFailure)?.message,TimerWatch.remainingRequirement)
      }
      report.agentMeterVersion = "0.9.7"
      try FleetHub.save(report,for:alias)
      XCTAssertThrowsError(try FleetExchange.execute(preview,now:now+151,transport:reject))
      func grant(_ scopes:String) throws {
        try EngineContext.$active.withValue(remote) {
          _ = try FleetControlCommand.run(["grant",controller,"--role","operator","--allow",scopes,"--apply"],now:now)
        }
      }
      try grant("timers,timer-control")
      XCTAssertThrowsError(try FleetExchange.execute(preview,now:now,transport:send))
      try grant("timers,timer-control,insights")
      let proposed = try FleetExchange.execute(preview,now:now,transport:send)
      let request = try XCTUnwrap(proposed["request"] as? String)
      let id = try XCTUnwrap((proposed["timer"] as? ObjectMap)?["id"] as? String)
      let apply = try FleetControlCommand.Options(["apply","studio",request,"--apply"])
      report.agentMeterVersion = "0.9.6"
      try FleetHub.save(report,for:alias)
      XCTAssertThrowsError(try FleetExchange.execute(apply,now:now+1,transport:reject))
      report.agentMeterVersion = "0.9.7"
      try FleetHub.save(report,for:alias)
      _ = try FleetExchange.execute(apply,now:now+2,transport:send)
      try EngineContext.$active.withValue(remote) {
        let saved = try TimerStore.status(id,now:now+3)
        XCTAssertEqual(saved.watch,timer().watch)
        let db = try Archive(write:true)
        try db.save([],changes:[:],samples:[],quotas:[sample(80,now+4)],index:IndexResult(now:now+4))
        XCTAssertEqual(try TimerStore.status(id,now:now+4).state,"expired")
      }
      XCTAssertFalse(fm.fileExists(atPath:TimerStore.file.path))
      let second = try FleetExchange.execute(preview,now:now+5,transport:send)
      let secondID = try XCTUnwrap(second["request"] as? String)
      try EngineContext.$active.withValue(remote) {
        _ = try FleetControlCommand.run(["deny",controller,"--apply"],now:now+6)
      }
      XCTAssertThrowsError(try FleetExchange.execute(
        FleetControlCommand.Options(["apply","studio",secondID,"--apply"]),now:now+7,transport:send))
      try EngineContext.$active.withValue(remote) {
        XCTAssertEqual(try TimerStore.rows(now:now+8).map(\.id),[id])
      }
    }
  }

  func testOlderReporterHidesRemainingOptionsAndStaleAlerts() {
    var query = FleetToolQuery(name:.timers)
    query.selections = ["--details":""]
    for version in [nil,"0.9.6","0.9.7","1.0.0"] as [String?] {
      var report:ObjectMap = ["asOf":now,"rows":[["state":"expired","alert":true] as ObjectMap]]
      FleetToolTimers.present(&report,query:query,at:now+600,stale:true,version:version,platform:"Linux")
      let metrics = (report["metrics"] as? [ObjectMap])?.compactMap { $0["metric"] as? String } ?? []
      let supported = version == "0.9.7" || version == "1.0.0"
      XCTAssertTrue(metrics.contains("quota-5h"))
      XCTAssertEqual(metrics.contains("quota-left-5h"),supported)
      XCTAssertEqual((report["scopeNote"] as? String)?.contains("0.9.7"),!supported)
      XCTAssertEqual((report["rows"] as? [ObjectMap])?.first?["alert"] as? Bool,false)
    }
  }
}
