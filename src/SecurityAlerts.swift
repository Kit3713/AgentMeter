#if os(macOS) && !SWIFT_PACKAGE
import AppKit
import SwiftUI
import UserNotifications

/// The only background state in the viewer is the subscription, a recency
/// check and a deduplication token. Never obtain an encrypted report or
/// request device-owner authentication on a timer.
struct SecurityDestination:Hashable {
  let host:String, identity:String
  static let local = Self(host:"",identity:"")
  var local:Bool { self == Self.local }
  var title:String { local ? "This Mac" : host }
  var valid:Bool { local || (MachineReport.validName(host) && FleetID.valid(identity)) }
  init(host:String,identity:String) {
    self.host = host
    self.identity = identity
  }
  init(_ peer:PrivateAlertModel.Peer?) {
    self.init(host:peer?.host ?? "",identity:peer?.identity ?? "")
  }
  func matches(_ machine:DashboardMachine.ID?) -> Bool {
    if local { return machine == nil }
    return valid && machine?.installation == identity && machine?.host == host
  }
}

struct SecuritySignal:Equatable {
  let asOf:Int, until:Int?, sharedUntil:Int?
  let partial:Bool, canReview:Bool
  let token:String?
  init?(_ row:ObjectMap,local:Bool,at now:Int) {
    guard AIPrivacyDisplay.flag(row["fresh"]) == true,let at = row["asOf"] as? Int,
          (now-20...now+10).contains(at),
          let pending = AIPrivacyDisplay.flag(row["pending"]),
          let partial = AIPrivacyDisplay.flag(row["partial"]),
          let review = AIPrivacyDisplay.flag(row["canReview"]) else { return nil }
    let token = row["token"] as? String
    guard token.map(FleetID.valid) != false, pending == (token != nil),
          row["token"] == nil || token != nil else { return nil }
    self.token = token
    self.asOf = at
    self.partial = partial
    canReview = review
    until = row["expiresAt"] as? Int
    sharedUntil = row["sharedUntil"] as? Int
    if local {
      guard review, until == nil else { return nil }
    } else {
      guard let until, until > max(now,at), until <= 4_102_444_800, sharedUntil == nil else { return nil }
    }
  }
}

struct SecurityIndicator:Equatable {
  var signal:SecuritySignal?
  var pending:String?
  private var presented:String?
  var interrupted = false
  var past = false
  var requestID:String?
  var lastAttempt = 0
  var sharedUntil:Int? { signal?.sharedUntil }
  var description:String {
    if interrupted { return pending == nil ? "Monitoring interrupted" : "Earlier warning · Check access" }
    if pending != nil { return past ? "Earlier warning" : "Security activity to review" }
    guard let signal else { return "Connecting…" }
    return signal.partial ? "Monitoring · Partial coverage" : "Monitoring"
  }
  /// Dismiss only the warning the user saw. A new observation could have
  /// arrived while the sheet was open or the OS was checking identity.
  mutating func reviewed(_ token:String?) {
    guard let token, token == pending else { return }
    pending = nil
    past = false
  }
  mutating func update(_ value:SecuritySignal?,at now:Int) -> Bool {
    lastAttempt = now
    guard let value else {
      signal = nil
      interrupted = true
      past = pending != nil
      return false
    }
    guard value.asOf >= (signal?.asOf ?? 0) else { return false }
    signal = value
    interrupted = false
    guard let next = value.token else {
      past = pending != nil
      return false
    }
    past = false
    guard next != presented else { return false }
    presented = next
    pending = next
    return true
  }
}

@MainActor final class SecurityAlerts:ObservableObject {
  static let shared = SecurityAlerts()
  private static let destinationKey = "securityNotificationReporters"
  private static let localKey = "securityBackgroundSource"
  private static let localQueue = DispatchQueue(label:"AgentMeter.desktopSafety",qos:.utility)
  private static let remoteQueue = DispatchQueue(label:"AgentMeter.reporterSafety",qos:.utility,attributes:.concurrent)
  @Published private(set) var indicators = [SecurityDestination:SecurityIndicator]() {
    didSet {
      let before = Set(oldValue.compactMap { $0.value.pending == nil ? nil:$0.key })
      let after = pendingTargets
      if before != after { badgesChanged?(after) }
    }
  }
  var badgesChanged:((Set<SecurityDestination>) -> Void)?
  var pendingTargets:Set<SecurityDestination> {
    Set(indicators.compactMap { $0.value.pending == nil ? nil:$0.key })
  }
  var subscriptions:[SecurityDestination] {
    indicators.keys.filter { !$0.local }.sorted {
      $0.host == $1.host ? $0.identity < $1.identity : $0.host < $1.host
    }
  }
  func canAdd(_ target:SecurityDestination) -> Bool {
    guard target.valid,indicators[target] == nil else { return false }
    if target.local { return true }
    let known = subscriptions
    return known.count < 64 && !known.contains {
      $0.identity == target.identity || $0.host.caseInsensitiveCompare(target.host) == .orderedSame
    }
  }
  @Published private(set) var bannersDenied = false
  @Published private(set) var controllers = [(id:String,name:String,until:Int)]()
  @Published private(set) var shareNote = ""
  @Published private(set) var checkingShare = false
  private var readers = [SecurityDestination:Task<Void,Never>]()
  private var epochs = [SecurityDestination:UUID]()
  private var timer:Timer?
  private var wake:NSObjectProtocol?
  private var localMode = ""
  var includesNetwork:Bool { localMode == "monitor-network" }
  private var owner = false
  private var prefs:UserDefaults = .standard
  private var opening:((SecurityDestination?) -> Void)?
  private(set) var pendingJump:(to:SecurityDestination,at:Int)?
  var pending:Bool { indicators.values.contains { $0.pending != nil } }

