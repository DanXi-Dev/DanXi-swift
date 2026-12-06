// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "UISAuthentication",
    platforms: [.iOS(.v16), .macOS(.v14), .watchOS(.v9)],
    products: [.library(name: "UISAuthentication", targets: ["UISAuthentication"]),
               .library(name: "UISAuthenticationUI", targets: ["UISAuthenticationUI"])],
    targets: [.target(name: "UISAuthentication"),
              .target(name: "UISAuthenticationUI", dependencies: ["UISAuthentication"]),
              .testTarget(name: "UISAuthenticationTests", dependencies: ["UISAuthentication", "UISAuthenticationUI"])]
)
