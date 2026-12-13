// Run from the repository's root with server/'s `swift package dump-package` on stdin, and each target the server
// takes from another package as `<target>=<folder>`: prints each finding of GateChecks over the server's manifest, the
// server's targets and those, and the repository's files as git lists them, and exits 1 when there is one.
import Foundation
import GateChecks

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

/// The paths `git ls-files` prints with `arguments`, relative to the repository's root. git is run by posix_spawn, as
/// every program the server's package runs is (server/SPEC.md, hazard 15).
func gitFiles(_ arguments: [String]) -> [String] {
  let words = ["git", "ls-files", "-z"] + arguments
  var ends: [Int32] = [0, 0]
  guard pipe(&ends) == 0 else { fail("cannot make a pipe for git ls-files") }
  #if canImport(Darwin)
    var actions: posix_spawn_file_actions_t?
  #else
    var actions = posix_spawn_file_actions_t()
  #endif
  posix_spawn_file_actions_init(&actions)
  defer { posix_spawn_file_actions_destroy(&actions) }
  posix_spawn_file_actions_adddup2(&actions, ends[1], 1)
  posix_spawn_file_actions_addclose(&actions, ends[0])
  posix_spawn_file_actions_addclose(&actions, ends[1])
  let argv = words.map { strdup($0) } + [nil]
  defer {
    for pointer in argv {
      free(pointer)
    }
  }
  var pid = pid_t()
  let started = posix_spawnp(&pid, "git", &actions, nil, argv, environ)
  guard started == 0 else { fail("cannot run git ls-files: \(String(cString: strerror(started)))") }
  close(ends[1])
  // read to its end before waiting: git blocks on a full pipe
  let listed = FileHandle(fileDescriptor: ends[0], closeOnDealloc: true).readDataToEndOfFile()
  var raw: Int32 = 0
  while waitpid(pid, &raw, 0) == -1 && errno == EINTR {}
  guard raw == 0 else {
    fail(
      "git ls-files \(arguments.joined(separator: " ")) ended with wait status \(raw): run RunGateChecks from "
        + "the repository's root")
  }
  return String(decoding: listed, as: UTF8.self).split(separator: "\0").map(String.init)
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

var folders = manifest.targets.filter { $0.type != .system }.map {
  (target: $0.name, folder: "server/\($0.folder)", isTest: $0.type == .test)
}
for argument in CommandLine.arguments.dropFirst() {
  let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
  guard parts.count == 2 else { fail("\(argument) is not <target>=<folder>") }
  folders.append((parts[0], parts[1], false))
}

var files: [SourceFile] = []
for folder in folders {
  guard let walk = FileManager.default.enumerator(atPath: folder.folder) else {
    fail("no folder \(folder.folder) for the target \(folder.target)")
  }
  for case let name as String in walk.allObjects where name.hasSuffix(".swift") {
    let path = "\(folder.folder)/\(name)"
    do {
      let text = try String(contentsOfFile: path, encoding: .utf8)
      files.append(SourceFile(path: path, target: folder.target, isTest: folder.isTest, text: text))
    } catch {
      fail("cannot read \(path): \(error)")
    }
  }
}
files.sort { $0.path < $1.path }

// side by side: one after another the files took 2.3 s of the gate, side by side 0.6 s
let perFile = await withTaskGroup(of: (Int, [Finding]).self) { group in
  for (index, file) in files.enumerated() {
    group.addTask { (index, check(file, in: manifest)) }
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
