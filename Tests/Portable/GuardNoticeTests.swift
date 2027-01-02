import Foundation
import AgentMeterCore
import XCTest
@testable import AgentMeterEngine

/// All requests and observations are local synthetic values. No watcher,
/// remote shell, native notification, device key or identity prompt is used.
final class GuardNoticeTests:XCTestCase {
  typealias Receipt = GuardNotice.Receipt
  private let actor = FleetFixtures.north, target = FleetFixtures.south
  private let now = 1_820_000_000
  private let pin = String(repeating:"a",count:64)

  private func request(_ seconds:Int = 0) -> FleetRequest {
    FleetRequest(kind:.notice,id:FleetID.make(),actor:actor,target:target,at:now+seconds)
  }
  private func policy(_ role:FleetRole = .administrator,_ grants:Set<FleetCapability> = [.insights,.aiPrivacy]) -> FleetPolicy {
    var p = FleetPolicy(machineID:target)
    p.grants[actor] = FleetGrant(role:role,allow:grants,revision:FleetID.make(),expires:now+7200)
    return p
  }
  private func observation(important:Bool = false,interrupted:Bool = false) -> GuardObservation {
    var value = GuardObservation(at:now,background:true)
    let changes = important ? UInt32(AM_GUARD_HOSTS | AM_GUARD_TRUST) : 1
    value.record(AMLiveNotice(active:UInt32(AM_GUARD_ALL),changed:changes,lost:interrupted ? 1 : 0),at:now)
    return value
  }
  private func receive(_ sample:GuardObservation,_ sender:GuardNotice.Publisher) throws -> ObjectMap {
    let call = request()
    let packet = try GuardNotice.answer(call,now:now,current:{now},pause:{
      XCTAssertTrue(sender.observe(sample))
    })
    XCTAssertTrue(packet.matches(call,now:now))
    XCTAssertFalse(packet.matches(request(),now:now))
    XCTAssertNil(packet.alertEnvelope)
    let encoded = try JSONEncoder().encode(packet)
    XCTAssertLessThan(encoded.count,512)
    let roundTrip = try JSONDecoder().decode(FleetResponse.self,from:encoded)
    XCTAssertTrue(roundTrip.matches(call,now:now))
    let row = try XCTUnwrap(roundTrip.notice?.desktop)
    var allowed:Set<String> = ["fresh","asOf","expiresAt","pending","partial","canReview"]
    if sample.importantID != nil { allowed.insert("token") }
    XCTAssertEqual(Set(row.keys),allowed)
    XCTAssertEqual(row["token"] as? String,sample.importantID)
    XCTAssertEqual(row["pending"] as? Bool,sample.importantID != nil)
    XCTAssertEqual(row["fresh"] as? Bool,true)
    for suffix in ["request","response"] {
      XCTAssertFalse(fm.fileExists(atPath:support.appendingPathComponent("guard-notice."+suffix).path))
    }
    return row
  }

  func testOnlyTheGenericBoundReplyMatches() throws {
    let req = request()
    XCTAssertEqual(try FleetRequest.read(req.command(),actor:actor),req)
    XCTAssertThrowsError(try FleetRequest.read(req.command(),actor:target))
    XCTAssertThrowsError(try FleetOperator.receive(req,boundActor:target,now:now))
    let token = FleetID.make()
    let good = Receipt(asOf:now,expiresAt:now+60,token:token,partial:false,canReview:false)
    var response = FleetResponse(req,now:now)
    XCTAssertFalse(response.matches(req,now:now))
    response.notice = good
    XCTAssertTrue(response.matches(req,now:now))
    XCTAssertFalse(response.matches(req,now:now+16))
    response.toolDenied = true
    XCTAssertFalse(response.matches(req,now:now))
    response.toolDenied = nil
    for id in ["",req.actor,req.target,req.id,"private-fixture"] {
      response.notice = Receipt(asOf:now,expiresAt:now+60,token:id,partial:false,canReview:false)
      XCTAssertFalse(response.matches(req,now:now))
    }
    response.notice = Receipt(asOf:now,expiresAt:now,token:nil,partial:false,canReview:false)
    XCTAssertFalse(response.matches(req,now:now))
    var detail = FleetRequest(kind:.privateReview,id:req.id,actor:actor,target:target,at:now,alertPin:pin)
    let envelope = GuardEnvelope(actor:actor,target:target,pin:pin,permit:FleetID.make(),id:req.id,
                                observed:now,expires:now+90,sealed:Data(repeating:0,count:384))
    response.alertEnvelope = envelope
    response.notice = good
    XCTAssertFalse(response.matches(req,now:now))
    XCTAssertFalse(response.matches(detail,now:now))
    response.notice = nil
    XCTAssertTrue(response.matches(detail,now:now))
    detail.alertHistory = true
    XCTAssertEqual(try FleetRequest.read(detail.command(),actor:actor),detail)
    detail.alertCheck = pin
    XCTAssertFalse(detail.valid)
    detail.alertCheck = nil
    detail.alertBasis = true
    detail.alertFollow = "begin"
    XCTAssertFalse(detail.valid)
    detail.alertFollow = nil
    detail.alertHistory = false
    XCTAssertFalse(detail.valid)
    for change in [ { (r:inout FleetRequest) in r.alertHistory = true },
                    { $0.alertPin = self.pin }, { $0.alertCheck = self.pin }, { $0.alertBasis = true },
                    { $0.alertFollow = "begin" }, { $0.usage = true }, { $0.tool = FleetToolQuery(name:.summary) },
                    { $0.since = self.now }, { $0.recover = FleetID.make() }] {
      var altered = req
      change(&altered)
      XCTAssertFalse(altered.valid)
      XCTAssertThrowsError(try altered.command())
    }
  }

