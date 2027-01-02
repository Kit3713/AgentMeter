import Foundation
import AgentMeterCore

/// Fixed, cross-platform triage for an opt-in unattended watch. A warning
/// groups observations that warrant a look. It cannot identify whoever made
/// a change, establish an upload or determine intent.
struct GuardIncidents: Equatable {
  static let span = 120
  static let capacity = 5
  private static let batch = 600
  private static let system = Int(AM_GUARD_HOSTS | AM_GUARD_TRUST | AM_GUARD_PROXY | AM_GUARD_STARTUP)
  private static let sensitive = GuardOptions.accessMask
  private static let credentials = 3 << GuardOptions.accessOffset
  private static let sockets = GuardOptions.networkMask
  private static let policy = Int(AM_GUARD_POLICY)
  private static let anchors = Int(AM_GUARD_HOSTS | AM_GUARD_TRUST | AM_GUARD_STARTUP)

  struct Group:Equatable {
    let at:Int
    let mask:Int
    var names:[String] {
      GuardObservation.areas.enumerated().compactMap { index, name in
        mask & (1 << index) == 0 ? nil : name
      }
    }
  }
  private(set) var groups = [Group]()
  private(set) var id:String?
  private var lastDropped = 0
  private var recent = Array(repeating:0,count:GuardObservation.areas.count)
  private var connected = 0
  var truncated:Bool { lastDropped > 0 }

  /// A configuration write, a browser read or a network sample on its own
  /// is common. Never raise a system banner for any of those in isolation.
  static func contributors(_ flags:Int) -> Int {
    let changes = flags & system, accessed = flags & sensitive
    let key = flags & credentials, net = flags & sockets
    var match = 0
    if changes & anchors != 0 && (changes.nonzeroBitCount >= 2 || flags & policy != 0) {
      match |= changes | (flags & policy)
    }
    if changes & anchors != 0 && (key != 0 || net != 0) {
      match |= changes | key | net
    }
    if key != 0 && accessed.nonzeroBitCount >= 2 && net != 0 {
      match |= accessed | net
    }
    if flags & policy != 0 && key != 0 && net != 0 {
      match |= policy | key | net
    }
    return match
  }

  mutating func observeConnections(active:Int,seen:Int,at time:Int) {
    let positive = (active & seen & 3)
    let changes = positive & ~connected
    // A sampling failure isn't evidence that a persistent connection closed.
    connected = (connected & ~active) | positive
    observe(changes << GuardOptions.networkOffset,at:time)
  }

  mutating func observe(_ flags:Int,at time:Int,interrupted:Bool = false) {
    let cutoff = time - GuardObservation.backgroundRetention
    if lastDropped <= cutoff { lastDropped = 0 }
    if let first = groups.first, first.at <= cutoff {
      groups.removeAll { $0.at <= cutoff }
      if groups.isEmpty { id = nil }
    }
    if interrupted {
      recent = Array(repeating:0,count:recent.count)
      connected = 0
    }
    guard flags != 0 else { return }
    var combined = 0
    for index in recent.indices {
      let bit = 1 << index
      if flags & bit != 0 { recent[index] = time }
      if recent[index] > 0 && time - recent[index] <= Self.span { combined |= bit }
    }
    let mask = Self.contributors(combined)
    guard mask & flags != 0 else { return }
    // Group the same chain once and do not carry prior evidence into
    // the next one. A stable random token lets a UI suppress repeats.
    if let last = groups.last, (0..<Self.batch).contains(time-last.at),
       mask & ~last.mask == 0 { return }
    if groups.count == Self.capacity { lastDropped = groups.removeFirst().at }
    groups.append(Group(at:time,mask:mask))
    id = FleetID.make()
    recent = Array(repeating:0,count:recent.count)
  }

  var reviewRows:[ObjectMap] {
    groups.reversed().map { group in
      ["title":"Security activity to review","value":"Related in time",
       "note":group.names.joined(separator:" · ") + ". Observed within two minutes. Compare with work you authorized around this time. These observations may have different causes.",
       "at":group.at,"state":"review"]
    }
  }

  /// Fixed-width supplement inside the existing sealed frame. Never carry
  /// the viewer-facing reminder token, free text or an identifier for a tool.
  static let marker = Data("AMH1".utf8)
  static let length = 8 + 8 * capacity
  func encoded() -> Data {
    var bytes = Self.marker
    func write(_ value:Int) {
      var word = UInt32(clamping:value).bigEndian
      withUnsafeBytes(of:&word) { bytes.append(contentsOf:$0) }
    }
    write(lastDropped)
    for index in 0..<Self.capacity {
      if groups.indices.contains(index) {
        write(groups[index].at)
        write(groups[index].mask)
      } else { write(0); write(0) }
    }
    return bytes
  }

  static func decode(_ data:Data, began:Int, at time:Int, mask:Int, last:[Int]) throws -> Self {
    guard data.count == length, data.starts(with:marker), began > 0, began <= time,
          time <= 4_102_444_800, last.count == GuardObservation.areas.count else { throw FleetOperator.denied }
    var bytes = data.dropFirst(4)
    func word() -> Int {
      defer { bytes = bytes.dropFirst(4) }
      return bytes.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
    }
    let window = max(began,time-GuardObservation.backgroundRetention+1)...time
    var result = Self()
    result.lastDropped = word()
    guard result.lastDropped == 0 || window.contains(result.lastDropped) else { throw FleetOperator.denied }
    var padded = false
    for _ in 0..<capacity {
      let at = word(), flags = word()
      if at == 0 && flags == 0 { padded = true; continue }
      guard !padded, window.contains(at), at >= (result.groups.last?.at ?? result.lastDropped),
            flags != 0, flags & ~mask == 0, Self.contributors(flags) == flags,
            last.indices.allSatisfy({ i in
              (flags & (1 << i)) == 0 || at - span < window.lowerBound ||
                (last[i] > 0 && last[i] >= at-span)
            }) else { throw FleetOperator.denied }
      result.groups.append(Group(at:at,mask:flags))
    }
    guard !result.truncated || result.groups.count == capacity else { throw FleetOperator.denied }
    return result
  }
}
