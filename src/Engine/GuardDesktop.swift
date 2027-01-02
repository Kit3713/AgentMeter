import Foundation
import AgentMeterCore

/// A direct, fresh, pinned Fleet enrollment is the only route for private
/// reports. Do not add cache, shared-folder, summary or local fallbacks.
struct GuardRemote {
  let host:String
  let binding:FleetExchange.Destination
  let packet:GuardEnvelope
  let platform:String
  let deadline:TimeInterval
  let expires:Int

  static let unavailable = EngineFailure("Check this Fleet connection, the viewer fingerprint, the separate alert approval and the running collector.",2)
  static func send(_ channel:String, _ request:FleetRequest) throws -> FleetResponse {
    try FleetExchange.send(channel,request,timeout:8)
  }

  static func current(_ name:String,identity:String,now:Int) throws -> FleetExchange.Destination {
    guard MachineReport.validName(name), FleetID.valid(identity) else { throw unavailable }
    let place = try FleetExchange.Destination(name,now:now,mutation:false)
    guard !place.suspended, place.role == .administrator, let device = place.device,
          device.machineID == identity, place.target == identity, place.actor != identity,
          let report = place.report, report.fresh(now), report.machineID == identity,
          let release = report.agentMeterVersion, FleetID.validVersion(release),
          let order = ReleaseVersion.compare(release,"0.9.5"), order >= 0 else {
      throw EngineFailure(GuardReviewPermit.requirement,2)
    }
    return place
  }

  private static func exchange(_ place:FleetExchange.Destination, pin:String, check:String?, follow:String? = nil,
                               transport:FleetExchange.Transport) throws -> GuardEnvelope {
    let now = epoch(), start = ProcessInfo.processInfo.systemUptime
    guard let device = place.device, let origin = place.report else { throw unavailable }
    var request = FleetRequest(kind:.privateReview,id:FleetID.make(),actor:place.actor,target:place.target,
                               at:now,alertPin:pin,alertCheck:check,alertBasis:true,alertFollow:follow)
    if check == nil, follow == nil, let version = origin.agentMeterVersion,
       let order = ReleaseVersion.compare(version,"0.9.7"), order >= 0 { request.alertHistory = true }
    guard request.valid else { throw unavailable }
    let result = try transport(device.channel,request)
    let finished = epoch(), elapsed = ProcessInfo.processInfo.systemUptime - start
    guard (0...12).contains(elapsed), (now...now+12).contains(finished),
          result.matches(request,now:finished), let envelope = result.alertEnvelope,
          origin.fresh(finished) else { throw unavailable }
    let latest = try current(place.alias,identity:place.target,now:finished)
    guard latest.actor == place.actor, latest.device == device, latest.report?.platform == origin.platform
      else { throw unavailable }
    return envelope
  }

  init(host:String, identity:String, key:GuardPublicKey, follow:Bool = false, transport:FleetExchange.Transport = send) throws {
    let current = try Self.current(host,identity:identity,now:epoch())
    guard let report = current.report else { throw Self.unavailable }
    let sealed = try Self.exchange(current,pin:key.pin,check:nil,follow:follow ? "begin" : nil,transport:transport)
    let now = epoch()
    let until = min(sealed.expires,report.timestamp+150,now+90)
    guard until > now else { throw Self.unavailable }
    self.host = host
    binding = current
    packet = sealed
    platform = report.platform
    expires = until
    deadline = ProcessInfo.processInfo.systemUptime + Double(until-now)
  }

  func review(host:String,identity:String,key:GuardPublicKey,bytes:Data,
              transport:FleetExchange.Transport = send) throws -> ObjectMap {
    try open(host:host,identity:identity,key:key,bytes:bytes,transport:transport).report
  }

  func open(host:String,identity:String,key:GuardPublicKey,bytes:Data,
            transport:FleetExchange.Transport = send) throws -> (report:ObjectMap,follow:Follow?) {
    guard self.host == host, binding.target == identity, packet.pin == key.pin,
          ProcessInfo.processInfo.systemUptime < deadline, epoch() < expires else { throw Self.unavailable }
    let current = try Self.current(host,identity:identity,now:epoch())
    guard current.actor == binding.actor, current.device == binding.device, current.report?.platform == platform
      else { throw Self.unavailable }
    var frame = bytes
    defer { frame.resetBytes(in:frame.indices) }
    let attention = packet.attention != nil ? try GuardAttention(opening:&frame,for:packet,now:epoch()) : nil
    let observation = try GuardFrame.decode(frame,envelope:packet,platform:platform)
    let confirmed = try Self.exchange(binding,pin:key.pin,check:AppUpdate.checksum(packet.sealed),transport:transport)
    let now = epoch()
    guard packet == confirmed, now < expires, ProcessInfo.processInfo.systemUptime < deadline else {
      throw Self.unavailable
    }
    let follow = attention.map { Follow(origin:self,attention:$0,now:now) }
    return (observation.review(host:host,expires:min(expires,now+45)),follow)
  }

