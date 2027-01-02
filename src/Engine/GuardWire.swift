import Foundation

/// A compact, versioned data frame. Fixed-size even on a quiet reporter.
/// IDs, time bounds and the OS have to agree with the authenticated Fleet
/// exchange before any observation is used. No arbitrary remote text.
enum GuardFrame {
  private static let original = Array("AMG1".utf8)
  private static let expanded = Array("AMG2".utf8)
  private static let withBasis = Array("AMG3".utf8)
  private static let firstLength = 4 + 4*32 + 1 + (4 + GuardOptions.accessOffset)*4
  private static let secondLength = 4 + 4*32 + 1 + (6 + GuardObservation.areas.count)*4

  static func encode(_ sample:GuardObservation,actor:String,target:String,permit:String,id:String,
                     includeBasis:Bool = true,includeHistory:Bool = false) throws -> Data {
    let history = sample.background && includeHistory
    // Older readers validate exactly fifteen minutes of history. Do not
    // extend their scope or cause the whole packet to become unreadable.
    let visible = history ? sample.last : sample.last.map { $0 <= sample.asOf - GuardObservation.retention ? 0 : $0 }
    let ids = [actor,target,permit,id]
    guard ids.allSatisfy(FleetID.valid), actor != target,
          GuardObservation(platform:sample.platform,began:sample.began,asOf:sample.asOf,active:sample.active,
                           lost:sample.lost,last:visible,options:sample.options,
                           connectionCheck:sample.connectionCheck,basis:sample.basis,
                           history:history ? sample.incidents : nil) != nil else { throw FleetOperator.denied }
    let basic = sample.options.isEmpty
    let basis = includeBasis ? sample.basis : nil
    var bytes = Data(basic ? original : basis == nil ? expanded : withBasis)
    for item in ids { bytes.append(contentsOf:item.utf8) }
    bytes.append(sample.platform.rawValue)
    var values = [sample.began,sample.asOf,sample.active,sample.lost]
    if !basic { values += [sample.options.rawValue,sample.connectionCheck] }
    values += visible.prefix(basic ? GuardOptions.accessOffset : visible.count)
    if let basis { values += [basis.source.rawValue,basis.sampleAt,basis.linked,basis.checked] }
    for value in values {
      var word = UInt32(value).bigEndian
      withUnsafeBytes(of:&word) { bytes.append(contentsOf:$0) }
    }
    guard bytes.count == (basic ? firstLength : secondLength + (basis == nil ? 0 : 16)), bytes.count <= 300 else { throw FleetOperator.denied }
    if history {
      bytes = sample.incidents.encoded() + bytes
      guard bytes.count <= 300 else { throw FleetOperator.denied }
    }
    return bytes
  }

  static func decode(_ bytes:Data,envelope:GuardEnvelope,platform:String) throws -> GuardObservation {
    let extended = bytes.starts(with:GuardIncidents.marker)
    var data = bytes.dropFirst(extended ? GuardIncidents.length : 0)
    let basic = data.count == firstLength
    let extra = data.count == secondLength + 16
    guard basic || extra || data.count == secondLength else { throw FleetOperator.denied }
    func consume(_ count:Int) -> Data {
      defer { data = data.dropFirst(count) }
      return data.prefix(count)
    }
    func number() -> Int { consume(4).reduce(0) { $0 * 256 + Int($1) } }
    guard consume(4).elementsEqual(basic ? original : extra ? withBasis : expanded) else { throw FleetOperator.denied }
    for expected in [envelope.actor,envelope.target,envelope.permit,envelope.id] {
      guard FleetID.valid(expected), consume(32).elementsEqual(expected.utf8) else { throw FleetOperator.denied }
    }
    guard let byte = consume(1).first, let os = GuardObservation.Platform(rawValue:byte), os.name == platform
      else { throw FleetOperator.denied }
    let start = number(), asOf = number(), active = number(), lost = number()
    let options = GuardOptions(rawValue:basic ? 0 : number()), checked = basic ? 0 : number()
    let last = GuardObservation.areas.indices.map { basic && $0 >= GuardOptions.accessOffset ? 0 : number() }
    var basis:GuardConnections.Basis?
    if extra {
      guard let source = GuardConnections.Basis.Source(rawValue:number()) else { throw FleetOperator.denied }
      basis = GuardConnections.Basis(source:source,sampleAt:number(),linked:number(),checked:number())
    }
    let history = extended ? try GuardIncidents.decode(bytes.prefix(GuardIncidents.length),began:start,
      at:asOf,mask:options.mask,last:last) : nil
    guard basic == options.isEmpty,
          let sample = GuardObservation(platform:os,began:start,asOf:asOf,active:active,lost:lost,
                                        last:last,options:options,connectionCheck:checked,basis:basis,history:history),
          sample.asOf == envelope.observed, data.isEmpty else { throw FleetOperator.denied }
    return sample
  }
}

