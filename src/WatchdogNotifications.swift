#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI
import UserNotifications
import AgentMeterCore

/// The user's action on this control is the only path to the system prompt.
/// Timer status, history and CLI waits work with all notification settings.
struct WatchdogNotificationToggle:View {
  private let key:String
  private let title:String
  private let hint:String
  @AppStorage private var enabled:Bool
  @State private var checking = false
  @State private var blocked = false

  init(key:String = "notifyTimers",title:String = "Show macOS notifications",
       hint:String = "Notify when a watchdog fires on this Mac. Private alerts are excluded.") {
    self.key = key
    self.title = title
    self.hint = hint
    _enabled = AppStorage(wrappedValue:false,key)
  }
  var body:some View {
    VStack(alignment:.leading,spacing:4) {
      Toggle(title,isOn:Binding(get:{ enabled },set:{ on in
        blocked = false
        guard on else { enabled = false; WatchdogNotices.withdraw(key); return }
        guard WatchdogNotices.available else { blocked = true; return }
        checking = true
        UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound]) { granted,_ in
          DispatchQueue.main.async {
            checking = false
            enabled = granted
            blocked = !granted
          }
        }
      })).disabled(checking).help(hint)
      if blocked {
        Text("Allow AgentMeter alerts in System Settings → Notifications. You can still review timers here.")
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
      }
    }
  }
}

/// Initial readings, absent readings and a newly selected pin never trigger
/// a banner. Store counts only, and require a fresh confirmation of a change.
struct MacNoticeGate {
  private var pin:MacPin?
  private var movement = AMGlanceActivity()
  private(set) var wentQuiet = false
  mutating func resetActivity() {
    movement = AMGlanceActivity()
    wentQuiet = false
  }
  private var sample = 0
  private var waits = AMGlanceWait()
  private var timers:(expired:Int,until:Int,deadline:Int?)?

  // A gap invalidates the comparison, but it does not undo a banner
  // already sent for this pin. Keep the same cooldown as the Qt client.
  mutating func pause() {
    resetActivity()
    am_glance_wait_pause(&waits)
    sample = 0
    timers = nil
  }

  mutating func observe(_ report:MacGlance?,now:Int,notifyWaiting:Bool = true,repeatWait:Bool = false,
                        allowRoutine:Bool = true) -> (waiting:Bool,expired:Bool) {
    guard let report,report.current(at:now),let stamp = report.sampled,let end = report.validUntil else {
      pause()
      return (false,false)
    }
    if pin != report.pin { self = Self() }
    else if stamp < sample { pause() }
    let currentWait = report.waitingComplete && allowRoutine ? report.waiting:nil
    wentQuiet = am_glance_activity_observe(&movement,Int64(report.activityAt ?? 0),Int64(end),Int64(now),
      Int32(exactly:report.busy ?? -1) ?? -1,Int32(exactly:currentWait ?? -1) ?? -1)
    let count = notifyWaiting ? currentWait:nil
    let newWait = am_glance_wait_update(&waits,Int32(exactly:count ?? -1) ?? -1,Int64(now),Int64(end),repeatWait)
    pin = report.pin
    sample = stamp
    // A reporter returning to a partial Fleet can raise the sum without
    // another timer firing. Require full coverage on both sides of the change.
    if report.pin.fleet && report.state != "fresh" {
      timers = nil
      return (newWait,false)
    }
    // A timer deadline is itself a report cutoff. Keep the previous count
    // across that boundary for at most one Fleet report lifetime. The
    // deadline alone is never evidence that the remote timer fired.
    let pending = timers?.deadline.map { $0 <= now && now-$0 <= 150 } == true
    guard let expired = report.expired else {
      if !pending { timers = nil }
      return (newWait,false)
    }
    let increased = timers.map { (now < $0.until || pending) && expired > $0.expired } ?? false
    let deadline = report.metrics.first(where:{ $0.id == "timers.next" })?.deadline
    timers = (expired,end,deadline == end ? deadline:nil)
    return (newWait,increased)
  }
}

