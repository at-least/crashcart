import Foundation
import GateChecks
import Testing

func messages(_ targets: [Target]) -> [String] {
  check(Manifest(targets: targets), path: "Package.swift").map(\.message)
}

@Test func theDumpsDependenciesAreRead() throws {
  let dump = """
    {"targets": [{"name": "DebugInfo", "type": "regular", "path": null, "settings": [], "dependencies": [
      {"byName": ["CZlib", null]}, {"target": ["Retrace", null]},
      {"product": ["libzstd", "zstd", null, null]}], "other": 1}], "name": "p", "dependencies": [
      {"sourceControl": [{"identity": "zstd", "location": {"remote": [
        {"urlString": "https://github.com/facebook/zstd.git"}]}, "requirement": {"exact": ["1.5.7"]}}]},
      {"fileSystem": [{"identity": "swift", "path": "/checkout/sdk/swift", "productFilter": null}]},
      {"registry": [{"identity": "apple.swift-log", "requirement": {"exact": ["1.18.0"]}}]}]}
    """
  let read = try JSONDecoder().decode(Manifest.self, from: Data(dump.utf8))
  #expect(
    read.dependencies == [
      .url("https://github.com/facebook/zstd.git"), .path("/checkout/sdk/swift"),
      .registry("apple.swift-log"),
    ])
  #expect(read.targets.map(\.name) == ["DebugInfo"])
  #expect(
    read.targets.first?.dependencies == [.byName("CZlib"), .target("Retrace"), .product("libzstd")])
  #expect(read.targets.first?.folder == "Sources/DebugInfo")
}

@Test func eachLibraryIsTakenByItsTargetAlone() {
  let owners = [
    Target(name: "Store", type: .regular, dependencies: [.product("OneSQLite")]),
    Target(name: "StoreTests", type: .test, dependencies: [.product("OneSQLite")]),
    Target(
      name: "HTTP", type: .regular,
      dependencies: [.product("Hummingbird"), .byName("NIOCore"), .product("VigilWireServer")]),
    Target(
      name: "Outbound", type: .regular,
      dependencies: [.product("AsyncHTTPClient"), .product("NIOHTTP1")]),
  ]
  #expect(messages(owners) == [])
  let others = [
    Target(name: "ServiceTests", type: .test, dependencies: [.product("OneSQLite")]),
    Target(name: "vigil", type: .executable, dependencies: [.product("HummingbirdCore")]),
    Target(name: "Worker", type: .regular, dependencies: [.product("AsyncHTTPClient")]),
    Target(name: "Service", type: .regular, dependencies: [.product("NIOCore")]),
    Target(name: "AcceptanceTests", type: .test, dependencies: [.product("AsyncHTTPClient")]),
    Target(name: "Worker", type: .regular, dependencies: [.product("VigilWireServer")]),
  ]
  #expect(
    messages(others) == [
      "remove \"OneSQLite\" from ServiceTests's dependencies in Package.swift: only Store may import OneSQLite, so "
        + "call Store's functions",
      "remove \"HummingbirdCore\" from vigil's dependencies in Package.swift: only HTTP may import "
        + "Hummingbird and HTTPTypes, so call HTTP's functions",
      "remove \"AsyncHTTPClient\" from Worker's dependencies in Package.swift: only Outbound may import "
        + "AsyncHTTPClient, so call Outbound's functions",
      "remove \"NIOCore\" from Service's dependencies in Package.swift: only HTTP and Outbound may import NIO, so "
        + "call HTTP's or Outbound's functions",
      "remove \"AsyncHTTPClient\" from AcceptanceTests's dependencies in Package.swift: only Outbound "
        + "may import AsyncHTTPClient, so call Outbound's functions",
      "remove \"AsyncHTTPClient\" from AcceptanceTests's dependencies in Package.swift: AcceptanceTests takes only "
        + "VigilHarness and VigilSDK and VigilWire, and goes in through HTTP and the CLI",
      "remove \"VigilWireServer\" from Worker's dependencies in Package.swift: only HTTP may import "
        + "VigilWireServer, the API's oneRPCAnswer and handler protocols, so call HTTP's functions",
    ])
}

