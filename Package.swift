// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ADBBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "ADBBarCore",
            targets: ["ADBBarCore"]
        ),
        .executable(
            name: "ADBBar",
            targets: ["ADBBar"]
        )
    ],
    targets: [
        .target(
            name: "ADBBarCore",
            path: "Sources/ADBBarCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreImage"),
                .linkedFramework("Network"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .executableTarget(
            name: "ADBBar",
            dependencies: ["ADBBarCore"],
            path: "Sources/ADBBar"
        ),
        .testTarget(
            name: "ADBBarTests",
            dependencies: ["ADBBarCore"],
            path: "Tests/ADBBarTests"
        )
    ]
)
