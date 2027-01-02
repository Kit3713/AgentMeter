// swift-tools-version: 5.9
import PackageDescription

// Keep the SwiftUI front end out of the library used by Qt and headless hosts.
var appFiles = [
  "App.swift", "Brand.swift", "Collector.swift", "Dashboard.swift", "DesktopPanel.swift",
  "GlanceView.swift", "GlanceLayouts.swift", "AppleWidgetBridge.swift", "SecurityAlerts.swift", "AgentAccessView.swift",
  "ProviderView.swift", "Views.swift", "LocalView.swift", "DirectFleet.swift",
  "PhoneView.swift", "Setup.swift", "AnalyticsView.swift", "ExecutionView.swift",
  "FinanceView.swift", "FleetControlView.swift", "IncidentsView.swift", "LabView.swift", "OperationsView.swift",
  "StorageView.swift", "StorageAuditView.swift", "StorageWriterView.swift", "FleetToolsView.swift", "FleetSavedView.swift",
  "MachineDashboardView.swift", "MachineActivityView.swift", "MachineUsageView.swift", "MachineSystemView.swift",
  "WatchdogView.swift", "WatchdogNotifications.swift", "AccessibilityView.swift", "DeveloperChecksView.swift",
  "DiagnosticOverview.swift", "PerformanceView.swift", "AIPrivacyView.swift", "PrivateReviewView.swift", "PrivateReviewApple.swift",
]
var products: [Product] = [
  .library(name: "AgentMeterEngine", type: .dynamic, targets: ["AgentMeterEngine"]),
]
#if os(Windows)
let sqlitePackage: String? = nil
#else
let sqlitePackage: String? = "sqlite3"
#endif
var targets: [Target] = [
  .target(name: "AgentMeterCore", path: "SharedCore", publicHeadersPath: "include",
          linkerSettings: [
            .linkedFramework("Security", .when(platforms: [.macOS])),
            .linkedFramework("IOKit", .when(platforms: [.macOS])),
            .linkedFramework("CoreFoundation", .when(platforms: [.macOS])),
            .linkedLibrary("util", .when(platforms: [.linux])),
            .linkedLibrary("dl", .when(platforms: [.linux])),
            .linkedLibrary("advapi32", .when(platforms: [.windows])),
            .linkedLibrary("bcrypt", .when(platforms: [.windows])),
            .linkedLibrary("crypt32", .when(platforms: [.windows])),
            .linkedLibrary("cfgmgr32", .when(platforms: [.windows])),
            .linkedLibrary("pdh", .when(platforms: [.windows])),
            .linkedLibrary("iphlpapi", .when(platforms: [.windows])),
            .linkedLibrary("shell32", .when(platforms: [.windows])),
            .linkedLibrary("ole32", .when(platforms: [.windows])),
            .linkedLibrary("powrprof", .when(platforms: [.windows])),
            .linkedLibrary("version", .when(platforms: [.windows])),
            .linkedLibrary("dnsapi", .when(platforms: [.windows])),
            .linkedLibrary("wevtapi", .when(platforms: [.windows])),
            .linkedLibrary("userenv", .when(platforms: [.windows])),
            .linkedLibrary("ws2_32", .when(platforms: [.windows])),
          ]),
  .systemLibrary(name: "CSQLite", path: "Tests/CSQLite",
                 pkgConfig: sqlitePackage, providers: [.apt(["libsqlite3-dev"])]),
]
#if os(Windows)
// The Windows console uses the same engine through the C interface and supplies
// its native process, service and transport adapters from the Qt Core host.
appFiles += ["CLI.swift", "PhoneFeed.swift"]
#else
products.append(.executable(name: "agentmeter", targets: ["MeterCLI"]))
targets.append(.executableTarget(name: "MeterCLI", dependencies: ["AgentMeterEngine"], path: "CommandLine"))
#endif

targets.append(.target(
  name: "AgentMeterEngine",
  dependencies: ["AgentMeterCore", .target(name: "CSQLite", condition: .when(platforms: [.linux, .windows]))],
  path: "src", exclude: appFiles,
  linkerSettings: [
    .linkedLibrary("sqlite3", .when(platforms: [.linux])),
    .linkedLibrary("winsqlite3", .when(platforms: [.windows])),
  ]))
targets.append(.testTarget(name: "PortabilityTests", dependencies: ["AgentMeterEngine"], path: "Tests/Portable"))

let package = Package(name: "AgentMeter", platforms: [.macOS(.v14)], products: products, targets: targets)
