#if os(macOS) && !SWIFT_PACKAGE
import AppKit
import WidgetKit
#if compiler(>=6.4.4) && canImport(ActivityKit) && !AM_WIDGET_NO_ACTIVITY
import ActivityKit
#endif

/// Only the desktop's opt-in pinned feed publishes. Normal builds without a
/// signed App Group and embedded extension never open a shared container.
@MainActor
enum AppleWidgetBridge {
    private static let writer: WidgetWriter? = {
        guard let plugins = Bundle.main.builtInPlugInsURL,
              Bundle(url:plugins.appendingPathComponent("AgentMeterWidgets.appex"))?.bundleIdentifier ==
                MeterWidgetStore.extensionID, let store = MeterWidgetStore.shared() else { return nil }
        return WidgetWriter(store)
    }()

    private static var latest: MeterWidgetReading?
    private static var generation = 0
    static var available: Bool { writer != nil }

    static var activitySupported: Bool {
        #if compiler(>=6.4.4) && canImport(ActivityKit) && !AM_WIDGET_NO_ACTIVITY
        if #available(macOS 27.3, *) {
            return available && Bundle.main.object(forInfoDictionaryKey:"NSSupportsLiveActivities") as? Bool == true
        }
        #endif
        return false
    }

    static var activityRunning: Bool {
        #if compiler(>=6.4.4) && canImport(ActivityKit) && !AM_WIDGET_NO_ACTIVITY
        if #available(macOS 27.3, *), activitySupported { return LiveReadings.running }
        #endif
        return false
    }

    static func publish(_ glance: [String:Any], palette: Int, showPercent: Bool) {
        guard let writer else { return }
        let now = Int(Date.now.timeIntervalSince1970)
        guard let reading = MeterWidgetReading.project(glance,palette:palette,showPercent:showPercent,now:now)
        else { clear(); return }
        generation &+= 1
        let ticket = generation
        writer.accept(reading) { accepted,reload in
            guard generation == ticket else { return }
            latest = accepted ? reading : nil
            if reload { WidgetCenter.shared.reloadTimelines(ofKind:MeterWidgetReading.widgetKind) }
            #if compiler(>=6.4.4) && canImport(ActivityKit) && !AM_WIDGET_NO_ACTIVITY
            if #available(macOS 27.3, *), activitySupported { LiveReadings.refresh(latest) }
            #endif
        }
    }

    static func clear() {
        guard let writer else { return }
        generation &+= 1
        latest = nil
        if writer.clear() { WidgetCenter.shared.reloadTimelines(ofKind:MeterWidgetReading.widgetKind) }
        #if compiler(>=6.4.4) && canImport(ActivityKit) && !AM_WIDGET_NO_ACTIVITY
        if #available(macOS 27.3, *), activitySupported { LiveReadings.refresh(nil) }
        #endif
    }

    static func startActivity(minutes: Int) async throws {
        #if compiler(>=6.4.4) && canImport(ActivityKit) && !AM_WIDGET_NO_ACTIVITY
        if #available(macOS 27.3, *), activitySupported, let writer {
            guard (1...30).contains(minutes), NSApp?.isActive == true else { throw StartError.foreground }
            guard !writer.paused else { throw StartError.paused }
            guard let latest,latest.usable(at:Int(Date.now.timeIntervalSince1970)) else { throw StartError.reading }
            try LiveReadings.start(latest,minutes:minutes)
            return
        }
        #endif
        throw StartError.unavailable
    }

    static func endActivity() async {
        #if compiler(>=6.4.4) && canImport(ActivityKit) && !AM_WIDGET_NO_ACTIVITY
        if #available(macOS 27.3, *), activitySupported { await LiveReadings.stop() }
        #endif
    }

    enum StartError: LocalizedError {
        case unavailable, foreground, paused, reading, running, permission
        var errorDescription: String? {
            switch self {
            case .unavailable: return "Live Activities need a widget-enabled build on macOS 27.3 or later."
            case .foreground: return "Start a 1–30 minute activity from the open dashboard."
            case .paused: return "Show AgentMeter readings in Control Center first."
            case .reading: return "Wait for a fresh reading from the pinned computer."
            case .running: return "A Live Activity is already running."
            case .permission: return "macOS couldn’t start a Live Activity. Check the app’s Live Activity settings."
            }
        }
    }
}