struct GuardEnvelope: Codable, Equatable {
  let actor:String, target:String, pin:String, permit:String, id:String
  let observed:Int, expires:Int
  let sealed:Data
  var attention:Data? = nil

  func matches(_ request:FleetRequest, now:Int) -> Bool {
    let signalOnly = request.alertFollow.map { $0 != "begin" } ?? false
    guard request.kind == .privateReview, request.actor == actor, request.target == target,
          request.alertPin == pin, FleetID.valid(permit), FleetID.valid(id), sealed.count == (signalOnly ? 0 : 384),
          (1...4_102_444_800).contains(observed), (1...4_102_444_800).contains(expires),
          expires > now, expires > observed, expires <= observed + 90, observed <= now + 10 else { return false }
    if let attention, attention.count != 32 { return false }
    if let check = request.alertCheck {
      return (try? AppUpdate.checksum(sealed)) == check
    }
    return (attention != nil) == (request.alertFollow != nil) && id == request.id && observed >= request.at - 10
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

  static func answer(_ request:FleetRequest, now:Int, current:() -> Int) throws -> FleetResponse {
    guard request.kind == .privateReview, request.valid, let pin = request.alertPin else {
      throw FleetOperator.denied
    }
    func verify() throws -> GuardReviewPermit {
      guard let policy = try FleetPolicy.load(),let permit = policy.privateReview,
            permit.actor == request.actor,permit.target == request.target else { throw FleetOperator.denied }
      _ = try permit.authorized(in:policy,at:current(),pin:pin)
      return permit
    }
    func audit(_ outcome:String) throws {
      try FleetJournal().audit("private-review",outcome,actor:request.actor,target:request.target,
                               request:request.id,now:now)
    }
    do {
      let (permit,key) = try IndexLease.withLock(FleetPolicy.file) { () -> (GuardReviewPermit,[UInt8]) in
        let lease = try verify()
        return (lease,try localKey(lease))
      }
      let packet = try IndexLease.withLock(inbox) {
        try collect(request,permit:permit,key:key,now:now)
      }
      return try IndexLease.withLock(FleetPolicy.file) {
        guard try verify() == permit,packet.matches(request,now:current()) else { throw FleetOperator.denied }
        try audit("exported")
        guard packet.expires > current() else { throw FleetOperator.denied }
        var response = FleetResponse(request,now:now)
        response.alertEnvelope = packet
        return response
      }
    } catch {
      if let current = try? FleetPolicy.load(), current.machineID == request.target {
        try? audit("rejected")
      }
      throw FleetOperator.denied
    }
  }

  private static func collect(_ request:FleetRequest,permit:GuardReviewPermit,key:[UInt8],now:Int) throws -> GuardEnvelope {
    remove(outbox)
    try write(request,to:inbox,key:key)
    defer { remove(inbox); remove(outbox) }
    let limit = ProcessInfo.processInfo.systemUptime + 3
    while ProcessInfo.processInfo.systemUptime < limit {
      guard let policy = try FleetPolicy.load(),permit.current(in:policy,at:epoch()) else {
        throw FleetOperator.denied
      }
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
