import Foundation

/// The optional attention check must not put even a "changed" bit into
/// command output, the local exchange, or a normal Fleet packet. After a
/// human opens one report, the viewer can recognize two keyed tags for
/// subsequent fresh replies. It cannot decrypt another report with this key.
/// Like any local UI check this requires a trusted viewer and OS.
struct GuardAttention {
  static let duration = 300
  private static let marker = Data("AMF1".utf8)
  let id:String
  let expires:Int
  private let key:[UInt8]

  init(id:String,now:Int,limit:Int) {
    self.id = id
    expires = min(now+Self.duration,limit)
    var generator = SystemRandomNumberGenerator()
    key = (0..<32).map { _ in UInt8.random(in:.min ... .max,using:&generator) }
  }

  /// This extension lives solely inside the existing OAEP ciphertext. It
  /// is never serialized into a separate field, user profile or CLI token.
  func wrapping(_ frame:Data) throws -> Data {
    guard frame.count <= 260,let timestamp = UInt32(exactly:expires) else { throw FleetOperator.denied }
    var end = timestamp.bigEndian
    var data = Self.marker
    withUnsafeBytes(of:&end) { data.append(contentsOf:$0) }
    data.append(contentsOf:key)
    data.append(frame)
    return data
  }

  init(opening bytes:inout Data,for packet:GuardEnvelope,now:Int) throws {
    guard (41...300).contains(bytes.count),bytes.prefix(4) == Self.marker else { throw FleetOperator.denied }
    let until = bytes.dropFirst(4).prefix(4).reduce(0) { $0 * 256 + Int($1) }
    guard until > now, until >= packet.expires,until <= packet.observed+Self.duration else { throw FleetOperator.denied }
    expires = until
    id = packet.id
    key = Array(bytes.dropFirst(8).prefix(32))
    guard try pending(packet) == false else { throw FleetOperator.denied }
    bytes = Data(bytes.dropFirst(40))
  }

  func tag(_ packet:GuardEnvelope,changed:Bool) throws -> Data {
    guard FleetID.valid(id),packet.sealed.count == (packet.id == id ? 384 : 0) else { throw FleetOperator.denied }
    let fields = ["AgentMeter/private-attention/1",id,packet.id,packet.actor,packet.target,
                  packet.pin,packet.permit,String(expires),String(packet.observed),String(packet.expires),
                  changed ? "1" : "0"]
    var input = Array(fields.joined(separator:"/").utf8)
    input.append(contentsOf:packet.sealed)
    return Data(try FleetPrivacy.mac(key:key,input:input))
  }

  func pending(_ packet:GuardEnvelope) throws -> Bool {
    guard let tag = packet.attention,tag.count == 32 else { throw FleetOperator.denied }
    func matches(_ candidate:Data) -> Bool {
      zip(candidate,tag).reduce(UInt8(0),{ $0 | ($1.0 ^ $1.1) }) == 0
    }
    let quiet = try matches(self.tag(packet,changed:false))
    let new = try matches(self.tag(packet,changed:true))
    guard quiet != new else { throw FleetOperator.denied }
    return new
  }
}

/// Only the watch timer owns this state. It is released with the monitor,
/// including when a permit is withdrawn. Repeated positive TCP snapshots
/// are one condition until a later check no longer observes the condition.
final class GuardAttentionBook {
  private struct Entry {
    let seal:GuardAttention, generation:Int
    var confirmed = false
    var until:Int
  }
  private var entries = [String:Entry]()
  private var generation = 0
  // Two different areas may change in separate polls within the same
  // whole second. One maximum timestamp cannot distinguish those cases.
  private var fileTimes = Array(repeating:0,count:GuardOptions.networkOffset)
  private var networkMask = 0
  private var checked = 0

  func observe(_ sample:GuardObservation) {
    if !entries.isEmpty { entries = entries.filter { $0.value.until > sample.asOf } }
    var updated = false
    for index in fileTimes.indices {
      let time = sample.last[index]
      if time > fileTimes[index] { updated = true }
      fileTimes[index] = time
    }
    if updated { generation += 1 }
    if sample.connectionCheck > checked {
      checked = sample.connectionCheck
      let flags = sample.last.suffix(2).enumerated().reduce(0) { bits, item in
        item.element == checked ? (bits | (1 << item.offset)) : bits
      }
      if flags & ~networkMask != 0 { generation += 1 }
      networkMask = flags
    }
  }

  func begin(id:String,now:Int,limit:Int) throws -> GuardAttention {
    guard entries[id] == nil, entries.count < 8 else { throw FleetOperator.denied }
    let seal = GuardAttention(id:id,now:now,limit:limit)
    entries[id] = Entry(seal:seal,generation:generation,until:min(limit,now+90))
    return seal
  }

  func confirm(_ packet:GuardEnvelope) {
    guard var entry = entries[packet.id],packet.attention != nil else { return }
    entry.until = entry.seal.expires
    entry.confirmed = true
    entries[packet.id] = entry
  }

  func code(_ packet:GuardEnvelope,following id:String) throws -> Data {
    guard let entry = entries[id],entry.confirmed,entry.until > packet.observed,packet.id != id else {
      throw FleetOperator.denied
    }
    return try entry.seal.tag(packet,changed:entry.generation != generation)
  }
}