/// One serial writer. Clear drains older writes before returning, including
/// when the host app quits immediately after a change of selection.
private final class WidgetWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label:"io.github.kit3713.AgentMeter.widget",qos:.utility)
    private let store: MeterWidgetStore
    private var cadence = MeterWidgetCadence()
    init(_ store: MeterWidgetStore) { self.store = store }
    var paused: Bool { queue.sync { store.isPaused() } }

    func accept(_ value: MeterWidgetReading,reply:@escaping @MainActor @Sendable (Bool,Bool) -> Void) {
        queue.async { [self] in
            let now = Int(Date.now.timeIntervalSince1970)
            // A pause and resume can both happen between two Glance reads.
            // A removed entry must be republished even if its values match.
            if !store.hasEntry() { cadence = MeterWidgetCadence() }
            let action = cadence.action(for:value)
            let accepted = value.usable(at:now) && !store.isPaused() &&
                (action == .skip || store.save(value,at:now))
            var reload = action == .reload
            if !accepted {
                cadence = MeterWidgetCadence()
                reload = store.clear()
            }
            let request = reload
            DispatchQueue.main.async { reply(accepted,request) }
        }
    }

    func clear() -> Bool {
        queue.sync {
            cadence = MeterWidgetCadence()
            return store.clear()
        }
    }
}

#if compiler(>=6.4.4) && canImport(ActivityKit) && !AM_WIDGET_NO_ACTIVITY
@available(macOS 27.3, *)
@MainActor private enum LiveReadings {
    typealias Run = ActivityKit.Activity<MeterActivityAttributes>
    typealias Content = ActivityContent<MeterActivityAttributes.ContentState>
    private static var active: Run?
    private static var timeout: Task<Void,Never>?
    private static var updating: Task<Void,Never>?
    private static var pending: MeterWidgetReading?
    private static var reconciled = false

    static var running: Bool {
        guard let active,active.attributes.endsAt > Int(Date.now.timeIntervalSince1970) else { return false }
        return active.activityState == .active || active.activityState == .stale
    }

    private static func content(_ value: MeterWidgetReading, until end: Int) -> Content {
        let stale = Date(timeIntervalSince1970:Double(min(end,value.validUntil)))
        return Content(state:.init(reading:value),staleDate:stale)
    }

    private static func reconcile() {
        guard !reconciled else { return }
        reconciled = true
        // Never adopt sessions from a previous launch.
        for id in Run.activities.map(\.id) { Task { await finish(id) } }
    }

    static func start(_ reading: MeterWidgetReading,minutes: Int) throws {
        reconcile()
        guard !running else { throw AppleWidgetBridge.StartError.running }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { throw AppleWidgetBridge.StartError.permission }
        if let last = detach() { Task { await finish(last) } }
        let end = Int(Date.now.timeIntervalSince1970)+minutes*60
        do {
            let run = try Run.request(attributes:.init(endsAt:end),content:content(reading,until:end),pushType:nil)
            active = run
            timeout = Task {
                do { try await Task.sleep(for:.seconds(minutes*60)) } catch { return }
                if active?.id == run.id {
                    timeout = nil
                    await stop()
                }
            }
        } catch { throw AppleWidgetBridge.StartError.permission }
    }

    static func refresh(_ reading: MeterWidgetReading?) {
        reconcile()
        guard let run = active else { return }
        guard running, let reading, reading.usable(at:Int(Date.now.timeIntervalSince1970)),
              let initial = run.content.state.reading, initial.sameSelection(as:reading) else {
            if let last = detach() { Task { await finish(last) } }
            return
        }
        if initial.sameValues(as:reading) && initial.validUntil == reading.validUntil { return }
        pending = reading
        guard updating == nil else { return }
        let id = run.id, deadline = run.attributes.endsAt
        updating = Task {
            defer { if active?.id == id { updating = nil } }
            while !Task.isCancelled, active?.id == id, let current = pending {
                pending = nil
                await update(id,content:content(current,until:deadline))
            }
        }
    }

    private static func detach() -> String? {
        let prior = active?.id
        active = nil
        pending = nil
        updating?.cancel()
        updating = nil
        timeout?.cancel()
        timeout = nil
        return prior
    }

    // ActivityKit handles aren't Sendable. Pass only IDs and immutable
    // snapshots across the boundary, then resolve each handle locally.
    nonisolated private static func update(_ id: String,content: Content) async {
        guard !Task.isCancelled, let run = Run.activities.first(where:{ $0.id == id }) else { return }
        await run.update(content)
    }

    nonisolated private static func finish(_ id: String) async {
        guard let run = Run.activities.first(where:{ $0.id == id }) else { return }
        await run.end(Content(state:.init(reading:nil),staleDate:.now),dismissalPolicy:.immediate)
    }

    static func stop() async {
        if let prior = detach() { await finish(prior) }
    }
}
#endif
#endif
