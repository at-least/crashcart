// swift-tools-version: 6.2
// What make runs: `gate`, every step of `make test`, `make format` and the release binary's check; RunGateChecks, the
// checks no compiler or formatter holds: those of server/SPEC.md section 7 over the server's sources and its manifest,
// and the repository's (section 8) over the files git lists; and GenerateAPI, which writes the SDKs' API from
// sdk/swift/Schema/v1 with OneRPC. `gate` links neither library, so make builds it in seconds. Its own package, so
// neither the server's build nor its test binary links swift-syntax or OneRPC.
import PackageDescription

let strict: [SwiftSetting] = [
  .treatAllWarnings(as: .error),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableUpcomingFeature("InternalImportsByDefault"),
  .strictMemorySafety(),
]

let oneGate: Target.Dependency = .product(name: "OneGate", package: "OneGate")

let package = Package(
  name: "crashcart-gate",
  // OneGate starts a program in a folder with posix_spawn_file_actions_addchdir, which macOS 26 has
  platforms: [.macOS(.v26)],
  dependencies: [
    // the release that parses the Swift of the toolchain the gate runs (6.4)
    .package(url: "https://github.com/swiftlang/swift-syntax.git", exact: "604.0.0"),
    // writes both sides of the SDKs' API from one schema
    .package(url: "https://github.com/at-least/OneRPC.git", exact: "0.14.0"),
    // what a gate is made of: its parts and steps, the programs they start by posix_spawn, the shared detekt check
    .package(url: "https://github.com/at-least/OneGate.git", exact: "0.10.0"),
  ],
  targets: [
    // what is read of the release binary and its journal, from what the tools and the server print
    .target(name: "ReleaseCheck", dependencies: [oneGate], swiftSettings: strict),
    .executableTarget(
      name: "gate", dependencies: [oneGate, "ReleaseCheck"], swiftSettings: strict),
    .testTarget(
      name: "ReleaseCheckTests", dependencies: [oneGate, "ReleaseCheck"], swiftSettings: strict),
    .target(
      name: "GateChecks",
      dependencies: [
        .product(name: "SwiftSyntax", package: "swift-syntax"),
        .product(name: "SwiftParser", package: "swift-syntax"),
      ],
      swiftSettings: strict),
    .executableTarget(
      name: "RunGateChecks", dependencies: ["GateChecks", oneGate], swiftSettings: strict),
    .testTarget(name: "GateChecksTests", dependencies: ["GateChecks"], swiftSettings: strict),
    .executableTarget(
      name: "GenerateAPI", dependencies: [.product(name: "OneRPC", package: "OneRPC")],
      swiftSettings: strict),
    .testTarget(name: "GenerateAPITests", dependencies: ["GenerateAPI"], swiftSettings: strict),
  ]
)
