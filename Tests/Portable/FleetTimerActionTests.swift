import Foundation
import XCTest
@testable import AgentMeterEngine

/// The transport below is an in-process pair of disposable installation
/// profiles. No SSH client, notification service or provider is involved.
final class FleetTimerActionTests:XCTestCase {
  typealias Options = FleetControlCommand.Options
  let now = 1_811_123_400
  let actor = FleetFixtures.north
  let target = FleetFixtures.south

  private func grant(_ scopes:Set<FleetCapability> = [.timers,.timerControl],until:Int? = nil) throws {
    var policy = try FleetPolicy.load() ?? FleetPolicy(machineID:target)
    policy.grants[actor] = FleetGrant(role:.operations,allow:scopes,revision:FleetID.make(),
                                      expires:until ?? now+3600)
    try policy.save()
  }

  private func ticket(_ change:FleetChange? = nil,kind:FleetRequest.Kind = .preview,id:String = FleetID.make(),
                      plus:Int = 0) throws -> FleetTicket {
    let when = now+plus
    let request = FleetRequest(kind:kind,id:id,actor:actor,target:target,at:when,change:change)
    let reply = try FleetOperator.receive(request,boundActor:actor,now:when,uptime:{ 0 })
    XCTAssertTrue(reply.matches(request,now:when))
    let wire = String(decoding:try JSONEncoder().encode(reply),as:UTF8.self)
    XCTAssertFalse(wire.contains("private"))
    XCTAssertFalse(wire.contains("\"name\""))
    return try XCTUnwrap(reply.ticket)
  }

  func testExplicitGrantsTypedRulesAndNoNamesOrUnrelatedFlags() throws {
    try FleetFixtures.isolated {
      let action = FleetChange(operation:.timerSet,value:"1h")
      for scopes:Set<FleetCapability> in [[.timers],[.insights],[.insights,.timers],[.history,.configuration]] {
        try grant(scopes)
        XCTAssertThrowsError(try ticket(action))
      }
      try grant()
      for bad in ["","0s","-1s","+1s","1H","1.5h","123","366d","1h task","1h/2h"] {
        XCTAssertFalse(FleetChange(operation:.timerSet,value:bad).valid,bad)
        XCTAssertFalse(FleetChange(operation:.timerCancel,value:bad).valid,bad)
      }
      for flags in [["--name":"private"],["--watch":"unknown"],["--provider":"CC"],["--window":"7d"],
                    ["--watch":"system-cpu","--above":"90","--at-least":"92"],
                    ["--heartbeat":"","--watch":"waiting","--above":"0"],
                    ["--watch":"quota-burn","--window":"7d","--provider":"private","--above":"1"]] {
        XCTAssertThrowsError(try FleetTimerAction.proposed("5m",flags))
      }
      XCTAssertThrowsError(try FleetTimerAction.proposed(nil,["--watch":"inactive","--provider":"codex"]))
      let rule = try FleetTimerAction.proposed(nil,["--watch":"quota-burn","--window":"7d",
                                                   "--provider":"claude","--at-least":"2.25"])
      XCTAssertEqual(rule.timerWatch?.metric,"pace-7d")
      XCTAssertEqual(rule.timerWatch?.provider,"CC")
      XCTAssertEqual(rule.timerWatch?.atLeast,true)
      XCTAssertEqual(FleetTimerAction.seconds(rule),0)
      XCTAssertThrowsError(try ticket(rule))
      XCTAssertFalse(FleetChange(operation:.suspend,timerWatch:rule.timerWatch).valid)
      XCTAssertFalse(FleetChange(operation:.timerSet,value:"3h",timerWatch:rule.timerWatch,heartbeat:true).valid)
      try grant([.timers,.timerControl,.insights])
      let proposed = try ticket(rule)
      XCTAssertEqual(proposed.json["requiresAll"] as? [String],["insights","timer-control","timers"])
      XCTAssertFalse(fm.fileExists(atPath:TimerStore.file.path))
      let applied = try ticket(kind:.apply,id:proposed.id,plus:1)
      let id = try XCTUnwrap(applied.timerReceipt?.id)
      XCTAssertEqual(applied.timerReceipt?.generation,1)
      XCTAssertNil(applied.timerReceipt?.deadline)
      XCTAssertEqual(applied.effect.timer?.watch,rule.timerWatch)
      try grant()
      XCTAssertThrowsError(try ticket(FleetChange(operation:.timerCancel,value:id),plus:3))
      XCTAssertTrue(try TimerStore.rows(now:now+3,includeConditions:false,persist:false).isEmpty)
    }
  }

