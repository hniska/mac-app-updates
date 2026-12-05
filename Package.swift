// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "mac-app-updates",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "AppUpdatesCore", targets: ["AppUpdatesCore"]),
    .library(name: "AppUpdates", targets: ["AppUpdates"]),
  ],
  dependencies: [
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0"),
  ],
  targets: [
    // Foundation only. No Sparkle, no AppKit, so a plain executable can test it.
    .target(name: "AppUpdatesCore"),
    .target(
      name: "AppUpdates",
      dependencies: ["AppUpdatesCore", .product(name: "Sparkle", package: "Sparkle")]
    ),
    // Run with `swift run AppUpdatesCoreChecks`. Not an XCTest target.
    .executableTarget(
      name: "AppUpdatesCoreChecks",
      dependencies: ["AppUpdatesCore"],
      path: "Tests/AppUpdatesCoreChecks"
    ),
  ]
)
