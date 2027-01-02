import Foundation
import Dispatch
import AgentMeterCore

/// Only this fixed vocabulary crosses the native watch boundary. A notice
/// identifies an area, never an actor, an operation count or a file's data.
/// Bit positions are the v1 LiveGuard.h positions on every reporter.
struct GuardObservation: Equatable {
  static let areas = ["Codex settings", "Claude Code settings", "Claude user configuration",
                      "Gemini settings", "Grok settings", "Ollama configuration",
                      "AgentMeter Fleet policy", "System hosts file", "User startup settings",
                      "Network configuration", "Trust settings",
                      "SSH key files", "Cloud credential files", "Home environment file", "Browser cookie files",
                      "AI listener beyond loopback", "AI child connection beyond loopback"]
  static let retention = 15 * 60
  static let backgroundRetention = 24 * 3600
  let background:Bool
  private var horizon:Int { background ? Self.backgroundRetention : Self.retention }
  private(set) var incidents = GuardIncidents()
  var importantID:String? { incidents.id }
  static let all = Int(AM_GUARD_ALL)
  enum Platform: UInt8 {
    case linux = 1, windows, mac
    static var local: Self {
      #if os(Windows)
      return .windows
      #elseif os(macOS)
      return .mac
      #else
      return .linux
      #endif
    }
    var source:String {
      switch self {
      case .linux: return "Linux inotify"
      case .windows: return "Windows directory and registry notifications"
      case .mac: return "macOS vnode notifications"
      }
    }
    var name:String {
      switch self {
      case .linux: return "Linux"
      case .windows: return "Windows"
      case .mac: return "macOS"
      }
    }
    func scope(_ index:Int) -> String {
      switch (self,index) {
      case (.linux,8): return "User autostart entries"
      case (.linux,9): return "System environment settings, which can include proxy changes"
      case (.linux,10): return "Local certificate source directories where available"
      case (.windows,8): return "Current user's Run key and Startup folder where available"
      case (.windows,9): return "Current user's Internet Settings area, including non-proxy settings"
      case (.windows,10): return "Current user's Root certificate subkeys"
      case (.mac,8): return "User LaunchAgents directory entries"
      case (.mac,9): return "System network preferences, including non-proxy settings"
      case (.mac,10): return "System trust settings directory entries"
      default: return "Selected configuration file"
      }
    }
  }
  let platform:Platform
  let options:GuardOptions
  let began:Int
  private(set) var connectionCheck = 0
  private(set) var basis:GuardConnections.Basis?
  private(set) var asOf:Int
  private(set) var active = 0
  private(set) var lost = 0
  private(set) var last = Array(repeating:0,count:areas.count)

  init(at time:Int, platform:Platform = .local, options:GuardOptions = [], background:Bool = false) {
    self.background = background
    self.options = options
    self.platform = platform
    began = time
    asOf = time
  }

  init?(platform:Platform,began:Int,asOf:Int,active:Int,lost:Int,last:[Int],
        options:GuardOptions = [],connectionCheck:Int = 0,basis:GuardConnections.Basis? = nil,
        history:GuardIncidents? = nil) {
    let duration = history == nil ? Self.retention : Self.backgroundRetention
    if let basis {
      guard options.contains(.network),basis.valid(at:connectionCheck),
            (basis.checked > 0) == ((active & GuardOptions.networkMask) != 0) else { return nil }
    }
    guard options.valid, !(platform == .mac && options.contains(.access)),
          (1...4_102_444_800).contains(asOf), (1...asOf).contains(began),
          active & ~options.mask == 0, lost & ~options.mask == 0,
          options.contains(.network) ? (began...asOf).contains(connectionCheck) : connectionCheck == 0,
          last.count == Self.areas.count, last.indices.allSatisfy({ i in
            last[i] == 0 || (options.mask & (1 << i) != 0 &&
              (max(began,asOf-duration+1)...asOf).contains(last[i]) &&
              (i < GuardOptions.networkOffset || last[i] <= connectionCheck))
          }) else { return nil }
    self.options = options
    background = history != nil
    if let history { incidents = history }
    self.connectionCheck = connectionCheck
    self.basis = basis
    self.platform = platform
    self.began = began
    self.asOf = asOf
    self.active = active
    self.lost = lost
    self.last = last
  }

  mutating func record(_ batch:AMLiveNotice,at time:Int) {
    let armed = Int(batch.active) & Self.all
    lost |= (active & Self.all & ~armed) | (Int(batch.lost) & Self.all)
    let interrupted = time - asOf > 5
    if interrupted { lost |= active | armed }
    active = (active & ~Self.all) | armed
    asOf = time
    for index in last.indices {
      if Int(batch.changed) & Self.all & (1 << index) != 0 { last[index] = time }
      if last[index] <= time - horizon { last[index] = 0 }
    }
    if background {
      incidents.observe(Int(batch.changed) & Self.all,at:time,interrupted:interrupted)
    }
  }

