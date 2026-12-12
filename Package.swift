// swift-tools-version: 6.0
import PackageDescription
import Foundation

let rustLibraryDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent(".build/oryn-rust", isDirectory: true)
    .path

let package = Package(
    name: "Oryn",
    defaultLocalization: "en",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "OrynDomain", targets: ["OrynDomain"]),
        .library(name: "OrynPersistence", targets: ["OrynPersistence"]),
        .library(name: "OrynPlatform", targets: ["OrynPlatform"]),
        .library(name: "OrynAppUI", targets: ["OrynAppUI"]),
        .executable(name: "OrynApp", targets: ["OrynApp"]),
        .executable(name: "OrynLiveVerify", targets: ["OrynLiveVerify"])
    ],
    targets: [
        .systemLibrary(name: "COrynRecordingCore", path: "Core/include"),
        .target(
            name: "OrynDomain",
            path: "Sources/OrynDomain"
        ),
        .target(
            name: "OrynPersistence",
            dependencies: ["OrynDomain"],
            path: "Sources/OrynPersistence",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "OrynPlatform",
            dependencies: ["OrynDomain", "OrynPersistence", "COrynRecordingCore"],
            path: "Sources/OrynPlatform",
            linkerSettings: [
                .unsafeFlags(["-L", rustLibraryDirectory]),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreImage"),
                .linkedFramework("Metal"),
                .linkedFramework("CryptoKit"),
                .linkedFramework("Security"),
                .linkedFramework("Speech"),
                .linkedFramework("FoundationModels"),
                .linkedFramework("AppKit"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("Carbon"),
                .linkedFramework("Network")
            ]
        ),
        .target(
            name: "OrynAppUI",
            dependencies: ["OrynDomain", "OrynPersistence", "OrynPlatform"],
            path: "Sources/OrynAppUI"
        ),
        .executableTarget(
            name: "OrynApp",
            dependencies: ["OrynDomain", "OrynPersistence", "OrynPlatform", "OrynAppUI"],
            path: "App/Sources"
        ),
        .executableTarget(
            name: "OrynLiveVerify",
            dependencies: ["OrynDomain", "OrynPlatform"],
            path: "Scripts/LiveDriveVerify"
        ),
        .testTarget(
            name: "OrynDomainTests",
            dependencies: ["OrynDomain"],
            path: "Tests/OrynDomainTests"
        ),
        .testTarget(
            name: "OrynIntegrationTests",
            dependencies: ["OrynDomain", "OrynPersistence", "OrynPlatform"],
            path: "Tests/OrynIntegrationTests"
        )
    ]
)