  func start(_ settings:UserDefaults,open:@escaping (SecurityDestination?) -> Void) {
    guard !owner, WatchdogNotices.available, EngineContext.active == nil else { return }
    owner = true
    prefs = settings
    opening = open
    let mode = settings.string(forKey:Self.localKey) ?? ""
    if ["monitor","monitor-network"].contains(mode) {
      localMode = mode
      receive(.local)
    }
    let records = settings.dictionary(forKey:Self.destinationKey) as? [String:String] ?? [:]
    for (identity,host) in records.sorted(by:{ $0.key < $1.key }).prefix(64) {
      let target = SecurityDestination(host:host,identity:identity)
      if !target.local && canAdd(target) { receive(target) }
    }
    wake = NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didWakeNotification,
      object:nil,queue:.main) { [weak self] _ in
        Task { @MainActor in self?.check(force:true) }
      }
    if !indicators.isEmpty { updatePermission(ask:false) }
    refreshTimer()
  }
  func stop() {
    owner = false
    if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
    wake = nil
    timer?.invalidate()
    timer = nil
    for reader in readers.values { reader.cancel() }
    readers.removeAll()
    epochs.removeAll()
    indicators.removeAll()
    opening = nil
    badgesChanged = nil
    pendingJump = nil
    controllers.removeAll()
    if !localMode.isEmpty { _ = try? GuardBackground.request("monitor-stop") }
    localMode = ""
  }
  func configure(_ target:SecurityDestination,on:Bool,network:Bool = false) {
    guard owner,target.valid else { return }
    if on {
      guard canAdd(target) else { return }
      if target.local { localMode = network ? "monitor-network":"monitor" }
      receive(target)
      updatePermission(ask:true)
    } else {
      if pendingJump?.to == target { pendingJump = nil }
      readers.removeValue(forKey:target)?.cancel()
      epochs[target] = nil
      dismiss(target,shown:indicators[target]?.pending)
      indicators[target] = nil
      if target.local {
        localMode = ""
        controllers.removeAll()
        checkingShare = false
        shareNote = ""
        Self.localQueue.async { _ = try? GuardBackground.request("monitor-stop") }
      }
    }
    prefs.set(localMode,forKey:Self.localKey)
    var remote = [String:String]()
    for key in indicators.keys where !key.local { remote[key.identity] = key.host }
    prefs.set(remote,forKey:Self.destinationKey)
    refreshTimer()
  }
  private func receive(_ target:SecurityDestination) {
    epochs[target] = UUID()
    indicators[target] = SecurityIndicator()
  }
  private func refreshTimer() {
    if indicators.isEmpty {
      timer?.invalidate()
      timer = nil
      return
    }
    if timer == nil {
      let heartbeat = Timer(timeInterval:5,repeats:true) { [weak self] _ in
        Task { @MainActor in self?.check() }
      }
      heartbeat.tolerance = 1
      RunLoop.main.add(heartbeat,forMode:.common)
      timer = heartbeat
    }
    check()
  }

  func check(force:Bool = false) {
    guard owner else { return }
    let now = epoch()
    let ordered = indicators.keys.sorted { (indicators[$0]?.lastAttempt ?? 0) < (indicators[$1]?.lastAttempt ?? 0) }
    for target in ordered {
      guard var item = indicators[target], let generation = epochs[target] else { continue }
      if let sample = item.signal,
         now < sample.asOf-10 || now >= (sample.until ?? Int.max) || now-sample.asOf > (target.local ? 20:90) {
        item.interrupted = true
        item.past = item.pending != nil
        indicators[target] = item
      }
      guard readers[target] == nil,
            target.local || readers.keys.filter({ !$0.local }).count < 2,
            force || now < item.lastAttempt || now - item.lastAttempt >= (target.local ? 5:30) else { continue }
      let operation = target.local && (item.signal == nil || item.interrupted) ? localMode:"signal"
      readers[target] = Task { [weak self] in
        guard let self, !Task.isCancelled,self.epochs[target] == generation else { return }
        let row = await self.read(operation,target)
        guard !Task.isCancelled,self.epochs[target] == generation,var state = self.indicators[target] else { return }
        self.readers[target] = nil
        let end = epoch()
        let value = row.flatMap { SecuritySignal($0,local:target.local,at:end) }
        let notify = state.update(value,at:end)
        if notify {
          if let prior = state.requestID { self.withdraw(prior) }
          state.requestID = UUID().uuidString
        }
        self.indicators[target] = state
        if notify, let id = state.requestID { self.post(target,id:id) }
      }
    }
  }

  private func read(_ operation:String,_ target:SecurityDestination,controller:String = "") async -> ObjectMap? {
    let queue = target.local ? Self.localQueue:Self.remoteQueue
    return await withCheckedContinuation { continuation in
      queue.async {
        let result = try? GuardDesktop.request(operation,host:target.host,
          identity:target.local ? controller:target.identity)
        continuation.resume(returning:result)
      }
    }
  }
  func share(_ operation:String,controller:String = "") {
    guard owner,!checkingShare,let generation = epochs[.local],
          ["monitor-controllers","monitor-share","monitor-unshare"].contains(operation) else { return }
    checkingShare = true
    shareNote = ""
    Task {
      let reply = await read(operation,.local,controller:controller)
      guard epochs[.local] == generation else { return }
      checkingShare = false
      guard let reply else { shareNote = "Check the recipient’s approval and the existing collector."; return }
      if operation == "monitor-controllers" {
        controllers = (reply["rows"] as? [ObjectMap] ?? []).compactMap { row -> (String,String,Int)? in
          guard let id = row["id"] as? String,FleetID.valid(id),let label = row["label"] as? String,
                let until = row["expiresAt"] as? Int,until > epoch() else { return nil }
          return (id,label,until)
        }
        if controllers.isEmpty { shareNote = "No eligible controller. Grant Insights and AI privacy to an administrator first." }
      } else {
        controllers.removeAll()
        shareNote = operation == "monitor-share" ? "Sharing warnings for this session.":"Sharing stopped."
        check(force:true)
      }
    }
  }
  func dismiss(_ target:SecurityDestination,shown:String?) {
    guard let shown,var item = indicators[target],item.pending == shown else { return }
    if let id = item.requestID { withdraw(id) }
    item.requestID = nil
    item.reviewed(shown)
    indicators[target] = item
  }
  func jump(_ target:SecurityDestination) { pendingJump = (target,epoch()) }
  func reviewFirst() {
    if pendingTargets.count == 1 { opening?(pendingTargets.first) }
    else if !pendingTargets.isEmpty { opening?(nil) }
  }
  func takeJump(_ target:SecurityDestination) -> Bool {
    guard let jump = pendingJump,jump.to == target else { return false }
    pendingJump = nil
    return (0...10).contains(epoch()-jump.at)
  }
  func respond(_ identifier:String) {
    let target = indicators.first { $0.value.requestID == identifier && $0.value.pending != nil }?.key
    opening?(target)
  }

  nonisolated static let category = "agentmeter.security"
  nonisolated static let action = "agentmeter.review-safety"
  private func withdraw(_ id:String) {
    guard WatchdogNotices.available else { return }
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers:[id])
    UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers:[id])
  }
  func updatePermission(ask:Bool) {
    guard owner,WatchdogNotices.available else { return }
    Task {
      let center = UNUserNotificationCenter.current()
      if ask { _ = try? await center.requestAuthorization(options:[.alert,.sound]) }
      let settings = await center.notificationSettings()
      bannersDenied = settings.authorizationStatus != .authorized || settings.alertSetting == .disabled
    }
  }
  private func post(_ target:SecurityDestination,id:String) {
    guard owner,WatchdogNotices.available else { return }
    let content = UNMutableNotificationContent()
    content.title = "AgentMeter security warning"
    content.body = prefs.bool(forKey:"securityBannerName") && !prefs.bool(forKey:"glancePresentation") ?
      "Review security activity on " + target.title + "." : "Open AgentMeter to review security activity."
    content.categoryIdentifier = Self.category
    content.threadIdentifier = Self.category
    if !prefs.bool(forKey:"securityBannerMute") { content.sound = .default }
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:id,content:content,trigger:nil)) { error in
      if error != nil { Task { @MainActor in SecurityAlerts.shared.bannersDenied = true } }
    }
  }
}

/// Keep a warning visible in Fleet even when notifications are silenced.
/// A stale machine or a signal-only permission never opens a detail request.
@MainActor struct FleetSecurityButton:View {
  @ObservedObject var store:Store
  let host:DashboardMachine?
  @ObservedObject private var alerts = SecurityAlerts.shared
  private var destination:SecurityDestination {
    guard let host else { return .local }
    return SecurityDestination(host:host.host,identity:host.id.installation ?? "")
  }
  var body:some View {
    let target = destination
    let state = alerts.indicators[target]
    let pending = state?.pending != nil
    let review = pending && state?.signal?.canReview == true && state?.interrupted == false
    let title = review ? "Review warning" : pending ? "Warning" : "Alerts"
    Button {
      if review { alerts.jump(target) }
      store.showSecurity(on:host?.id)
    } label: {
      Label(title,systemImage:pending ? "exclamationmark.shield.fill" : "lock.shield")
        .foregroundStyle(pending ? Color.orange:accent)
        .frame(minWidth:35,minHeight:32).contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .help((state?.description ?? "Open Security & Privacy") + " · " + target.title)
    .accessibilityLabel(title + " for " + target.title)
    .accessibilityIdentifier("fleet.openSecurity")
  }
}
#endif
