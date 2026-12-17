public struct Finding: Equatable, Sendable, CustomStringConvertible {
  /// `path:line:column`, or the manifest's path.
  public var place: String
  public var message: String

  public var description: String {
    "\(place): error: \(message)"
  }
}

/// The dependency rules of server/SPEC.md section 7 (hazards 2 and 5), section 8 (the acceptance tests) and section
/// 10 (the packages the server takes, its direct ones: what those bring is theirs).
public func check(_ manifest: Manifest, path: String) -> [Finding] {
  var findings: [Finding] = []
  for dependency in manifest.dependencies {
    let source: String
    switch dependency {
    case .url(let url) where Role.serverPackages.contains(url): continue
    case .path(let folder) where folder.hasSuffix(Role.serverPackageFolder): continue
    case .url(let url): source = "the package \(url)"
    case .path(let folder): source = "the package at \(folder)"
    case .registry(let identity): source = "the registry's package \(identity)"
    }
    findings.append(
      Finding(
        place: path,
        message:
          "remove \(source) from the dependencies of \(path): the server's packages are those "
          + "server/SPEC.md section 10 lists and no other; for one of that list a stage first needs, add its URL "
          + "to Role.serverPackages in Gate/Sources/GateChecks/Roles.swift"))
  }
  func refuse(_ target: String, _ dependency: String, _ why: String) {
    findings.append(
      Finding(
        place: path,
        message: "remove \"\(dependency)\" from \(target)'s dependencies in \(path): \(why)"))
  }
  for target in manifest.targets {
    let isSwift = target.type != .system && !Role.cTargets.contains(target.name)
    let isStrict =
      Setting.strict.allSatisfy(target.settings.contains)
      && !target.settings.contains { $0.kind == .warningLevel }
    if isSwift, !isStrict {
      findings.append(
        Finding(
          place: path,
          message:
            "\(target.name) builds without every setting of `strict`: write \"swiftSettings: strict\" in "
            + "its target in \(path), and leave `strict` whole, on every platform and for every warning"
        ))
    }
    for dependency in target.dependencies {
      if let library = Library(module: dependency.name), !library.mayBeTaken(by: target.name) {
        refuse(target.name, dependency.name, library.refusal)
      }
    }
    if target.name == Role.http, target.dependencies.contains(where: { $0.name == Role.store }) {
      refuse(
        target.name, Role.store,
        "HTTP turns requests into Service's calls, and reads and writes only through them")
    }
    if Role.decisionTargets.contains(target.name) {
      for route in reach(from: target.name, in: manifest) where isIO(route.last ?? "") {
        refuse(
          target.name, route[1],
          "\(target.name) is a decision target and reaches \(route.last ?? "") through "
            + "\(route.joined(separator: " → ")), and a decision takes values, with no storage or network"
        )
      }
    }
    if target.name == Role.acceptanceTests {
      for dependency in target.dependencies
      where !Role.acceptanceTestsMayTake.contains(dependency.name) {
        refuse(
          target.name, dependency.name,
          "AcceptanceTests takes only \(Role.acceptanceTestsMayTake.sorted().joined(separator: " and ")), "
            + "and goes in through HTTP and the CLI")
      }
      for route in reach(from: target.name, in: manifest)
      where isBehindTheEntryPoints(route.last ?? "") {
        refuse(
          target.name, route[1],
          "AcceptanceTests reaches \(route.last ?? "") through \(route.joined(separator: " → ")), and it reads "
            + "back only through HTTP and the CLI")
      }
    }
  }
  return findings
}

private func isIO(_ name: String) -> Bool {
  [Role.store, Role.blobs, Role.http, Role.outbound].contains(name) || Library(module: name) != nil
}

private func isBehindTheEntryPoints(_ name: String) -> Bool {
  name == Role.store || name == Role.blobs || Library(module: name) == .database
    || (Role.decisionTargets.contains(name) && !Role.acceptanceTestsMayTake.contains(name))
}

/// Every target and product a target depends on, directly or not, each with the route from the target that reaches
/// it first, in the order a breadth-first walk meets them.
private func reach(from start: String, in manifest: Manifest) -> [[String]] {
  var routes: [[String]] = []
  var seen: Set<String> = [start]
  var queue: [[String]] = [[start]]
  while !queue.isEmpty {
    let route = queue.removeFirst()
    guard let last = route.last, let target = manifest.target(named: last) else { continue }
    for dependency in target.dependencies where seen.insert(dependency.name).inserted {
      routes.append(route + [dependency.name])
      queue.append(route + [dependency.name])
    }
  }
  return routes
}
