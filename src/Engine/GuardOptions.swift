import Foundation
import AgentMeterCore

/// Every source beyond the original eleven configuration watches needs
/// explicit local opt-in. A viewer may never expand the reporter's scope.
struct GuardOptions:OptionSet {
  let rawValue:Int
  static let access = Self(rawValue:1)
  static let network = Self(rawValue:2)
  static let all:Self = [.access,.network]
  static let flagNames = ["--sensitive-access","--ai-connections"]
  init(rawValue:Int) { self.rawValue = rawValue }
  init(_ args:[String]) {
    self = []
    if args.contains(Self.flagNames[0]) { insert(.access) }
    if args.contains(Self.flagNames[1]) { insert(.network) }
  }

  static let accessOffset = 11, networkOffset = 15
  static let accessMask = Int(AM_ACCESS_ALL) << accessOffset
  static let networkMask = 3 << networkOffset
  var mask:Int {
    Int(AM_GUARD_ALL) | (contains(.access) ? Self.accessMask : 0) | (contains(.network) ? Self.networkMask : 0)
  }
  var valid:Bool { isSubset(of:.all) }
  var supportedLocally:Bool {
    #if os(macOS)
    return valid && !contains(.access)
    #else
    return valid
    #endif
  }
  var description:String {
    var list = ["configuration notifications"]
    if contains(.access) { list.append("sensitive file access notices for fixed user locations, including activity unrelated to AI") }
    if contains(.network) { list.append("AI listener and child connection checks every 30 seconds") }
    return list.joined(separator:", ")
  }
}

/// Check local, already sampled AI processes only. The existing native TCP
/// readers independently check identity and lifetime. A listener does not
/// establish reachability, and an established connection has no direction
/// or payload here. No endpoint or per-process identity enters a notice.
struct GuardConnections {
  let at:Int
  let active:Int, seen:Int, partial:Int
  struct Basis:Equatable {
    enum Source:Int { case dashboard = 1, headless = 2 }
    let source:Source
    let sampleAt:Int, linked:Int, checked:Int

    func valid(at time:Int) -> Bool {
      (1...4_102_444_800).contains(time) && (1...4_102_444_800).contains(sampleAt) &&
        (time-90...time+5).contains(sampleAt) && (0...65_536).contains(linked) &&
        (0...min(Int(AM_AI_TCP_LIMIT),linked)).contains(checked)
    }
    func note(at time:Int) -> String {
      let label = source == .headless ? "Headless collector" : "Desktop collector"
      return "\(label) sample age at last TCP check \(max(0,time-sampleAt)) s. OS checks returned for \(checked) of \(linked) eligible AI-linked processes."
    }
  }
  let basis:Basis?

  init(at time:Int,evidence:AIPrivacyEvidence,source:Basis.Source? = nil) {
    at = time
    var checked = 0, positive = 0, gap = 0
    if evidence.networkAt == time, evidence.observedAt.map({ (time-90...time+5).contains($0) }) == true {
      for use in evidence.activity.values {
        guard use.valid, let flags = use.tcp, (use.tcpChecked ?? 0) > 0 else {
          if (use.processes ?? 0) > 0 { gap |= 3 }
          continue
        }
        checked |= 1
        if flags & Int(AM_AI_LISTEN_OTHER) != 0 { positive |= 1 }
        if let child = use.childTCP {
          checked |= 2
          if child & Int(AM_AI_TCP_OTHER) != 0 { positive |= 2 }
        } else if (use.children ?? 1) > 0 { gap |= 2 }
        if use.tcpPartial == true || use.tcpChecked != use.processes { gap |= 3 }
      }
    }
    active = checked
    seen = positive
    partial = gap
    if let source,let sampleAt = evidence.observedAt,
       evidence.activity.count <= AIPrivacyEvidence.names.count,evidence.activity.values.allSatisfy({ $0.valid }) {
      let count = evidence.activity.values.reduce(0) { $0 + ($1.processes ?? 0) }
      let verified = evidence.activity.values.reduce(0) { $0 + ($1.tcpChecked ?? 0) }
      let scoped = Basis(source:source,sampleAt:sampleAt,linked:count,checked:verified)
      basis = scoped.valid(at:time) && (verified > 0) == (checked != 0) ? scoped : nil
    } else { basis = nil }
  }

  static func snapshot(at now:Int,live:Bool) -> Self {
    var evidence = AIPrivacyEvidence()
    if live,let (sample,origin) = ResourceCapture.savedObservation(at:now),
       (now-90...now+5).contains(sample.load.t),sample.rows.count <= 65_536,
       sample.rows.allSatisfy({ $0.id > 0 }),Set(sample.rows.map(\.id)).count == sample.rows.count {
      evidence.add(sample,at:now,network:true)
      return Self(at:now,evidence:evidence,source:origin == "history" ? .headless : .dashboard)
    }
    return Self(at:now,evidence:evidence)
  }
}

/// Kept separate from the configuration adapter. On a principal without
/// access a missing source remains unavailable, with no privilege request,
/// file-content fallback or expansion to a broader set of targets.
final class GuardAccess {
  #if os(Linux) || os(Windows)
  private var handle:OpaquePointer?
  private let root:String
  private var retry = epoch()+30
  init(home:String) {
    root = home
    handle = am_access_watch_start(home)
  }
  func poll() -> AMLiveNotice {
    var notice = AMLiveNotice()
    if let handle, am_access_watch_poll(handle,&notice) != 1 {
      am_access_watch_stop(handle)
      self.handle = nil
      return AMLiveNotice(active:0,changed:0,lost:UInt32(AM_ACCESS_ALL))
    }
    #if os(Linux)
    // Specific inode marks do not follow replacement or a new alternative
    // path. Arm before draining the old queue so the handoff has overlap.
    let now = epoch()
    if now >= retry {
      retry = now+30
      if let next = am_access_watch_start(root) {
        var fresh = AMLiveNotice(), tail = AMLiveNotice()
        if am_access_watch_poll(next,&fresh) == 1 {
          if let handle,am_access_watch_poll(handle,&tail) != 1 { tail.lost |= notice.active }
          fresh.lost |= notice.lost | tail.lost | (notice.active ^ fresh.active)
          fresh.changed |= notice.changed | tail.changed
          am_access_watch_stop(handle)
          handle = next
          return fresh
        }
        am_access_watch_stop(next)
      }
    }
    #endif
    return notice
  }
  deinit { am_access_watch_stop(handle) }
  #else
  init(home:String) {}
  func poll() -> AMLiveNotice { AMLiveNotice() }
  #endif
}
