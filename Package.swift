// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "NanoDisplay",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "NanoDisplay", targets: ["NanoDisplay"])
    ],
    targets: [
        .executableTarget(
            name: "NanoDisplay",
            path: "Sources/NanoDisplay",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "NanoDisplayTests",
            dependencies: ["NanoDisplay"],
            path: "Tests/NanoDisplayTests"
        )
    ]
)