  mutating func record(access:AMLiveNotice) {
    guard options.contains(.access) else { return }
    supplementary(offset:GuardOptions.accessOffset,mask:GuardOptions.accessMask,
                  armed:Int(access.active),noticed:Int(access.changed),partial:Int(access.lost))
    if background {
      incidents.observe((Int(access.changed) << GuardOptions.accessOffset) & GuardOptions.accessMask, at:asOf)
    }
  }

  mutating func record(network:GuardConnections) {
    guard options.contains(.network),network.at == asOf else { return }
    connectionCheck = network.at
    basis = network.basis
    supplementary(offset:GuardOptions.networkOffset,mask:GuardOptions.networkMask,
                  armed:network.active,noticed:network.seen,partial:network.partial)
    if background { incidents.observeConnections(active:network.active,seen:network.seen,at:asOf) }
  }

  private mutating func supplementary(offset:Int,mask:Int,armed:Int,noticed:Int,partial:Int) {
    let next = (armed << offset) & mask
    lost |= ((active & ~next) | (partial << offset)) & mask
    active = (active & ~mask) | next
    for i in last.indices where ((noticed << offset) & mask & (1 << i)) != 0 { last[i] = asOf }
  }

  var pending:Bool { last.contains(where:{ $0 > 0 }) }
  var total:Int { options.mask.nonzeroBitCount }
  var coverage:String { "\(active.nonzeroBitCount) of \(total) checks armed or sampled" }

  /// Constructed on the viewing desktop from a known category. No remote
  /// instructions, links, paths or action controls enter the report.
  private static func guidance(_ area:Int) -> String {
    switch area {
    case 0...5: return "Compare saved tool permissions and connected services with your last intentional edit."
    case 6: return "Check which Fleet grants or enrolled computers changed. An approval can cause this."
    case 7: return "Check for an expected hostname mapping or a recent installer change."
    case 8: return "Review which programs you expect to start automatically."
    case 9: return "Check whether a VPN, proxy or network setting changed around this time."
    case 10: return "Compare the time with a system update or a planned certificate change."
    case 11: return "Check for a recent SSH connection, Git operation or backup."
    case 12: return "Compare the time with cloud tools, sign-ins or backups."
    case 13: return "Check for a shell, build or developer tool loading environment settings."
    case 14: return "Normal browser activity can cause frequent notices. Compare with recent browser use."
    case 15: return "Check whether the server should accept connections beyond this computer."
    case 16: return "Compare the time with a build, package download or other task you requested."
    default: return ""
    }
  }

  func review(host:String,expires:Int) -> ObjectMap {
    // A short reveal should show the latest notices before quiet areas.
    // Preserve the stable category order for ties and for the wire format.
    let selected = Self.areas.indices.filter { options.mask & (1 << $0) != 0 }
    let sorted = selected.sorted { last[$0] == last[$1] ? $0 < $1 : last[$0] > last[$1] }
    let rows:[ObjectMap] = sorted.map { index in
      let bit = 1 << index
      let armed = active & bit != 0
      let gap = lost & bit != 0
      let noticed = last[index] > 0
      let network = index >= GuardOptions.networkOffset
      let access = !network && index >= GuardOptions.accessOffset
      var value = "Change notice"
      var note = platform.scope(index) + "."
      if network {
        value = "Observed in snapshot"
        note = index == 15 ? "A linked process listened on a non-loopback or wildcard interface. Reachability is unknown." :
          "An AI-linked child had a non-loopback TCP connection. Its direction and contents are unknown."
        if !noticed { note = index == 15 ? "Check for a linked listener beyond loopback." : "Check for a linked child connection beyond loopback." }
        note += " Sampled every 30 seconds. Last check \(max(0,asOf-connectionCheck)) seconds before this report."
        if let basis { note += " " + basis.note(at:connectionCheck) }
        else { note += " Process sample source and coverage unverified." }
        if !armed { note += " No eligible process could be verified on the most recent check." }
      } else if access {
        value = "Access notice"
        note = platform == .linux ? "Linux IN_ACCESS on selected files." :
          "Windows 4663 ReadData or ListDirectory right used. Existing audit rules determine coverage."
        note += " Partial coverage. Any application can cause this. No attribution or byte count."
      }
      if !armed && !network { note += " Unavailable now. Check support, permissions and whether the item exists." }
      if gap { note += " Coverage was interrupted or incomplete during this watch." }
      if noticed { note += " " + Self.guidance(index) }
      var row:ObjectMap = ["title":Self.areas[index],"note":note,
        "value":noticed ? value : !armed ? "Unavailable" : gap ? "Partial coverage" : "No recent notice",
        "state":noticed ? "review" : !armed || gap ? "unknown" : "info"]
      if noticed { row["at"] = last[index] }
      return row
    }
    let count = last.filter { $0 > 0 }.count
    let span = min(horizon,asOf-began)
    let period = span < 60 ? "\(span) seconds" : span < 3600 ? "\(span/60) min \(span%60) s" : "\(span/3600) h \(span%3600/60) min"
    let priority = incidents.reviewRows
    let topline = priority.isEmpty ? "" : "\(priority.count) grouped warnings · "
    let limit = incidents.truncated ? " Only the latest five warning groups are shown." : ""
    return ["title":"Private activity review","host":host,"fresh":true,"asOf":asOf,"expiresAt":expires,
            "summary":topline + "\(count) areas with recent notices · \(coverage) · \(platform.source)",
            "note":"Latest observation per area over \(period) of this watch.\(limit) File and settings notices can reflect routine activity by any program. TCP samples are separate. No causal link, content or transfer is established.",
            "rows":priority + rows]
  }
}

