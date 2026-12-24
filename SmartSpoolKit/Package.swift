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
            dependencies: ["SmartSpoolKit"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
