// swift-tools-version: 6.2
import PackageDescription

// UI targets run on the main actor by default; service targets do not.
let ui: [SwiftSetting] = [.defaultIsolation(MainActor.self)]

// Service modules depend on ShellCore only, never on each other. An app links the ones it needs.
let services: [Target] = [
    .target(name: "ShellStore", dependencies: ["ShellCore", .product(name: "GRDB", package: "GRDB.swift")]),
    .target(name: "ShellSecrets", dependencies: ["ShellCore"]),
    .target(name: "ShellData", dependencies: ["ShellCore", "CDuckDB"]),
    .target(name: "ShellIntegrations", dependencies: ["ShellCore"], resources: [.copy("Resources/Connectors")]),
    .target(name: "ShellAgent", dependencies: ["ShellCore"]),
    .target(name: "ShellAppleIntelligence", dependencies: ["ShellCore"]),
    .target(name: "ShellSpeech", dependencies: ["ShellCore"]),
    .target(name: "ShellMCP", dependencies: ["ShellCore", .product(name: "MCP", package: "swift-sdk")]),
    .target(name: "ShellUpdates", dependencies: ["ShellCore", .product(name: "Sparkle", package: "Sparkle")]),
    .target(name: "ShellLicence", dependencies: ["ShellCore"]),
    .target(name: "ShellTelemetry", dependencies: ["ShellCore"]),
    .target(name: "ShellSystem", dependencies: ["ShellCore"]),
    .target(name: "ShellEngine", dependencies: ["ShellCore"]),
]
let serviceNames = ["ShellStore", "ShellSecrets", "ShellData", "ShellIntegrations", "ShellAgent",
                    "ShellAppleIntelligence", "ShellSpeech", "ShellMCP",
                    "ShellUpdates", "ShellLicence", "ShellTelemetry", "ShellSystem", "ShellEngine"]
let uiNames = ["ShellSidebar", "ShellChatUI", "ShellCharts", "ShellEditor", "ShellWeb", "ShellUI"]

let package = Package(
    name: "mac-app-boilerplate",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: (["ShellCore", "ShellTesting"] + serviceNames + uiNames).map { .library(name: $0, targets: [$0]) } + [
        .executable(name: "Starter", targets: ["Starter"]),
        .executable(name: "starter-mcp", targets: ["StarterMCP"]),
        .executable(name: "Gallery", targets: ["Gallery"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.1"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "1.0.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle.git", from: "2.11.0"),
    ],
    targets: [.target(name: "ShellCore")] + services + [
        // Made by scripts/setup.
        .binaryTarget(name: "CDuckDB", path: "Vendor/CDuckDB.xcframework"),
        // In-memory implementations of every ShellCore protocol, for tests, previews and the gallery.
        .target(name: "ShellTesting", dependencies: ["ShellCore"]),

        .target(name: "ShellSidebar", swiftSettings: ui),
        .target(name: "ShellChatUI", swiftSettings: ui),
        .target(name: "ShellCharts", dependencies: ["ShellCore"], swiftSettings: ui),
        .target(name: "ShellEditor", dependencies: ["ShellCore", "ShellWeb"], resources: [.copy("Resources/editor")], swiftSettings: ui),
        .target(name: "ShellWeb", dependencies: ["ShellCore"], swiftSettings: ui),
        .target(name: "ShellUI",
                dependencies: ["ShellCore", "ShellSidebar", "ShellChatUI", "ShellCharts", "ShellEditor"],
                swiftSettings: ui),

        // What Starter and its MCP helper share: records, tools, sample data. No UI.
        .target(name: "StarterCore", dependencies: ["ShellCore", "ShellStore", "ShellData", "ShellMCP", "ShellIntegrations", .product(name: "GRDB", package: "GRDB.swift")],
                path: "Apps/StarterCore"),
        .executableTarget(name: "StarterMCP", dependencies: ["StarterCore"], path: "Apps/StarterMCP"),
        .executableTarget(name: "Starter",
                          dependencies: ["StarterCore", "ShellUI", "ShellCharts", "ShellEditor"].map { .byName(name: $0) }
                              + serviceNames.map { .byName(name: $0) },
                          path: "Apps/Starter", swiftSettings: ui),
        .testTarget(name: "StarterTests", dependencies: ["Starter", "StarterCore", "ShellCore", "ShellEditor", "ShellIntegrations", "ShellTesting", "ShellUI"].map { .byName(name: $0) },
                    path: "Tests/StarterTests", swiftSettings: ui),
        .executableTarget(name: "Gallery", dependencies: ["ShellUI", "ShellTesting", "ShellWeb", "ShellSystem"],
                          path: "Apps/Gallery", swiftSettings: ui),
    ] + (["ShellCore", "ShellCharts", "ShellEditor", "ShellWeb", "ShellUI", "StarterCore"] + serviceNames).map {
        .testTarget(name: "\($0)Tests", dependencies: Set([$0, "ShellCore", "ShellTesting"]).sorted().map { .byName(name: $0) }, path: "Tests/\($0)Tests",
                    exclude: ["ShellUI": ["Snapshots/References"], "ShellIntegrations": ["Runner/Examples", "Runner/Recorded"]][$0] ?? [])
    }
)
