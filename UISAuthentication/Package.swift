// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "UISAuthentication",
    platforms: [.iOS(.v16), .macOS(.v14), .watchOS(.v9)],
    products: [.library(name: "UISAuthentication", targets: ["UISAuthentication"]),
               .library(name: "UISAuthenticationUI", targets: ["UISAuthenticationUI"])],
    dependencies: [.package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.6.0")],
    targets: [.target(name: "UISAuthentication", dependencies: ["SwiftSoup"]),
              .target(name: "UISAuthenticationUI", dependencies: ["UISAuthentication"]),
              .testTarget(name: "UISAuthenticationTests", dependencies: ["UISAuthentication", "UISAuthenticationUI"])]
)