@Test func eachSwiftTargetBuildsWithEveryStrictSetting() throws {
  let dump = """
    {"dependencies": [], "targets": [
      {"name": "CZlib", "type": "system", "dependencies": [], "settings": []},
      {"name": "CVersion", "type": "regular", "dependencies": [], "settings": [
        {"kind": {"define": {"_0": "V=1"}}, "tool": "c"}]},
      {"name": "Strict", "type": "regular", "dependencies": [], "settings": [
        {"kind": {"treatAllWarnings": {"_0": "error"}}, "tool": "swift"},
        {"kind": {"enableUpcomingFeature": {"_0": "ExistentialAny"}}, "tool": "swift"},
        {"kind": {"enableUpcomingFeature": {"_0": "MemberImportVisibility"}}, "tool": "swift"},
        {"kind": {"enableUpcomingFeature": {"_0": "InternalImportsByDefault"}}, "tool": "swift"},
        {"kind": {"strictMemorySafety": {}}, "tool": "swift"},
        {"kind": {"unsafeFlags": {"_0": ["-O"]}}, "tool": "swift"}]},
      {"name": "Bare", "type": "test", "dependencies": [], "settings": [
        {"kind": {"define": {"_0": "V=1"}}, "tool": "c"}]},
      {"name": "Conditional", "type": "regular", "dependencies": [], "settings": [
        {"kind": {"treatAllWarnings": {"_0": "error"}}, "tool": "swift",
          "condition": {"platformNames": ["macos"]}},
        {"kind": {"enableUpcomingFeature": {"_0": "ExistentialAny"}}, "tool": "swift"},
        {"kind": {"enableUpcomingFeature": {"_0": "MemberImportVisibility"}}, "tool": "swift"},
        {"kind": {"enableUpcomingFeature": {"_0": "InternalImportsByDefault"}}, "tool": "swift"},
        {"kind": {"strictMemorySafety": {}}, "tool": "swift"}]},
      {"name": "Lowered", "type": "regular", "dependencies": [], "settings": [
        {"kind": {"treatAllWarnings": {"_0": "error"}}, "tool": "swift"},
        {"kind": {"treatWarning": {"_0": "DeprecatedDeclaration", "_1": "warning"}}, "tool": "swift"},
        {"kind": {"enableUpcomingFeature": {"_0": "ExistentialAny"}}, "tool": "swift"},
        {"kind": {"enableUpcomingFeature": {"_0": "MemberImportVisibility"}}, "tool": "swift"},
        {"kind": {"enableUpcomingFeature": {"_0": "InternalImportsByDefault"}}, "tool": "swift"},
        {"kind": {"strictMemorySafety": {}}, "tool": "swift"}]}]}
    """
  let read = try JSONDecoder().decode(Manifest.self, from: Data(dump.utf8))
  #expect(read.targets[2].settings == Setting.strict + [Setting(tool: "swift", kind: .other)])
  func refusal(_ target: String) -> String {
    "\(target) builds without every setting of `strict`: write \"swiftSettings: strict\" in its target in "
      + "Package.swift, and leave `strict` whole, on every platform and for every warning"
  }
  #expect(
    check(read, path: "Package.swift").map(\.message)
      == [refusal("Bare"), refusal("Conditional"), refusal("Lowered")])
  for index in Setting.strict.indices {
    var settings = Setting.strict
    settings.remove(at: index)
    #expect(
      messages([Target(name: "Domain", type: .regular, dependencies: [], settings: settings)])
        == [refusal("Domain")], "without \(Setting.strict[index])")
  }
}

