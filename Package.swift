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
                .linkedFramework("Carbon"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices")
            ]
        ),
        .testTarget(
            name: "ToogetTests",
            dependencies: ["Tooget"]
        )
    ]
)
