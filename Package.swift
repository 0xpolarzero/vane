// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Vane",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Vane", targets: ["VaneApp"]),
        .library(name: "VaneCore", targets: ["VaneCore"]),
        .library(name: "VaneUI", targets: ["VaneUI"]),
        .library(name: "VaneRuntime", targets: ["VaneRuntime"]),
    ],
    targets: [
        .target(
            name: "CVaneTelemetry",
            path: "Sources/CVaneTelemetry",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "VaneCore",
            dependencies: ["CVaneTelemetry"],
            path: "Sources/VaneCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("SystemConfiguration")
            ]
        ),
        .target(
            name: "VaneUI",
            dependencies: ["VaneCore"],
            path: "Sources/VaneUI",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("QuartzCore")
            ]
        ),
        .target(
            name: "VaneRuntime",
            dependencies: ["VaneCore", "VaneUI"],
            path: "Sources/VaneRuntime",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .executableTarget(
            name: "VaneApp",
            dependencies: ["VaneRuntime"],
            path: "Sources/VaneApp"
        ),
        .testTarget(
            name: "VaneCoreTests",
            dependencies: ["VaneCore"],
            path: "Tests/VaneCoreTests"
        ),
        .testTarget(
            name: "VaneRuntimeTests",
            dependencies: ["VaneRuntime", "VaneCore"],
            path: "Tests/VaneRuntimeTests"
        ),
    ]
)
