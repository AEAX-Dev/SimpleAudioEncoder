// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SimpleAudioEncoder",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        // SwiftUI GUIとメインロジックを扱うSwiftターゲット
        .executableTarget(
            name: "SimpleAudioEncoder",
            dependencies: [],
            path: "Sources/SimpleAudioEncoder"
        ),
        .testTarget(
            name: "SimpleAudioEncoderTests",
            dependencies: ["SimpleAudioEncoder"],
            path: "Tests/SimpleAudioEncoderTests",
            resources: [.copy("Fixtures")]
        )
    ]
)
