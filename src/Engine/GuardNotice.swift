import Foundation

/// Generic desktop attention only. The restricted channel binds this response
/// to an actor, direct reporter and one nonce. No shared-report or CLI fallback.
enum GuardNotice {
  static let unavailable = EngineFailure("A current, authorized notification watch is unavailable.",2)

  struct Receipt:Codable,Equatable {
    let asOf:Int
    let expiresAt:Int
    let token:String?
    let partial:Bool
    let canReview:Bool

    func valid(for request:FleetRequest,now:Int) -> Bool {
      request.kind == .notice && request.valid && (1...4_102_444_800).contains(now) &&
        (1...4_102_444_800).contains(asOf) && (1...4_102_444_800).contains(expiresAt) &&
        request.at >= now-30 && request.at <= now+10 && asOf >= request.at-10 &&
        asOf >= now-15 && asOf <= now+10 && expiresAt > max(now,asOf) &&
        token.map { FleetID.valid($0) && $0 != request.id && $0 != request.actor && $0 != request.target } != false
    }

    var desktop:ObjectMap {
      var row:ObjectMap = ["fresh":true,"asOf":asOf,"expiresAt":expiresAt,"pending":token != nil,
                           "partial":partial,"canReview":canReview]
      row["token"] = token
      return row
    }
  }

  static func check(host:String,identity:String) throws -> ObjectMap {
    guard !StorageDevices.isolated else { throw unavailable }
    return try check(host:host,identity:identity,clock:epoch,uptime:{ ProcessInfo.processInfo.systemUptime },
                     transport:GuardRemote.send)
  }

  static func check(host:String,identity:String,clock:() -> Int,uptime:() -> TimeInterval,
                    transport:FleetExchange.Transport) throws -> ObjectMap {
    func destination(_ now:Int) throws -> FleetExchange.Destination {
      let place = try GuardRemote.current(host,identity:identity,now:now)
      guard let version = place.report?.agentMeterVersion,
            let order = ReleaseVersion.compare(version,"0.9.7"), order >= 0 else { throw unavailable }
      return place
    }
    let start = uptime(), now = clock()
    let place = try destination(now)
    guard let device = place.device, let origin = place.report else { throw unavailable }
    let request = FleetRequest(kind:.notice,id:FleetID.make(),actor:place.actor,target:place.target,at:now)
    guard request.valid else { throw unavailable }
    let reply = try transport(device.channel,request)
    let end = clock()
    guard (0...12).contains(uptime()-start), (now...now+12).contains(end),
          origin.fresh(end), reply.matches(request,now:end), let receipt = reply.notice else { throw unavailable }
    let current = try destination(end)
    guard current.actor == place.actor, current.device == device, current.report?.platform == origin.platform,
          receipt.valid(for:request,now:end) else { throw unavailable }
    return receipt.desktop
  }

}
