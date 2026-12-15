// swift-tools-version: 6.2
import PackageDescription

// the settings the root Package.swift builds the same sources with, so they compile alike in both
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
  // macOS is for `swift test`; apps are iOS
  platforms: [.iOS(.v18), .macOS(.v15)],
  products: [
    .library(name: "CrashcartSDK", targets: ["CrashcartSDK"]),
    // the batch's types, which the server takes by path (server/Package.swift)
    .library(name: "CrashcartWire", targets: ["CrashcartWire"]),
    // the server's side of the API, OneRPC's handler protocols and oneRPCAnswer: the server's HTTP target alone takes it,
    // and the root Package.swift an app takes leaves it out
    .library(name: "CrashcartWireServer", targets: ["CrashcartWireServer"]),
  ],
  // no dependencies, as the root Package.swift an app takes has none: its two targets are built from the same sources
  targets: [
    .target(name: "CrashcartWire", swiftSettings: strict),
    .target(name: "CrashcartSDK", dependencies: ["CrashcartWire"], swiftSettings: strict),
    .target(name: "CrashcartWireServer", dependencies: ["CrashcartWire"], swiftSettings: strict),
    .testTarget(
      name: "CrashcartSDKTests", dependencies: ["CrashcartSDK", "CrashcartWire"],
      swiftSettings: strict),
  ]
)
