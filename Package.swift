// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "EditDay",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "EditDayCore", targets: ["EditDayCore"]),
        .library(name: "EditDayPipeline", targets: ["EditDayPipeline"]),
        .library(name: "EditDayServices", targets: ["EditDayServices"]),
        .executable(name: "eday", targets: ["eday"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        .target(name: "EditDayCore", resources: [.copy("Resources/platforms")]),
        .target(name: "EditDayMedia", dependencies: ["EditDayCore"]),
        .target(name: "EditDaySpeech", dependencies: ["EditDayCore"]),
        .target(name: "EditDayVision", dependencies: ["EditDayCore"]),
        .target(name: "EditDayGraphics", dependencies: ["EditDayCore"],
                resources: [.copy("Resources/styles"), .copy("Resources/motion"), .copy("Resources/blender")]),
        .target(name: "EditDayServices", dependencies: ["EditDayCore"], resources: [.copy("Resources/pricing.json")]),
        .target(
            name: "EditDayPipeline",
            dependencies: ["EditDayCore", "EditDayMedia", "EditDaySpeech", "EditDayVision", "EditDayGraphics", "EditDayServices", "EditDayEval"],
            resources: [.copy("Resources/project-CLAUDE.md")]
        ),
        .target(name: "EditDayEval", dependencies: ["EditDayCore"]),
        .executableTarget(
            name: "eday",
            dependencies: ["EditDayCore", "EditDayPipeline", .product(name: "ArgumentParser", package: "swift-argument-parser")]
        ),
        .testTarget(name: "EditDayCoreTests", dependencies: ["EditDayCore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "EditDayMediaTests", dependencies: ["EditDayCore", "EditDayMedia"], resources: [.copy("Fixtures")]),
        .testTarget(name: "EditDaySpeechTests", dependencies: ["EditDayCore", "EditDaySpeech"]),
        .testTarget(name: "EditDayVisionTests", dependencies: ["EditDayCore", "EditDayVision"], resources: [.copy("Fixtures")]),
        .testTarget(name: "EditDayGraphicsTests", dependencies: ["EditDayCore", "EditDayGraphics"], resources: [.copy("Fixtures")]),
        .testTarget(name: "EditDayServicesTests", dependencies: ["EditDayCore", "EditDayServices"], resources: [.copy("Fixtures")]),
        .testTarget(name: "EditDayPipelineTests",
                    dependencies: ["EditDayCore", "EditDayEval", "EditDayGraphics", "EditDayMedia", "EditDayPipeline", "EditDayServices", "EditDayVision"], resources: [.copy("Fixtures")]),
        .testTarget(name: "EditDayEvalTests", dependencies: ["EditDayCore", "EditDayEval"]),
    ],
    swiftLanguageModes: [.v6]
)
