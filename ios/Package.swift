// swift-tools-version: 6.0

import Foundation
import PackageDescription

let includeMacRunner =
    ProcessInfo.processInfo.environment["SILMU_MAC_RUNNER"] == "1" ||
    ProcessInfo.processInfo.environment["ANTIGRAVITY_MAC_RUNNER"] == "1"

var products: [Product] = [
    // An xtool project should contain exactly one library product,
    // representing the main iOS app.
    .library(
        name: "Silmu",
        targets: ["SilmuMobile"]
    ),
]

var targets: [Target] = [
    .target(
        name: "SilmuCore"
    ),
    .target(
        name: "SilmuMobile",
        dependencies: ["SilmuCore"]
    ),
    .testTarget(
        name: "SilmuCoreTests",
        dependencies: ["SilmuCore"]
    ),
]

if includeMacRunner {
    products.append(
        .executable(
            name: "SilmuDesktopPreview",
            targets: ["SilmuDesktopPreview"]
        )
    )
    products.append(
        .executable(
            name: "SilmuCoreSelfTest",
            targets: ["SilmuCoreSelfTest"]
        )
    )
    targets.append(
        .executableTarget(
            name: "SilmuDesktopPreview",
            dependencies: ["SilmuMobile"]
        )
    )
    targets.append(
        .executableTarget(
            name: "SilmuCoreSelfTest",
            dependencies: ["SilmuCore"]
        )
    )
}

let package = Package(
    name: "Silmu",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: products,
    targets: targets
)
