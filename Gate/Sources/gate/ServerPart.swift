import Foundation
import OneGate

/// SwiftPM's native build system, deprecated: a rebuild after an edit takes seconds where the default one's planning
/// alone takes about 10 (measured on lab, Swift 6.4.3).
private let native = ["--build-system", "native"]

/// The Swift server's part, on lab (swift.org's toolchain) or the mini, past OneGate's standard: ShellCheck over
/// server/testdata's scripts (on lab alone, whose packages hold it), the checks of GateChecks (those of server/SPEC.md section 7 over the server's targets,
/// the CrashcartWire and CrashcartWireServer it takes from sdk/swift, and server/Package.swift; those of the repository, section 8, over the files git lists), then the server
/// package's build with its tests', its compiler warnings errors (server/Package.swift), and the planted await in
/// Store.write refused. Its test steps: the server's tests and ReaderFuzz; gate runs the checks' own tests, Gate's, before every run.
let serverPart = Part("server") { (steps) throws(PartStopped) in
  try steps.check("hooks") {
    // the hooks are the repository's: a fresh clone gets them here
    if try attempt(["git", "config", "core.hooksPath"]).text != ".githooks" {
      try run(["git", "config", "core.hooksPath", ".githooks"])
      steps.say("set core.hooksPath to .githooks")
    }
  }
  #if os(Linux)
    try steps.check("shellcheck") { try shellCheckTestdata() }
  #endif
  try steps.check("tombstone") { try run(["scripts/tombstone-fresh.sh"]) }
  try steps.check("checks") { try runGateChecks() }
  var products = ""
  try steps.check("build") {
    try run(["swift", "build", "--package-path", "server", "--build-tests"] + native)
    products = try productsFolder(of: "server")
  }
  try steps.check("await-in-store-write") {
    try anAwaitInStoreWriteIsRefused(modules: "\(products)/Modules")
  }

  // the server's tests read CrashcartWire and CrashcartWireServer, and its end-to-end tests build an app of each SDK
  // (e2e/, the root Package.swift and sdk/)
  try steps.step("tests", reads: ["server", "sdk", "e2e", "Package.swift"]) {
    #if os(macOS)
      // theIOSAppsReleaseStepAndLaunchReachTheServer runs its app in it
      try withSimulator("iPhone 17 Pro", iOS: .newest) { simulator in
        try nativeSwiftTestsPass(
          package: "server", environment: ["CRASHCART_SIMULATOR": simulator.udid])
      }
    #else
      try nativeSwiftTestsPass(package: "server")
    #endif
  }
  try steps.step("fuzz", reads: ["server", "sdk/swift"]) {
    try readerFuzz("\(products)/ReaderFuzz")
  }
}

private func productsFolder(of package: String) throws -> String {
  try answer(["swift", "build", "--package-path", package, "--show-bin-path"] + native)
}

/// ShellCheck over the scripts that record server/testdata's answers: OneGate's standard reads no testdata folder.
private func shellCheckTestdata() throws {
  let scripts = try answer(["git", "ls-files", "server/testdata/*.sh"])
    .split(separator: "\n").map(String.init)
  guard !scripts.isEmpty else {
    throw Refused("git lists no script in server/testdata: delete this check, which reads none")
  }
  try run(["shellcheck", "-x", "-P", "SCRIPTDIR"] + scripts)
}

private func runGateChecks() throws {
  let manifest = try answer(["swift", "package", "--package-path", "server", "dump-package"])
  // only the gate's own tests build it otherwise, and those are skipped where they have passed for Gate/ as it is
  try run(["swift", "build", "--package-path", "Gate", "--product", "RunGateChecks"] + native)
  let checks = try productsFolder(of: "Gate") + "/RunGateChecks"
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
    words = ["sh", "-c", #"ulimit -v 4194304 && exec "$@""#, "sh"] + words
  #endif
  do {
    try run(words, environment: ["SWIFT_DETERMINISTIC_HASHING": "1"], stoppingAfter: 120)
  } catch {
    throw Refused("ReaderFuzz failed with seed \(seed); its input is in \(found) (\(error))")
  }
  try FileManager.default.removeItem(atPath: found)
}

/// A package's tests, built already by SwiftPM's native build: each test target's counted, and the run refused unless
/// it held them all.
private func nativeSwiftTestsPass(package: String, environment: [String: String] = [:]) throws {
  let counts = try swiftTests(package: package, options: native)
  let (end, output) = try attempt(
    ["swift", "test", "--skip-build"] + native, in: package, environment: environment)
  try refuseSwiftTestsOtherThan(counts, end: end, output: output)
}