  func testNoNewCommandsCanStartOrReadAnObserver() throws {
    try FleetFixtures.isolated {
      let valid = ["watch","--history","--notify-controller",actor]
      XCTAssertNoThrow(try FleetHub.validateWatch(valid))
      XCTAssertNoThrow(try FleetHub.validateWatch(valid+["--ai-connections"]))
      XCTAssertNoThrow(try FleetHub.validateWatch(["watch","--history","--private-alerts",pin]))
      XCTAssertNoThrow(try FleetHub.validateWatch(["watch","--history","--once"]))
      for extra in [["--once"],["--history"],["--notifications"],["--private-alerts",pin],
                    ["--notify-controller",target],["--ai-connections","--ai-connections"]] {
        XCTAssertThrowsError(try FleetHub.validateWatch(valid+extra))
      }
      for flags in [["watch","--notify-controller",actor],["watch","--history","--notify-controller"],
                    ["watch","--history","--notify-controller","controller"],["watch","--ai-connections"]] {
        XCTAssertThrowsError(try FleetHub.validateWatch(flags))
      }
      XCTAssertThrowsError(try GuardReporter.startIfRequested(valid))
      for flags in [["notice"],["manage","notice"],["manage","inspect","studio","notice"],
                    ["glance","--notice"],["brief","--notifications"]] {
        XCTAssertThrowsError(try EngineRouter.query(flags,now:now))
      }
      XCTAssertThrowsError(try GuardNotice.answer(request(),now:now,current:{now}))
      XCTAssertFalse(fm.fileExists(atPath:FleetPrivacy.file.path))
    }
  }

  func testSignalOnlyNeedsLiveDualGrantAndOneExplicitOwner() throws {
    try FleetFixtures.isolated {
      for p in [policy(.observer),policy(.administrator,[.insights])] {
        try p.save()
        XCTAssertTrue(try GuardNotice.controllers(now:now).isEmpty)
        XCTAssertThrowsError(try GuardNotice.publisher(controller:actor,now:now))
      }
      let p = policy()
      try p.save()
      let eligible = try XCTUnwrap(GuardNotice.controllers(now:now).first)
      XCTAssertEqual(eligible["id"] as? String,actor)
      XCTAssertEqual(Set(eligible.keys),["id","label","expiresAt"])
      XCTAssertThrowsError(try GuardNotice.publisher(controller:target,now:now))
      XCTAssertThrowsError(try GuardNotice.publisher(controller:actor,now:now+7200))
      XCTAssertThrowsError(try GuardNotice.answer(request(),now:now,current:{now}))
      let sender = try GuardNotice.publisher(controller:actor,now:now)
      defer { sender.stop() }
      XCTAssertThrowsError(try GuardNotice.publisher(controller:actor,now:now))
      let quiet = observation()
      XCTAssertNil(quiet.importantID)
      let normal = try receive(quiet,sender)
      XCTAssertEqual(normal["canReview"] as? Bool,false)
      XCTAssertEqual(normal["expiresAt"] as? Int,now+7200)
      XCTAssertEqual(normal["partial"] as? Bool,false)
      let severe = observation(important:true,interrupted:true)
      let token = try XCTUnwrap(severe.importantID)
      let cue = try receive(severe,sender)
      XCTAssertEqual(cue["partial"] as? Bool,true)
      XCTAssertEqual(try receive(severe,sender)["token"] as? String,token)
      let persistent = try fm.contentsOfDirectory(at:support,includingPropertiesForKeys:nil)
      for file in persistent where file.lastPathComponent.hasPrefix("guard-notice.") {
        let bytes = try Data(contentsOf:file)
        XCTAssertNil(bytes.range(of:Data(token.utf8)))
      }
      for flags in [["glance","--json"],["manage","grants","--json"],["manage","identity","--json"]] {
        let row = try EngineRouter.query(flags,now:now)
        let text = String(decoding:try JSONSerialization.data(withJSONObject:row),as:UTF8.self)
        XCTAssertFalse(text.contains(token))
        XCTAssertFalse(text.contains("pending"))
      }
      sender.stop()
      XCTAssertFalse(sender.observe(quiet))
      XCTAssertThrowsError(try GuardNotice.answer(request(),now:now,current:{now}))
    }
  }

