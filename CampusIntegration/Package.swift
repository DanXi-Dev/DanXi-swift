// swift-tools-version: 5.10
import PackageDescription
let package = Package(
    name: "CampusIntegration", platforms: [.iOS(.v16)],
    products: [.library(name: "CampusIntegration", targets: ["CampusIntegration"])],
    dependencies: [.package(path: "../ATrust"), .package(path: "../CampusNetwork"),
        .package(path: "../UISAuthentication"), .package(name: "FudanKit", path: "../Fudan Kit"),
        .package(path: "../FudanUI"), .package(path: "../Utils")],
    targets: [.target(name: "CampusIntegration", dependencies: ["ATrust", "CampusNetwork", "UISAuthentication",
        .product(name: "UISAuthenticationUI", package: "UISAuthentication"), "FudanKit", "FudanUI", "Utils"])]
)
