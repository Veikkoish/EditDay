// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "EditDay",
    platforms: [.macOS(.v26), .iOS(.v26)],  // iOS: EditDayInboxKit only
    products: [
        .library(name: "EditDayCore", targets: ["EditDayCore"]),
        .library(name: "EditDayPipeline", targets: ["EditDayPipeline"]),
        .library(name: "EditDayServices", targets: ["EditDayServices"]),
        .library(name: "EditDayInboxKit", targets: ["EditDayInboxKit"]),
        .executable(name: "eday", targets: ["eday"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        .target(name: "EditDayCore", resources: [.copy("Resources/platforms")]),
        .target(name: "EditDayMedia", dependencies: ["EditDayCore"]),
        .target(name: "EditDaySpeech", dependencies: ["EditDayCore"]),
        // Following things in the picture is arithmetic on every pixel: unoptimised it takes all cores for half a minute and makes
        // other tests miss their times.
        .target(name: "EditDayVision", dependencies: ["EditDayCore"],
                swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),
        .target(name: "EditDayGraphics", dependencies: ["EditDayCore"],
                resources: [.copy("Resources/styles"), .copy("Resources/motion"), .copy("Resources/blender")]),
        .target(name: "EditDayInboxKit"),
        .target(name: "EditDayServices", dependencies: ["EditDayCore", "EditDayInboxKit"], resources: [.copy("Resources/pricing.json")]),
        .target(
            name: "EditDayPipeline",
            dependencies: ["EditDayCore", "EditDayMedia", "EditDaySpeech", "EditDayVision", "EditDayGraphics", "EditDayServices", "EditDayEval",
                           "EditDayInboxKit"],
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
        .testTarget(name: "EditDayInboxKitTests", dependencies: ["EditDayInboxKit"]),
        .testTarget(name: "EditDayServicesTests", dependencies: ["EditDayCore", "EditDayServices"], resources: [.copy("Fixtures")]),
        .testTarget(name: "EditDayPipelineTests",
                    dependencies: ["EditDayCore", "EditDayEval", "EditDayGraphics", "EditDayInboxKit", "EditDayMedia", "EditDayPipeline", "EditDayServices", "EditDayVision"], resources: [.copy("Fixtures")]),
        .testTarget(name: "EditDayEvalTests", dependencies: ["EditDayCore", "EditDayEval"]),
    ],
    swiftLanguageModes: [.v6]
)
