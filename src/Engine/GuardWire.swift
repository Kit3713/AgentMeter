import Foundation

/// A compact, versioned data frame. Fixed-size even on a quiet reporter.
/// IDs, time bounds and the OS have to agree with the authenticated Fleet
/// exchange before any observation is used. No arbitrary remote text.
enum GuardFrame {
  private static let original = Array("AMG1".utf8)
  private static let expanded = Array("AMG2".utf8)
  private static let firstLength = 4 + 4*32 + 1 + (4 + GuardOptions.accessOffset)*4
  private static let secondLength = 4 + 4*32 + 1 + (6 + GuardObservation.areas.count)*4

  static func encode(_ sample:GuardObservation,actor:String,target:String,permit:String,id:String) throws -> Data {
    let ids = [actor,target,permit,id]
    guard ids.allSatisfy(FleetID.valid), actor != target,
          GuardObservation(platform:sample.platform,began:sample.began,asOf:sample.asOf,active:sample.active,
                           lost:sample.lost,last:sample.last,options:sample.options,
                           connectionCheck:sample.connectionCheck) != nil else { throw FleetOperator.denied }
    let basic = sample.options.isEmpty
    var bytes = Data(basic ? original : expanded)
    for item in ids { bytes.append(contentsOf:item.utf8) }
    bytes.append(sample.platform.rawValue)
    var values = [sample.began,sample.asOf,sample.active,sample.lost]
    if !basic { values += [sample.options.rawValue,sample.connectionCheck] }
    values += sample.last.prefix(basic ? GuardOptions.accessOffset : sample.last.count)
    for value in values {
      var word = UInt32(value).bigEndian
      withUnsafeBytes(of:&word) { bytes.append(contentsOf:$0) }
    }
    guard bytes.count == (basic ? firstLength : secondLength), bytes.count <= 300 else { throw FleetOperator.denied }
    return bytes
  }

  static func decode(_ bytes:Data,envelope:GuardEnvelope,platform:String) throws -> GuardObservation {
    let basic = bytes.count == firstLength
    guard basic || bytes.count == secondLength else { throw FleetOperator.denied }
    var data = bytes[...]
    func consume(_ count:Int) -> Data {
      defer { data = data.dropFirst(count) }
      return data.prefix(count)
    }
    func number() -> Int { consume(4).reduce(0) { $0 * 256 + Int($1) } }
    guard consume(4).elementsEqual(basic ? original : expanded) else { throw FleetOperator.denied }
    for expected in [envelope.actor,envelope.target,envelope.permit,envelope.id] {
      guard FleetID.valid(expected), consume(32).elementsEqual(expected.utf8) else { throw FleetOperator.denied }
    }
    guard let byte = consume(1).first, let os = GuardObservation.Platform(rawValue:byte), os.name == platform
      else { throw FleetOperator.denied }
    let start = number(), asOf = number(), active = number(), lost = number()
    let options = GuardOptions(rawValue:basic ? 0 : number()), checked = basic ? 0 : number()
    let last = GuardObservation.areas.indices.map { basic && $0 >= GuardOptions.accessOffset ? 0 : number() }
    guard basic == options.isEmpty,
          let sample = GuardObservation(platform:os,began:start,asOf:asOf,active:active,lost:lost,
                                        last:last,options:options,connectionCheck:checked),
          sample.asOf == envelope.observed, data.isEmpty else { throw FleetOperator.denied }
    return sample
  }
}

struct GuardEnvelope: Codable, Equatable {
  let actor:String, target:String, pin:String, permit:String, id:String
  let observed:Int, expires:Int
  let sealed:Data

  func matches(_ request:FleetRequest, now:Int) -> Bool {
    guard request.kind == .privateReview, request.actor == actor, request.target == target,
          request.alertPin == pin, FleetID.valid(permit), FleetID.valid(id), sealed.count == 384,
          (1...4_102_444_800).contains(observed), (1...4_102_444_800).contains(expires),
          expires > now, expires > observed, expires <= observed + 90, observed <= now + 10 else { return false }
    if let check = request.alertCheck {
      return (try? AppUpdate.checksum(sealed)) == check
    }
    return id == request.id && observed >= request.at - 10
  }
}

/// A short rendezvous with the already-running collector. No listener,
/// persistent event queue or cross-process cleartext. A request and an
/// encrypted reply are staged only on an explicit private Fleet read. The
/// viewer must ask the same live collector to confirm its packet on reveal.
enum GuardMailbox {
  static var inbox:URL { support.appendingPathComponent("private-review.request") }
  static var outbox:URL { support.appendingPathComponent("private-review.sealed") }
  struct Message<T:Codable>: Codable {
    let body:Data, tag:Data
    init(_ object:T,key:[UInt8]) throws {
      let data = try JSONEncoder().encode(object)
      body = data
      tag = Data(try FleetPrivacy.mac(key:key,input:Array(data)))
    }
    func object(key:[UInt8]) throws -> T {
      let expected = try FleetPrivacy.mac(key:key,input:Array(body))
      guard tag.count == 32, zip(expected,tag).reduce(UInt8(0),{ $0 | ($1.0 ^ $1.1) }) == 0
        else { throw FleetOperator.denied }
      return try JSONDecoder().decode(T.self,from:body)
    }
  }
  struct Answer: Codable {
    let request:String
    let packet:GuardEnvelope
  }

  static func localKey(_ permit:GuardReviewPermit) throws -> [UInt8] {
    let context = "AgentMeter/private-review/1/\(permit.target)/\(permit.actor)/\(permit.revision)"
    return try FleetPrivacy.mac(key:FleetPrivacy.localKey(),input:Array(context.utf8))
  }

  static func write<T:Codable>(_ object:T,to url:URL,key:[UInt8]) throws {
    let data = try JSONEncoder().encode(Message(object,key:key))
    guard data.count <= 4096 else { throw FleetOperator.denied }
    try HubRole.write(data,url)
  }

  static func read<T:Codable>(_ type:T.Type,from url:URL,key:[UInt8]) -> T? {
    guard let data = HubRole.limited(url,4096) else { return nil }
    return try? JSONDecoder().decode(Message<T>.self,from:data).object(key:key)
  }

  static func remove(_ url:URL) {
    if let info = try? fm.attributesOfItem(atPath:url.path), info[.type] as? FileAttributeType == .typeRegular {
      try? fm.removeItem(at:url)
    }
  }

  /// The serve process holds the target policy lease. A separate watcher
  /// checks its own pinned permit by atomic read, never waiting on that lease.
  static func collect(_ request:FleetRequest, policy:FleetPolicy, now:Int) throws -> GuardEnvelope {
    guard let permit = policy.privateReview, permit.actor == request.actor, permit.target == request.target,
          let pin = request.alertPin, request.kind == .privateReview else { throw FleetOperator.denied }
    _ = try permit.authorized(in:policy,at:now,pin:pin)
    let key = try localKey(permit)
    remove(outbox)
    try write(request,to:inbox,key:key)
    defer { remove(inbox); remove(outbox) }
    let limit = ProcessInfo.processInfo.systemUptime + 3
    while ProcessInfo.processInfo.systemUptime < limit {
      if let answer = read(Answer.self,from:outbox,key:key), answer.request == request.id {
        let packet = answer.packet
        guard packet.permit == permit.revision, packet.expires <= permit.expires,
              packet.matches(request,now:now) else { throw FleetOperator.denied }
        return packet
      }
      Thread.sleep(forTimeInterval:0.05)
    }
    throw GuardReviewPermit.unavailable
  }
}
