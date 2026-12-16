// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Hourhand",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(name: "HourhandCore", targets: ["HourhandCore"]),
        .executable(name: "Hourhand", targets: ["HourhandApp"]),
        .executable(name: "hourhand-cli", targets: ["HourhandCLI"])
    ],
    targets: [
        .target(
            name: "HourhandCore",
            dependencies: [],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "HourhandApp",
            dependencies: ["HourhandCore"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "HourhandCLI",
            dependencies: ["HourhandCore"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "HourhandCoreTests",
            dependencies: ["HourhandCore"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        )
    ]
)
