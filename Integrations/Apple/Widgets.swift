import SwiftUI
import WidgetKit
import AppIntents
#if compiler(>=6.4.4) && canImport(ActivityKit) && !AM_WIDGET_NO_ACTIVITY
import ActivityKit
#endif

#if !AM_WIDGET_TESTS
@main
struct AgentMeterWidgets: WidgetBundle {
    var body: some Widget {
        PinnedReadingWidget()
        #if compiler(>=6.2) && canImport(AppIntents) && !AM_WIDGET_NO_CONTROLS
        if #available(macOS 26.0, *) { PauseReadingControl() }
        #endif
        #if compiler(>=6.4.4) && canImport(ActivityKit) && !AM_WIDGET_NO_ACTIVITY
        if #available(macOS 27.3, *) { PinnedReadingActivity() }
        #endif
    }
}
#endif

struct MeterEntry: TimelineEntry {
    enum Status { case ready, waiting, expired, paused }
    let date: Date
    let status: Status
    let reading: MeterWidgetReading?
    var display = MeterWidgetDisplay()

    func styled(_ style: MeterWidgetDisplay) -> Self {
        Self(date:date,status:status,reading:reading,display:style)
    }

    static func preview(at date: Date) -> Self {
        let now = Int(date.timeIntervalSince1970)
        let reading = MeterWidgetReading(schema:1,scope:.local,host:"@local",preset:.quota,partial:false,
            observedAt:now-15,publishedAt:now,validUntil:now+120,
            metrics:[.init(id:"agents.waiting",text:"1",deadline:nil,estimated:false,verifiedOnly:false),
                     .init(id:"agents.busy",text:"3",deadline:nil,estimated:false,verifiedOnly:false)],
            quotas:[.init(provider:0,label:"Codex",leftPct:42,minutes:300,reset:now+3_600,
                          forecast:"≈50m left",forecastUntil:now+120),
                    .init(provider:1,label:"Claude",leftPct:63,minutes:10080,reset:now+86_400,
                          forecast:"Likely lasts to reset",forecastUntil:now+120),
                    .init(provider:2,label:"AG Gemini",leftPct:87,minutes:300,reset:now+7_200)],
            quotaCount:3,palette:0,showPercent:true)
        return Self(date:date,status:.ready,reading:reading)
    }

    /// Even when the app goes away, the next timeline entry has no figures.
    static func entries(in store: MeterWidgetStore?, at date: Date) -> [Self] {
        if store?.isPaused() == true { return [Self(date:date,status:.paused,reading:nil)] }
        guard let value = store?.read(at:Int(date.timeIntervalSince1970)) else {
            return [Self(date:date,status:.waiting,reading:nil)]
        }
        return [Self(date:date,status:.ready,reading:value),
                Self(date:Date(timeIntervalSince1970:Double(value.validUntil)),status:.expired,reading:nil)]
    }
}

struct PinnedProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> MeterEntry {
        .preview(at:.now)
    }

    func snapshot(for configuration: MeterWidgetOptions, in context: Context) async -> MeterEntry {
        let now = Date.now
        let entry = context.isPreview ? MeterEntry.preview(at:now) : MeterEntry.entries(in:.shared(),at:now)[0]
        return entry.styled(configuration.display)
    }

    func timeline(for configuration: MeterWidgetOptions, in context: Context) async -> Timeline<MeterEntry> {
        let now = Date.now
        let style = configuration.display
        let timeline = MeterEntry.entries(in:.shared(),at:now).map { $0.styled(style) }
        return Timeline(entries:timeline,policy:.after(now.addingTimeInterval(900)))
    }
}

struct PinnedReadingWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind:MeterWidgetReading.widgetKind,intent:MeterWidgetOptions.self,
                               provider:PinnedProvider()) { entry in
            MeterEntryView(entry:entry)
                .privacySensitive()
        }
        .configurationDisplayName("Pinned readings")
        .description("Follow the computer, Fleet or quota view pinned in AgentMeter.")
        .supportedFamilies([.systemSmall,.systemMedium,.systemLarge])
    }
}

#if compiler(>=6.2) && canImport(AppIntents) && !AM_WIDGET_NO_CONTROLS
@available(macOS 26.0, *)
struct PauseReadingControl: ControlWidget {
    struct Status: ControlValueProvider {
        var previewValue: Bool { false }
        func currentValue() async throws -> Bool {
            guard let store = MeterWidgetStore.shared() else { throw CocoaError(.fileReadNoPermission) }
            return store.isPaused()
        }
    }

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind:MeterWidgetReading.controlKind,provider:Status()) { paused in
            ControlWidgetToggle(isOn:paused, action:PauseMeterReading()) {
                Label("Pause AgentMeter widgets",systemImage:"eye.slash")
            } valueLabel: { paused in
                Label(paused ? "Paused" : "Ready",systemImage:paused ? "eye.slash.fill" : "eye")
            }
        }
        .displayName("Pause AgentMeter widgets")
        .description("Pause the pinned readings. Resuming waits for AgentMeter to publish again.")
    }
}

@available(macOS 26.0, *)
struct PauseMeterReading: SetValueIntent {
    static let title: LocalizedStringResource = "Pause AgentMeter widgets"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let isDiscoverable = false
    @Parameter(title:"Paused") var value: Bool

    func perform() async throws -> some IntentResult {
        guard let store = MeterWidgetStore.shared(),store.setPaused(value) else {
            throw CocoaError(.fileWriteNoPermission)
        }
        WidgetCenter.shared.reloadTimelines(ofKind:MeterWidgetReading.widgetKind)
        ControlCenter.shared.reloadControls(ofKind:MeterWidgetReading.controlKind)
        #if compiler(>=6.4.4) && canImport(ActivityKit) && !AM_WIDGET_NO_ACTIVITY
        if #available(macOS 27.3, *), value {
            for run in Activity<MeterActivityAttributes>.activities {
                await run.end(.init(state:.init(reading:nil),staleDate:.now),dismissalPolicy:.immediate)
            }
        }
        #endif
        return .result()
    }
}
#endif

#if compiler(>=6.4.4) && canImport(ActivityKit) && !AM_WIDGET_NO_ACTIVITY
@available(macOS 27.3, *)
struct PinnedReadingActivity: Widget {
    private func reading(_ context: ActivityViewContext<MeterActivityAttributes>) -> MeterWidgetReading? {
        let now = Int(Date.now.timeIntervalSince1970)
        guard !context.isStale, now < context.attributes.endsAt,
              let value = context.state.reading, value.usable(at:now) else { return nil }
        return value
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for:MeterActivityAttributes.self) { context in
            MeterLiveView(reading:reading(context),endsAt:context.attributes.endsAt)
                .padding().privacySensitive()
        } dynamicIsland: { context in
            let value = reading(context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(value?.displayHost ?? "AgentMeter",systemImage:"waveform.path.ecg")
                        .font(.headline).lineLimit(1).privacySensitive()
                }
                DynamicIslandExpandedRegion(.trailing) {
                    MeterCountdown(endsAt:context.attributes.endsAt)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    MeterLiveView(reading:value,endsAt:context.attributes.endsAt,heading:false)
                        .privacySensitive()
                }
            } compactLeading: {
                Image(systemName:value == nil ? "clock.badge.exclamationmark" : "waveform.path.ecg")
            } compactTrailing: {
                MeterCountdown(endsAt:context.attributes.endsAt)
            } minimal: {
                Image(systemName:value == nil ? "clock.badge.exclamationmark" : "waveform.path.ecg")
            }
        }
    }
}
#endif
