import Foundation
import XCTest
@testable import AgentMeterEngine

final class FleetQuotaWaitTests:XCTestCase {
  typealias Options = FleetControlCommand.Options
  typealias Transport = FleetExchange.Transport
  private let now = 1_798_000_000
  private let peer = FleetPeer(host:"studio",windows:false,models:false)

  private final class Simulated {
    var elapsed:Double = 0
    var offset = 0
    var cancelled = false
    var pauses:[Double] = []
    var duringPause:(() throws -> Void)?
    var clock:FleetQuotaWait.Clock {
      .init(seconds:{ self.elapsed },date:{ 1_798_000_000 + Int(self.elapsed) + self.offset },
            pause:{ value in
              self.elapsed += value
              self.pauses.append(value)
              do { try self.duringPause?() } catch { XCTFail("Unexpected fixture failure: \(error)") }
            },stopped:{ self.cancelled })
    }
  }

  private func args(_ account:String,_ threshold:String = "50",timeout:Int = 0,
                    window:String = "5h") -> [String] {
    ["wait","studio",account,"--window",window,"--below",threshold,
     "--timeout",String(timeout),"--source","live"]
  }

  private func fails(_ code:Int32, file:StaticString = #filePath, line:UInt = #line,
                     _ block:() throws -> ObjectMap) {
    XCTAssertThrowsError(try block(),file:file,line:line) { error in
      XCTAssertEqual((error as? EngineFailure)?.code,code,String(describing:error),file:file,line:line)
    }
  }

  private func save(_ remote:EngineContext,_ time:Int,_ percent:Double, age:Int = 0) throws {
    try EngineContext.$active.withValue(remote) {
      let amounts = Array(repeating:Counts(),count:sources.count)
      let values = [
        Sample(provider:0,minutes:300,used:percent,reset:time+1000,time:time-age,feed:"private-source"),
        Sample(provider:0,minutes:10080,used:2.25,reset:time+5000,time:time),
        Sample(provider:1,minutes:300,used:0,reset:time+600,time:time)]
      let meter = Meter(updated:time,today:amounts,week:amounts,recent:[],perMinute:0,projectedHour:0,
                        limits:values,exhaust:[:],days:[:],models:[:],problems:["private-problem"])
      try JSONEncoder().encode(meter).write(to:cache)
    }
  }

  private func pair(_ block:(EngineContext,String,String,String,@escaping Transport) throws -> Void) throws {
    #if os(Windows)
    throw XCTSkip("The paired fixture uses a Unix route. The packaged CLI checks exercise Windows routing.")
    #else
    try FleetDetailFixture.paired(now:now) { remote,owner,target,send in
      var machine = MachineReport(name:peer.id,platform:FleetInspection.platformName,sample:FleetFixtures.impact(now))
      machine.machineID = target
      try FleetHub.save(machine,for:peer)
      _ = try EngineContext.$active.withValue(remote) {
        try FleetControlCommand.run(["grant",owner,"--role","observer","--allow","insights",
                                     "--hours","1","--apply"],now:now)
      }
      try save(remote,now,50)
      let selection = ["inspect",peer.id,"quotas","--by","5h","--source","live"]
      let first = try FleetTools.inspect(Options(selection),now:now,transport:send)
      let windows = try XCTUnwrap(first["windows"] as? [ObjectMap])
      let account = try XCTUnwrap(windows.first(where:{ $0["usedPct"] as? Double == 50 })?["account"] as? String)
      XCTAssertTrue(FleetID.valid(account))
      try block(remote,owner,target,account,send)
    }
    #endif
  }

