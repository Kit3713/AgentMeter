import XCTest
import Foundation
@testable import AgentMeterEngine

final class WatchdogTimerTests:XCTestCase {
  private let now = 1_800_000_000
  private typealias Row = ObjectMap

  private func command(_ args:[String],_ offset:Int = 0) throws -> Row {
    try EngineRouter.query(["timer"]+args,now:now+offset)
  }

  private func id(_ result:Row) throws -> String {
    let value = try XCTUnwrap(result["id"] as? String)
    XCTAssertTrue(FleetID.valid(value))
    return value
  }

  func testCommittedTimerReadsDoNotWaitForWritersOrClaimAlerts() throws {
    try FleetFixtures.isolated {
      let key = try id(command(["set","3s"]))
      let saved = try Data(contentsOf:TimerStore.file)
      try IndexLease.withLock(TimerStore.file) {
        XCTAssertEqual(try TimerStore.rows(now:now+1).map(\.id),[key])
        XCTAssertEqual(try TimerStore.status(key,now:now+2).state,"active")
        XCTAssertEqual(TimerStore.summary(now:now+2)?.active,1)
        XCTAssertEqual(TimerStore.peek(now:now+3)?.expired,1)
        XCTAssertEqual(try TimerStore.rows(now:now+3,persist:false).first?.state,"expired")
        XCTAssertEqual(try Data(contentsOf:TimerStore.file),saved)
      }
      XCTAssertEqual(try TimerStore.status(key,now:now+3).state,"expired")
      XCTAssertNotEqual(try Data(contentsOf:TimerStore.file),saved)
      XCTAssertEqual(TimerStore.collect(now:now+3).map(\.id),[key])
      XCTAssertTrue(TimerStore.collect(now:now+4).isEmpty)
    }
  }

  func testSeparateCountdownsRenewalRestartAndOneClaimOnly() throws {
    try FleetFixtures.isolated {
      XCTAssertEqual(TimerStore.peek(now:now)?.active,0)
      XCTAssertFalse(fm.fileExists(atPath:TimerStore.file.path))
      let heartbeat = try id(command(["set","15s","--name","build","--heartbeat"]))
      let short = try id(command(["set","5s","--name","build"]))
      XCTAssertNotEqual(short,heartbeat)
      let initial = try Data(contentsOf:TimerStore.file)
      XCTAssertEqual(try command(["list"],2)["active"] as? Int,2)
      XCTAssertEqual(try command(["wait",short,"--timeout","0"],2)["outcome"] as? String,"timeout")
      XCTAssertEqual(try Data(contentsOf:TimerStore.file),initial)
      let renewed = try command(["check-in",heartbeat],3)
      XCTAssertEqual(renewed["generation"] as? Int,2)
      XCTAssertEqual(renewed["deadline"] as? Int,now+18)
      let saved = try Data(contentsOf:TimerStore.file)
      XCTAssertEqual(TimerStore.peek(now:now+5)?.expired,1)
      XCTAssertEqual(try TimerStore.rows(now:now+6,persist:false).first?.id,short)
      XCTAssertEqual(try Data(contentsOf:TimerStore.file),saved)
      let expired = try command(["status",short],7)
      XCTAssertEqual(TimerCommand.exitCode(expired),3)
      XCTAssertTrue(expired["alert"] as? Bool == true)
      XCTAssertThrowsError(try command(["check-in",short],7))
      XCTAssertThrowsError(try command(["cancel",short],7))
      let wait = try command(["wait","--any","--timeout","0"],8)
      XCTAssertEqual(try id(wait),short)
      XCTAssertEqual(TimerCommand.exitCode(wait),0)
      let read = TimerStore.observe(now:now+8,deliver:false)
      XCTAssertEqual(read.summary?.active,1)
      XCTAssertEqual(read.summary?.nextDeadline,now+18)
      XCTAssertTrue(read.events.isEmpty)
      XCTAssertEqual(TimerStore.collect(now:now+8).map(\.id),[short])
      XCTAssertTrue(TimerStore.collect(now:now+8).isEmpty)
      XCTAssertEqual(try command(["acknowledge",short],9)["state"] as? String,"acknowledged")
      XCTAssertEqual(try command(["cancel",heartbeat],10)["state"] as? String,"canceled")
      XCTAssertEqual(TimerCommand.exitCode(try command(["wait",heartbeat],11)),5)
      XCTAssertEqual(TimerCommand.exitCode(try command(["wait","--any"],11)),5)
      XCTAssertEqual(TimerStore.summary(now:now+86400)?.expired,0)
      XCTAssertTrue(TimerStore.collect(now:now+86400).isEmpty)
    }
  }

