// swift-tools-version: 6.2
// The crashcart server, built from server/SPEC.md. Its own package: the root Package.swift is the SDK an app takes by
// git URL.
import PackageDescription

let strict: [SwiftSetting] = [
  .treatAllWarnings(as: .error),
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("MemberImportVisibility"),
  .enableUpcomingFeature("InternalImportsByDefault"),
  .strictMemorySafety(),
]

// The demanglers are built optimized in every configuration, so their depth bounds hold on the stack of the
// cooperative pool in the tests as in the server: SwiftDemangle's deepest accepted names take 16 to 32 MiB unoptimized
// and 384 KiB optimized; CxxDemangle's deepest accepted names fit in 384 KiB, optimized.
let optimized: [SwiftSetting] = [.unsafeFlags(["-O"])]

let package = Package(
  name: "crashcart-server",
  platforms: [.macOS(.v26)],
  dependencies: [
    // zstd's own package, built from its C source on every platform, so no system libzstd is needed
    .package(url: "https://github.com/facebook/zstd.git", exact: "1.5.7"),
    // CrashcartWire, the batch's types, compiled by the Swift SDK and the server alike, and CrashcartWireServer, the
    // API's handler side, which HTTP alone takes
    .package(path: "../sdk/swift"),
    // the owner's SQLite package, which carries SQLite itself; only Store and its tests import it
    .package(url: "https://github.com/at-least/OneDB.git", exact: "0.14.0"),
    // Swift has no official HTTP server library; Hummingbird 2 on SwiftNIO, and only the HTTP target imports it
    .package(url: "https://github.com/hummingbird-project/hummingbird.git", exact: "2.29.0"),
    // the base of Hummingbird and AsyncHTTPClient, named for its types HTTP reads (a body past its limit, the bound
    // port) and Outbound does (an answer's headers, status and bytes)
    .package(url: "https://github.com/apple/swift-nio.git", exact: "2.106.0"),
    // the types of Hummingbird's requests and answers, whose members HTTP reads
    .package(url: "https://github.com/apple/swift-http-types.git", exact: "1.8.0"),
    .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2"),
    // the Swift Server Workgroup's client, the same on Linux and macOS; only the Outbound target imports it
    .package(url: "https://github.com/swift-server/async-http-client.git", exact: "1.37.1"),
    // SHA-256 of a token and of a diagnostic: Apple's package, already built for AsyncHTTPClient
    .package(url: "https://github.com/apple/swift-crypto.git", exact: "5.2.0"),
    // the tombstone's types, generated from Android's tombstone.proto by scripts/tombstone-proto.sh
    .package(url: "https://github.com/apple/swift-protobuf.git", exact: "1.43.0"),
    // the language's own logging API, through which Hummingbird and NIO log; Journal writes its records as JSON lines
    .package(url: "https://github.com/apple/swift-log.git", exact: "1.18.0"),
  ],
  targets: [
    .systemLibrary(
      name: "CZlib", providers: [.apt(["zlib1g-dev"])]),
    // what the binary says it was built from: a C macro carries a string from the build's environment, which no
    // Swift setting does, so a release is stamped without a tracked file edited
    .target(
      name: "CVersion",
      cSettings: [
        .define(
          "CRASHCART_VERSION", to: "\"\(Context.environment["CRASHCART_VERSION"] ?? "dev")\"")
      ]),
    .target(name: "Domain", swiftSettings: strict),
    .testTarget(
      name: "DomainTests",
      dependencies: ["Domain", .product(name: "CrashcartWire", package: "swift")],
      swiftSettings: strict),
    .target(
      name: "Store",
      dependencies: [
        "Domain", .product(name: "CrashcartWire", package: "swift"),
        .product(name: "OneDB", package: "OneDB"),
      ],
      swiftSettings: strict),
    .testTarget(
      name: "StoreTests",
      dependencies: ["Store", "Domain", .product(name: "OneDB", package: "OneDB")],
      swiftSettings: strict),
    .target(name: "Blobs", dependencies: ["Domain"], swiftSettings: strict),
    .testTarget(name: "BlobsTests", dependencies: ["Blobs", "Domain"], swiftSettings: strict),
    .target(
      name: "Outbound",
      dependencies: [
        .product(name: "AsyncHTTPClient", package: "async-http-client"),
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOHTTP1", package: "swift-nio"),
      ],
      swiftSettings: strict),
    .target(
      name: "Ingest",
      dependencies: [
        "Domain", "Reports", .product(name: "CrashcartWire", package: "swift"),
        .product(name: "Crypto", package: "swift-crypto"),
      ],
      swiftSettings: strict),
    .testTarget(
      name: "IngestTests",
      dependencies: [
        "Ingest", "Domain", "Reports", "Tombstone",
        .product(name: "SwiftProtobuf", package: "swift-protobuf"),
        .product(name: "CrashcartWire", package: "swift"),
      ],
      swiftSettings: strict),
    .target(
      name: "Service",
      dependencies: [
        "Budget", "Store", "Blobs", "Ingest", "Reports", "Symbolicate", "Grouping", "Keep",
        "Verify",
        "Findings",
        "Setup", "Brief", "Domain",
        .product(name: "CrashcartWire", package: "swift"),
        .product(name: "Crypto", package: "swift-crypto"),
      ],
      swiftSettings: strict),
    .target(name: "Tools", dependencies: ["Domain", "Findings"], swiftSettings: strict),
    .target(
      name: "Journal",
      dependencies: [
        .product(name: "CrashcartWire", package: "swift"),
        .product(name: "Logging", package: "swift-log"),
      ],
      swiftSettings: strict),
    .target(
      name: "HTTP",
      dependencies: [
        "Budget", "Service", "Ingest", "Symbolicate", "Setup", "Domain", "Tools", "Journal",
        "Findings",
        "CZlib",
        .product(name: "Logging", package: "swift-log"),
        .product(name: "CrashcartWire", package: "swift"),
        .product(name: "CrashcartWireServer", package: "swift"),
        .product(name: "HTTPTypes", package: "swift-http-types"),
        .product(name: "Hummingbird", package: "hummingbird"),
        .product(name: "NIOCore", package: "swift-nio"),
      ],
      swiftSettings: strict),
    .executableTarget(
      name: "crashcart",
      dependencies: [
        "HTTP", "Service", "Store", "Blobs", "Domain", "Tools", "Outbound", "Journal", "CVersion",
        "Verify",
        .product(name: "Logging", package: "swift-log"),
        .product(name: "CrashcartWire", package: "swift"),
        "Symbolicate", "Findings",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ],
      swiftSettings: strict),
    .target(name: "CrashcartHarness", dependencies: ["Outbound", "CZlib"], swiftSettings: strict),
    .testTarget(name: "HarnessTests", dependencies: ["CrashcartHarness"], swiftSettings: strict),
    .testTarget(
      name: "AcceptanceTests",
      dependencies: [
        "CrashcartHarness", .product(name: "CrashcartWire", package: "swift"),
        // the Swift SDK's own queue and sender against a server; it is Apple's alone (MetricKit, os)
        .product(name: "CrashcartSDK", package: "swift", condition: .when(platforms: [.macOS])),
      ],
      swiftSettings: strict),
    // what a reader may spend on an input from outside, which every reader entry takes
    .target(name: "Budget", swiftSettings: strict),
    .target(name: "Retrace", dependencies: ["Budget"], swiftSettings: strict),
    .testTarget(
      name: "RetraceTests", dependencies: ["Retrace", "Budget", "CraftedInputs"],
      swiftSettings: strict),
    .target(name: "SwiftDemangle", swiftSettings: strict + optimized),
    .testTarget(name: "SwiftDemangleTests", dependencies: ["SwiftDemangle"], swiftSettings: strict),
    .target(name: "CxxDemangle", swiftSettings: strict + optimized),
    .testTarget(name: "CxxDemangleTests", dependencies: ["CxxDemangle"], swiftSettings: strict),
    .target(
      name: "DebugInfo",
      dependencies: [
        "Budget", "SwiftDemangle", "CxxDemangle", "CZlib",
        .product(name: "libzstd", package: "zstd"),
      ],
      swiftSettings: strict),
    .target(
      name: "Symbolicate", dependencies: ["Budget", "Domain", "DebugInfo", "Retrace", "Reports"],
      swiftSettings: strict),
    .testTarget(
      name: "SymbolicateTests",
      dependencies: [
        "Symbolicate", "Retrace", "Reports", "Domain", "Budget", "CraftedInputs",
        .product(name: "CrashcartWire", package: "swift"),
      ],
      swiftSettings: strict),
    // inputs crafted to cost a reader more than their size, which the readers' tests and ReaderFuzz read
    .target(name: "CraftedInputs", dependencies: ["CZlib"], swiftSettings: strict),
    // the crafted inputs and mutations of server/testdata's fixtures through the reader entries, which
    // `gate test` runs for a few seconds
    .executableTarget(
      name: "ReaderFuzz",
      dependencies: [
        "Budget", "CraftedInputs", "DebugInfo", "Domain", "Reports", "Retrace", "Symbolicate",
        "Tombstone", .product(name: "CrashcartWire", package: "swift"),
      ],
      swiftSettings: strict),
    .target(
      name: "Tombstone",
      dependencies: ["Budget", .product(name: "SwiftProtobuf", package: "swift-protobuf")],
      exclude: ["tombstone.proto"], swiftSettings: strict),
    .testTarget(
      name: "TombstoneTests",
      dependencies: [
        "Tombstone", "Budget", "CraftedInputs",
        .product(name: "SwiftProtobuf", package: "swift-protobuf"),
      ],
      swiftSettings: strict),
    .target(
      name: "Reports",
      dependencies: [
        "Budget", "Domain", "Tombstone",
      ],
      swiftSettings: strict),
    .testTarget(
      name: "ReportsTests",
      dependencies: [
        "Reports", "Domain", "Budget", .product(name: "CrashcartWire", package: "swift"),
      ],
      swiftSettings: strict),
    .target(
      name: "Grouping",
      dependencies: ["Domain", .product(name: "Crypto", package: "swift-crypto")],
      swiftSettings: strict),
    .testTarget(
      name: "GroupingTests", dependencies: ["Grouping", "Domain"], swiftSettings: strict),
    .target(name: "Verify", dependencies: ["Domain"], swiftSettings: strict),
    .testTarget(
      name: "JournalTests",
      dependencies: [
        "Journal", .product(name: "Logging", package: "swift-log"),
        .product(name: "CrashcartWire", package: "swift"),
      ],
      swiftSettings: strict),
    .target(name: "Findings", dependencies: ["Domain"], swiftSettings: strict),
    .testTarget(
      name: "FindingsTests", dependencies: ["Findings", "Domain"], swiftSettings: strict),
    .target(name: "Setup", dependencies: ["Domain"], swiftSettings: strict),
    .target(name: "Brief", dependencies: ["Domain", "Setup"], swiftSettings: strict),
    .testTarget(
      name: "BriefTests", dependencies: ["Brief", "Domain", "Setup"], swiftSettings: strict),
    .testTarget(name: "SetupTests", dependencies: ["Setup", "Domain"], swiftSettings: strict),
    .testTarget(name: "VerifyTests", dependencies: ["Verify", "Domain"], swiftSettings: strict),
    .target(name: "Keep", swiftSettings: strict),
    .testTarget(name: "KeepTests", dependencies: ["Keep"], swiftSettings: strict),
    .target(name: "ToolAnswers", dependencies: ["DebugInfo"], swiftSettings: strict),
    .executableTarget(
      name: "DebugInfoCompare", dependencies: ["Budget", "DebugInfo", "ToolAnswers"],
      swiftSettings: strict),
    .testTarget(
      name: "DebugInfoTests",
      dependencies: ["DebugInfo", "ToolAnswers", "Budget", "CraftedInputs"],
      swiftSettings: strict),
  ]
)