  func testExplicitLiveSourceAndStrictLocalWaitBounds() throws {
    let id = FleetID.make()
    let good = args(id)
    let bad = [
      Array(good.dropLast(2)), Array(good.dropLast(1)) + ["cached"], args("CX"), args("private"),
      args(id,"NaN"), args(id,"0"), args(id,"101"), args(id,timeout:-1), args(id,timeout:604801),
      args(id,window:"1h"), good+["--apply"], good+["--limit","1"], good+["--expected-id","invalid"],
      good+["--source","live"], good+["--json","--json"], good+["--csv"],
      ["wait","studio",id,"--window","5h","--below","50","--source","live"]]
    for values in bad {
      fails(1) { try FleetControlCommand.run(values,now:now) }
    }
    for value in ["0.001","99.9999","100"] {
      XCTAssertNoThrow(try FleetQuotaWait.Request(Options(args(id,value,timeout:604800))))
    }
    for desktop in [false,true] {
      let schema = Report.commandSchema(compact:false,desktop:desktop)
      XCTAssertEqual(schema["manageWait"] as? String,FleetQuotaWait.help)
      XCTAssertTrue((schema["engine"] as? [String:String])?["manage"]?.contains("manage wait HOST") == true)
      for help in [["help","manage","wait"],["manage","wait","--help"]] {
        XCTAssertEqual(try EngineRouter.command(help,now:now,desktop:desktop).0,FleetQuotaWait.help)
      }
    }
  }

  func testWaitOnlyPacketCannotSelectAnotherToolOrBeReplayedFromCache() throws {
    let req = try FleetQuotaWait.Request(Options(args(FleetID.make())))
    let q = req.query
    XCTAssertTrue(q.valid(at:now))
    XCTAssertEqual(q.permission,.insights)
    XCTAssertEqual(try JSONDecoder().decode(FleetToolQuery.self,from:JSONEncoder().encode(q)),q)
    var other = FleetToolQuery(name:.finance)
    other.quotaWait = true
    XCTAssertFalse(other.valid(at:now))
    for edit in [0,1,2,3,4] {
      var malformed = q
      if edit == 0 { malformed.quotaWait = false }
      if edit == 1 { malformed.selections?.removeValue(forKey:"--latest") }
      if edit == 2 { malformed.selections?.removeValue(forKey:"--account") }
      if edit == 3 { malformed.limit = 2 }
      if edit == 4 { malformed.by = "all" }
      XCTAssertFalse(malformed.valid(at:now))
    }
    let normal = try FleetToolQuery(Options(["inspect","studio"]+q.arguments),now:now)
    XCTAssertNil(normal.quotaWait)
    XCTAssertNotEqual(q,normal)
    var display = FleetToolDisplay(query:normal,result:[:])
    let lines = try XCTUnwrap(display.render(stale:false,platform:"Windows")["notes"] as? [String])
    let example = try XCTUnwrap(lines.first { $0.hasPrefix("agentmeter manage wait ") })
    let cli = example.replacingOccurrences(of:"HOST",with:"studio")
      .replacingOccurrences(of:"ACCOUNT_ID",with:FleetID.make())
    let command = try FleetQuotaWait.Request(Options(cli.split(separator:" ").dropFirst(2).map(String.init)))
    XCTAssertEqual(command.threshold.window,"7d")
    XCTAssertEqual(command.threshold.timeout,600)
    XCTAssertFalse(String(decoding:try JSONEncoder().encode(normal),as:UTF8.self).contains("quotaWait"))
  }

