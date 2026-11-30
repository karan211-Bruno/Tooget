// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MacRemote",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MacRemote", targets: ["MacRemote"])
    ],
    targets: [
        .executableTarget(
            name: "MacRemote",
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
            name: "MacRemoteTests",
            dependencies: ["MacRemote"]
        )
    ]
)
