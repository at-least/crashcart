import Foundation
import GateRun

/// SwiftPM's native build system, deprecated: a rebuild after an edit takes seconds where the default one's planning
/// alone takes about 10 (measured on lab, Swift 6.4.3).
private let native = ["--build-system", "native"]

/// The Swift server's part, on lab (swift.org's toolchain) or the mini: swift-format, ShellCheck (on lab
/// alone, whose packages hold it), the checks of GateChecks (those of server/SPEC.md section 7 over the server's targets,
/// the CrashcartWire and CrashcartWireServer it takes from sdk/swift, and server/Package.swift; those of the repository, section 8, over the files git lists), then the server
/// package's build with its tests', its compiler warnings errors (server/Package.swift), and the planted await in
/// Store.write refused. Its test steps: the checks' own tests, the server's, and ReaderFuzz.
let serverPart = Part(
  "server",
  holds:
    "swift-format, the section 7 and repository checks, the server's build, its tests and ReaderFuzz"
) { (steps) throws(PartStopped) in
  try steps.check("hooks") {
    // the hooks are the repository's: a fresh clone gets them here
    if try attempt(["git", "config", "core.hooksPath"]).text != ".githooks" {
      try run(["git", "config", "core.hooksPath", ".githooks"])
      say(.passed("server: set core.hooksPath to .githooks"))
    }
  }
  try steps.check("swift-format") {
    do {
      try swiftFormat(["lint", "--strict", "--parallel"])
    } catch {
      throw Refused(
        "the files above are not in the repository's layout: make format rewrites them (\(error))")
    }
  }
  #if os(Linux)
    try steps.check("shellcheck") { try shellCheck() }
  #endif
  try steps.check("tombstone") { try run(["scripts/tombstone-fresh.sh"]) }
  try steps.check("checks") {
    try run(["swift", "build", "--package-path", "server/Gate", "--build-tests"] + native)
    try runGateChecks()
  }
  var products = ""
  try steps.check("build") {
    try run(["swift", "build", "--package-path", "server", "--build-tests"] + native)
    products = try productsFolder(of: "server")
  }
  try steps.check("await-in-store-write") {
    try anAwaitInStoreWriteIsRefused(modules: "\(products)/Modules")
  }

  // the checks' tests read their own package alone
  try steps.step("checks-tests", reads: ["server/Gate"]) {
    try run(["swift", "test", "--package-path", "server/Gate", "--skip-build"] + native)
  }
  // the server's tests read CrashcartWire and CrashcartWireServer, and its end-to-end tests build an app of each SDK
  // (e2e/, the root Package.swift and sdk/)
  try steps.step("tests", reads: ["server", "sdk", "e2e", "Package.swift"]) {
    try run(["swift", "test", "--package-path", "server", "--skip-build"] + native)
  }
  try steps.step("fuzz", reads: ["server", "sdk/swift"]) {
    try readerFuzz("\(products)/ReaderFuzz")
  }
}

private func productsFolder(of package: String) throws -> String {
  try answer(["swift", "build", "--package-path", package, "--show-bin-path"] + native)
}

/// ShellCheck over every shell script but the vendored gradlew, named *.sh or not.
private func shellCheck() throws {
  let named = try answer(["git", "ls-files", "*.sh"])
  let begun = try answer(["git", "grep", "-lE", #"^#!.*[/ ](ba)?sh( |$)"#, "--", ":!*/gradlew"])
  let scripts = Set((named + "\n" + begun).split(separator: "\n").map(String.init)).sorted()
  for wanted in ["scripts/release-build.sh", "deploy/crashcart-admin"]
  where !scripts.contains(wanted) {
    throw Refused("ShellCheck would not read \(wanted), a shell script: git lists \(scripts)")
  }
  try run(["shellcheck", "-x", "-P", "SCRIPTDIR"] + scripts)
}

private func runGateChecks() throws {
  let manifest = try answer(["swift", "package", "--package-path", "server", "dump-package"])
  let checks = try productsFolder(of: "server/Gate") + "/RunGateChecks"
  try inFolder { folder in
    let input = "\(folder)/manifest.json"
    try manifest.write(toFile: input, atomically: false, encoding: .utf8)
    let end = try Running(
      [
        checks, "CrashcartWire=sdk/swift/Sources/CrashcartWire",
        "CrashcartWireServer=sdk/swift/Sources/CrashcartWireServer",
      ], input: input
    ).wait()
    guard end == .exited(0) else { throw Refused("RunGateChecks ended with \(end)") }
  }
}

/// Hazard 3: Store.write's closure is synchronous, so an await inside it does not build.
private func anAwaitInStoreWriteIsRefused(modules: String) throws {
  let plant = "server/testdata/plants/await-in-store-write.swift"
  let typecheck = [
    "swiftc", "-typecheck", "-swift-version", "6", "-I", modules, "-Xcc",
    "-fmodule-map-file=server/.build/checkouts/OneDB/Sources/CSQLite/include/module.modulemap",
    plant,
  ]
  try run(typecheck)
  let planted = try attempt(typecheck + ["-D", "PLANT"])
  guard planted.end != .exited(0) else {
    throw Refused("an await inside Store.write built: \(plant)")
  }
  let refusal =
    "await-in-store-write.swift:8:29: error: cannot pass function of type '@Sendable (WriteTx) async throws"
  guard planted.text.contains(refusal) else {
    throw Refused("the planted await was refused for another reason:\n\(planted.text)")
  }
}

/// Hazard 10: ReaderFuzz for 5 s, a new seed each run, with the hashing fixed so a failure repeats.
private func readerFuzz(_ program: String) throws {
  let seed = String(Int(Date().timeIntervalSince1970))
  let found = FileManager.default.temporaryDirectory.appending(
    path: "crashcart-fuzz-\(seed)-\(UUID().uuidString)"
  ).path
  try FileManager.default.createDirectory(atPath: found, withIntermediateDirectories: true)
  var words = [program, "5", seed, "server/testdata", found]
  #if os(Linux)
    words = ["sh", "-c", #"ulimit -v 4194304 && exec timeout 120 "$@""#, "sh"] + words
  #endif
  do {
    try run(words, environment: ["SWIFT_DETERMINISTIC_HASHING": "1"])
  } catch {
    throw Refused("ReaderFuzz failed with seed \(seed); its input is in \(found) (\(error))")
  }
  try FileManager.default.removeItem(atPath: found)
}

/// swift-format over every Swift file of the repository, with its .swift-format:
/// the Xcode toolchain's on the mini, swift.org's toolchain's on lab. server/testdata's Swift is left out: it is the
/// source of the recorded dSYM fixtures, whose line tables the tests compare. So is OneRPC's output
/// (*.generated.swift), written by GenerateAPI in OneRPC's own layout and held by GenerateAPITests; and .claude, an
/// agent's own files.
func swiftFormat(_ words: [String]) throws {
  let files = try answer([
    "git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "*.swift",
    ":!server/testdata/*", ":!*.generated.swift", ":!.claude/*",
  ])
  .split(separator: "\0").map(String.init)
  // a file deleted and not yet committed is listed too
  .filter { FileManager.default.fileExists(atPath: $0) }
  guard files.contains("Package.swift") else {
    throw Refused("swift-format would not read Package.swift: git lists \(files.count) Swift files")
  }
  #if os(macOS)
    let tool = ["xcrun", "swift-format"]
  #else
    let tool = ["swift-format"]
  #endif
  try run(tool + words + files)
}
