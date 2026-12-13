// swift-tools-version: 6.2
import PackageDescription

// The package an app takes by this repository's git URL at a tag (SwiftPM reads a package at
// the repository's root only): the targets of sdk/swift/Package.swift, built from the same
// sources, with CrashcartSDK its one product. sdk/swift's package holds the tests (`swift test` there).

// the language features sdk/swift/Package.swift builds the SDK with, so the same sources compile alike here; the
// app's own settings decide its warnings
let languageFeatures: [SwiftSetting] = [
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableUpcomingFeature("InternalImportsByDefault"),
]

let package = Package(
  name: "CrashcartSDK",
  platforms: [.iOS(.v17), .macOS(.v14)],
  products: [.library(name: "CrashcartSDK", targets: ["CrashcartSDK"])],
  targets: [
    .target(
      name: "CrashcartWire", path: "sdk/swift/Sources/CrashcartWire",
      swiftSettings: languageFeatures),
    .target(
      name: "CrashcartSDK", dependencies: ["CrashcartWire"], path: "sdk/swift/Sources/CrashcartSDK",
      swiftSettings: languageFeatures),
  ]
)
