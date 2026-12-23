// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "AgentMeter",
  platforms: [.macOS(.v14)],
  products: [.executable(name: "agentmeter", targets: ["MeterCLI"])],
  targets: [
    .executableTarget(
      name: "MeterCLI", path: "src",
      exclude: [
        "Antigravity.swift", "App.swift", "Brand.swift", "Collector.swift", "Dashboard.swift",
        "Drive.swift", "History.swift", "ReadLogs.swift", "Setup.swift",
      ],
      sources: ["Shared.swift", "Query.swift", "CLI.swift"])
  ]
)
