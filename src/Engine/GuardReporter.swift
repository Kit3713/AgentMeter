import Foundation

/// Lives inside the one existing fleet watch owner. The authorization is
/// captured once, including the public pin supplied by the launch command.
/// Policy edits cannot silently redirect, restart or extend this monitor.
final class GuardReporter {
  private let context:EngineContext?
  private let permit:GuardReviewPermit
  private let recipient:GuardPublicKey
  private let key:[UInt8]
  private var monitor:GuardMonitor?
  private var packets = [String:GuardEnvelope]()
  private var served:String?

  init(pin:String,options:GuardOptions = []) throws {
    let setup = try IndexLease.withLock(FleetPolicy.file) { () -> (GuardReviewPermit,GuardPublicKey,[UInt8],GuardNotice.Publisher?) in
      guard let policy = try FleetPolicy.load(), let permit = policy.privateReview,
            options.supportedLocally, permit.scope == options else {
        throw GuardReviewPermit.unavailable
      }
      let viewer = try permit.authorized(in:policy,at:epoch(),pin:pin)
      _ = try viewer.seal(Data("AgentMeter collector preflight".utf8))
      let key = try GuardMailbox.localKey(permit)
      GuardMailbox.remove(GuardMailbox.inbox)
      GuardMailbox.remove(GuardMailbox.outbox)
      let notices = permit.notifications == true
        ? try GuardNotice.Publisher(policy:policy,actor:permit.actor,paired:permit,now:epoch()) : nil
      return (permit,viewer,key,notices)
    }
    let notices:GuardNotice.Publisher?
    (permit,recipient,key,notices) = setup
    context = EngineContext.active
    let attention = GuardAttentionBook()
    monitor = try GuardMonitor(expires:permit.expires,options:options,background:true) { [weak self] sample in
      guard let self else { return false }
      return EngineContext.$active.withValue(self.context) { self.process(sample,book:attention,notices:notices) }
    }
  }

  func stop() { monitor?.stop() }
  // GuardMonitor owns its own cleanup. Never take its lock during the
  // release of the callback's last temporary reference to this reporter.

  private func process(_ sample:GuardObservation,book:GuardAttentionBook,notices:GuardNotice.Publisher?) -> Bool {
    let now = sample.asOf
    guard let policy = try? FleetPolicy.load(), permit.current(in:policy,at:now) else {
      notices?.stop()
      packets.removeAll()
      return false
    }
    if let notices, !notices.observe(sample,policy:policy) { return false }
    book.observe(sample)
    if !packets.isEmpty { packets = packets.filter { $0.value.expires > now } }
    guard fm.fileExists(atPath:GuardMailbox.inbox.path),
          let request = GuardMailbox.read(FleetRequest.self,from:GuardMailbox.inbox,key:key),
          request.kind == .privateReview, request.valid, request.actor == permit.actor,
          request.target == permit.target, request.alertPin == recipient.pin,
          request.at >= now-35, request.at <= now+10, request.id != served else { return true }
    served = request.id
    do {
      let packet:GuardEnvelope
      if let digest = request.alertCheck {
        // Never endorse a stored reply after a restart or a second open.
        guard let prior = packets.removeValue(forKey:digest), prior.expires > now else { return true }
        book.confirm(prior)
        packet = prior
      } else if let follow = request.alertFollow,follow != "begin" {
        // Send a keyed indicator only. No observation frame is even made.
        var reply = GuardEnvelope(actor:permit.actor,target:permit.target,pin:recipient.pin,permit:permit.revision,
                                  id:request.id,observed:now,expires:min(permit.expires,now+90),sealed:Data())
        reply.attention = try book.code(reply,following:follow)
        packet = reply
      } else {
        var clear = try GuardFrame.encode(sample,actor:permit.actor,target:permit.target,
                                          permit:permit.revision,id:request.id,includeBasis:request.alertBasis == true,
                                          includeHistory:request.alertHistory == true)
        let setup = request.alertFollow == "begin"
        let notice = setup ? try book.begin(id:request.id,now:now,limit:permit.expires) : nil
        if let notice { clear = try notice.wrapping(clear) }
        defer { clear.resetBytes(in:clear.indices) }
        var reply = GuardEnvelope(actor:permit.actor,target:permit.target,pin:recipient.pin,permit:permit.revision,
                                  id:request.id,observed:now,expires:min(permit.expires,now+90),
                                  sealed:try recipient.seal(clear))
        if let notice { reply.attention = try notice.tag(reply,changed:false) }
        packet = reply
        if packets.count >= 8, let oldest = packets.min(by:{ $0.value.expires < $1.value.expires })?.key {
          packets.removeValue(forKey:oldest)
        }
        packets[try AppUpdate.checksum(packet.sealed)] = packet
      }
      guard let current = try FleetPolicy.load(), permit.current(in:current,at:epoch()),
            packet.matches(request,now:epoch()),
            GuardMailbox.read(FleetRequest.self,from:GuardMailbox.inbox,key:key) == request else { return true }
      try GuardMailbox.write(GuardMailbox.Answer(request:request.id,packet:packet),to:GuardMailbox.outbox,key:key)
    } catch {
      // Never emit event details to the foreground collector, service log
      // or phone publisher, even if a reply cannot be produced.
      return true
    }
    return true
  }

  // The existing native and Qt watch loops both acquire FleetWatcher.lock
  // before the first response. No bridge operation can arm an arbitrary
  // profile or a process launched without the explicit watch arguments.
  private static let ownerLock = NSLock()
  private static var owner:GuardReporter?
  private static var signalOwner:GuardMonitor?
  private static var attempted = false
  static func startIfRequested(_ args:[String]) throws {
    let signalOnly = args.contains("--notify-controller")
    guard let index = args.firstIndex(of:signalOnly ? "--notify-controller" : "--private-alerts") else { return }
    try FleetHub.validateWatch(args)
    guard args.first == "watch", index+1 < args.count, !StorageDevices.isolated,
          CommandLine.arguments.dropFirst().filter({ $0 != "--json" }) == ["fleet"] + args else {
      throw GuardReviewPermit.unavailable
    }
    ownerLock.lock()
    defer { ownerLock.unlock() }
    guard !attempted else { return }
    attempted = true
    do {
      if signalOnly {
        let publisher = try GuardNotice.publisher(controller:args[index+1])
        signalOwner = try GuardMonitor(expires:publisher.expires,options:GuardOptions(args),background:true) { sample in
          publisher.observe(sample)
        }
      } else {
        owner = try GuardReporter(pin:args[index+1],options:GuardOptions(args))
      }
    } catch {
      // An expired optional review grant on service restart must not stop
      // normal collection or re-arm itself under a later policy.
      guard args.contains("--history") else { throw GuardReviewPermit.unavailable }
      FileHandle.standardError.write(Data("Private watch unavailable. History collection continues. Check approval, options and local permissions before restarting.\n".utf8))
    }
  }
}
