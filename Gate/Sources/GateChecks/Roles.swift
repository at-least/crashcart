/// The targets section 7 of server/SPEC.md names by role: some do not exist yet, and a rule about one holds once it
/// does.
public enum Role {
  /// The targets that decide on values: no storage, no network, no clock.
  public static let decisionTargets: Set<String> = [
    "VigilWire", "Domain", "Ingest", "Verify", "Findings", "Keep", "Setup", "Grouping", "Brief",
    "Budget", "Retrace", "DebugInfo", "SwiftDemangle", "CxxDemangle", "Tombstone", "Reports",
    "Symbolicate",
  ]
  /// The readers of input from outside whose for, while and repeat loops each draw from a WorkBudget, or say why not. The demanglers are not among them: a
  /// name's length and its nesting are bounded where they are read, so no loop of theirs outgrows its name.
  public static let budgetedReaders: Set<String> = [
    "DebugInfo", "Retrace", "Reports", "Symbolicate", "Tombstone",
  ]
  /// The readers that make a WorkBudget rather than take their caller's: Symbolicate gives each symbol file it parses
  /// one of the file's size.
  public static let budgetGivers: Set<String> = ["Symbolicate"]
  /// The packages server/Package.swift takes by URL, those server/SPEC.md section 10 lists that a stage has added so
  /// far: a stage that first needs another of that list adds its URL here.
  public static let serverPackages: Set<String> = [
    "https://github.com/facebook/zstd.git", "https://github.com/at-least/OneSQLite.git",
    "https://github.com/hummingbird-project/hummingbird.git",
    "https://github.com/apple/swift-nio.git",
    "https://github.com/apple/swift-http-types.git",
    "https://github.com/apple/swift-argument-parser.git",
    "https://github.com/swift-server/async-http-client.git",
    "https://github.com/apple/swift-crypto.git",
    "https://github.com/apple/swift-log.git",
  ]
  /// The one package server/Package.swift takes by path: the Swift SDK's, for VigilWire and VigilWireServer.
  public static let serverPackageFolder = "/sdk/swift"
  /// The targets written in C, which no Swift setting holds.
  static let cTargets: Set<String> = ["CVersion"]
  public static let store = "Store"
  /// The bodies' files under `BLOB_DIR`, the storage beside Store's database.
  public static let blobs = "Blobs"
  public static let http = "HTTP"
  public static let outbound = "Outbound"
  public static let acceptanceTests = "AcceptanceTests"
  /// The one target that runs a program: the built vigil binary and a test's commands, by posix_spawn.
  public static let harness = "VigilHarness"
  /// VigilSDK is an app's client of the same HTTP surface.
  public static let acceptanceTestsMayTake: Set<String> = [
    "VigilHarness", "VigilSDK", "VigilWire",
  ]
}

/// A package only its own targets may import, and those targets' tests.
public enum Library: Sendable {
  case database, httpServer, httpClient, nio, apiServer

  /// The library a module or product of that name belongs to, if any.
  public init?(module: String) {
    if module == "OneSQLite" || module == "CSQLite" {
      self = .database
    } else if module.hasPrefix("Hummingbird") || module == "HTTPTypes" {
      self = .httpServer
    } else if module.hasPrefix("NIO") || module.hasPrefix("_NIO") {
      self = .nio
    } else if module == "AsyncHTTPClient" {
      self = .httpClient
    } else if module == "VigilWireServer" {
      self = .apiServer
    } else {
      return nil
    }
  }

  /// An owner's tests read the library's values that the owner's internals answer with.
  func mayBeTaken(by target: String) -> Bool {
    owners.contains { target == $0 || target == "\($0)Tests" }
  }

  var owners: [String] {
    switch self {
    case .database: [Role.store]
    case .httpServer: [Role.http]
    case .httpClient: [Role.outbound]
    // what Hummingbird and AsyncHTTPClient answer with: a file that reads a member of NIO's types imports NIO
    case .nio: [Role.http, Role.outbound]
    case .apiServer: [Role.http]
    }
  }

  var words: String {
    switch self {
    case .database: "OneSQLite"
    case .httpServer: "Hummingbird and HTTPTypes"
    case .httpClient: "AsyncHTTPClient"
    case .nio: "NIO"
    case .apiServer: "VigilWireServer, the API's oneRPCAnswer and handler protocols"
    }
  }

  /// Why another target may not take it, and what to do instead.
  var refusal: String {
    "only \(owners.joined(separator: " and ")) may import \(words), so call "
      + "\(owners.map { "\($0)'s" }.joined(separator: " or ")) functions"
  }
}
