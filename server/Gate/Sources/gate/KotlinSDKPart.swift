#if os(Linux)
  import Foundation
  import OneGate

  private let sdk = "sdk/android"
  /// crashcart's own detekt rules, given after the shared ones, when it has any.
  private let localDetekt = "\(sdk)/detekt-local.yml"

  /// The Kotlin SDK's part, on lab (the Android SDK at $ANDROID_HOME): ktfmt in the Kotlin coding conventions' style
  /// (4-space indent, 100 columns) for layout and import order, detekt for every rule (sdk/android/detekt.yml, the
  /// shared configuration of every Kotlin project byte for byte, then detekt-local.yml beside it when there is one),
  /// the compiler with every warning an error, and the SDK's unit tests.
  let kotlinSDKPart = Part("kotlin-sdk") { (steps) throws(PartStopped) in
    try steps.check("ktfmt") {
      try refuseFilesKtfmtWouldChange(
        kotlinFiles(), jarFolder: jars(), fix: "make format rewrites them")
    }
    try steps.check("detekt") {
      try refuseADetektConfigurationOtherThan(
        shared: NSHomeDirectory() + "/.config/detekt/detekt.yml",
        project: "\(sdk)/detekt.yml")
      let detekt = try Detekt()
      let local = FileManager.default.fileExists(atPath: localDetekt) ? localDetekt : nil
      try run(detekt.words(for: "\(sdk)/src", local: local))
      try aPlantedPrintlnIsReported(by: detekt)
    }
    // -Pcrashcart.gate: build.gradle's warnings-as-errors, which an app's build of the SDK has not
    let gradle = ["\(sdk)/gradlew", "-p", sdk, "-q", "-Pcrashcart.gate"]
    try steps.check("compile") { try run(gradle + ["compileDebugUnitTestSources"]) }
    try steps.step("unit", reads: ["sdk/android"]) {
      let declared = try kotlinFiles(in: "\(sdk)/src/test").reduce(0) {
        $0 + kotlinTestsDeclared(in: try String(contentsOfFile: $1, encoding: .utf8))
      }
      let (end, output) = try attempt(gradle + ["testDebugUnitTest"])
      let results = "\(sdk)/build/test-results/testDebugUnitTest"
      let reports = try (FileManager.default.contentsOfDirectory(atPath: results))
        .filter { $0.hasSuffix(".xml") }
        .map { try String(contentsOfFile: "\(results)/\($0)", encoding: .utf8) }
      try refuseKotlinTestsOtherThan(declared, end: end, output: output, reports: reports)
    }
  }

  func formatKotlin() throws {
    try rewriteByKtfmt(kotlinFiles(), jarFolder: jars())
  }

  /// The folder the gate's jars are kept in, each fetched once at its pinned version and checked against its sha256:
  /// nothing of them is in the repository or in the SDK's build.gradle, which an app's build reads, so ktfmt runs from
  /// its jar and not its Gradle plugin.
  private func jars() -> String {
    let caches = ProcessInfo.processInfo.environment["XDG_CACHE_HOME"].flatMap {
      $0.isEmpty ? nil : $0
    }
    return (caches ?? NSHomeDirectory() + "/.cache") + "/crashcart-gate"
  }

  /// The Kotlin files written by hand under `folder`. A *.generated.kt file is OneRPC's output, from
  /// sdk/swift/Schema/v1, in OneRPC's own layout: ktfmt does not read it and detekt reports nothing of it (the shared
  /// detekt.yml), as OneRPC's tests hold its code and GenerateAPITests holds it to what the schema generates.
  private func kotlinFiles(in folder: String = "\(sdk)/src") throws -> [String] {
    let files = (FileManager.default.enumerator(atPath: folder)?.allObjects as? [String] ?? [])
      .filter { $0.hasSuffix(".kt") && !$0.hasSuffix(".generated.kt") }
      .map { "\(folder)/\($0)" }.sorted()
    guard !files.isEmpty else { throw Refused("\(folder) holds no Kotlin file") }
    return files
  }

  /// detekt 2 in its full analysis, with the classpath and the JDK that give it the types its type-resolving rules read
  /// (!!, a platform type, println): without either they are silent, with no error.
  private struct Detekt {
    private let jar: String
    private let classpath: String
    private let jdk: String

    init() throws {
      jar = try Jar.detekt.fetched(into: jars())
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
      guard let android = ProcessInfo.processInfo.environment["ANDROID_HOME"], !android.isEmpty
      else {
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
        + libraries.map { try $0.fetched(into: jars()) })
        .joined(separator: ":")
      // the JDK java runs from: its bin/java's folder's folder
      jdk =
        URL(fileURLWithPath: try programOnPath("java")).resolvingSymlinksInPath()
        .deletingLastPathComponent().deletingLastPathComponent().path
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
  /// reported; and a detekt-local.yml that turns its rule off must silence it, so a project's own file is read and its
  /// rules win over the shared ones.
  private func aPlantedPrintlnIsReported(by detekt: Detekt) throws {
    try inFolder { folder in
      let copy = "\(folder)/src"
      try FileManager.default.copyItem(atPath: "\(sdk)/src", toPath: copy)
      let local = "\(folder)/detekt-local.yml"
      try "style:\n  ForbiddenMethodCall:\n    active: false\n".write(
        toFile: local, atomically: false, encoding: .utf8)
      try refuseADetektThatMissesThePlant(
        package: "crashcart.sdk", in: "\(copy)/main/java/crashcart/sdk"
      ) { plant in
        let overridden = try attempt(detekt.words(for: copy, local: local))
        let file = URL(fileURLWithPath: plant).lastPathComponent
        let silenced = !overridden.text.split(separator: "\n").contains {
          $0.contains(file) && $0.hasSuffix("[ForbiddenMethodCall]")
        }
        guard silenced else {
          throw Refused(
            "a detekt-local.yml that turns ForbiddenMethodCall off left the planted println reported, so detekt "
              + "does not take a project's own rules over the shared ones:\n\(overridden.text)")
        }
        return try attempt(detekt.words(for: copy, local: nil))
      }
    }
  }
#endif
