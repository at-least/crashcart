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

  public init(name: String, type: Kind, path: String? = nil, dependencies: [Dependency]) {
    self.name = name
    self.type = type
    self.path = path
    self.dependencies = dependencies
  }

  /// The folder of its sources, relative to the package's.
  public var folder: String {
    path ?? (type == .test ? "Tests/\(name)" : "Sources/\(name)")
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
