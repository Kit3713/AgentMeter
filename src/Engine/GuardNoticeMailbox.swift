import Foundation

/// A one-shot exchange with an already-running watcher in the reporter's own
/// profile. A launch writes a signed registration with no events. The watcher
/// never writes periodic snapshots. A registration left by a crash cannot
/// answer a new challenge.
extension GuardNotice {
  private static var registration:URL { support.appendingPathComponent("guard-notice.registration") }
  private static var inbox:URL { support.appendingPathComponent("guard-notice.request") }
  private static var outbox:URL { support.appendingPathComponent("guard-notice.response") }

  private struct Registration:Codable,Equatable {
    let session:String
    let review:String?
  }
  private struct Challenge:Codable,Equatable {
    let session:String
    let request:FleetRequest
  }
  private struct Answer:Codable {
    let session:String
    let request:String
    let receipt:Receipt
  }

  private struct Authority:Equatable {
    let actor:String, target:String
    let grant:FleetGrant

    init(_ policy:FleetPolicy,actor:String,now:Int) throws {
      guard FleetID.valid(actor), !policy.suspended, let target = policy.publicID, actor != target,
            let grant = policy.grants[actor], grant.role == .administrator,
            grant.permits(.insights,now:now), grant.permits(.aiPrivacy,now:now) else { throw FleetOperator.denied }
      self.actor = actor
      self.target = target
      self.grant = grant
    }

    func deadline(_ registration:Registration,in policy:FleetPolicy,now:Int) -> Int? {
      guard FleetID.valid(registration.session), (try? Self(policy,actor:actor,now:now)) == self else { return nil }
      guard let revision = registration.review else { return grant.expires }
      guard let permit = policy.privateReview, permit.notifications == true,
            permit.actor == actor, permit.revision == revision, permit.current(in:policy,at:now) else { return nil }
      return permit.expires
    }

    // Use the existing OS-backed mailbox MAC with a separate purpose and
    // exactly the same grant lifetime as the restricted transport.
    func mailboxKey() throws -> [UInt8] {
      let domain = "AgentMeter/notice/1/\(target)/\(actor)/\(grant.revision)"
      return try FleetPrivacy.mac(key:FleetPrivacy.localKey(),input:Array(domain.utf8))
    }
  }

  /// Private desktop selection only. A channel/host address, secret, approval
  /// fingerprint or pending observation never belongs in this list.
  static func controllers(now:Int = epoch()) throws -> [ObjectMap] {
    guard let policy = try FleetPolicy.load() else { return [] }
    return policy.grants.keys.sorted().compactMap { actor in
      guard let authority = try? Authority(policy,actor:actor,now:now) else { return nil }
      let label = policy.devices.first { $0.value.machineID == actor && !$0.value.revoked }?.key
      return ["id":actor,"label":label ?? "Controller " + String(actor.prefix(8)),
              "expiresAt":authority.grant.expires]
    }
  }

  /// Only an explicit choice on this computer can enable this share. The
  /// existing monitor supplies ticks and remains independent of grant loss.
  static func publisher(controller:String,now:Int = epoch()) throws -> Publisher {
    try IndexLease.withLock(FleetPolicy.file) {
      guard let policy = try FleetPolicy.load() else { throw unavailable }
      return try Publisher(policy:policy,actor:controller,paired:nil,now:now)
    }
  }

  /// Created only by the local watch owner under the policy lease. This class
  /// does not start a monitor. Feed it from the owner's existing serial tick.
  final class Publisher {
    private let authority:Authority
    private let launch:Registration
    private let key:[UInt8]
    private let marker = registration
    private let requestFile = inbox
    private let replyFile = outbox
    private let policyFile = FleetPolicy.file
    private let lock = NSLock()
    private var owner:IndexDatabase?
    private var served:String?
    let expires:Int

    init(policy:FleetPolicy,actor:String,paired:GuardReviewPermit?,now:Int) throws {
      let authority = try Authority(policy,actor:actor,now:now)
      let launch = Registration(session:FleetID.make(),review:paired?.revision)
      guard paired == nil || paired == policy.privateReview,
            let end = authority.deadline(launch,in:policy,now:now) else { throw FleetOperator.denied }
      // An empty lock database holds an OS-released lease, including across
      // desktop and CLI processes. A second owner cannot replace a live watch.
      let lease = try IndexDatabase(url:marker.appendingPathExtension("lock"),write:true,create:true)
      try lease.run("PRAGMA busy_timeout=0; PRAGMA journal_mode=MEMORY; BEGIN EXCLUSIVE")
      let key = try authority.mailboxKey()
      self.authority = authority
      self.launch = launch
      self.key = key
      expires = end
      try GuardMailbox.write(launch,to:marker,key:key)
      owner = lease
    }

