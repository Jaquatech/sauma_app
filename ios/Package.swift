// swift-tools-version: 6.0

import Foundation
import PackageDescription

let includeMacRunner =
    ProcessInfo.processInfo.environment["SAUMA_MAC_RUNNER"] == "1" ||
    ProcessInfo.processInfo.environment["ANTIGRAVITY_MAC_RUNNER"] == "1"

var products: [Product] = [
    // An xtool project should contain exactly one library product,
    // representing the main iOS app.
    .library(
        name: "Sauma",
        targets: ["SaumaMobile"]
    ),
]

var targets: [Target] = [
    .target(
        name: "SaumaCore"
    ),
    .target(
        name: "SaumaMobile",
        dependencies: ["SaumaCore"]
    ),
    .testTarget(
        name: "SaumaCoreTests",
        dependencies: ["SaumaCore"]
    ),
]

if includeMacRunner {
    products.append(
        .executable(
            name: "SaumaDesktopPreview",
            targets: ["SaumaDesktopPreview"]
        )
    )
    products.append(
        .executable(
            name: "SaumaCoreSelfTest",
            targets: ["SaumaCoreSelfTest"]
        )
    )
    targets.append(
        .executableTarget(
            name: "SaumaDesktopPreview",
            dependencies: ["SaumaMobile"]
        )
    )
    targets.append(
        .executableTarget(
            name: "SaumaCoreSelfTest",
            dependencies: ["SaumaCore"]
        )
    )
}

let package = Package(
    name: "Sauma",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: products,
    targets: targets
)
