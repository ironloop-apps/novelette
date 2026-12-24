// swift-tools-version:5.9
// Linux/desktop test harness only: builds the app's Foundation-only files as a module named
// `Novelette` so NoveletteTests/Portable runs with `swift test` in seconds. The iOS app is
// built by XcodeGen + Xcode (project.yml) and does not use this package.
import PackageDescription

let package = Package(
    name: "Novelette",
    targets: [
        .target(
            name: "Novelette",
            path: "Novelette",
            sources: [
                "Core",
                "API/Models.swift",
                "API/APIClient.swift",
                "API/LiveUpdates.swift",
                "Support/OfflineStore.swift",
                "Support/DiagnosticLog.swift",
            ]
        ),
        .testTarget(name: "NoveletteTests", dependencies: ["Novelette"], path: "NoveletteTests/Portable"),
    ]
)