@Test func allWarningsLoweredAfterStrictAreRefused() throws {
  let strict = """
    {"kind": {"treatAllWarnings": {"_0": "error"}}, "tool": "swift"},
    {"kind": {"enableUpcomingFeature": {"_0": "ExistentialAny"}}, "tool": "swift"},
    {"kind": {"enableUpcomingFeature": {"_0": "MemberImportVisibility"}}, "tool": "swift"},
    {"kind": {"enableUpcomingFeature": {"_0": "InternalImportsByDefault"}}, "tool": "swift"},
    {"kind": {"strictMemorySafety": {}}, "tool": "swift"}
    """
  let dump = """
    {"dependencies": [], "targets": [
      {"name": "Lowered", "type": "regular", "dependencies": [], "settings": [\(strict),
        {"kind": {"treatAllWarnings": {"_0": "warning"}}, "tool": "swift"}]},
      {"name": "LoweredOnLinux", "type": "regular", "dependencies": [], "settings": [\(strict),
        {"kind": {"treatAllWarnings": {"_0": "warning"}}, "tool": "swift",
          "condition": {"platformNames": ["linux"]}}]},
      {"name": "RaisedOnLinux", "type": "regular", "dependencies": [], "settings": [\(strict),
        {"kind": {"treatAllWarnings": {"_0": "error"}}, "tool": "swift",
          "condition": {"platformNames": ["linux"]}}]}]}
    """
  let read = try JSONDecoder().decode(Manifest.self, from: Data(dump.utf8))
  #expect(read.targets.map { $0.settings.last?.kind } == [.warningLevel, .warningLevel, .other])
  #expect(
    check(read, path: "Package.swift").map(\.message) == [
      "Lowered builds without every setting of `strict`: write \"swiftSettings: strict\" in its target in "
        + "Package.swift, and leave `strict` whole, on every platform and for every warning",
      "LoweredOnLinux builds without every setting of `strict`: write \"swiftSettings: strict\" in its target "
        + "in Package.swift, and leave `strict` whole, on every platform and for every warning",
    ])
}

@Test func aDecisionTargetReachesNoStorageOrNetwork() {
  let targets = [
    Target(name: "Store", type: .regular, dependencies: [.product("OneSQLite")]),
    Target(name: "Helpers", type: .regular, dependencies: [.byName("Store")]),
    Target(name: "Verify", type: .regular, dependencies: [.byName("Helpers")]),
  ]
  #expect(
    messages(targets) == [
      "remove \"Helpers\" from Verify's dependencies in Package.swift: Verify is a decision target and reaches "
        + "Store through Verify → Helpers → Store, and a decision takes values, with no storage or network",
      "remove \"Helpers\" from Verify's dependencies in Package.swift: Verify is a decision target and reaches "
        + "OneSQLite through Verify → Helpers → Store → OneSQLite, and a decision takes values, with no storage or "
        + "network",
    ])
  #expect(
    messages([
      Target(name: "Domain", type: .regular, dependencies: []),
      Target(name: "Verify", type: .regular, dependencies: [.byName("Domain")]),
    ]) == [])
}

@Test func aDecisionTargetAndTheAcceptanceTestsReachNoBlobs() {
  let targets = [
    Target(name: "Domain", type: .regular, dependencies: []),
    Target(name: "Blobs", type: .regular, dependencies: [.byName("Domain")]),
    Target(name: "Symbolicate", type: .regular, dependencies: [.byName("Blobs")]),
    Target(name: "VigilHarness", type: .regular, dependencies: [.byName("Blobs")]),
    Target(name: "AcceptanceTests", type: .test, dependencies: [.byName("VigilHarness")]),
  ]
  #expect(
    messages(targets) == [
      "remove \"Blobs\" from Symbolicate's dependencies in Package.swift: Symbolicate is a decision target and "
        + "reaches Blobs through Symbolicate → Blobs, and a decision takes values, with no storage or network",
      "remove \"VigilHarness\" from AcceptanceTests's dependencies in Package.swift: AcceptanceTests reaches "
        + "Blobs through AcceptanceTests → VigilHarness → Blobs, and it reads back only through HTTP and the CLI",
      "remove \"VigilHarness\" from AcceptanceTests's dependencies in Package.swift: AcceptanceTests reaches "
        + "Domain through AcceptanceTests → VigilHarness → Blobs → Domain, and it reads back only through HTTP and "
        + "the CLI",
    ])
}

