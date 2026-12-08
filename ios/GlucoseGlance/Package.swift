// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "GlucoseGlance",
    platforms: [.iOS(.v15), .watchOS(.v9), .macOS(.v13)],
    products: [.library(name: "GlucoseGlance", targets: ["GlucoseGlance"])],
    targets: [.target(name: "GlucoseGlance"), .testTarget(name: "GlucoseGlanceTests", dependencies: ["GlucoseGlance"])]
)
