// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Cabinet",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Cabinet", targets: ["Cabinet"]),
    ],
    targets: [
        // UI-free logic: directory loading, sorting, naming, the copy/move engine.
        .target(
            name: "CabinetCore",
            path: "Sources/CabinetCore"
        ),
        // The AppKit application.
        .executableTarget(
            name: "Cabinet",
            dependencies: ["CabinetCore"],
            path: "Sources/Cabinet",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Quartz"),
            ]
        ),
        .testTarget(
            name: "CabinetCoreTests",
            dependencies: ["CabinetCore"],
            path: "Tests/CabinetCoreTests"
        ),
    ]
)
