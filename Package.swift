// swift-tools-version: 6.2
import PackageDescription

// The package an app takes by this repository's git URL at a tag (SwiftPM reads a package at
// the repository's root only): sdk/swift/Package.swift's VigilWire and VigilSDK, built from the same
// sources, with VigilSDK its one product. sdk/swift's package also holds the server's VigilWireServer, which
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
  name: "VigilSDK",
  platforms: [.iOS(.v18), .macOS(.v15)],
  products: [.library(name: "VigilSDK", targets: ["VigilSDK"])],
  targets: [
    .target(
      name: "VigilWire", path: "sdk/swift/Sources/VigilWire",
      swiftSettings: strict),
    .target(
      name: "VigilSDK", dependencies: ["VigilWire"], path: "sdk/swift/Sources/VigilSDK",
      swiftSettings: strict),
  ]
)
