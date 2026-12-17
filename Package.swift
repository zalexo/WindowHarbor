// swift-tools-version: 6.0
import PackageDescription
import Foundation

// Opt-in local Debug build. Repository scripts explicitly clear this for ordinary
// release builds/tests and disable manifest caching when selecting the build graph.
let sparkleDebug = ProcessInfo.processInfo.environment["WINDOWHARBOR_SPARKLE_DEBUG"] == "1"
let appDependencies: [Target.Dependency] = sparkleDebug
    ? ["HarborCore", .product(name: "Sparkle", package: "Sparkle")]
    : ["HarborCore"]
let appLinkerSettings: [LinkerSetting] = sparkleDebug
    ? [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
    : []

let package = Package(
    name: "WindowHarbor",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "WindowHarbor", targets: ["WindowHarbor"]),
        .executable(name: "SparklePackagingProbe", targets: ["SparklePackagingProbe"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.10.1")
    ],
    targets: [
        .target(name: "HarborCore"),
        .executableTarget(name: "WindowHarbor", dependencies: appDependencies,
                          swiftSettings: sparkleDebug ? [.define("WINDOWHARBOR_SPARKLE_DEBUG", .when(configuration: .debug))] : [],
                          linkerSettings: appLinkerSettings),
        // Isolated loading/packaging proof; not the application's updater.
        .executableTarget(name: "SparklePackagingProbe", dependencies: [
            .product(name: "Sparkle", package: "Sparkle")
        ], path: "Tools/SparklePackagingProbe", linkerSettings: [
            .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
        ]),
        .testTarget(name: "HarborCoreTests", dependencies: ["HarborCore"]),
        .testTarget(name: "WindowHarborTests", dependencies: ["WindowHarbor", "HarborCore"])
    ],
    swiftLanguageModes: [.v5]
)
