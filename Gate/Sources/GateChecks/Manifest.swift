/// The part of `swift package dump-package`'s JSON the checks read.
public struct Manifest: Decodable, Sendable {
  /// The packages the manifest takes, each a `.package(…)` of its `dependencies:`.
  public var dependencies: [PackageDependency]
  public var targets: [Target]

  public init(dependencies: [PackageDependency] = [], targets: [Target]) {
    self.dependencies = dependencies
    self.targets = targets
  }

  func target(named name: String) -> Target? {
    targets.first { $0.name == name }
  }
}

public struct Target: Decodable, Sendable {
  public enum Kind: String, Decodable, Sendable {
    case regular, executable, test, system, macro, plugin, binary
  }

  public var name: String
  public var type: Kind
  public var path: String?
  public var dependencies: [Dependency]
  public var settings: [Setting]

  public init(
    name: String, type: Kind, path: String? = nil, dependencies: [Dependency],
    settings: [Setting] = Setting.strict
  ) {
    self.name = name
    self.type = type
    self.path = path
    self.dependencies = dependencies
    self.settings = settings
  }

  /// The folder of its sources, relative to the package's.
  public var folder: String {
    path ?? (type == .test ? "Tests/\(name)" : "Sources/\(name)")
  }
}

/// One setting of a target's `swiftSettings:` or `cSettings:`.
public struct Setting: Decodable, Sendable, Equatable {
  /// The compiler it is for: `swift`, `c`, `cxx` or `linker`.
  public var tool: String
  public var kind: Kind

  public enum Kind: Sendable, Equatable {
    case warningsAsErrors
    case upcomingFeature(String)
    case strictMemorySafety
    /// One group of warnings, or all of them, given a level other than error, which takes them out of warnings as
    /// errors.
    case warningLevel
    /// Any other, and any that holds on some platforms or configurations alone.
    case other
  }

  public init(tool: String, kind: Kind) {
    self.tool = tool
    self.kind = kind
  }

  /// What each Swift target of the server builds with.
  public static let strict: [Setting] = [
    Setting(tool: "swift", kind: .warningsAsErrors),
    Setting(tool: "swift", kind: .upcomingFeature("ExistentialAny")),
    Setting(tool: "swift", kind: .upcomingFeature("MemberImportVisibility")),
    Setting(tool: "swift", kind: .upcomingFeature("InternalImportsByDefault")),
    Setting(tool: "swift", kind: .strictMemorySafety),
  ]

  private enum Key: String, CodingKey {
    case tool, kind, condition
  }

  private enum KindKey: String, CodingKey {
    case treatAllWarnings, treatWarning, enableUpcomingFeature, strictMemorySafety
  }

  /// That a setting has one is all the checks ask.
  private struct Condition: Decodable {}

  private struct Word: Decodable {
    var word: String

    private enum CodingKeys: String, CodingKey {
      case word = "_0"
    }
  }

  // dump-package writes a kind as one key holding its values
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: Key.self)
    tool = try container.decode(String.self, forKey: .tool)
    let kinds = try container.nestedContainer(keyedBy: KindKey.self, forKey: .kind)
    let allWarnings = try kinds.decodeIfPresent(Word.self, forKey: .treatAllWarnings)
    // every warning at another level, on some platforms or all, undoes the errors of a setting before it
    if kinds.contains(.treatWarning) || allWarnings.map({ $0.word != "error" }) == true {
      kind = .warningLevel
    } else if try container.decodeIfPresent(Condition.self, forKey: .condition) != nil {
      kind = .other
    } else if allWarnings != nil {
      kind = .warningsAsErrors
    } else if let feature = try kinds.decodeIfPresent(Word.self, forKey: .enableUpcomingFeature) {
      kind = .upcomingFeature(feature.word)
    } else if kinds.contains(.strictMemorySafety) {
      kind = .strictMemorySafety
    } else {
      kind = .other
    }
  }
}

public enum Dependency: Decodable, Sendable, Equatable {
  /// `"Name"` in a target's dependencies: a target of the package or a product of a dependency.
  case byName(String)
  case target(String)
  case product(String)

  /// The module an import of it names.
  public var name: String {
    switch self {
    case .byName(let name), .target(let name), .product(let name): name
    }
  }

  private enum Key: String, CodingKey {
    case byName, target, product
  }

  // dump-package writes each as one key holding an array whose first element is the name
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: Key.self)
    guard let key = container.allKeys.first else {
      throw DecodingError.dataCorrupted(
        .init(codingPath: decoder.codingPath, debugDescription: "a dependency of no known kind"))
    }
    var fields = try container.nestedUnkeyedContainer(forKey: key)
    let name = try fields.decode(String.self)
    switch key {
    case .byName: self = .byName(name)
    case .target: self = .target(name)
    case .product: self = .product(name)
    }
  }
}

public enum PackageDependency: Decodable, Sendable, Equatable {
  /// A git repository, by its URL as the manifest writes it.
  case url(String)
  /// A folder, by its absolute path.
  case path(String)
  /// A package of a registry, by its identity.
  case registry(String)

  private enum Key: String, CodingKey {
    case sourceControl, fileSystem, registry
  }

  private struct SourceControl: Decodable {
    struct Location: Decodable {
      struct Remote: Decodable {
        var urlString: String
      }
      var remote: [Remote]?
      var local: [String]?
    }
    var location: Location
  }

  private struct FileSystem: Decodable {
    var path: String
  }

  private struct Registry: Decodable {
    var identity: String
  }

  // dump-package writes each as one key holding an array of one object
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: Key.self)
    if let git = try container.decodeIfPresent([SourceControl].self, forKey: .sourceControl)?.first
    {
      if let remote = git.location.remote?.first {
        self = .url(remote.urlString)
      } else if let local = git.location.local?.first {
        self = .path(local)
      } else {
        throw DecodingError.dataCorrupted(
          .init(codingPath: decoder.codingPath, debugDescription: "a git package with no location"))
      }
    } else if let folder = try container.decodeIfPresent([FileSystem].self, forKey: .fileSystem)?
      .first
    {
      self = .path(folder.path)
    } else if let registry = try container.decodeIfPresent([Registry].self, forKey: .registry)?
      .first
    {
      self = .registry(registry.identity)
    } else {
      throw DecodingError.dataCorrupted(
        .init(
          codingPath: decoder.codingPath, debugDescription: "a package dependency of no known kind")
      )
    }
  }
}
