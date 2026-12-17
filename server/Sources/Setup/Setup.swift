public import Domain

/// What a production release's release step left: what the gaps are computed from.
public struct ReleaseFacts: Equatable, Sendable {
  /// The release's service's name.
  public var service: String
  public var version: String
  public var build: String
  public var isDeployed: Bool
  public var isRegistered: Bool
  /// The debug ids of the app's own the release named, sorted, each with its binary's file name when a frame said it.
  public var debugIDs: [NamedDebugID]
  /// Those of `debugIDs` a symbol file answers.
  public var uploaded: [DebugID]

  public init(
    service: String, version: String, build: String, isDeployed: Bool, isRegistered: Bool,
    debugIDs: [NamedDebugID], uploaded: [DebugID]
  ) {
    self.service = service
    self.version = version
    self.build = build
    self.isDeployed = isDeployed
    self.isRegistered = isRegistered
    self.debugIDs = debugIDs
    self.uploaded = uploaded
  }
}

/// A release step's missing part, computed when read and never stored.
public enum Gap: Equatable, Sendable {
  /// A deploy CI never registered: its commit range, and every fix it brought, are unknown.
  case notRegistered(service: String, version: String, build: String)
  /// A binary of the app's own with no symbol file: its crashes stay unreadable. `binary` is its file name, which a
  /// declaration of a symbol-less binary takes, when a frame said it.
  case noSymbolFile(service: String, version: String, build: String, DebugID, binary: String?)
}

/// The gaps of a project's production releases, in the order given, a release's registration before its files. An
/// id of a binary among `symbolless`, the project's declared symbol-less binaries, is no gap.
public func gaps(_ releases: [ReleaseFacts], symbolless: [String]) -> [Gap] {
  releases.flatMap { release -> [Gap] in
    let registration: [Gap] =
      release.isDeployed && !release.isRegistered
      ? [.notRegistered(service: release.service, version: release.version, build: release.build)]
      : []
    let files = release.debugIDs.filter { named in
      !release.uploaded.contains(named.debugID)
        && !(named.binary.map(symbolless.contains) ?? false)
    }.map {
      Gap.noSymbolFile(
        service: release.service, version: release.version, build: release.build, $0.debugID,
        binary: $0.binary)
    }
    return registration + files
  }
}

extension Gap {
  /// The release step's part that fills the gap, for the project named `slug`.
  public func step(project slug: String) -> String {
    switch self {
    case .notRegistered(let service, _, _):
      return "the release step registers the release last: git log --format=%H -n 1000 posted to "
        + "/api/v1/releases?project=\(slug)&service=\(service)&version=<version>&build=<build> with a ci token"
    case .noSymbolFile(_, _, _, let id, let binary):
      let upload =
        switch id.kind {
        case .r8Mapping: "upload the build's R8 mapping.txt to /api/v1/symbols?project=\(slug)"
        case .machO:
          "upload the DWARF file inside the build's dSYM to /api/v1/symbols?project=\(slug)"
        case .elf:
          "upload the unstripped library the NDK build leaves to /api/v1/symbols?project=\(slug)"
        }
      guard let binary, id.kind != .r8Mapping, isBinaryName(binary) else { return upload }
      return upload
        + "; or, when \(binary) is a vendor's binary no symbol file exists for, a person declares it "
        + "on the server: \(declareCommand(project: slug, binary: binary))"
    }
  }
}

/// The admin command that declares `binary` symbol-less, as a gap's step and the setup item's refusal say it.
public func declareCommand(project slug: String, binary: String) -> String {
  "vigil-admin binary declare \(slug) \(binary) --reason <why it has no symbol file>"
}
