import Foundation
import OneGate

private let sdk = "sdk/android"

/// The Kotlin SDK's part, on Linux alone (the Android SDK at $ANDROID_HOME), past OneGate's standard (ktfmt): detekt by
/// OneGate's configuration, its program reading the sources (the SDK is a library an app takes as source), the
/// compiler with OneGate's warnings as errors (its Gradle init script), and the SDK's unit tests.
func kotlinSDKPart(environment: [String: String]) -> Part {
  Part("kotlin-sdk", on: .linux) { (steps) throws(PartStopped) in
    try steps.check("detekt") {
      let detekt = try Detekt(environment: environment)
      try detekt.refuseWhatItReports(reading: "\(sdk)/src")
      try aPlantedPrintlnIsReported(by: detekt)
    }
    try steps.check("compile") {
      try run(gradle(["-q", "compileDebugUnitTestSources"]), in: sdk)
    }
    try steps.step("unit", reads: ["sdk/android", "sdk/testdata"]) {
      let declared = try kotlinFiles(in: "\(sdk)/src/test").reduce(0) {
        $0 + kotlinTestsDeclared(in: try String(contentsOfFile: $1, encoding: .utf8))
      }
      let (end, output) = try attempt(gradle(["-q", "testDebugUnitTest"]), in: sdk)
      let results = "\(sdk)/build/test-results/testDebugUnitTest"
      var reports: [String] = []
      // Gradle stopped before its tests writes no folder: no report, which the refusal names with Gradle's end
      if FileManager.default.fileExists(atPath: results) {
        reports = try FileManager.default.contentsOfDirectory(atPath: results)
          .filter { $0.hasSuffix(".xml") }
          .map { try String(contentsOfFile: "\(results)/\($0)", encoding: .utf8) }
      } else {
        steps.say("Gradle wrote no \(results), so no JUnit report is read")
      }
      try refuseKotlinTestsOtherThan(declared, end: end, output: output, reports: reports)
    }
  }
}

/// The folder the gate's jars are kept in, each fetched once at its pinned version and checked against its sha256:
/// nothing of them is in the repository or in the SDK's build.gradle, which an app's build reads, so detekt runs from
/// its jar and not its Gradle plugin.
private func jars(environment: [String: String]) -> String {
  let caches = environment["XDG_CACHE_HOME"].flatMap {
    $0.isEmpty ? nil : $0
  }
  return (caches ?? NSHomeDirectory() + "/.cache") + "/vigil-gate"
}

/// The Kotlin files of `folder`, the unit tests' sources.
private func kotlinFiles(in folder: String) throws -> [String] {
  let listed = try files(under: [folder], endingIn: ".kt", repository: ".")
  guard !listed.isEmpty else { throw Refused("\(folder) holds no Kotlin file") }
  return listed
}

/// detekt 2 in its full analysis, with the classpath and the JDK that give it the types its type-resolving rules read
/// (!!, a platform type, println): without either they are silent, with no error.
private struct Detekt {
  private let classpath: String
  private let jdk: String

  init(environment: [String: String]) throws {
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
    guard let android = environment["ANDROID_HOME"], !android.isEmpty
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
      + libraries.map { try $0.fetched(into: jars(environment: environment)) })
      .joined(separator: ":")
    // the JDK java runs from: its bin/java's folder's folder
    jdk =
      URL(fileURLWithPath: try programOnPath("java")).resolvingSymlinksInPath()
      .deletingLastPathComponent().deletingLastPathComponent().path
  }

  /// Refuses what detekt reports in `source`, and an analysis that could not resolve some of its lines.
  func refuseWhatItReports(reading source: String) throws {
    try refuseWhatDetektReports(
      reading: source, classpath: classpath, jdkHome: jdk, jvmTarget: "17")
  }

  /// The command that reads `source`, for the plant's run.
  func words(for source: String) throws -> [String] {
    try detekt(reading: source, classpath: classpath, jdkHome: jdk, jvmTarget: "17")
  }
}

/// The failure the classpath guards against is silence, so a println planted in a copy of the sources must still be
/// reported.
private func aPlantedPrintlnIsReported(by detekt: Detekt) throws {
  try inFolder { folder in
    let copy = "\(folder)/src"
    try FileManager.default.copyItem(atPath: "\(sdk)/src", toPath: copy)
    try refuseADetektThatMissesThePlant(
      package: "vigil.sdk", in: "\(copy)/main/java/vigil/sdk"
    ) { _ in try attempt(detekt.words(for: copy)) }
  }
}
