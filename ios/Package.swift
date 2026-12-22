// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PlantCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "PlantCore", targets: ["PlantCore"])],
    targets: [
        .target(name: "PlantCore"),
        .testTarget(name: "PlantCoreTests", dependencies: ["PlantCore"])
    ]
)

#if os(macOS)
// Run the real camera preprocessor alongside PlantCore tests without an iPhone or model files.
package.targets.append(.testTarget(
    name: "LiveInputTests", dependencies: ["PlantCore"], path: "App/LiveInput"
))
#endif
