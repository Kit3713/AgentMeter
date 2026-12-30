import Foundation
import XCTest
@testable import AgentMeterEngine

/// Advance a simulated clock. Every request and response is still encoded
/// and checked by the regular Fleet pair. No socket or actual delay is used.
final class FleetTimerWaitTests:XCTestCase {
  typealias Options = FleetControlCommand.Options
  let now = 1_811_123_400

  private final class Clock {
    var time:Int
    var pauses = [Int]()
    var stopped = false
    var block:(() throws -> Void)?
    init(_ now:Int) { time = now }
    var fake:FleetTimerWait.Clock {
      FleetTimerWait.Clock(seconds:{ Double(self.time) },date:{ self.time },pause:{ seconds in
        let duration = Int(seconds)
        self.pauses.append(duration)
        self.time += duration
        do { try self.block?() } catch { XCTFail("Synthetic clock transition failed") }
      },stopped:{ self.stopped })
    }
  }

  private func options(_ id:String = "--any",timeout:Int = 60,details:Bool = false) throws -> Options {
    try Options(["timer-wait","studio",id,"--source","live","--timeout",String(timeout)] + (details ? ["--details"]:[]))
  }

  func testAwaitOneConfirmedAlertWithNoNamesAcknowledgmentOrClockInference() throws {
    try FleetDetailFixture.paired(now:now) { remote,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      let id = FleetID.make()
      try EngineContext.$active.withValue(remote) {
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","timers","--apply"],now:now)
        _ = try TimerStore.change("set",id:id,durationSeconds:20,name:"private title",now:now,apply:true)
      }
      let clock = Clock(now)
      var sent = [Int]()
      let result = try FleetTimerWait.run(options(id),now:now,clock:clock.fake) { alias,packet in
        sent.append(packet.at)
        XCTAssertEqual(packet.kind,.inspect)
        XCTAssertEqual(packet.tool?.name,.timers)
        XCTAssertEqual(packet.tool?.limit,1)
        XCTAssertEqual(packet.tool?.selections,["--timer":id])
        return try send(alias,packet)
      }
      XCTAssertEqual(sent,[now,now+15,now+30])
      XCTAssertEqual(result["outcome"] as? String,"alert")
      XCTAssertEqual(result["id"] as? String,id)
      XCTAssertEqual(result["waitedSeconds"] as? Int,30)
      XCTAssertEqual(result["machineID"] as? String,target)
      XCTAssertEqual(TimerCommand.exitCode(result),0)
      XCTAssertFalse(String(decoding:try JSONSerialization.data(withJSONObject:result),as:UTF8.self).contains("private"))
      try EngineContext.$active.withValue(remote) {
        let timer = try TimerStore.status(id,now:clock.time)
        XCTAssertEqual(timer.state,"expired")
        XCTAssertEqual(timer.generation,1)
      }
    }
  }

  func testAnyReadsOneEarliestAlertEvenBeyondFirstPageAndStopsOnCanceledTimer() throws {
    try FleetDetailFixture.paired(now:now) { remote,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      let first = FleetID.make(), second = FleetID.make()
      try EngineContext.$active.withValue(remote) {
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","timers,insights","--apply"],now:now)
        _ = try TimerStore.change("set",id:first,durationSeconds:30,now:now-90,apply:true)
        _ = try TimerStore.change("set",id:second,durationSeconds:30,now:now-70,apply:true)
        for _ in 0..<21 { _ = try TimerStore.change("set",id:FleetID.make(),durationSeconds:90,now:now,apply:true) }
      }
      let clock = Clock(now)
      let any = try FleetTimerWait.run(options(timeout:0,details:true),now:now,clock:clock.fake,transport:send)
      XCTAssertEqual(any["id"] as? String,first)
      XCTAssertEqual(any["checks"] as? Int,1)
      XCTAssertEqual(any["includesConditions"] as? Bool,true)
      let canceled = FleetID.make()
      try EngineContext.$active.withValue(remote) {
        _ = try TimerStore.change("set",id:canceled,durationSeconds:90,now:now,apply:true)
        _ = try TimerStore.change("cancel",id:canceled,now:now,apply:true)
      }
      let stop = try FleetTimerWait.run(options(canceled),now:now,clock:clock.fake,transport:send)
      XCTAssertEqual(stop["outcome"] as? String,"stopped")
      XCTAssertEqual(TimerCommand.exitCode(stop),5)
      XCTAssertTrue(clock.pauses.isEmpty)
    }
  }

