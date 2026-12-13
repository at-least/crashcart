// swift-tools-version: 6.2
import PackageDescription

// the gate refuses a warning as it does an error; the root Package.swift an app takes leaves its warnings to the app
let warningsAreErrors: [SwiftSetting] = [.treatAllWarnings(as: .error)]

let package = Package(
  name: "CrashcartSDK",
  // macOS is for `swift test`; apps are iOS
  platforms: [.iOS(.v17), .macOS(.v14)],
  products: [
    .library(name: "CrashcartSDK", targets: ["CrashcartSDK"]),
    // the batch's types, which the server takes by path (server/Package.swift)
    .library(name: "CrashcartWire", targets: ["CrashcartWire"]),
  ],
  // no dependencies, as the root Package.swift an app takes has none: these are the same sources
  targets: [
    .target(name: "CrashcartWire", swiftSettings: warningsAreErrors),
    .target(
      name: "CrashcartSDK", dependencies: ["CrashcartWire"], swiftSettings: warningsAreErrors),
    .testTarget(
      name: "CrashcartSDKTests", dependencies: ["CrashcartSDK", "CrashcartWire"],
      swiftSettings: warningsAreErrors),
  ]
)