  func testSinglePollMatchesWindowAndThresholdAndNeverSendsPrivateInputs() throws {
    try pair { _,_,target,id,send in
      var checks = 0
      let checked:Transport = { channel, packet in
        checks += 1
        XCTAssertEqual(packet.kind,.inspect)
        XCTAssertEqual(packet.tool?.quotaWait,true)
        XCTAssertEqual(packet.tool?.limit,1)
        XCTAssertEqual(packet.tool?.selections,["--account":id,"--latest":""])
        let request = String(decoding:try JSONEncoder().encode(packet),as:UTF8.self)
        for text in ["--below","--timeout","private-","--source"] { XCTAssertFalse(request.contains(text)) }
        let response = try send(channel,packet)
        let body = String(decoding:try XCTUnwrap(response.inspection?.data),as:UTF8.self)
        for text in ["private-","provider","sourceIndex","Codex","estimatedUSD","last300CompleteMinutesTokens"] {
          XCTAssertFalse(body.contains(text))
        }
        return response
      }
      let clock = Simulated()
      let flags = args(id,"50.01")+["--expected-id",target]
      var result = try FleetQuotaWait.run(Options(flags),now:now,clock:clock.clock,transport:checked)
      XCTAssertEqual(result["checks"] as? Int,1)
      XCTAssertEqual(result["account"] as? String,id)
      XCTAssertEqual(result["usedPct"] as? Double,50)
      XCTAssertEqual(result["remainingPct"] as? Double,50)
      XCTAssertEqual((result["fleet"] as? ObjectMap)?["machineID"] as? String,target)
      XCTAssertEqual((result["fleet"] as? ObjectMap)?["source"] as? String,"live")
      result["action"] = "wait"
      let text = try EngineRouter.output(["manage"]+flags,result:result)
      XCTAssertTrue(text.contains("studio") && text.contains(id) && text.contains("5h"))
      let raw = try EngineRouter.output(["manage"]+flags+["--json"],result:result)
      XCTAssertFalse(raw.contains("private-"))
      XCTAssertTrue(raw.contains("remainingPct"))
      fails(3) { try FleetQuotaWait.run(Options(args(id)),now:now,clock:clock.clock,transport:checked) }
      let weekly = try FleetQuotaWait.run(Options(args(id,window:"7d")),now:now,clock:clock.clock,transport:checked)
      XCTAssertEqual(weekly["usedPct"] as? Double,2.25)
      XCTAssertEqual(weekly["minutes"] as? Int,10080)
      XCTAssertEqual(checks,3)
      XCTAssertTrue(clock.pauses.isEmpty)
      let request = try FleetQuotaWait.Request(Options(flags))
      let binding = try FleetTools.Binding(peer.id,expected:target)
      XCTAssertThrowsError(try FleetToolCache.read(binding,query:request.query,now:now))
      XCTAssertThrowsError(try FleetTools.inspect(binding,query:request.query,source:"cached",now:now,transport:checked))
      XCTAssertEqual(checks,3)
    }
  }

  func testRepeatedPollingUsesActualFreshReceiptsAndBoundedIntervals() throws {
    try pair { remote,_,_,id,send in
      let timer = Simulated()
      var requests = [Int]()
      let result = try FleetQuotaWait.run(Options(args(id,timeout:45)),now:now,clock:timer.clock) { alias,packet in
        requests.append(packet.at)
        if requests.count == 3 { try self.save(remote,packet.at,49.999) }
        return try send(alias,packet)
      }
      XCTAssertEqual(result["checks"] as? Int,3)
      XCTAssertEqual(result["usedPct"] as? Double,49.999)
      XCTAssertEqual(timer.pauses,[15,15])
      XCTAssertEqual(requests,[now,now+15,now+30])
      let limit = Simulated()
      try save(remote,now,50)
      fails(3) { try FleetQuotaWait.run(Options(args(id,timeout:19)),now:now,clock:limit.clock,transport:send) }
      XCTAssertEqual(limit.pauses,[15,4])
      let late = Simulated()
      fails(3) {
        try FleetQuotaWait.run(Options(args(id,"60",timeout:2)),now:now,clock:late.clock) { channel,packet in
          let response = try send(channel,packet)
          late.elapsed += 3
          return response
        }
      }
      XCTAssertTrue(late.pauses.isEmpty)
    }
  }

