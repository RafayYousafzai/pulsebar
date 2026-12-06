// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PulseBar",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "PulseBarCore", targets: ["PulseBarCore"]),
        .executable(name: "PulseBar", targets: ["PulseBar"])
    ],
    targets: [
        .target(
            name: "PulseBarCore",
            path: "Sources/PulseBarCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "PulseBar",
            dependencies: ["PulseBarCore"],
            path: "Sources/PulseBar"
        ),
        .testTarget(
            name: "PulseBarTests",
            dependencies: ["PulseBarCore"],
            path: "Tests/PulseBarTests"
        )
    ]
)