  func testWaitUsesElapsedTimeHonorsRenewalsAndSystemSleep() throws {
    try FleetFixtures.isolated {
      let timer = try id(command(["set","3s"]))
      var elapsed = 0.0
      let monotonic = TimerCommand.Clock(monotonic:{ elapsed },wall:{ self.now-90 },pause:{ step in
        elapsed += step
        if elapsed == 1 { XCTAssertNotNil(try? self.command(["check-in",timer],1)) }
      })
      let result = try TimerCommand.run(["wait",timer,"--timeout","10"],now:now,clock:monotonic)
      XCTAssertEqual(result["outcome"] as? String,"alert")
      XCTAssertEqual(result["waitedSeconds"] as? Int,4)
      XCTAssertEqual(result["deadline"] as? Int,now+4)
      XCTAssertEqual(result["generation"] as? Int,2)
      var wake = now+5
      let suspend = TimerCommand.Clock(monotonic:{ 0 },wall:{ wake },pause:{ _ in wake += 1200 })
      let afterSleep = try TimerCommand.run(["set","15m","--wait"],now:now+5,clock:suspend)
      XCTAssertEqual(afterSleep["outcome"] as? String,"alert")
      XCTAssertEqual(afterSleep["waitedSeconds"] as? Int,1200)
      XCTAssertEqual(TimerStore.summary(now:wake)?.expired,2)
      XCTAssertNil(TimerStore.summary(now:now))
      let immediate = try TimerCommand.run(["set","15m","--wait","--timeout","0"],now:wake)
      XCTAssertEqual(TimerCommand.exitCode(immediate),4)
      XCTAssertEqual(try TimerStore.status(id(immediate),now:wake).state,"active")
    }
  }

  func testMutationsBindTheExactReviewAndRejectConcurrentChanges() throws {
    try FleetFixtures.isolated {
      let planned = FleetID.make()
      let preview = try TimerStore.change("set",id:planned,durationSeconds:20,now:now,apply:false)
      XCTAssertNil(preview.before)
      XCTAssertFalse(fm.fileExists(atPath:TimerStore.file.path))
      _ = try TimerStore.change("set",id:planned,durationSeconds:20,now:now,apply:true)
      let original = try Data(contentsOf:TimerStore.file)
      XCTAssertThrowsError(try TimerStore.change("cancel",id:planned,now:now+1,apply:true) { _,_ in
        throw EngineFailure("Canceled review")
      })
      XCTAssertEqual(try Data(contentsOf:TimerStore.file),original)
      let first = try TimerStore.change("check-in",id:planned,expectedGeneration:1,expectedDeadline:now+20,
                                        expectedState:"active",now:now+2,apply:true)
      XCTAssertEqual(first.after.deadline,now+22)
      XCTAssertThrowsError(try TimerStore.change("cancel",id:planned,expectedGeneration:1,now:now+3,apply:true))
      XCTAssertThrowsError(try TimerStore.change("cancel",id:planned,expectedGeneration:2,
                                                 expectedDeadline:now+20,now:now+3,apply:true))
      XCTAssertThrowsError(try TimerStore.change("cancel",id:planned,expectedGeneration:2,
                                                 expectedState:"active",now:now+22,apply:true))
      XCTAssertEqual(try TimerStore.status(planned,now:now+22).state,"expired")
    }
  }

  func testLateAlertAfterSleepIsAvailableToAnotherWait() throws {
    try FleetFixtures.isolated {
      let first = try id(command(["set","5m"]))
      _ = try command(["set","10m"])
      var wake = now
      let clock = TimerCommand.Clock(monotonic:{ 0 },wall:{ wake },pause:{ _ in wake += 900 })
      let result = try TimerCommand.run(["wait","--any","--timeout","60"],now:now,clock:clock)
      XCTAssertEqual(TimerCommand.exitCode(result),4)
      XCTAssertEqual(result["alert"] as? Bool,false)
      let next = try TimerCommand.run(["wait","--any","--timeout","0"],now:wake)
      XCTAssertEqual(TimerCommand.exitCode(next),0)
      XCTAssertEqual(try id(next),first)
      XCTAssertEqual(TimerStore.peek(now:wake)?.expired,2)
    }
  }