  func testTimeoutRevocationChangedGrantAndStaleBindingStopPolling() throws {
    try FleetDetailFixture.paired(now:now) { remote,actor,target,send in
      try FleetDetailFixture.matchReporterPlatform(target,now:now)
      try EngineContext.$active.withValue(remote) {
        _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","timers","--apply"],now:now)
      }
      let empty = try FleetTimerWait.run(options(),now:now,clock:Clock(now).fake,transport:send)
      XCTAssertEqual(empty["outcome"] as? String,"stopped")
      XCTAssertEqual(empty["checks"] as? Int,1)
      try EngineContext.$active.withValue(remote) {
        _ = try TimerStore.change("set",id:FleetID.make(),durationSeconds:90,now:now,apply:true)
      }
      let timeout = Clock(now)
      let result = try FleetTimerWait.run(options(timeout:26),now:now,clock:timeout.fake,transport:send)
      XCTAssertEqual(result["outcome"] as? String,"timeout")
      XCTAssertEqual(TimerCommand.exitCode(result),4)
      XCTAssertEqual(timeout.pauses,[15,11])
      XCTAssertEqual(result["checks"] as? Int,2)
      XCTAssertNil(result["deadline"])
      XCTAssertThrowsError(try FleetTimerWait.run(options(details:true),now:now,clock:Clock(now).fake,transport:send))
      let changed = Clock(now)
      changed.block = {
        try EngineContext.$active.withValue(remote) {
          _ = try FleetControlCommand.run(["grant",actor,"--role","observer","--allow","timers","--apply"],now:self.now)
        }
      }
      XCTAssertThrowsError(try FleetTimerWait.run(options(),now:now,clock:changed.fake,transport:send))
      XCTAssertEqual(changed.pauses,[15])
      let revoked = Clock(now)
      revoked.block = {
        try EngineContext.$active.withValue(remote) {
          _ = try FleetControlCommand.run(["deny",actor,"--apply"],now:self.now)
        }
      }
      XCTAssertThrowsError(try FleetTimerWait.run(options(),now:now,clock:revoked.fake,transport:send))
      XCTAssertEqual(revoked.pauses,[15])
      XCTAssertThrowsError(try FleetTimerWait.run(options(),now:now+151,clock:Clock(now+151).fake) { _,_ in
        XCTFail("A stale host was contacted")
        throw FleetOperator.denied
      })
    }
  }

  func testNoDefaultLiveConnectionAndNoCachedOrMalformedWait() throws {
    try FleetFixtures.isolated {
      let malformed = [
        ["studio","--any","--timeout","30"],["studio","--any","--source","cached","--timeout","10"],
        ["studio","--source","live","--timeout","0"],["studio","bad","--source","live","--timeout","0"],
        ["studio",FleetID.make(),"--any","--source","live","--timeout","0"],
        ["studio","--any","--source","live","--timeout","01"],["studio","--any","--source","live","--timeout","604801"],
        ["studio","--any","--source","live","--timeout","10","--apply"],
        ["studio","--any","--source","live","--timeout","10","--expected-id","bad"]
      ]
      for args in malformed {
        XCTAssertThrowsError(try FleetTimerWait.run(Options(["timer-wait"]+args),now:now,clock:Clock(now).fake) { _,_ in
          XCTFail("Unexpected contact")
          throw FleetOperator.denied
        })
      }
    }
  }
}
