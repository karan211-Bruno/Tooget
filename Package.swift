// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Tooget",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Tooget", targets: ["Tooget"])
    ],
    targets: [
        .executableTarget(
            name: "Tooget",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Network"),
                .linkedFramework("Carbon"),
                .linkedFramework("AVFoundation")
            ]
        ),
        .testTarget(
            name: "ToogetTests",
            dependencies: ["Tooget"]
        )
    ]
)
