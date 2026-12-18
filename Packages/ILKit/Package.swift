// swift-tools-version: 6.0
import PackageDescription

let featureDeps: [Target.Dependency] = ["ILCore", "ILDesign"]

let package = Package(
    name: "ILKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ILAPI", targets: ["ILAPI"]),
        .library(name: "ILCore", targets: ["ILCore"]),
        .library(name: "ILMock", targets: ["ILMock"]),
        .library(name: "ILDesign", targets: ["ILDesign"]),
        .library(name: "ILAppShell", targets: ["ILAppShell"]),
        .library(name: "ILGrid", targets: ["ILGrid"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-openapi-generator", from: "1.6.0"),
        .package(url: "https://github.com/apple/swift-openapi-runtime", from: "1.7.0"),
        .package(url: "https://github.com/apple/swift-openapi-urlsession", from: "1.0.2"),
        .package(url: "https://github.com/apple/swift-http-types", from: "1.0.0"),
    ],
    targets: [
        // Generated from the vendored InterlinedList contract (scripts/update-contract.sh).
        .target(
            name: "ILAPI",
            dependencies: [.product(name: "OpenAPIRuntime", package: "swift-openapi-runtime")],
            plugins: [.plugin(name: "OpenAPIGenerator", package: "swift-openapi-generator")]
        ),
        .target(
            name: "ILCore",
            dependencies: [
                "ILAPI",
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
            ]
        ),
        .target(name: "ILMock", dependencies: ["ILCore", "ILAPI", .product(name: "HTTPTypes", package: "swift-http-types")]),
        .target(name: "ILDesign", dependencies: ["ILCore"]),
        .target(name: "ILAuthFeature", dependencies: featureDeps),
        .target(name: "ILMessagesFeature", dependencies: featureDeps),
        .target(name: "ILPeopleFeature", dependencies: featureDeps),
        .target(name: "ILNotificationsFeature", dependencies: featureDeps),
        .target(name: "ILSettingsFeature", dependencies: featureDeps),
        .target(name: "ILDirectMessagesFeature", dependencies: featureDeps),
        .target(name: "ILDocumentsFeature", dependencies: featureDeps),
        .target(name: "ILListsFeature", dependencies: featureDeps),
        // Spike S-2: virtualised NSTableView data grid with server-side paging (docs/spikes/S-2-data-grid.md).
        .target(name: "ILGrid", dependencies: ["ILCore", "ILDesign"]),
        // Measurement harness for S-2; opens a window, scrolls, prints JSON. Not part of the app.
        .executableTarget(name: "ILGridBench", dependencies: ["ILGrid", "ILCore"]),
        .target(
            name: "ILAppShell",
            dependencies: [
                "ILCore", "ILDesign", "ILMock",
                "ILAuthFeature", "ILMessagesFeature", "ILPeopleFeature",
                "ILNotificationsFeature", "ILSettingsFeature",
                "ILDirectMessagesFeature", "ILDocumentsFeature", "ILListsFeature",
            ]
        ),
        .testTarget(name: "ILCoreTests", dependencies: ["ILCore", "ILMock"]),
        .testTarget(name: "ILGridTests", dependencies: ["ILGrid", "ILCore"]),
    ]
)
