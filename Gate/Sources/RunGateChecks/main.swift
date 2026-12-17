// Run from the repository's root with server/'s `swift package dump-package` on stdin, and each target the server
// takes from another package as `<target>=<package folder>`, whose manifest this reads with `swift package
// dump-package`: prints each finding of GateChecks over the server's manifest, the server's targets and those, each
// target's files checked against its own package's manifest, and the repository's files as git lists them, and exits 1
// when there is one.
import Foundation
import GateChecks
import OneGate

let manifestPath = "server/Package.swift"

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("RunGateChecks: \(message)\n".utf8))
  exit(2)
}

let manifest: Manifest
do {
  manifest = try JSONDecoder().decode(
    Manifest.self, from: FileHandle.standardInput.readDataToEndOfFile())
} catch {
  fail("stdin is not server/'s dump-package JSON: \(error)")
}

if manifest.dependencies.isEmpty {
  fail("stdin's dump-package JSON names no package: the check of the server's packages reads none")
}

/// The paths `git ls-files` prints with `arguments`, relative to the repository's root.
func gitFiles(_ arguments: [String]) -> [String] {
  do {
    return try answer(["git", "ls-files", "-z"] + arguments).split(separator: "\0").map(String.init)
  } catch {
    fail("\(error): run RunGateChecks from the repository's root")
  }
}

/// Every file of the checkout: those git has, then those not yet added and not ignored.
func repositoryFiles() -> [RepositoryFile] {
  var files: [RepositoryFile] = []
  for (arguments, isCommitted) in [
    (["--cached"], true), (["--others", "--exclude-standard"], false),
  ] {
    // a path ending in / is another checkout (a worktree under .claude/worktrees), whose files are not this one's
    for path in gitFiles(arguments) where !path.hasSuffix("/") {
      // a file deleted and not yet committed is listed and has no contents
      guard let contents = FileManager.default.contents(atPath: path) else { continue }
      files.append(RepositoryFile(path: path, bytes: Array(contents), isCommitted: isCommitted))
    }
  }
  return files
}

async let repositoryFindings = check(repositoryFiles())

/// A folder of a target's sources, with the manifest of the package that declares the target and that manifest's path.
struct TargetFolder {
  var target: String
  var folder: String
  var isTest: Bool
  var manifest: Manifest
  var manifestPath: String
}

var folders = manifest.targets.filter { $0.type != .system }.map {
  TargetFolder(
    target: $0.name, folder: "server/\($0.folder)", isTest: $0.type == .test, manifest: manifest,
    manifestPath: manifestPath)
}
// read once for each package the arguments name
var otherManifests: [(package: String, manifest: Manifest)] = []
for argument in CommandLine.arguments.dropFirst() {
  let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
  guard parts.count == 2 else { fail("\(argument) is not <target>=<package folder>") }
  let (name, package) = (parts[0], parts[1])
  if !otherManifests.contains(where: { $0.package == package }) {
    do {
      let dump = try answer(["swift", "package", "--package-path", package, "dump-package"])
      otherManifests.append(
        (package, try JSONDecoder().decode(Manifest.self, from: Data(dump.utf8))))
    } catch {
      fail("cannot read the manifest of \(package) by swift package dump-package: \(error)")
    }
  }
  guard let other = otherManifests.first(where: { $0.package == package })?.manifest,
    let target = other.targets.first(where: { $0.name == name })
  else {
    fail("\(package)/Package.swift declares no target \(name): correct the argument \(argument)")
  }
  folders.append(
    TargetFolder(
      target: name, folder: "\(package)/\(target.folder)", isTest: target.type == .test,
      manifest: other, manifestPath: "\(package)/Package.swift"))
}

var files: [(file: SourceFile, folder: TargetFolder)] = []
for folder in folders {
  guard let walk = FileManager.default.enumerator(atPath: folder.folder) else {
    fail("no folder \(folder.folder) for the target \(folder.target)")
  }
  for case let name as String in walk.allObjects where name.hasSuffix(".swift") {
    let path = "\(folder.folder)/\(name)"
    do {
      let text = try String(contentsOfFile: path, encoding: .utf8)
      files.append(
        (SourceFile(path: path, target: folder.target, isTest: folder.isTest, text: text), folder))
    } catch {
      fail("cannot read \(path): \(error)")
    }
  }
}
files.sort { $0.file.path < $1.file.path }

// side by side: one after another the files took 2.3 s of the gate, side by side 0.6 s
let perFile = await withTaskGroup(of: (Int, [Finding]).self) { group in
  for (index, (file, folder)) in files.enumerated() {
    group.addTask { (index, check(file, in: folder.manifest, at: folder.manifestPath)) }
  }
  var perFile = [[Finding]](repeating: [], count: files.count)
  for await (index, findings) in group {
    perFile[index] = findings
  }
  return perFile
}
let findings =
  check(manifest, path: manifestPath) + perFile.flatMap { $0 } + (await repositoryFindings)
for finding in findings {
  print(finding)
}
if !findings.isEmpty {
  exit(1)
}