  func testRevocationExpiryAndBusyNeverReturnAQuietFallback() throws {
    try FleetFixtures.isolated {
      let initial = policy()
      try initial.save()
      let sender = try GuardNotice.publisher(controller:actor,now:now)
      defer { sender.stop() }
      let row = observation(important:true)
      let req = request()
      let other = request()
      var attempts = 0
      XCTAssertThrowsError(try GuardNotice.answer(req,now:now,current:{now},pause:{ attempts += 1 }))
      XCTAssertEqual(attempts,60)
      // A simultaneous read cannot consume the first caller's reply.
      let valid = try GuardNotice.answer(other,now:now,current:{now},pause:{
        XCTAssertThrowsError(try GuardNotice.answer(req,now:now,current:{now},pause:{ XCTFail("Second poll entered the mailbox") }))
        XCTAssertTrue(sender.observe(row))
      })
      XCTAssertTrue(valid.matches(other,now:now))
      // Expire the grant between publication and the final policy check.
      var t = now
      XCTAssertThrowsError(try GuardNotice.answer(request(),now:now,current:{ t },pause:{
        XCTAssertTrue(sender.observe(row))
        t = now+7200
      }))
      // Replacing an equally powerful grant must invalidate an in-flight
      // answer as well as the old launch, even with exactly the same actor.
      let replacement = policy()
      XCTAssertThrowsError(try GuardNotice.answer(request(),now:now,current:{now},pause:{
        XCTAssertTrue(sender.observe(row))
        try replacement.save()
      }))
      XCTAssertFalse(sender.observe(row))
      XCTAssertThrowsError(try GuardNotice.answer(request(),now:now,current:{now},pause:{ XCTFail() }))
      let fresh = try GuardNotice.publisher(controller:actor,now:now+1)
      var suspended = replacement
      suspended.suspended = true
      try suspended.save()
      XCTAssertFalse(fresh.observe(row))
      try replacement.save()
      XCTAssertFalse(fresh.observe(row))
    }
  }