  struct Follow {
    let host:String, target:String
    let expires:Int
    private let actor:String, pin:String, permit:String, platform:String
    private let device:FleetDevice?
    private let attention:GuardAttention
    private let deadline:TimeInterval
    init(origin:GuardRemote,attention:GuardAttention,now:Int) {
      self.attention = attention
      host = origin.host
      actor = origin.binding.actor
      target = origin.binding.target
      pin = origin.packet.pin
      permit = origin.packet.permit
      platform = origin.platform
      device = origin.binding.device
      expires = min(attention.expires,now+GuardAttention.duration)
      deadline = ProcessInfo.processInfo.systemUptime + Double(expires-now)
    }

    func check(host:String,identity:String,key:GuardPublicKey,
               transport:FleetExchange.Transport = GuardRemote.send) throws -> (pending:Bool,at:Int) {
      guard self.host == host,identity == target,key.pin == pin,epoch() < expires,
            ProcessInfo.processInfo.systemUptime < deadline else { throw GuardRemote.unavailable }
      let direct = try GuardRemote.current(host,identity:identity,now:epoch())
      guard direct.actor == actor,direct.device == device,direct.report?.platform == platform
        else { throw GuardRemote.unavailable }
      let reply = try GuardRemote.exchange(direct,pin:pin,check:nil,follow:attention.id,transport:transport)
      guard reply.permit == permit,reply.sealed.isEmpty,reply.observed < expires,epoch() < expires,
            ProcessInfo.processInfo.systemUptime < deadline else { throw GuardRemote.unavailable }
      return (try attention.pending(reply),reply.observed)
    }
  }
}

/// Dedicated in-process surface for the desktop clients. Session IDs are
/// unguessable handles, never persisted or returned by EngineRouter. Human
/// authentication and key operations are owned by the native desktop views.
enum GuardDesktop {
  private static let lock = NSLock()
  private struct Session {
    let root:URL, storage:URL, expires:Int
    let local:GuardMonitor?
    let remote:GuardRemote?
    let follow:GuardRemote.Follow?
    var valid:Bool { root == home && storage == support && expires > epoch() }
  }
  private static var sessions = [String:Session]()