  func testLocalProcessRechecksEarlierClockOnlyBeforeMutation() throws {
    try FleetFixtures.isolated {
      _ = try command(["set","5m"],1)
      let ticked = TimerCommand.Clock(wall:{ self.now+1 })
      let report = try TimerCommand.run(["set","10m"],now:now,clock:ticked)
      XCTAssertEqual(report["createdAt"] as? Int,now+1)
      XCTAssertEqual(report["asOf"] as? Int,now+1)
      XCTAssertEqual(report["deadline"] as? Int,now+601)
      let timer = try id(report)
      let checked = try TimerCommand.run(["check-in",timer],now:now,clock:ticked)
      XCTAssertEqual(checked["generation"] as? Int,2)
      let refreshed = try TimerCommand.run(["list"],now:now,clock:ticked)
      XCTAssertEqual(refreshed["active"] as? Int,2)
      let immutable = try Data(contentsOf:TimerStore.file)
      XCTAssertThrowsError(try TimerStore.change("cancel",id:timer,now:now,apply:true))
      XCTAssertThrowsError(try TimerCommand.run(["cancel",timer],now:now,clock:.init(wall:{ self.now })))
      XCTAssertThrowsError(try TimerCommand.run(["set","10m"],now:now,clock:.init(wall:{ self.now+120 })))
      XCTAssertEqual(try Data(contentsOf:TimerStore.file),immutable)
      // A second writer can finish between two attempts by the same
      // caller. The clock may catch up without repeating a mutation.
      _ = try command(["set","5m"],3)
      var tick = now
      let queued = TimerCommand.Clock(wall:{ tick += 1; return tick })
      let one = try TimerCommand.run(["set","10m"],now:now,clock:queued)
      XCTAssertEqual(one["createdAt"] as? Int,now+3)
      XCTAssertEqual(try command(["list"],3)["active"] as? Int,4)
    }
  }

  func testFleetSummaryDeduplicatesAndExcludesPausedOldOrElapsedReports() throws {
    try FleetFixtures.isolated {
      let local = try id(command(["set","5m","--name","Private timer"]))
      let peer = FleetPeer(host:"studio",windows:false,models:false)
      try FleetHub.add(peer)
      var host = FleetFixtures.report("studio",now)
      host.timers = TimerSummary(asOf:now,active:2,expired:1,nextDeadline:now+15,earliestExpired:now-1)
      try FleetHub.save(host,for:peer)
      let duplicate = FleetPeer(host:"alias",windows:false,models:false)
      try FleetHub.add(duplicate)
      var other = FleetFixtures.report("alias",now-1)
      other.timers = TimerSummary(asOf:now-1,active:99,expired:0)
      try FleetHub.save(other,for:duplicate)
      let old = FleetPeer(host:"older",windows:false,models:false)
      try FleetHub.add(old)
      try FleetHub.save(FleetFixtures.report("older",now,id:FleetFixtures.south),for:old)
      let result = try command(["list","--fleet"],1)
      XCTAssertEqual(result["reporting"] as? Int,2)
      XCTAssertEqual(result["active"] as? Int,3)
      XCTAssertEqual(result["expired"] as? Int,1)
      XCTAssertEqual(result["nextDeadline"] as? Int,now+15)
      XCTAssertEqual(result["partial"] as? Bool,true)
      XCTAssertEqual((result["hosts"] as? [Row])?.count,3)
      let data = String(decoding:try JSONSerialization.data(withJSONObject:result),as:UTF8.self)
      XCTAssertFalse(data.contains(local))
      XCTAssertFalse(data.contains("Private timer"))
      XCTAssertTrue(TimerCommand.table(result).contains("Next deadline"))
      XCTAssertEqual(try command(["list","--machine","@local"],2)["active"] as? Int,1)
      XCTAssertEqual(try command(["list","--machine",FleetFixtures.north],2)["active"] as? Int,2)
      XCTAssertNil(try command(["list","--machine","older"],2)["active"])
      XCTAssertThrowsError(try command(["list","--machine","unknown"],2))
      try FleetHub.pause(peer,true)
      // Pause applies to a registration. The other connection still has a
      // current report for this installation, with its own complete counts.
      let viaAlias = try command(["list","--fleet"],3)
      XCTAssertEqual(viaAlias["reporting"] as? Int,2)
      XCTAssertEqual(viaAlias["active"] as? Int,100)
      XCTAssertEqual(viaAlias["expired"] as? Int,0)
      XCTAssertEqual(try command(["list","--machine",FleetFixtures.north],3)["active"] as? Int,99)
      try FleetHub.pause(duplicate,true)
      XCTAssertEqual(try command(["list","--fleet"],3)["reporting"] as? Int,1)
      try FleetHub.pause(peer,false)
      let expired = try command(["list","--machine","studio"],15)
      XCTAssertNil(expired["active"])
      XCTAssertTrue(TimerCommand.table(expired).contains("Historical only"))
      XCTAssertEqual(try command(["list","--fleet"],180)["active"] as? Int,1)
    }
  }