    func stop() {
      lock.lock()
      defer { lock.unlock() }
      release()
    }
    private func release() {
      guard let lease = owner else { return }
      GuardMailbox.remove(marker)
      try? lease.run("ROLLBACK")
      owner = nil
    }
    deinit { stop() }

    func observe(_ sample:GuardObservation) -> Bool {
      guard let policy = try? FleetPolicy.load(policyFile) else { stop(); return false }
      return observe(sample,policy:policy)
    }

    func observe(_ sample:GuardObservation,policy:FleetPolicy) -> Bool {
      lock.lock()
      defer { lock.unlock() }
      let now = sample.asOf
      guard owner != nil, sample.background, authority.deadline(launch,in:policy,now:now) == expires else {
        release()
        return false
      }
      guard fm.fileExists(atPath:requestFile.path),
            let challenge = GuardMailbox.read(Challenge.self,from:requestFile,key:key),
            challenge.session == launch.session else { return true }
      let request = challenge.request
      let receipt = Receipt(asOf:now,expiresAt:expires,token:sample.importantID,
                            partial:sample.lost != 0 || sample.active != sample.options.mask,
                            canReview:launch.review != nil)
      guard request.id != served, request.actor == authority.actor, request.target == authority.target,
            receipt.valid(for:request,now:now) else { return true }
      let answer = Answer(session:launch.session,request:request.id,receipt:receipt)
      do {
        try GuardMailbox.write(answer,to:replyFile,key:key)
        served = request.id
        // A receiver can time out or disconnect during publication.
        if GuardMailbox.read(Challenge.self,from:requestFile,key:key) != challenge {
          GuardMailbox.remove(replyFile)
        }
      } catch { /* A missing reply is unavailable, never a quiet confirmation. */ }
      return true
    }
  }

  static func answer(_ request:FleetRequest,now:Int,current:() -> Int,
                     pause:() throws -> Void = { Thread.sleep(forTimeInterval:0.05) }) throws -> FleetResponse {
    guard request.valid, request.kind == .notice, (1...4_102_444_800).contains(now),
          (now-30...now+10).contains(request.at), fm.fileExists(atPath:registration.path),
          fm.fileExists(atPath:FleetPrivacy.file.path) else { throw FleetOperator.denied }
    let (authority,launch,key) = try IndexLease.withLock(FleetPolicy.file) { () -> (Authority,Registration,[UInt8]) in
      let time = current()
      guard let policy = try FleetPolicy.load(), policy.publicID == request.target else { throw FleetOperator.denied }
      let auth = try Authority(policy,actor:request.actor,now:time)
      let key = try auth.mailboxKey()
      guard let marker = GuardMailbox.read(Registration.self,from:registration,key:key),
            auth.deadline(marker,in:policy,now:time) != nil else { throw FleetOperator.denied }
      return (auth,marker,key)
    }
    // No policy lock while waiting. A concurrent poll gets a bounded busy
    // failure, never the other request's response or a cached result.
    let receipt = try IndexLease.withLock(inbox) { () -> Receipt in
      GuardMailbox.remove(outbox)
      defer { GuardMailbox.remove(inbox); GuardMailbox.remove(outbox) }
      try GuardMailbox.write(Challenge(session:launch.session,request:request),to:inbox,key:key)
      let deadline = ProcessInfo.processInfo.systemUptime + 3
      for _ in 0..<60 {
        try pause()
        guard ProcessInfo.processInfo.systemUptime < deadline else { break }
        if let answer = GuardMailbox.read(Answer.self,from:outbox,key:key),
           answer.session == launch.session, answer.request == request.id {
          return answer.receipt
        }
      }
      throw unavailable
    }
    return try IndexLease.withLock(FleetPolicy.file) {
      let time = current()
      guard let policy = try FleetPolicy.load(),
            authority.deadline(launch,in:policy,now:time) == receipt.expiresAt,
            receipt.canReview == (launch.review != nil),
            GuardMailbox.read(Registration.self,from:registration,key:key) == launch,
            receipt.valid(for:request,now:time) else { throw FleetOperator.denied }
      var response = FleetResponse(request,now:time)
      response.notice = receipt
      return response
    }
  }
}
