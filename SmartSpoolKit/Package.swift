// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SmartSpoolKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "SmartSpoolKit", targets: ["SmartSpoolKit"]),
    ],
    targets: [
        .target(name: "SmartSpoolKit"),
        .executableTarget(name: "SmartSpoolHook", dependencies: ["SmartSpoolKit"]),
        .testTarget(
            name: "SmartSpoolKitTests",
            dependencies: ["SmartSpoolKit", "SmartSpoolCrashHarness"],
            resources: [.copy("Fixtures")]
        ),
        // Test-only: a process the crash tests can kill mid-write. Not part of any product.
        .executableTarget(name: "SmartSpoolCrashHarness", dependencies: ["SmartSpoolKit"], path: "Tests/CrashHarness"),
    ],
    swiftLanguageModes: [.v6]
)
