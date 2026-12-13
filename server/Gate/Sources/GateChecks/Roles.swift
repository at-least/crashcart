/// The targets section 7 of server/SPEC.md names by role: some do not exist yet, and a rule about one holds once it
/// does.
public enum Role {
  /// The targets that decide on values: no storage, no network, no clock.
  public static let decisionTargets: Set<String> = [
    "CrashcartWire", "Domain", "Ingest", "Verify", "Findings", "Keep", "Setup", "Grouping", "Brief",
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
    "https://github.com/facebook/zstd.git", "https://github.com/at-least/OneDB.git",
    "https://github.com/hummingbird-project/hummingbird.git",
    "https://github.com/apple/swift-nio.git",
    "https://github.com/apple/swift-argument-parser.git",
    "https://github.com/swift-server/async-http-client.git",
    "https://github.com/apple/swift-crypto.git",
    "https://github.com/apple/swift-protobuf.git", "https://github.com/apple/swift-log.git",
  ]
  /// The one package server/Package.swift takes by path: the Swift SDK's, for CrashcartWire.
  public static let serverPackageFolder = "/sdk/swift"
  public static let store = "Store"
  public static let http = "HTTP"
  public static let outbound = "Outbound"
  public static let acceptanceTests = "AcceptanceTests"
  /// The one target that runs a program: the built crashcart binary and a test's commands, by posix_spawn.
  public static let harness = "CrashcartHarness"
  /// CrashcartSDK is an app's client of the same HTTP surface.
  public static let acceptanceTestsMayTake: Set<String> = [
    "CrashcartHarness", "CrashcartSDK", "CrashcartWire",
  ]
}

/// A package only one target may import.
public enum Library: Sendable {
  case database, httpServer, httpClient

  /// The library a module or product of that name belongs to, if any.
  public init?(module: String) {
    if module == "OneDB" || module == "CSQLite" {
      self = .database
    } else if module.hasPrefix("Hummingbird") || module.hasPrefix("NIO") || module.hasPrefix("_NIO")
    {
      self = .httpServer
    } else if module == "AsyncHTTPClient" {
      self = .httpClient
    } else {
      return nil
    }
  }

  public var owner: String {
    switch self {
    case .database: Role.store
    case .httpServer: Role.http
    case .httpClient: Role.outbound
    }
  }

  var words: String {
    switch self {
    case .database: "OneDB"
    case .httpServer: "Hummingbird and NIO"
    case .httpClient: "AsyncHTTPClient"
    }
  }
}
