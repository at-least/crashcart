// swift-tools-version: 6.2
import PackageDescription

// the gate refuses a warning as it does an error; the root Package.swift an app takes leaves its warnings to the app
// and takes the language features alone, so the same sources compile alike in both
let languageFeatures: [SwiftSetting] = [
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableUpcomingFeature("InternalImportsByDefault"),
]
let strict: [SwiftSetting] =
  [.treatAllWarnings(as: .error), .strictMemorySafety()] + languageFeatures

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
    .target(name: "CrashcartWire", swiftSettings: strict),
    .target(name: "CrashcartSDK", dependencies: ["CrashcartWire"], swiftSettings: strict),
    .testTarget(
      name: "CrashcartSDKTests", dependencies: ["CrashcartSDK", "CrashcartWire"],
      swiftSettings: strict),
  ]
)
