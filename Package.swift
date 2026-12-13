// swift-tools-version: 6.0
import PackageDescription

// The package an app takes by this repository's git URL at a tag (SwiftPM reads a package at
// the repository's root only): the targets of sdk/swift/Package.swift, built from the same
// sources, with CrashcartSDK its one product. sdk/swift's package holds the tests (`swift test` there).
let package = Package(
  name: "CrashcartSDK",
  platforms: [.iOS(.v17), .macOS(.v14)],
  products: [.library(name: "CrashcartSDK", targets: ["CrashcartSDK"])],
  targets: [
    .target(name: "CrashcartWire", path: "sdk/swift/Sources/CrashcartWire"),
    .target(
      name: "CrashcartSDK", dependencies: ["CrashcartWire"], path: "sdk/swift/Sources/CrashcartSDK"),
  ]
)
