// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "CampusNetwork",
    defaultLocalization: "en",
    platforms: [.iOS(.v16), .macOS(.v13), .watchOS(.v9)],
    products: [.library(name: "CampusNetwork", targets: ["CampusNetwork"])],
    targets: [
        .target(name: "CampusNetwork", resources: [.process("Resources")]),
        .testTarget(name: "CampusNetworkTests", dependencies: ["CampusNetwork"])
    ]
)