  private static func remember(local:GuardMonitor? = nil,remote:GuardRemote? = nil,
                               follow:GuardRemote.Follow? = nil) throws -> String {
    lock.lock()
    defer { lock.unlock() }
    sessions = sessions.filter { $0.value.expires > epoch() }
    if let target = remote?.binding.target ?? follow?.target {
      sessions = sessions.filter { $0.value.remote?.binding.target != target && $0.value.follow?.target != target }
    }
    guard sessions.count < 8, let expires = local?.expires ?? remote?.expires ?? follow?.expires, expires > epoch() else {
      throw GuardMonitor.unavailable
    }
    let id = FleetID.make()
    sessions[id] = Session(root:home,storage:support,expires:expires,local:local,remote:remote,follow:follow)
    if follow != nil {
      DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now() + .seconds(max(0,expires-epoch()))) {
        lock.lock()
        sessions[id] = nil
        lock.unlock()
      }
    }
    return id
  }

  private static func lookup(_ id:String,remove:Bool) -> Session? {
    lock.lock()
    defer { lock.unlock() }
    guard let value = sessions[id], value.valid else { sessions[id] = nil; return nil }
    if remove { sessions[id] = nil }
    return value
  }

  private static func status(_ id:String,_ monitor:GuardMonitor) throws -> ObjectMap {
    let sample = try monitor.sample()
    return ["session":id,"pending":sample.pending,"summary":sample.coverage + " · " + sample.platform.source,
            "note":sample.lost != 0 ? "Some coverage was interrupted. Verify to see current scope." :
              "Local notices stay in memory. Verify your identity to see private notices.",
            "fresh":true,"asOf":sample.asOf,"expiresAt":monitor.expires,
            "active":sample.active.nonzeroBitCount,"total":sample.total]
  }

  static func request(_ operation:String,host:String = "",identity:String = "",session:String = "",
                      recipient:Data = Data(),bytes:Data = Data()) throws -> ObjectMap {
    let here = host.isEmpty && identity.isEmpty
    let hasID = FleetID.valid(session)
    guard bytes.count <= 300, recipient.count <= 384 else { throw GuardMonitor.unavailable }
    switch operation {
    case "monitor","monitor-access","monitor-network","monitor-both","monitor-stop","monitor-open",
         "monitor-controllers","monitor-share","monitor-unshare","signal":
      guard session.isEmpty,recipient.isEmpty,bytes.isEmpty else { throw GuardMonitor.unavailable }
      if operation == "signal" && !here {
        return try GuardNotice.check(host:host,identity:identity)
      }
      guard host.isEmpty else { throw GuardMonitor.unavailable }
      return try GuardBackground.request(operation,controller:identity)
    case "stop" where here && hasID && bytes.isEmpty && recipient.isEmpty:
      lookup(session,remove:true)?.local?.stop()
      return ["stopped":true]
    case "start","start-access","start-network","start-both":
      guard here,session.isEmpty,bytes.isEmpty,recipient.isEmpty else { throw GuardMonitor.unavailable }
      var options:GuardOptions = []
      if operation == "start-network" || operation == "start-both" { options.insert(.network) }
      if operation == "start-access" || operation == "start-both" { options.insert(.access) }
      let monitor = try GuardMonitor(expires:epoch()+1800,options:options)
      let id = try remember(local:monitor)
      do { return try status(id,monitor) }
      catch { lookup(id,remove:true)?.local?.stop(); throw error }
    case "review","status":
      guard here,hasID,bytes.isEmpty,recipient.isEmpty,
            let local = lookup(session,remove:false)?.local else { throw GuardMonitor.unavailable }
      if operation == "status" { return try status(session,local) }
      return try local.sample().review(host:"This computer",expires:min(epoch()+45,local.expires))
    case "recipient" where session.isEmpty && bytes.isEmpty:
      let key = try GuardPublicKey(recipient)
      var output:ObjectMap = ["key":key.encoded,"pin":key.pin,
                              "note":"Compare the full fingerprint and both installation IDs on the reporter before approval."]
      if !here {
        // Use the local direct enrollment. Preparing a preview never contacts
        // the server, changes permission or starts a private watch.
        let place = try GuardRemote.current(host,identity:identity,now:epoch())
        output["controller"] = place.actor
        output["reporter"] = place.target
        output["preview"] = try key.preview(controller:place.actor,reporter:place.target)
      }
      return output
    case "fetch","fetch-follow":
      guard !here,session.isEmpty,bytes.isEmpty else { throw GuardRemote.unavailable }
      let key = try GuardPublicKey(recipient)
      let remote = try GuardRemote(host:host,identity:identity,key:key,follow:operation == "fetch-follow")
      let id = try remember(remote:remote)
      // A report is available even when there were no notices. Revealing
      // whether this host changed would itself leak information.
      return ["session":id,"pending":true,"fresh":true,"summary":"Encrypted private report ready",
              "note":"Verify to see coverage and any recent notices. A ready report does not imply an alert.",
              "asOf":remote.packet.observed,"expiresAt":remote.expires,"sealed":remote.packet.sealed.base64EncodedString()]
    case "open" where !here && hasID && !bytes.isEmpty:
      guard let saved = lookup(session,remove:true)?.remote else { throw GuardRemote.unavailable }
      let opened = try saved.open(host:host,identity:identity,key:GuardPublicKey(recipient),bytes:bytes)
      var result = opened.report
      if let follow = opened.follow {
        result["followSession"] = try remember(follow:follow)
        result["followUntil"] = follow.expires
      }
      return result
    case "follow" where !here && hasID && bytes.isEmpty:
      guard let follow = lookup(session,remove:false)?.follow else { throw GuardRemote.unavailable }
      do {
        let result = try follow.check(host:host,identity:identity,key:GuardPublicKey(recipient))
        guard lookup(session,remove:result.pending)?.follow != nil else { throw GuardRemote.unavailable }
        return ["session":session,"asOf":result.at,"expiresAt":follow.expires,"pending":result.pending,"fresh":true]
      } catch {
        _ = lookup(session,remove:true)
        throw GuardRemote.unavailable
      }
    default: throw GuardMonitor.unavailable
    }
  }
}

/// Deliberately separate from am_engine_v1_request. There is no CLI, MCP,
/// URL, clipboard or reporting operation which proxies this interface.
@_cdecl("am_guard_desktop_v1")
public func guardDesktopCall(_ input:UnsafePointer<UInt8>?,_ size:Int,
                             _ output:UnsafeMutablePointer<UInt8>?,_ capacity:Int) -> Int32 {
  guard let input, let output, (1...65_536).contains(size), capacity == 32_768,
        let request = try? JSONSerialization.jsonObject(with:Data(bytes:input,count:size)) as? ObjectMap,
        Set(request.keys).isSubset(of:["context","operation","host","identity","session","recipient","bytes"]),
        let spec = request["context"] as? ObjectMap,let operation = request["operation"] as? String else { return 0 }
  func string(_ name:String) throws -> String {
    if request[name] == nil { return "" }
    guard let value = request[name] as? String, value.utf8.count <= 512 else { throw GuardMonitor.unavailable }
    return value
  }
  func blob(_ name:String) throws -> Data {
    let value = try string(name)
    if value.isEmpty { return Data() }
    guard let data = Data(base64Encoded:value),data.base64EncodedString() == value else { throw GuardMonitor.unavailable }
    return data
  }
  let result:ObjectMap
  do {
    let context = try EngineContext.fixture() ?? EngineContext(desktop:spec,quotasOnly:true,skipUsageArchive:true)
    result = try EngineContext.$active.withValue(context) {
      try GuardDesktop.request(operation,host:string("host"),identity:string("identity"),session:string("session"),
                               recipient:blob("recipient"),bytes:blob("bytes"))
    }
  } catch { result = ["error":"Private review unavailable. Check this computer, the viewer approval and the watch."] }
  guard JSONSerialization.isValidJSONObject(result),let data = try? JSONSerialization.data(withJSONObject:result),
        data.count <= capacity else { return 0 }
  data.copyBytes(to:output,count:data.count)
  return Int32(data.count)
}