final class WatchdogNotices:NSObject,UNUserNotificationCenterDelegate {
  enum Kind:String,CaseIterable {
    case local = "notifyTimers", waiting = "notifyWaiting", pinned = "notifyPinnedTimers"
    case quiet = "notifyQuiet"
    var category:String { "agentmeter."+rawValue }
    var routine:Bool { self == .waiting || self == .quiet }
    var title:String { self == .waiting ? "Agent input requested" : self == .quiet ? "Agent activity went quiet":"Watchdog alert" }
    var action:String { routine ? "Open Activity":"Open timers" }
    var body:String {
      switch self {
      case .local: return "Review timers on this computer."
      case .waiting: return "Check the pinned view for waiting agents."
      case .pinned: return "Review timers on the pinned view."
      case .quiet: return "No busy or waiting agents in the pinned view. Completion is unconfirmed."
      }
    }
    static func enabled(_ kind:Kind,in prefs:UserDefaults,at now:Int) -> Bool {
      prefs.bool(forKey:kind.rawValue) && prefs.integer(forKey:"noticeResumeAt") <= now &&
        (!kind.routine || !prefs.bool(forKey:"glancePresentation"))
    }
  }

  static let shared = WatchdogNotices()
  private static let open = "agentmeter.open"
  private static let snooze = "agentmeter.snooze"
  private var handler:((Kind) -> Void)?
  static var available:Bool {
    Bundle.main.bundleIdentifier == "io.github.kit3713.AgentMeter" &&
      ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] == nil
  }
  static func install(_ handler:@escaping (Kind) -> Void) {
    guard available else { return }
    shared.handler = handler
    let center = UNUserNotificationCenter.current()
    center.delegate = shared
    let pause = UNNotificationAction(identifier:snooze,title:"Snooze 15 minutes")
    var categories = Set(Kind.allCases.map { kind in
      let review = UNNotificationAction(identifier:open,title:kind.action,options:[.foreground])
      return UNNotificationCategory(identifier:kind.category,actions:[review,pause],intentIdentifiers:[])
    })
    let action = UNNotificationAction(identifier:SecurityAlerts.action,title:"Review in AgentMeter",options:[.foreground])
    categories.insert(UNNotificationCategory(identifier:SecurityAlerts.category,
      actions:[action],intentIdentifiers:[],options:[]))
    center.setNotificationCategories(categories)
  }
  static func withdraw(_ key:String) {
    guard available,let kind = Kind(rawValue:key) else { return }
    let center = UNUserNotificationCenter.current()
    center.removePendingNotificationRequests(withIdentifiers:[kind.category])
    center.removeDeliveredNotifications(withIdentifiers:[kind.category])
  }
  static func resetPin() {
    withdraw(Kind.waiting.rawValue)
    withdraw(Kind.quiet.rawValue)
    withdraw(Kind.pinned.rawValue)
  }
  static func mute(minutes:Int = 15) {
    UserDefaults.standard.set(epoch()+60*(minutes == 60 ? 60:15),forKey:"noticeResumeAt")
    for kind in Kind.allCases { withdraw(kind.rawValue) }
  }

  func userNotificationCenter(_ center:UNUserNotificationCenter,
                              willPresent notification:UNNotification,
                              withCompletionHandler completionHandler:@escaping (UNNotificationPresentationOptions) -> Void) {
    let id = notification.request.content.categoryIdentifier
    if id == SecurityAlerts.category {
      completionHandler([.banner,.list,.sound])
      return
    }
    guard let kind = Kind.allCases.first(where:{ $0.category == id }),
          Kind.enabled(kind,in:.standard,at:epoch()) else { completionHandler([]); return }
    if kind.routine && UserDefaults.standard.bool(forKey:"noticeBackgroundOnly") {
      completionHandler([])
    } else { completionHandler([.banner,.list,.sound]) }
  }
  func userNotificationCenter(_ center:UNUserNotificationCenter,didReceive response:UNNotificationResponse,
                              withCompletionHandler completionHandler:@escaping () -> Void) {
    let id = response.notification.request.content.categoryIdentifier
    if id == SecurityAlerts.category {
      let action = response.actionIdentifier
      let identifier = response.notification.request.identifier
      DispatchQueue.main.async {
        if action == SecurityAlerts.action || action == UNNotificationDefaultActionIdentifier {
          SecurityAlerts.shared.respond(identifier)
        }
        completionHandler()
      }
      return
    }
    guard let kind = Kind.allCases.first(where:{ $0.category == id }) else { completionHandler(); return }
    let action = response.actionIdentifier
    DispatchQueue.main.async {
      defer { completionHandler() }
      if action == Self.snooze { Self.mute() }
      else if action == UNNotificationDefaultActionIdentifier || action == Self.open { self.handler?(kind) }
    }
  }
  static func post(count:Int) {
    if count > 0 { send(.local) }
  }
  static func notifyPinned(waiting:Bool) {
    send(waiting ? .waiting:.pinned)
  }
  static func notifyQuiet() { send(.quiet) }
  private static func send(_ kind:Kind) {
    guard available,Kind.enabled(kind,in:.standard,at:epoch()) else { return }
    let content = UNMutableNotificationContent()
    content.title = kind.title
    content.body = kind.body
    content.categoryIdentifier = kind.category
    content.threadIdentifier = "agentmeter.activity"
    if UserDefaults.standard.bool(forKey:"noticeSound") { content.sound = .default }
    // No machine names, timer labels, counts, private details or
    // userInfo. Neither delivery nor snoozing acknowledges a timer.
    let request = UNNotificationRequest(identifier:kind.category,content:content,trigger:nil)
    UNUserNotificationCenter.current().add(request) { error in
      if error != nil { NSLog("AgentMeter could not deliver an activity banner.") }
    }
  }
}

