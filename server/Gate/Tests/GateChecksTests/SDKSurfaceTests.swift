import Testing

@testable import GateChecks

private let kotlin = """
  package crashcart.sdk

  /** A doc comment with a brace { and `fun hidden()` in it. */
  public object Crashcart {
      public const val VERSION: String = "2.0 { fun inAString() }"
      @Volatile private var started: Boolean = false

      @JvmStatic
      public fun start(context: Context, url: String) {
          val local = url.trim()
          fun nested() {}
      }

      internal fun flush() {}

      public var installId: String = ""
          private set

      public enum class Severity(internal val wire: LogSeverity) {
          INFO(LogSeverity.info),
          WARN(LogSeverity.warn),
          ERROR(LogSeverity.error),
          FATAL(LogSeverity.fatal),
      }

      private class Hidden {
          fun unreachable() {}
      }

      public companion object {
          public fun shared(): Crashcart = this
      }
  }

  public class Options(
      public val url: String,
      private val secret: String,
      val retries: Int = 3,
  ) : Base(),
      Closeable {
      public fun close() {}
  }

  internal class Sender(val url: String) {
      fun send() {}
  }

  public typealias Attributes = Map<String, String>
  """

@Test func theKotlinSurfaceIsWhatAnAppCanName() {
  #expect(
    kotlinSurface(kotlin) == [
      "crashcart", "crashcart.version", "crashcart.start", "crashcart.installid",
      "crashcart.severity",
      "crashcart.shared", "options", "options.url", "options.retries", "options.close",
      "attributes",
    ])
}

private let swift = """
  import CrashcartWire

  /// A doc comment with `public func hidden()` in it.
  public enum Crashcart {
    public static let version = "2.0 { public func inAString() }"
    private static var started = false
    public private(set) static var installID = ""

    public static func start(url: URL) {
      func nested() {}
    }

    static func flush() {}

    public typealias Severity = Level
  }

  public struct Options {
    public var url: URL
    var secret: String
    public init(url: URL) {}
    public subscript(key: String) -> String? { nil }
  }

  extension Options {
    public func close() {}
    func hidden() {}
  }

  public extension Options {
    func retries() -> Int { 3 }
    private func alsoHidden() {}
  }

  public protocol Sink {
    func write(_ line: String)
  }

  struct Sender {
    public func send() {}
  }

  func free() {}
  """

@Test func theSwiftSurfaceIsWhatSaysPublic() {
  #expect(
    swiftSurface(swift) == [
      "crashcart", "crashcart.version", "crashcart.installid", "crashcart.start",
      "crashcart.severity",
      "options", "options.url", "options.init", "options.subscript", "options.close",
      "options.retries",
      "sink", "sink.write", "sender.send",
    ])
}

@Test func eachSDKsSeveritiesAreRead() {
  #expect(kotlinSeverities(kotlin) == ["info", "warn", "error", "fatal"])
  let wire =
    "public enum Severity: String, Codable, Sendable {\n  case info, warn\n  case error\n  case fatal\n}"
  #expect(swiftSeverities(wire) == ["info", "warn", "error", "fatal"])
  #expect(
    swiftSeverities("public enum Crashcart {\n\(wire)\n}") == ["info", "warn", "error", "fatal"])
  #expect(swiftSeverities("enum Level { case info }") == [])
}

/// Two SDKs of one surface: `start` and `log` on Crashcart, and the four severities.
private func twoSDKs(
  kotlinExtra: String = "", swiftExtra: String = "",
  swiftCases: String = "info, warn, error, fatal",
  apiVisibility: String = "internal"
)
  -> [RepositoryFile]
{
  let kotlin = """
    public object Crashcart {
        public fun start() {}
        public fun log() {}
    \(kotlinExtra)
        public enum class Severity(internal val wire: LogSeverity) {
            INFO(LogSeverity.info),
            WARN(LogSeverity.warn),
            ERROR(LogSeverity.error),
            FATAL(LogSeverity.fatal),
        }
    }
    """
  let swift = """
    public enum Crashcart {
      public static func start() {}
      public static func log() {}
    \(swiftExtra)
      public enum Severity: String, Sendable {
        case \(swiftCases)
      }
    }
    """
  return [
    RepositoryFile(path: "sdk/android/src/main/java/crashcart/sdk/Crashcart.kt", text: kotlin),
    RepositoryFile(
      path: "sdk/android/src/main/java/crashcart/sdk/Sender.kt", text: "internal class Sender"),
    RepositoryFile(path: "sdk/swift/Sources/CrashcartSDK/Crashcart.swift", text: swift),
    RepositoryFile(path: "sdk/swift/Sources/CrashcartSDK/Sender.swift", text: "struct Sender {}"),
    RepositoryFile(
      path: "sdk/android/src/main/java/crashcart/sdk/api/Api.generated.kt",
      text: "\(apiVisibility) data class Launch(\n    public val installID: String = \"\",\n)\n"),
  ]
}

