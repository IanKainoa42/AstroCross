// swift-tools-version: 6.0
// The simulation on its own, so `swift test` can fly it on the Mac in seconds
// instead of booting a simulator. The app is built from project.yml.
import PackageDescription

let package = Package(
    name: "WARBLECore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "WARBLECore", targets: ["WARBLECore"])],
    targets: [
        .target(
            name: "WARBLECore",
            path: "WARBLECore",
            exclude: ["Tests"],
            resources: [.copy("Tracks"), .copy("Ships.json")]
        ),
        .testTarget(name: "WARBLECoreTests", dependencies: ["WARBLECore"], path: "WARBLECoreTests"),
    ]
)