@Test func theAcceptanceTestsTakeTheHarnessTheWireAndTheSDKAlone() {
  let allowed = [
    Target(name: "VigilHarness", type: .regular, dependencies: [.product("VigilWire")]),
    Target(
      name: "AcceptanceTests", type: .test,
      dependencies: [
        .byName("VigilHarness"), .product("VigilWire"), .product("VigilSDK"),
      ]),
  ]
  #expect(messages(allowed) == [])
  let reaching = [
    Target(name: "Domain", type: .regular, dependencies: []),
    Target(name: "VigilHarness", type: .regular, dependencies: [.byName("Domain")]),
    Target(
      name: "AcceptanceTests", type: .test,
      dependencies: [.byName("VigilHarness"), .byName("Store")]),
  ]
  #expect(
    messages(reaching) == [
      "remove \"Store\" from AcceptanceTests's dependencies in Package.swift: AcceptanceTests takes only "
        + "VigilHarness and VigilSDK and VigilWire, and goes in through HTTP and the CLI",
      "remove \"Store\" from AcceptanceTests's dependencies in Package.swift: AcceptanceTests reaches Store "
        + "through AcceptanceTests → Store, and it reads back only through HTTP and the CLI",
      "remove \"VigilHarness\" from AcceptanceTests's dependencies in Package.swift: AcceptanceTests reaches "
        + "Domain through AcceptanceTests → VigilHarness → Domain, and it reads back only through HTTP and the "
        + "CLI",
    ])
  let storing = [
    Target(name: "VigilHarness", type: .regular, dependencies: [.product("OneSQLite")]),
    Target(name: "AcceptanceTests", type: .test, dependencies: [.byName("VigilHarness")]),
  ]
  #expect(
    messages(storing) == [
      "remove \"OneSQLite\" from VigilHarness's dependencies in Package.swift: only Store may import OneSQLite, "
        + "so call Store's functions",
      "remove \"VigilHarness\" from AcceptanceTests's dependencies in Package.swift: AcceptanceTests reaches "
        + "OneSQLite through AcceptanceTests → VigilHarness → OneSQLite, and it reads back only through HTTP and the CLI",
    ])
}

@Test func httpTakesStorageOnlyThroughService() {
  let http = Target(
    name: "HTTP", type: .regular, dependencies: [.byName("Service"), .byName("Store")])
  #expect(
    messages([http]) == [
      "remove \"Store\" from HTTP's dependencies in Package.swift: HTTP turns requests into Service's "
        + "calls, and reads and writes only through them"
    ])
  #expect(
    messages([Target(name: "HTTP", type: .regular, dependencies: [.byName("Service")])]) == [])
}

@Test func theServerTakesOnlyThePackagesItsBuildOrderLists() {
  func messages(_ dependencies: [PackageDependency]) -> [String] {
    check(Manifest(dependencies: dependencies, targets: []), path: "server/Package.swift").map(
      \.message)
  }
  let fix =
    " from the dependencies of server/Package.swift: the server's packages are those server/SPEC.md section 10 "
    + "lists and no other; for one of that list a stage first needs, add its URL to Role.serverPackages in "
    + "Gate/Sources/GateChecks/Roles.swift"
  #expect(
    messages(Role.serverPackages.sorted().map { .url($0) } + [.path("/checkout/sdk/swift")]) == [])
  #expect(
    messages([
      .url("https://github.com/vapor/vapor.git"), .url("git@github.com:someone/OneSQLite.git"),
      .path("/checkout/vendor/lib"), .registry("apple.swift-log"),
    ]) == [
      "remove the package https://github.com/vapor/vapor.git" + fix,
      "remove the package git@github.com:someone/OneSQLite.git" + fix,
      "remove the package at /checkout/vendor/lib" + fix,
      "remove the registry's package apple.swift-log" + fix,
    ])
}
