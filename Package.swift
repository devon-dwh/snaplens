// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SnapLens",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "SnapLens", targets: ["SnapLens"])
    ],
    targets: [
        .executableTarget(
            name: "SnapLens",
            path: "Sources/SnapLens",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Combine"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("CoreImage"),
                .linkedFramework("Vision"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Security")
            ]
        )
    ]
)