@Test func aNameOneSDKAloneOffersIsRefused() {
  #expect(sdkSurfaces(twoSDKs()) == [])
  #expect(
    sdkSurfaces(twoSDKs(kotlinExtra: "    public fun flush() {}")) == [
      Finding(
        place: "sdk",
        message:
          "Android's SDK alone offers [\"crashcart.flush\"] and iOS's alone [], of 5 and 4 names, want "
          + "the same names on both, crashcart.start among them: give the other SDK each name, or keep it from "
          + "an app (Kotlin's internal or private; no public in Swift)")
    ])
  #expect(
    sdkSurfaces(twoSDKs(swiftExtra: "  public static var installID = \"\"")).map(\.message) == [
      "Android's SDK alone offers [] and iOS's alone [\"crashcart.installid\"], of 4 and 5 names, want the "
        + "same names on both, crashcart.start among them: give the other SDK each name, or keep it from an app "
        + "(Kotlin's internal or private; no public in Swift)"
    ])
}

@Test func theGeneratedAPIIsNoNameOfTheSurface() {
  #expect(sdkSurfaces(twoSDKs()) == [])
  #expect(
    sdkSurfaces(twoSDKs(apiVisibility: "public")).map(\.message) == [
      "Android's SDK alone offers [\"launch\", \"launch.installid\"] and iOS's alone [], of 6 and 4 names, want "
        + "the same names on both, crashcart.start among them: give the other SDK each name, or keep it from an "
        + "app (Kotlin's internal or private; no public in Swift)"
    ])
}

@Test func aSeverityOneSDKAloneHasIsRefused() {
  #expect(
    sdkSurfaces(twoSDKs(swiftCases: "info, warn, error")).map(\.message) == [
      "Android's severities are [\"info\", \"warn\", \"error\", \"fatal\"] (enum class Severity in Crashcart.kt) "
        + "and iOS's [\"info\", \"warn\", \"error\"] (enum Severity in sdk/swift/Sources/CrashcartSDK/Crashcart.swift), "
        + "want [\"info\", \"warn\", \"error\", \"fatal\"] on both: write the same cases in that order"
    ])
}

private func caps(
  android: String, wire: String, recorder: String = "cap: Int = batchLimitBytes"
) -> [RepositoryFile] {
  [
    RepositoryFile(
      path: "sdk/swift/Sources/CrashcartSDK/LogQueue.swift",
      text: "init(dir: URL, cap: Int = batchLimitBytes) {"),
    RepositoryFile(
      path: "sdk/swift/Sources/CrashcartSDK/Recorder.swift", text: "init(\(recorder)) {"),
    RepositoryFile(
      path: "sdk/android/src/main/java/crashcart/sdk/LogQueue.kt",
      text: "internal const val \(android)\n"),
    RepositoryFile(
      path: "sdk/swift/Sources/CrashcartWire/JSON.swift", text: "public let \(wire)\n"),
  ]
}

@Test func aBatchCapOneSDKAloneHasIsRefused() {
  let android = "BATCH_LIMIT_BYTES = 5L shl 20"
  #expect(sdkBatchCaps(caps(android: android, wire: "batchLimitBytes = 5 << 20")) == [])
  #expect(
    sdkBatchCaps(caps(android: android, wire: "batchLimitBytes = 4 << 20")) == [
      Finding(
        place: "sdk",
        message:
          "Android's SDK caps a batch at 5242880 bytes (BATCH_LIMIT_BYTES) and the Swift SDK and ingest at "
          + "4194304 (batchLimitBytes), want one number: a batch between the two is refused and its lines lost"
      )
    ])
  #expect(
    sdkBatchCaps(caps(android: android, wire: "batchLimitBytes = limit")).map(\.place) == [
      "sdk/swift/Sources/CrashcartWire/JSON.swift"
    ])
  #expect(
    sdkBatchCaps(
      caps(android: android, wire: "batchLimitBytes = 5 << 20", recorder: "cap: Int = 1 << 20")
    ).map(\.place) == ["sdk/swift/Sources/CrashcartSDK/Recorder.swift"])
}

@Test func theCheckOfTheSurfaceSaysItReadsTooLittle() {
  let files = twoSDKs().filter { $0.fileExtension != ".kt" || $0.path.hasSuffix("/Crashcart.kt") }
  #expect(sdkSurfaces(files).map(\.place) == ["git ls-files"])
}
