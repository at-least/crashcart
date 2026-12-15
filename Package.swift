// swift-tools-version: 6.2
import PackageDescription

// The package an app takes by this repository's git URL at a tag (SwiftPM reads a package at
// the repository's root only): sdk/swift/Package.swift's CrashcartWire and CrashcartSDK, built from the same
// sources, with CrashcartSDK its one product. sdk/swift's package also holds the server's CrashcartWireServer, which
// no app needs, and the tests (`swift test` there).

// the settings sdk/swift/Package.swift builds the SDK with, OneGate's standard, so the same sources compile alike
// here; SwiftPM ignores a remote package's warning settings, so an app's build of the SDK does not fail on a warning
let strict: [SwiftSetting] = [
  .treatAllWarnings(as: .error),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableUpcomingFeature("InternalImportsByDefault"),
  .strictMemorySafety(),
  .treatWarning("ExplicitSendable", as: .error),
]

let package = Package(
  name: "CrashcartSDK",
  platforms: [.iOS(.v18), .macOS(.v15)],
  products: [.library(name: "CrashcartSDK", targets: ["CrashcartSDK"])],
  targets: [
    .target(
      name: "CrashcartWire", path: "sdk/swift/Sources/CrashcartWire",
      swiftSettings: strict),
    .target(
      name: "CrashcartSDK", dependencies: ["CrashcartWire"], path: "sdk/swift/Sources/CrashcartSDK",
      swiftSettings: strict),
  ]
)
