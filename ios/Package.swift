// swift-tools-version: 6.0

import Foundation
import PackageDescription

let includeMacRunner = ProcessInfo.processInfo.environment["ANTIGRAVITY_MAC_RUNNER"] == "1"

var products: [Product] = [
    // An xtool project should contain exactly one library product,
    // representing the main iOS app.
    .library(
        name: "AntigravityMobile",
        targets: ["AntigravityMobile"]
    ),
]

var targets: [Target] = [
    .target(
        name: "AntigravityCore"
    ),
    .target(
        name: "AntigravityMobile",
        dependencies: ["AntigravityCore"]
    ),
    .testTarget(
        name: "AntigravityCoreTests",
        dependencies: ["AntigravityCore"]
    ),
]

if includeMacRunner {
    products.append(
        .executable(
            name: "AntigravityDesktopPreview",
            targets: ["AntigravityDesktopPreview"]
        )
    )
    products.append(
        .executable(
            name: "AntigravityCoreSelfTest",
            targets: ["AntigravityCoreSelfTest"]
        )
    )
    targets.append(
        .executableTarget(
            name: "AntigravityDesktopPreview",
            dependencies: ["AntigravityMobile"]
        )
    )
    targets.append(
        .executableTarget(
            name: "AntigravityCoreSelfTest",
            dependencies: ["AntigravityCore"]
        )
    )
}

let package = Package(
    name: "AntigravityMobile",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: products,
    targets: targets
)