  func testUnexpectedTimerStateCannotBeSilentlyOverwritten() throws {
    try FleetFixtures.isolated {
      _ = try command(["set","15m"])
      let bytes = Data("{\"version\":2,\"savedAt\":1800000000,\"items\":[],\"delivered\":[]}".utf8)
      try bytes.write(to:TimerStore.file)
      XCTAssertNil(TimerStore.peek(now:now))
      XCTAssertThrowsError(try command(["set","5m"]))
      XCTAssertEqual(try Data(contentsOf:TimerStore.file),bytes)
    }
  }

  func testMeasuredThresholdsRequireEvidenceAndRespectStrictComparison() throws {
    try FleetFixtures.isolated {
      let inclusive = try id(command(["set","--watch","system-cpu","--at-least","40","--name","Private label"]))
      let strict = try id(command(["set","--watch","system-cpu","--above","40"]))
      let sustained = try id(command(["set","10s","--watch","system-cpu","--above","39"]))
      XCTAssertNil(TimerStore.peek(now:now+99)?.earliestExpired)
      func poll(_ offset:Int,_ cpu:Double,_ deliver:Bool) -> [WatchdogTimer] {
        var impact = FleetFixtures.impact(now+offset)
        impact.load.systemCPU = cpu
        return TimerEvidence.withReadings(meter:nil,impact:impact) {
          TimerStore.observe(now:now+offset,deliver:deliver).events
        }
      }
      XCTAssertEqual(poll(5,40,true).map(\.id),[inclusive])
      let before = try Data(contentsOf:TimerStore.file)
      XCTAssertTrue(poll(5,40,true).isEmpty)
      XCTAssertEqual(try Data(contentsOf:TimerStore.file),before)
      XCTAssertEqual(poll(10,40,true).map(\.id),[sustained])
      XCTAssertTrue(poll(15,41,false).isEmpty)
      XCTAssertEqual(poll(20,0,true).map(\.id),[strict])
      let alerted = try TimerStore.status(inclusive,now:now+20)
      XCTAssertEqual(alerted.observation?.through,now+5)
      let wire = alerted.json(at:now+20)
      XCTAssertNil(wire["name"])
      XCTAssertNotNil(WatchdogTimer.checked(wire,at:now+20))
      var altered = wire
      altered["name"] = "Private label"
      XCTAssertNil(WatchdogTimer.checked(altered,at:now+20))
      altered = wire
      altered["alert"] = 1
      XCTAssertNil(WatchdogTimer.checked(altered,at:now+20))
      var wrongSource = alerted
      wrongSource.observation = TimerObservation(state:"triggered",since:now,through:now+5,value:40,
                                                triggeredAt:now+5,source:"quota")
      XCTAssertNil(WatchdogTimer.checked(wrongSource.json(at:now+20),at:now+20))
      wrongSource.observation = TimerObservation(state:"triggered",since:now,through:now+5,value:101,
                                                triggeredAt:now+5,source:"dashboard")
      XCTAssertNil(WatchdogTimer.checked(wrongSource.json(at:now+20),at:now+20))
    }
  }