struct MacNotificationSettings:View {
  @AppStorage("noticeResumeAt") private var resume = 0
  @AppStorage("noticeSound") private var sound = false
  @AppStorage("notifyWaiting") private var notifyWaiting = false
  @AppStorage("repeatWaiting") private var repeatWaiting = false
  @AppStorage("noticeBackgroundOnly") private var backgroundOnly = false
  var body:some View {
    VStack(alignment:.leading,spacing:10) {
      Divider()
      Label("Notifications",systemImage:"bell").font(.headline)
      WatchdogNotificationToggle(title:"Local watchdogs")
      WatchdogNotificationToggle(key:"notifyWaiting",title:"New waiting agents in the pinned view",
        hint:"Alerts start after a clear reading changes to waiting. At most one every 15 minutes.")
      if notifyWaiting {
        Toggle("Remind me every 30 minutes while still waiting",isOn:$repeatWaiting)
          .padding(.leading,18)
      }
      WatchdogNotificationToggle(key:"notifyPinnedTimers",title:"New expired timers in a remote or Fleet pin",
        hint:"Fleet counts include this computer. A higher current count can trigger a banner.")
      WatchdogNotificationToggle(key:"notifyQuiet",title:"Activity goes quiet after sustained work",
        hint:"At least a minute of activity, then two clear checks at least 15 seconds apart. A quiet session may still have failed.")
      Toggle("Only show waiting and quiet alerts when AgentMeter is in the background",isOn:$backgroundOnly)
      Toggle("Play a sound for activity and timers",isOn:$sound)
      Text("Banners omit machine names, paths and private details. Snooze pauses activity and timer banners on this Mac. Security warnings and timers stay active.")
        .font(.caption).foregroundStyle(soft).fixedSize(horizontal:false,vertical:true)
      TimelineView(.periodic(from:.now,by:15)) { clock in
        if resume > stamp(clock.date) {
          HStack {
            Text("Snoozed until " + dateAt(resume).formatted(date:.omitted,time:.shortened))
            Button("Resume now") { resume = 0 }
          }
        } else {
          HStack {
            Button("Snooze for 15 minutes") { WatchdogNotices.mute() }
            Button("Snooze for an hour") { WatchdogNotices.mute(minutes:60) }
          }
        }
      }
    }
  }
}
#endif
