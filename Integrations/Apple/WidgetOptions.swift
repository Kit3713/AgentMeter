import AppIntents
import SwiftUI
import WidgetKit

/// These choices belong to a widget instance. They cannot change the pinned
/// host, request a report, extend its lifetime or write the shared snapshot.
enum MeterPercentage: String, AppEnum, Sendable {
    case app, show, hide
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name:"Allowance percentages")
    static let caseDisplayRepresentations: [Self:DisplayRepresentation] = [
        .app:"Follow AgentMeter", .show:"Show", .hide:"Hide"
    ]

    func visible(for reading: MeterWidgetReading) -> Bool {
        self == .app ? reading.showPercent : self == .show
    }
}

enum MeterInk: String, AppEnum, Sendable {
    case app, brand, gray, mint, sky, amber, contrast
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name:"Quota colors")
    static let caseDisplayRepresentations: [Self:DisplayRepresentation] = [
        .app:"Follow AgentMeter", .brand:"Color to black and white", .gray:"Color to gray",
        .mint:"Mint", .sky:"Sky", .amber:"Amber", .contrast:"High contrast"
    ]

    func palette(for reading: MeterWidgetReading) -> Int {
        switch self {
        case .app: return reading.palette
        case .brand: return 0
        case .gray: return 1
        case .mint: return 2
        case .sky: return 3
        case .amber: return 4
        case .contrast: return 5
        }
    }
}

enum MeterSurface: String, AppEnum, Sendable {
    case automatic, light, dark, ocean, mint, plum, peach
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name:"Widget background")
    static let caseDisplayRepresentations: [Self:DisplayRepresentation] = [
        .automatic:"System", .light:"Light", .dark:"Dark", .ocean:"Ocean",
        .mint:"Mint", .plum:"Plum", .peach:"Peach"
    ]

    func resolved(mode: WidgetRenderingMode, showsBackground: Bool, increasedContrast: Bool) -> Self {
        guard mode == .fullColor && showsBackground else { return .automatic }
        if increasedContrast, let scheme { return scheme == .dark ? .dark : .light }
        return self
    }

    var scheme: ColorScheme? {
        switch self {
        case .automatic: return nil
        case .light,.mint,.peach: return .light
        case .dark,.ocean,.plum: return .dark
        }
    }

    var tones: [UInt32] {
        switch self {
        case .automatic: return []
        case .light: return [0xFFFFFF,0xF4F6F9]
        case .dark: return [0x171D26,0x0D1017]
        case .ocean: return [0x093B53,0x101E38]
        case .mint: return [0xDCFAEE,0xD9F1F4]
        case .plum: return [0x442E64,0x211931]
        case .peach: return [0xFFF0DA,0xF8DBD5]
        }
    }

    @ViewBuilder var backdrop: some View {
        if self == .automatic {
            Rectangle().fill(.fill.tertiary)
        } else {
            LinearGradient(colors:tones.map(MeterWidgetArt.color),startPoint:.topLeading,endPoint:.bottomTrailing)
        }
    }
}

struct MeterWidgetDisplay: Sendable, Equatable {
    var percentages: MeterPercentage = .app
    var ink: MeterInk = .app
    var surface: MeterSurface = .automatic
}

struct MeterWidgetOptions: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Pinned readings"
    static let description = IntentDescription("Style this widget. Choose the pinned computer and view in AgentMeter.")
    @Parameter(title:"Percentages",default:.app) var percentages: MeterPercentage
    @Parameter(title:"Quota colors",default:.app) var ink: MeterInk
    @Parameter(title:"Background",default:.automatic) var surface: MeterSurface

    var display: MeterWidgetDisplay {
        MeterWidgetDisplay(percentages:percentages,ink:ink,surface:surface)
    }
}
