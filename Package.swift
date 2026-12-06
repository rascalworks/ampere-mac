// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AmpereNative",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .library(name: "AmpereAudio", targets: ["AmpereAudio"]),
        .executable(name: "AmperePlayerApp", targets: ["AmperePlayerApp"])
    ],
    targets: [
        .target(
            name: "AmpereAudio",
            path: "Sources/AmpereAudio"
        ),
        .executableTarget(
            name: "AmperePlayerApp",
            dependencies: ["AmpereAudio"],
            path: "Sources/AmperePlayerApp",
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "AmpereAudioTests",
            dependencies: ["AmpereAudio"],
            path: "Tests/AmpereAudioTests"
        )
    ]
)