  func testReviewedTargetDeadlineReplayAndJournalRecovery() throws {
    try FleetFixtures.isolated {
      try grant()
      let plan = try ticket(FleetChange(operation:.timerSet,value:"30s",heartbeat:true))
      let timer = try XCTUnwrap(plan.effect.timer)
      XCTAssertEqual(timer.mode,"heartbeat")
      XCTAssertTrue(FleetID.valid(timer.id))
      XCTAssertFalse(fm.fileExists(atPath:TimerStore.file.path))
      let applied = try ticket(kind:.apply,id:plan.id,plus:5)
      XCTAssertEqual(applied.phase,.verified)
      XCTAssertEqual(applied.timerReceipt?.deadline,now+35)
      XCTAssertEqual(applied.timerReceipt?.changedAt,now+5)
      XCTAssertNil(applied.recovery)
      XCTAssertThrowsError(try ticket(kind:.apply,id:plan.id,plus:6))
      XCTAssertEqual(try ticket(kind:.status,id:plan.id,plus:6),applied)
      let journal = try FleetJournal(write:false)
      XCTAssertEqual(try journal.entries(limit:50,request:plan.id).filter {
        $0["outcome"] as? String == "verified"
      }.count,1)
      let renewal = try ticket(FleetChange(operation:.timerCheckIn,value:timer.id),plus:9)
      XCTAssertEqual(renewal.expires,now+35)
      let adjusted = try ticket(kind:.apply,id:renewal.id,plus:10)
      XCTAssertEqual(adjusted.timerReceipt?.generation,2)
      XCTAssertEqual(adjusted.timerReceipt?.deadline,now+40)
      let stale = try ticket(FleetChange(operation:.timerCancel,value:timer.id),plus:12)
      _ = try TimerStore.change("check-in",id:timer.id,now:now+14,apply:true)
      XCTAssertThrowsError(try ticket(kind:.apply,id:stale.id,plus:15))
      let latest = try ticket(FleetChange(operation:.timerCheckIn,value:timer.id),plus:16)
      XCTAssertThrowsError(try ticket(kind:.apply,id:latest.id,plus:44))
      XCTAssertThrowsError(try ticket(FleetChange(operation:.timerCheckIn,value:timer.id),plus:45))
      let ack = try ticket(FleetChange(operation:.timerAcknowledge,value:timer.id),plus:45)
      XCTAssertEqual(ack.effect.timer?.beforeState,"expired")
      let stopped = try ticket(kind:.apply,id:ack.id,plus:46)
      XCTAssertEqual(stopped.timerReceipt?.state,"acknowledged")
      XCTAssertEqual(stopped.timerReceipt?.generation,4)
      var bad = stopped
      bad.timerReceipt = nil
      XCTAssertFalse(bad.valid)
      bad.timerReceipt = FleetTimerReceipt(id:FleetID.make(),state:"acknowledged",generation:4,changedAt:now+46,deadline:now+44)
      XCTAssertFalse(bad.valid)
      XCTAssertFalse(stopped.matches(bad))
      var edited = applied
      edited.timerReceipt = FleetTimerReceipt(id:timer.id,state:"active",generation:1,changedAt:now+5,deadline:now+46)
      XCTAssertFalse(edited.valid)
      XCTAssertThrowsError(try ticket(FleetChange(operation:.timerAcknowledge,value:timer.id),plus:48))
    }
  }

  func testNamesStayLocalAndGrantExpiryRevocationAndApprovalTimeAreRechecked() throws {
    try FleetFixtures.isolated {
      try grant(until:now+4)
      let row = try TimerStore.change("set",id:FleetID.make(),durationSeconds:60,name:"private project",now:now,apply:true)
      let cancel = FleetChange(operation:.timerCancel,value:row.after.id)
      let plan = try ticket(cancel)
      XCTAssertEqual(plan.expires,now+4)
      XCTAssertThrowsError(try ticket(kind:.apply,id:plan.id,plus:4))
      try grant()
      XCTAssertThrowsError(try ticket(kind:.apply,id:plan.id,plus:2))
      let next = try ticket(cancel,plus:5)
      try grant([.timers])
      XCTAssertThrowsError(try ticket(kind:.apply,id:next.id,plus:6))
      XCTAssertThrowsError(try ticket(kind:.status,id:next.id,plus:6))
      try grant()
      let approved = try ticket(cancel,plus:7)
      XCTAssertEqual(try ticket(kind:.apply,id:approved.id,plus:9).timerReceipt?.state,"canceled")
      let stored = try TimerStore.status(row.after.id,now:now+10)
      XCTAssertEqual(stored.name,"private project")
      XCTAssertEqual(stored.generation,2)
    }
  }