  func testWindowsCatalogAllowsHostWritesAndExplainsProcessTransferLimit() throws {
    let windows = TimerCommand.catalog(on:"Windows").compactMap { $0["metric"] as? String }
    XCTAssertFalse(windows.contains("ai-writes"))
    XCTAssertTrue(windows.contains("host-writes"))
    XCTAssertTrue(TimerCommand.catalog(on:"Linux").contains { $0["metric"] as? String == "ai-writes" })
    XCTAssertTrue(TimerCommand.catalog(on:"macOS").contains { $0["metric"] as? String == "ai-writes" })
    try FleetFixtures.isolated {
      let args = ["set","--watch","ai-writes","--above","1000"]
      #if os(Windows)
      XCTAssertThrowsError(try command(args)) { error in
        XCTAssertTrue((error as? EngineFailure)?.message.contains("host-writes") == true)
      }
      XCTAssertFalse(fm.fileExists(atPath:TimerStore.file.path))
      #else
      XCTAssertEqual(try command(args)["mode"] as? String,"condition")
      #endif
    }
  }

  func testLateLocalCheckInPreservesTheFirstObservedThresholdCrossing() throws {
    try FleetFixtures.isolated {
      let timer = try id(command(["set","--watch","system-cpu","--above","30"]))
      try TimerEvidence.withReadings(meter:nil,impact:FleetFixtures.impact(now+5)) {
        XCTAssertThrowsError(try command(["check-in",timer],5))
      }
      var later = FleetFixtures.impact(now+10)
      later.load.systemCPU = 10
      let status = try TimerEvidence.withReadings(meter:nil,impact:later) {
        try TimerStore.status(timer,now:now+10)
      }
      XCTAssertEqual(status.state,"expired")
      XCTAssertEqual(status.generation,1)
      XCTAssertEqual(status.observation?.value,40)
      XCTAssertEqual(status.deadline,now+5)
    }
  }

  func testStrictNamesIDsOptionsAndBoundedDurations() throws {
    try FleetFixtures.isolated {
      for metric in ["tokens-today","tokens-minute","host-writes"] {
        XCTAssertNil(TimerCommand.watch(metric:metric,above:"1000000000000000.000001",provider:nil))
        XCTAssertNil(TimerCommand.watch(metric:metric,above:"999999999999999.999999",provider:nil))
        XCTAssertEqual(TimerCommand.watch(metric:metric,above:"1000000000000000.000000",provider:nil)?.above,1e15)
      }
      XCTAssertEqual(TimerCommand.duration("1s"),1)
      XCTAssertEqual(TimerCommand.duration("30d"),2592000)
      for raw in ["0s","-1s","+1m","01m","31d","15 minutes","1.5h","1h30m","99999999m"] {
        XCTAssertNil(TimerCommand.duration(raw),raw)
      }
      let bad = [["set"],["set","1s","--name","/private/path"],["set","1s","--name","a\nb"],
                 ["set","1m","--name","a","--name","b"],["set","1m","--timeout","5"],
                 ["set","1m","--watch","inactive"],["set","--watch","inactive","--provider","CC"],
                 ["set","--watch","system-cpu","--above","90","--at-least","91"],
                 ["set","--watch","quota-used","--window","9d","--provider","claude","--above","80"],
                 ["set","--watch","quota-used","--provider","CC","--above","90"],
                 ["set","--watch","ai-watts","--above","inf"],["set","1s","--command","test"],
                 ["list","--json","--json"],["wait","--any","--timeout","-1"],["cancel","abc"],
                 ["check-in",String(repeating:"A",count:32)]]
      for args in bad { XCTAssertThrowsError(try command(args),args.joined(separator:" ")) }
      XCTAssertFalse(fm.fileExists(atPath:TimerStore.file.path))
      let normalized = try command(["set","--watch","quota-used","--provider","claude","--window","7d","--above","80"])
      let watch = try XCTUnwrap(normalized["watch"] as? Row)
      XCTAssertEqual(watch["metric"] as? String,"quota-7d")
      XCTAssertEqual(watch["provider"] as? String,"CC")
      XCTAssertEqual(normalized["durationSeconds"] as? Int,0)
      XCTAssertEqual(normalized["state"] as? String,"active")
      XCTAssertNil(normalized["deadline"])
    }
  }
}
