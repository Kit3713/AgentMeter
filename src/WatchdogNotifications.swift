#if os(macOS) && !SWIFT_PACKAGE
import SwiftUI
import UserNotifications

/// The user's action on this control is the only path to the system prompt.
/// Timer status, history and CLI waits work with all notification settings.
struct WatchdogNotificationToggle:View {
  @AppStorage("notifyTimers") private var enabled = false
  @State private var checking = false
  @State private var blocked = false
  var body:some View {
    VStack(alignment:.leading,spacing:4) {
      Toggle("Show macOS notifications", isOn:Binding(get:{ enabled },set:{ on in
        blocked = false
        guard on else { enabled = false; return }
        guard WatchdogNotices.available else { blocked = true; return }
        checking = true
        UNUserNotificationCenter.current().requestAuthorization(options:[.alert]) { granted,_ in
          DispatchQueue.main.async {
            checking = false
            enabled = granted
            blocked = !granted
          }
        }
      })).disabled(checking)
      .help("Notify when a watchdog fires on this Mac. The notification shows the count only.")
      if blocked {
        Text("Allow AgentMeter alerts in System Settings → Notifications. You can still review timers here.")
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
      }
    }
  }
}

final class WatchdogNotices:NSObject, UNUserNotificationCenterDelegate {
  static let shared = WatchdogNotices()
  static var available:Bool {
    Bundle.main.bundleIdentifier == "io.github.kit3713.AgentMeter" &&
      ProcessInfo.processInfo.environment["AGENTMETER_TEST_HOME"] == nil
  }
  static func install() {
    guard available else { return }
    UNUserNotificationCenter.current().delegate = shared
  }
  func userNotificationCenter(_ center: UNUserNotificationCenter,
                              willPresent notification: UNNotification,
                              withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler([.banner,.list])
  }
  static func post(count:Int) {
    guard count > 0, available, UserDefaults.standard.bool(forKey:"notifyTimers") else { return }
    let content = UNMutableNotificationContent()
    content.title = count == 1 ? "A watchdog fired" : "\(count) watchdogs fired"
    content.body = "Open Activity in AgentMeter to review your timers."
    content.threadIdentifier = "agentmeter.watchdogs"
    let request = UNNotificationRequest(identifier:UUID().uuidString,content:content,trigger:nil)
    UNUserNotificationCenter.current().add(request) { error in
      if error != nil {
        // Delivery is best effort. A notification never acknowledges the
        // underlying alerts. Keep them available under Activity and CLI.
        NSLog("AgentMeter could not deliver a watchdog banner.")
      }
    }
  }
}
#endif
