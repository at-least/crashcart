#if os(Linux)
  import Foundation
  import GateRun

  private let sdk = "sdk/android"
  /// crashcart's own detekt rules, given after the shared ones, when it has any.
  private let localDetekt = "\(sdk)/detekt-local.yml"

  /// The Kotlin SDK's part, on lab (the Android SDK at $ANDROID_HOME): ktfmt in the Kotlin coding conventions' style
  /// (4-space indent, 100 columns) for layout and import order, detekt for every rule (sdk/android/detekt.yml, the
  /// shared configuration of every Kotlin project byte for byte, then detekt-local.yml beside it when there is one),
  /// the compiler with every warning an error, and the SDK's unit tests.
  let kotlinSDKPart = Part(
    "kotlin-sdk",
    holds:
      "ktfmt, detekt (its shared configuration, a planted println reported), the compiler's warnings and the SDK's tests"
  ) { (steps) throws(PartStopped) in
    try steps.check("ktfmt") {
      guard try Ktfmt().run(["--dry-run", "--set-exit-if-changed"]) == .exited(0) else {
        throw Refused("ktfmt would change the files above: make format rewrites them")
      }
    }
    try steps.check("detekt") {
      let shared = NSHomeDirectory() + "/.config/detekt/detekt.yml"
      guard FileManager.default.fileExists(atPath: shared) else {
        throw Refused(
          "\(shared) is not there: put it there")
      }
      try refuseADetektConfigurationOtherThan(shared: shared, project: "\(sdk)/detekt.yml")
      let detekt = try Detekt()
      let local = FileManager.default.fileExists(atPath: localDetekt) ? localDetekt : nil
      try run(detekt.words(for: "\(sdk)/src", local: local))
      try aPlantedPrintlnIsReported(by: detekt)
    }
    // -Pcrashcart.gate: build.gradle's warnings-as-errors, which an app's build of the SDK has not
    let gradle = ["\(sdk)/gradlew", "-p", sdk, "-q", "-Pcrashcart.gate"]
    try steps.check("compile") { try run(gradle + ["compileDebugUnitTestSources"]) }
    try steps.step("unit", reads: ["sdk/android"]) { try run(gradle + ["testDebugUnitTest"]) }
  }

  func formatKotlin() throws {
    let ktfmt = try Ktfmt()
    // one pass can leave a file the next pass changes again
    for _ in 1...4 where try ktfmt.run(["--set-exit-if-changed"]) == .exited(0) {
      return
    }
    throw Refused("ktfmt still changed a file on its fourth pass")
  }

  /// The environment's `name`, nil when it is empty too.
  private func setVariable(_ name: String) -> String? {
    ProcessInfo.processInfo.environment[name].flatMap { $0.isEmpty ? nil : $0 }
  }

  /// A jar run by java, fetched once at its pinned version and checked against its sha256 before it is kept: nothing
  /// of it is in the repository or in the SDK's build.gradle, which an app's build reads.
  private struct Jar {
    let url: String
    let sha256: String

    /// Its path, fetched first when it is not there.
    func path() throws -> String {
      let caches = setVariable("XDG_CACHE_HOME") ?? NSHomeDirectory() + "/.cache"
      let folder = "\(caches)/crashcart-gate"
      let name = String(url.split(separator: "/").last ?? "")
      let kept = "\(folder)/\(name)"
      let files = FileManager.default
      if files.fileExists(atPath: kept) { return kept }
      try files.createDirectory(atPath: folder, withIntermediateDirectories: true)
      let part = "\(kept).\(UUID().uuidString)"
      defer { try? files.removeItem(atPath: part) }
      try run(["curl", "-fsSL", "-o", part, url])
      let sum = try answer(["sha256sum", part]).prefix { $0 != " " }
      guard sum == sha256 else {
        throw Refused("\(url) is not the file its sha256 names, but \(sum)")
      }
      // in place of one another run fetched meanwhile, as mv does
      guard unsafe rename(part, kept) == 0 else {
        throw Refused(unsafe "cannot keep \(kept): \(String(cString: strerror(errno)))")
      }
      return kept
    }
  }

  /// ktfmt's jar, not its Gradle plugin: an app takes the SDK as a source dependency, so a plugin in build.gradle would
  /// be resolved in the app's build.
  private struct Ktfmt {
    private let jar: String
    /// A *.generated.kt file is OneRPC's output, from sdk/swift/Schema/v1, in OneRPC's own layout: ktfmt does not read
    /// it and detekt reports nothing of it (the shared detekt.yml), as OneRPC's tests hold its code and
    /// GenerateAPITests holds it to what the schema generates.
    private let files: [String]

    init() throws {
      jar = try Jar(
        url:
          "https://github.com/Kotlin/ktfmt/releases/download/v0.65.1/ktfmt-0.65.1-with-dependencies.jar",
        sha256: "97caf2a7f78fe4d129e96b53d6df238d00540c2fc35cb930a86548ebfeb36da1"
      ).path()
      let source = "\(sdk)/src"
      files = (FileManager.default.enumerator(atPath: source)?.allObjects as? [String] ?? [])
        .filter { $0.hasSuffix(".kt") && !$0.hasSuffix(".generated.kt") }
        .map { "\(source)/\($0)" }.sorted()
      guard !files.isEmpty else { throw Refused("\(source) holds no Kotlin file") }
    }

    func run(_ options: [String]) throws -> End {
      try Running(["java", "-jar", jar, "--kotlinlang-style"] + options + files).wait()
    }
  }

  /// detekt 2 in its full analysis, with the classpath and the JDK that give it the types its type-resolving rules read
  /// (!!, a platform type, println): without either they are silent, with no error.
  private struct Detekt {
    private let jar: String
    private let classpath: String
    private let jdk: String

    init() throws {
      jar = try Jar(
        url:
          "https://github.com/detekt/detekt/releases/download/v2.0.0-alpha.8/detekt-cli-2.0.0-alpha.8-all.jar",
        sha256: "ccd64e300167dea08270c51b67d5aee0cf1d5f89b1be9f03da8a9dfd4f7dcc4c"
      ).path()
      // the build's Kotlin, whose standard library detekt resolves calls against: AGP 9 compiles with its own, the
      // version settings.gradle gives the serialization plugin, which must match it
      let kotlin = "2.2.10"
      let settings = try String(contentsOfFile: "\(sdk)/settings.gradle", encoding: .utf8)
      guard settings.contains("id 'org.jetbrains.kotlin.plugin.serialization' version '\(kotlin)'")
      else {
        throw Refused(
          "\(sdk)/settings.gradle builds with no Kotlin \(kotlin): give KotlinSDKPart.swift its version and the "
            + "sha256 of its standard library")
      }
      let gradle = try String(contentsOfFile: "\(sdk)/build.gradle", encoding: .utf8)
      // the SDK's one dependency, at build.gradle's version, so detekt resolves its annotations and types
      let version = "1.9.0"
      guard gradle.contains("'org.jetbrains.kotlinx:kotlinx-serialization-json:\(version)'") else {
        throw Refused(
          "\(sdk)/build.gradle takes no kotlinx-serialization-json \(version): give KotlinSDKPart.swift its version"
        )
      }
      // the tests' one dependency, so detekt resolves their annotations and assertions
      let junit = "4.13.2"
      guard gradle.contains("testImplementation 'junit:junit:\(junit)'") else {
        throw Refused(
          "\(sdk)/build.gradle tests with no junit \(junit): give KotlinSDKPart.swift its version and the sha256 of "
            + "its jar")
      }
      // the platform build.gradle's compileSdk names
      guard let compileSDK = gradle.firstMatch(of: /(?m)^ *compileSdk *= *(\d+) *$/)?.1 else {
        throw Refused("no compileSdk in \(sdk)/build.gradle")
      }
      guard let android = setVariable("ANDROID_HOME") else {
        throw Refused("ANDROID_HOME is not set: it is the Android SDK's folder")
      }
      let maven = "https://repo1.maven.org/maven2/org/jetbrains"
      let libraries = [
        Jar(
          url: "\(maven)/kotlin/kotlin-stdlib/\(kotlin)/kotlin-stdlib-\(kotlin).jar",
          sha256: "9c67cc79efd6b9215b49d2a4308f5f3433537376c7c88e89bdd6729bd096e61a"),
        Jar(
          url:
            "\(maven)/kotlinx/kotlinx-serialization-core-jvm/\(version)/kotlinx-serialization-core-jvm-\(version).jar",
          sha256: "1f0afa172110e45a7231ef1b44ae8fd84c1ebaff96f3fc3ad68ef8c48120b59c"),
        Jar(
          url:
            "\(maven)/kotlinx/kotlinx-serialization-json-jvm/\(version)/kotlinx-serialization-json-jvm-\(version).jar",
          sha256: "d94cc34cae39246a1af74fda63f9c4812ce12216ef641d5fa3bbbb539a6922d8"),
        Jar(
          url: "https://repo1.maven.org/maven2/junit/junit/\(junit)/junit-\(junit).jar",
          sha256: "8e495b634469d64fb8acfa3495a065cbacc8a0fff55ce1e31007be4c16dc57d3"),
      ]
      classpath = try
        (["\(android)/platforms/android-\(compileSDK).0/android.jar"]
        + libraries.map { try $0.path() })
        .joined(separator: ":")
      // the JDK java runs from: its bin/java's folder's folder
      let java = try answer(["sh", "-c", "readlink -f \"$(command -v java)\""])
        .trimmingCharacters(in: .whitespacesAndNewlines)
      jdk = URL(fileURLWithPath: java).deletingLastPathComponent().deletingLastPathComponent().path
    }

    /// The command that reads `source`, with the rules of `local` after the shared ones.
    func words(for source: String, local: String?) -> [String] {
      let configs = ["\(sdk)/detekt.yml"] + (local.map { [$0] } ?? [])
      return [
        "java", "-jar", jar, "--input", source, "--analysis-mode", "full", "--config",
        configs.joined(separator: ":"), "--build-upon-default-config", "--classpath", classpath,
        "--jdk-home", jdk, "--jvm-target", "17",
      ]
    }
  }

  /// The failure the classpath guards against is silence, so a println planted in a copy of the sources must still be
  /// reported; and a planted detekt-local.yml that turns its rule off must silence it, so a project's own file is read
  /// and its rules win over the shared ones.
  private func aPlantedPrintlnIsReported(by detekt: Detekt) throws {
    try inFolder { folder in
      let copy = "\(folder)/src"
      try FileManager.default.copyItem(atPath: "\(sdk)/src", toPath: copy)
      try "package crashcart.sdk\n\ninternal fun gatePlant() {\n    println(\"plant\")\n}\n".write(
        toFile: "\(copy)/main/java/crashcart/sdk/GatePlant.kt", atomically: false, encoding: .utf8)
      let planted = try attempt(detekt.words(for: copy, local: nil))
      guard planted.end != .exited(0),
        planted.text.contains(/GatePlant\.kt:4:5 .*\[ForbiddenMethodCall\]/)
      else {
        throw Refused(
          "detekt did not report the planted println, so its type-resolving rules are silent:\n\(planted.text)"
        )
      }
      let local = "\(folder)/detekt-local.yml"
      try "style:\n  ForbiddenMethodCall:\n    active: false\n".write(
        toFile: local, atomically: false, encoding: .utf8)
      let overridden = try attempt(detekt.words(for: copy, local: local))
      guard !overridden.text.contains("GatePlant.kt") else {
        throw Refused(
          "a detekt-local.yml that turns ForbiddenMethodCall off left the planted println reported, so detekt does "
            + "not take a project's own rules over the shared ones:\n\(overridden.text)")
      }
    }
  }
#endif