  func testExpiredOrRevokedGrantAndChangedEnrollmentStopPolling() throws {
    for change in ["deny","pause","revoke","replace","grant","cancel","clock"] {
      try pair { remote,owner,target,id,send in
        let timer = Simulated()
        timer.duringPause = {
          switch change {
          case "deny":
            _ = try EngineContext.$active.withValue(remote) {
              try FleetControlCommand.run(["deny",owner,"--apply"],now:self.now+15)
            }
          case "pause": try FleetHub.pause(self.peer,true)
          case "revoke": _ = try FleetControlCommand.run(["revoke","studio","--apply"],now:self.now+15)
          case "replace":
            _ = try FleetControlCommand.run(["enroll","studio","--id",target,"--channel","different",
                                             "--role","observer","--apply"],now:self.now+15)
          case "grant":
            _ = try EngineContext.$active.withValue(remote) {
              try FleetControlCommand.run(["grant",owner,"--role","observer","--allow","history,insights",
                                           "--apply"],now:self.now+15)
            }
          case "cancel": timer.cancelled = true
          default: timer.offset += 3600
          }
        }
        defer { timer.duringPause = nil }
        var requests = 0
        fails(2) {
          try FleetQuotaWait.run(Options(args(id,timeout:120)),now:now,clock:timer.clock) { alias,packet in
            requests += 1
            return try send(alias,packet)
          }
        }
        XCTAssertEqual(timer.pauses,[15],change)
        XCTAssertEqual(requests,["deny","grant"].contains(change) ? 2 : 1,change)
      }
    }
  }

  func testStaleOrMissingReporterCannotUnblockTheController() throws {
    try pair { remote,owner,_,id,send in
      let never:Transport = { _,_ in XCTFail("Contacted a stale or replaced peer"); throw FleetTools.invalid }
      fails(2) { try FleetQuotaWait.run(Options(args(id)),now:now+151,transport:never) }
      fails(2) { try FleetQuotaWait.run(Options(args(id)+["--expected-id",FleetID.make()]),now:now,transport:never) }
      fails(2) { try FleetQuotaWait.run(Options(args(FleetID.make())),now:now,transport:send) }
      fails(2) {
        try FleetQuotaWait.run(Options(args(id)),now:now) { _,_ in throw FleetOperator.unavailable }
      }
      try save(remote,now,10,age:1799)
      let timer = Simulated()
      fails(2) {
        try FleetQuotaWait.run(Options(args(id)),now:now,clock:timer.clock) { alias,packet in
          let response = try send(alias,packet)
          timer.elapsed += 2
          return response
        }
      }
      try save(remote,now,10,age:1800)
      fails(2) { try FleetQuotaWait.run(Options(args(id)),now:now,transport:send) }
      _ = try EngineContext.$active.withValue(remote) {
        try FleetControlCommand.run(["deny",owner,"--apply"],now:now)
      }
      fails(2) { try FleetQuotaWait.run(Options(args(id)),now:now,transport:send) }
    }
  }

  func testArchivedPercentagesNeedCurrentProducerHeartbeat() throws {
    try pair { remote,_,_,id,send in
      try save(remote,now-100,10)
      try EngineContext.$active.withValue(remote) {
        let db = try Archive(write:true)
        let sample = Sample(provider:0,minutes:300,used:7,reset:now+500,time:now-15)
        try db.save([],changes:[:],samples:[],quotas:[sample])
      }
      let flags = ["inspect","studio","quotas","--latest","--account",id,"--by","5h","--source","live"]
      let report = try FleetTools.inspect(Options(flags),now:now,transport:send)
      XCTAssertEqual((report["windows"] as? [ObjectMap])?.first?["usedPct"] as? Double,7)
      fails(2) { try FleetQuotaWait.run(Options(args(id)),now:now,transport:send) }
      try EngineContext.$active.withValue(remote) {
        try Archive(write:true).save([],changes:[:],samples:[],index:IndexResult(now:now))
      }
      let result = try FleetQuotaWait.run(Options(args(id)),now:now,transport:send)
      XCTAssertEqual(result["usedPct"] as? Double,7)
    }
  }
}