  func testManagedPreviewPinsIdentityVersionAndSurvivesLostReplyWithoutRepeating() throws {
    try FleetDetailFixture.paired(now:now) { remote,controller,device,send in
      try FleetDetailFixture.matchReporterPlatform(device,now:now)
      let enroll = ["enroll","studio","--id",device,"--channel","restricted","--role","operator","--apply"]
      _ = try FleetControlCommand.run(enroll,now:now)
      let args = ["preview","studio","timer-set","5m","--heartbeat"]
      let options = try Options(args+["--expected-id",device])
      XCTAssertThrowsError(try FleetExchange.execute(options,now:now,transport:send))
      try EngineContext.$active.withValue(remote) {
        _ = try FleetControlCommand.run(["grant",controller,"--role","operator","--allow","timers,timer-control","--apply"],now:now)
      }
      let reject:FleetExchange.Transport = { _,_ in
        XCTFail("A malformed or unbound preview reached the reporter.")
        throw FleetOperator.denied
      }
      for suffix in [["--name","private"],["--expected-id",FleetID.make()],["--heartbeat"],["--apply"]] {
        XCTAssertThrowsError(try FleetExchange.execute(Options(args+suffix),now:now,transport:reject))
      }
      let alias = try XCTUnwrap(FleetHub.list().first { $0.id == "studio" })
      var old = try XCTUnwrap(MachineReport.read(FleetHub.file(alias)))
      // A resources-only report is deliberately ineligible for a change.
      XCTAssertTrue(old.partial)
      XCTAssertThrowsError(try FleetExchange.execute(options,now:now,transport:reject))
      old.tools = FleetFixtures.report(alias.id,now,id:device).tools
      let complete = old
      old.agentMeterVersion = "0.8.1"
      try FleetHub.save(old,for:alias)
      XCTAssertThrowsError(try FleetExchange.execute(options,now:now,transport:reject))
      try FleetHub.save(complete,for:alias)
      XCTAssertThrowsError(try FleetExchange.execute(options,now:now+151,transport:reject))
      let preview = try FleetExchange.execute(options,now:now,transport:send)
      let request = try XCTUnwrap(preview["request"] as? String)
      let id = try XCTUnwrap((preview["timer"] as? ObjectMap)?["id"] as? String)
      let apply = try Options(["apply","studio",request,"--apply"])
      XCTAssertThrowsError(try FleetExchange.execute(apply,now:now+2) { alias,packet in
        _ = try send(alias,packet)
        throw FleetOperator.unavailable
      })
      XCTAssertThrowsError(try FleetExchange.execute(apply,now:now+3,transport:reject))
      let status = try FleetExchange.execute(Options(["status","studio",request]),now:now+4,transport:send)
      XCTAssertEqual(status["phase"] as? String,"verified")
      XCTAssertEqual((status["timerReceipt"] as? ObjectMap)?["id"] as? String,id)
      try EngineContext.$active.withValue(remote) {
        XCTAssertEqual(try TimerStore.rows(now:now+6,persist:false).map(\.id),[id])
      }
      XCTAssertFalse(fm.fileExists(atPath:TimerStore.file.path))
    }
  }

  func testUnsupportedWindowsTransferRuleCannotReachAReporter() throws {
    try FleetDetailFixture.paired(now:now) { _,_,device,_ in
      try FleetDetailFixture.matchReporterPlatform(device,now:now,platform:"Windows")
      let host = try XCTUnwrap(FleetHub.list().first { $0.id == "studio" })
      var report = try XCTUnwrap(MachineReport.read(FleetHub.file(host)))
      report.tools = []
      try FleetHub.save(report,for:host)
      _ = try FleetControlCommand.run(["enroll","studio","--id",device,"--channel","restricted",
                                       "--role","operator","--apply"],now:now)
      let options = try Options(["preview","studio","timer-set","--watch","ai-writes","--above","1000"])
      XCTAssertThrowsError(try FleetExchange.execute(options,now:now) { _,_ in
        XCTFail("Unsupported Windows condition was sent")
        throw FleetOperator.denied
      }) { error in
        XCTAssertTrue((error as? EngineFailure)?.message.contains("host-writes") == true)
      }
    }
  }
}
