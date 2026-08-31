// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CapabilityContract",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "CapabilityContract", targets: ["CapabilityContract"]),
        .library(name: "CapabilityContractUI", targets: ["CapabilityContractUI"])
    ],
    targets: [
        .target(name: "CapabilityContract"),
        .target(name: "CapabilityContractUI", dependencies: ["CapabilityContract"]),
        .testTarget(name: "CapabilityContractTests", dependencies: ["CapabilityContract"])
    ]
)
