// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ATrust",
    platforms: [.iOS(.v16), .macOS(.v14)],
    products: [.library(name: "ATrust", targets: ["ATrust"])],
    targets: [.target(name: "ATrust"),
              .testTarget(name: "ATrustTests", dependencies: ["ATrust"])]
)
