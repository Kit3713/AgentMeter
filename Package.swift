// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "AgentMeter",
  platforms: [.macOS(.v14)],
  products: [.executable(name: "agentmeter", targets: ["MeterCLI"])],
  targets: [
    .target(name:"AgentMeterCore", path:"SharedCore", publicHeadersPath:"include",
            linkerSettings:[.linkedFramework("IOKit", .when(platforms:[.macOS])),
                            .linkedFramework("CoreFoundation", .when(platforms:[.macOS]))]),
    .systemLibrary(name: "CSQLite", path: "Tests/CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]),
    .testTarget(name: "PortabilityTests", dependencies:["MeterCLI"], path:"Tests/Portable"),
    .executableTarget(
      name: "MeterCLI", dependencies: ["AgentMeterCore", .target(name:"CSQLite", condition:.when(platforms:[.linux]))], path: "src",
      exclude: [
        "Antigravity.swift", "App.swift", "Brand.swift", "Collector.swift", "Dashboard.swift",
        "DesktopPanel.swift", "ProviderView.swift",
        "Views.swift", "LocalView.swift", "DirectFleet.swift", "PhoneView.swift",
        "Setup.swift",
      ],
      sources: ["Shared.swift", "Query.swift", "Archive.swift", "Impact.swift", "CLI.swift", "MacProbe.swift", "Drive.swift", "LinuxProbe.swift", "Machines.swift", "FleetPeer.swift", "Aggregator.swift", "PhoneFeed.swift", "History.swift", "ReadLogs.swift", "Tokens.swift"])
  ]
)
