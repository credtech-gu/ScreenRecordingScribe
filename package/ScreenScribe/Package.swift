// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ScreenScribe",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "ScreenRecordingScribe", targets: ["ScreenScribe"]),
        .executable(name: "ScreenScribeChecks", targets: ["ScreenScribeChecks"])
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", from: "1.2.0")
    ],
    targets: [
        .target(
            name: "ScreenScribeCore",
            path: "Sources/Core"
        ),
        .target(
            name: "ScreenScribePipeline",
            dependencies: [
                "ScreenScribeCore",
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
                .product(name: "SpeakerKit", package: "argmax-oss-swift")
            ],
            path: "Sources/Pipeline"
        ),
        .executableTarget(
            name: "ScreenScribe",
            dependencies: ["ScreenScribeCore", "ScreenScribePipeline"],
            path: "Sources/ScreenScribe"
        ),
        .executableTarget(
            name: "ScreenScribeChecks",
            dependencies: ["ScreenScribeCore"],
            path: "Sources/ScreenScribeChecks"
        ),
        .executableTarget(
            name: "ScreenScribeE2E",
            dependencies: ["ScreenScribeCore", "ScreenScribePipeline"],
            path: "Sources/ScreenScribeE2E"
        ),
        .executableTarget(
            name: "ScreenScribeBatchE2E",
            dependencies: ["ScreenScribeCore", "ScreenScribePipeline"],
            path: "Sources/ScreenScribeBatchE2E"
        )
    ]
)