/// User-started watch. This is independent of privacy report snapshots.
/// Only masks, grouped warnings and per-area times live in RAM. No archive, system
/// notification text, remote destination, credential or command-line event.
final class GuardMonitor: @unchecked Sendable {
  static let unavailable = EngineFailure("The private watch is unavailable or expired. Check local permissions and start a new watch.",2)
  private let lock = NSLock()
  private let root:String, storage:String, mask:UInt32
  let expires:Int
  private let deadline:TimeInterval
  private let context:EngineContext?
  private let live:Bool
  private var access:GuardAccess?
  private var handle:OpaquePointer?
  private var timer:DispatchSourceTimer?
  private var state:GuardObservation
  private var retry:Int
  private var closed = false
  private var sink:((GuardObservation) -> Bool)?

  init(expires:Int, options:GuardOptions = [], background:Bool = false, onTick:((GuardObservation) -> Bool)? = nil) throws {
    let now = epoch()
    guard options.supportedLocally, expires > now,
          expires <= now + 86_400 || (background && (expires == Int.max || expires <= 4_102_444_800)) else {
      throw Self.unavailable
    }
    self.expires = expires
    deadline = ProcessInfo.processInfo.systemUptime + Double(expires-now)
    root = home.path
    storage = support.path
    let test = StorageDevices.isolated || home.standardizedFileURL != EngineContext.defaultHome.standardizedFileURL
    context = EngineContext.active
    live = !test
    mask = UInt32(test ? AM_GUARD_AI | AM_GUARD_POLICY : AM_GUARD_ALL)
    sink = onTick
    state = GuardObservation(at:now,options:options,background:background)
    retry = now + 30
    handle = am_live_guard_start(root,storage,mask)
    guard handle != nil else { throw Self.unavailable }
    #if os(Linux)
    // Linux binds each inode to this exact user profile. This also permits
    // an isolated synthetic profile with no operating system roots.
    if options.contains(.access) { access = GuardAccess(home:root) }
    #elseif os(Windows)
    // Never open a real Event Log subscription from a test profile.
    if options.contains(.access), live { access = GuardAccess(home:root) }
    #endif
    guard poll(at:now) else { closeLocked(); throw Self.unavailable }
    let source = DispatchSource.makeTimerSource(queue:DispatchQueue(label:"app.agentmeter.guard",qos:.utility))
    timer = source
    source.schedule(deadline:.now() + 1,repeating:1,leeway:.milliseconds(100))
    source.setEventHandler { [weak self] in self?.tick() }
    source.resume()
  }

  private func poll(at time:Int) -> Bool {
    guard !closed, time >= state.asOf, time < expires,
          ProcessInfo.processInfo.systemUptime < deadline, let handle else { return false }
    var notice = AMLiveNotice()
    guard am_live_guard_poll(handle,&notice) == 1 else { return false }
    state.record(notice,at:time)
    if let access { state.record(access:access.poll()) }
    if state.options.contains(.network) && (state.connectionCheck == 0 || time - state.connectionCheck >= 30) {
      let check = EngineContext.$active.withValue(context) { GuardConnections.snapshot(at:time,live:live) }
      state.record(network:check)
    }
    // Some parent directories are created after enrollment. Re-arm a
    // missing scope with overlapping watches and retain all known gaps.
    if time >= retry && notice.active != mask {
      retry = time + 30
      if let replacement = am_live_guard_start(root,storage,mask) {
        var first = AMLiveNotice(), tail = AMLiveNotice()
        if am_live_guard_poll(replacement,&first) == 1,
           (first.active & notice.active) == notice.active, first.active != notice.active {
          if am_live_guard_poll(handle,&tail) == 1 { state.record(tail,at:time) }
          else { first.lost |= notice.active }
          first.lost |= first.active & ~notice.active
          state.record(first,at:time)
          self.handle = replacement
          am_live_guard_stop(handle)
        } else { am_live_guard_stop(replacement) }
      }
    }
    return true
  }

  private func tick() {
    lock.lock()
    defer { lock.unlock() }
    guard poll(at:epoch()), sink?(state) != false else { closeLocked(); return }
  }

  func sample() throws -> GuardObservation {
    lock.lock()
    defer { lock.unlock() }
    guard poll(at:epoch()) else { closeLocked(); throw Self.unavailable }
    return state
  }

  private func closeLocked() {
    guard !closed else { return }
    closed = true
    timer?.cancel()
    timer = nil
    sink = nil
    access = nil
    am_live_guard_stop(handle)
    handle = nil
    state = GuardObservation(at:0)
  }

  func stop() {
    lock.lock()
    closeLocked()
    lock.unlock()
  }
  deinit { stop() }
}