  func testNotificationScopeBoundToApprovalAndNeverImplicit() throws {
    // Public half of the discarded synthetic pair used by Tests/GuardSeal.py.
    let fixture = """
      z/mzbskTpsEx7cY3jB4K4soQ8KHZg7xjt1e3n9WhobPoTmAET+Y8OmMKSY1qVGQztlaQDDa1EY3KYjocB3bM5L+h
      VoFS1Ul19AejeSn9rB3iImH6wNoYVD1K4iL38K77Fq5dVVKrfmcihr1AY2PhV3ZKqF7yYi71n6/16sg2hHE0vtUY
      HXt8XpNFmQS3MMdwnNJUSfATrxkT+OzTkkT0Y0urEFb1yO/8BLx9/pgWxrWriJt7u1H8IsW4Uj/S6Z+fh66cISRU
      SaNvw62BI2nCjvfnhR3UEDUTqFT7m8ilrqjIEZD/Z9Lcbkic/rUmNjmH5UrATr5zSGjq6AMocReK4nt1bC86oYhd
      wucYWd3x7XCDP6/Oxgimvyy5Vj0Ukyu6PKtdD7lkrH1HbX7unOS7Ti3qYU+OSUJrrgbje4ypWgZTtK2deEfBfMsc
      aVXJxS004/qIaUQ7SiW5Av5m6XnSySBqYXLB1ByUFtTWleymimwemZy2oLhCzflfG7kOR+Nl
      """
    let key = try GuardPublicKey(XCTUnwrap(Data(base64Encoded:fixture,options:.ignoreUnknownCharacters)))
    try FleetFixtures.isolated {
      try policy().save()
      let flags = try key.preview(controller:actor,reporter:target).split(separator:" ").dropFirst(2).map(String.init)
      let legacy = try key.preview(controller:actor,reporter:target,notifications:false)
        .split(separator:" ").dropFirst(2).map(String.init)
      XCTAssertEqual(flags,legacy+["--notifications"])
      func preview(_ args:[String]) throws -> String {
        let reply = try FleetControlCommand.run(args,now:now)
        XCTAssertEqual(reply["notifications"] as? Bool,args.contains("--notifications"))
        XCTAssertEqual(reply["applied"] as? Bool,false)
        return try XCTUnwrap(reply["revision"] as? String)
      }
      func approve(_ args:[String],revision:String) throws {
        _ = try FleetControlCommand.run(args+["--pin",key.pin,"--expected",revision,"--apply"],now:now)
      }
      let oldRevision = try preview(legacy)
      let newRevision = try preview(flags)
      XCTAssertNotEqual(oldRevision,newRevision)
      XCTAssertThrowsError(try preview(flags+["--notifications"]))
      XCTAssertThrowsError(try approve(flags,revision:oldRevision))
      XCTAssertThrowsError(try approve(legacy,revision:newRevision))
      try approve(legacy,revision:oldRevision)
      let old = try XCTUnwrap(FleetPolicy.load())
      let prior = try XCTUnwrap(old.privateReview)
      XCTAssertNil(prior.notifications)
      XCTAssertNoThrow(try prior.authorized(in:old,at:now,pin:key.pin))
      XCTAssertThrowsError(try GuardNotice.Publisher(policy:old,actor:actor,paired:prior,now:now))
      try approve(flags,revision:preview(flags))
      let current = try XCTUnwrap(FleetPolicy.load())
      let permit = try XCTUnwrap(current.privateReview)
      XCTAssertEqual(permit.notifications,true)
      XCTAssertThrowsError(try permit.authorized(in:current,at:now,pin:pin))
      let sender = try GuardNotice.Publisher(policy:current,actor:actor,paired:permit,now:now)
      defer { sender.stop() }
      let cue = try receive(observation(important:true),sender)
      XCTAssertEqual(cue["canReview"] as? Bool,true)
      XCTAssertEqual(cue["expiresAt"] as? Int,permit.expires)
      let withdrawal = ["withdraw-alerts",actor]
      let plan = try FleetControlCommand.run(withdrawal,now:now)
      let revision = try XCTUnwrap(plan["revision"] as? String)
      _ = try FleetControlCommand.run(withdrawal + ["--expected",revision,"--apply"],now:now)
      XCTAssertFalse(sender.observe(observation()))
      XCTAssertThrowsError(try GuardNotice.answer(request(),now:now,current:{now},pause:{ XCTFail() }))
    }
  }

  func testControllerRechecksDirectIdentityRoleVersionAndTime() throws {
    try FleetFixtures.isolated {
      let peer = FleetPeer(host:"station",windows:false,models:false)
      try FleetHub.add(peer)
      var p = FleetPolicy(machineID:actor)
      func install(_ role:FleetRole) throws {
        p.devices[peer.id] = FleetDevice(machineID:target,role:role,channel:"restricted",
          revision:FleetID.make(),tags:[],revoked:false)
        try p.save()
      }
      func report(_ version:String,_ time:Int) throws {
        var row = FleetFixtures.report(peer.id,time,id:target)
        row.agentMeterVersion = version
        try FleetHub.save(row,for:peer)
      }
      var end = now
      var calls = 0
      func poll(change:() throws -> Void = {}) throws -> ObjectMap {
        end = now
        return try GuardNotice.check(host:peer.id,identity:target,clock:{ end },uptime:{ 1 }) { route,call in
          XCTAssertEqual(route,"restricted")
          XCTAssertEqual(call.kind,.notice)
          XCTAssertEqual(call.actor,self.actor)
          XCTAssertEqual(call.target,self.target)
          calls += 1
          try change()
          var reply = FleetResponse(call,now:self.now)
          reply.notice = Receipt(asOf:self.now,expiresAt:self.now+300,token:nil,partial:true,canReview:false)
          return reply
        }
      }
      try install(.observer)
      try report("0.9.7",now)
      XCTAssertThrowsError(try poll())
      try install(.administrator)
      try report("0.9.6",now)
      XCTAssertThrowsError(try poll())
      try report("0.9.7",now-151)
      XCTAssertThrowsError(try poll())
      try report("0.9.7",now)
      try FleetHub.pause(peer,true)
      XCTAssertThrowsError(try poll())
      XCTAssertEqual(calls,0)
      try FleetHub.pause(peer,false)
      XCTAssertEqual(try poll()["pending"] as? Bool,false)
      XCTAssertThrowsError(try poll { end = self.now+13 })
      XCTAssertThrowsError(try poll { try install(.administrator) })
      XCTAssertThrowsError(try poll { p.devices[peer.id]?.revoked = true; try p.save() })
      XCTAssertEqual(calls,4)
      XCTAssertThrowsError(try poll())
      XCTAssertEqual(calls,4)
    }
  }
}
