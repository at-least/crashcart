// The API the SDKs send to: OneRPC reads this folder as syntax and writes CrashcartWire's API.generated.swift,
// CrashcartWireServer's API.server.generated.swift and the Android SDK's Api.generated.kt from it (Gate's
// GenerateAPI). No target compiles it.
// A field added to a batch is written `T?`: installed apps do not send it, and a batch without any other is refused.
import Foundation

/// A batch of one launch, sent with the project's ingest key: answered once stored, or once stored before (the same
/// `batchID`).
enum SendBatch: SignedIn {
  struct Input {
    /// A lowercase UUID the SDK gives the batch when it seals it: a batch sent again is stored once.
    var batchID: String
    var launch: Launch
    /// The launch's first batch: the server counts a session by it.
    var launchStart: Bool
    var logs: [Log]
    var reports: [Report]
  }

  /// What tells crashcart's answer from a 200 of something in front of it, which an SDK must not take for a stored batch:
  /// Caddy answers an empty one where no route matches.
  struct Output {
    /// The stored batch's.
    var batchID: String
  }
}

/// What the launch that sealed the batch ran.
struct Launch {
  /// A lowercase UUID the SDK keeps for the install.
  var installID: String
  var version: String
  var build: String
  var environment: Environment
  var osVersion: String
  var deviceModel: String
  var platform: Platform
}

/// The platform the launch ran on, with what only its builds have.
enum Platform {
  case ios(IOSBuild)
  case android(AndroidBuild)
}

struct IOSBuild {
  /// The executable's LC_UUID, lowercase.
  var executableUUID: String
  /// The bundle's binaries, since a MetricKit frame names its binary but not whose it is.
  var appBinaries: [String]
}

struct AndroidBuild {
  /// The R8 map id, for a build R8 processed.
  var r8MapID: String?
}

/// Which build of the app runs: `debug` is a debug build, `production` any other, a tester's too. Only `production`
/// counts.
enum Environment: String {
  case debug, production
}

/// A line the app logged through the SDK.
struct Log {
  var at: Date
  var severity: LogSeverity
  var message: String
}

enum LogSeverity: String {
  case info, warn, error, fatal
}

/// What the platform kept of a process's end, or of a hang; or an error the app logged, the first time its launch
/// logged one at that site.
enum Report {
  case androidExit(AndroidExit)
  case metricKitDiagnostic(MetricKitDiagnostic)
  case loggedError(LoggedError)
}

/// An error the app logged through the SDK at `error` or `fatal`: sent once a launch for each site, so a loop that logs
/// one error a hundred times is one report. The line itself is among the batch's `logs` too.
struct LoggedError {
  var at: Date
  /// `error` or `fatal`: the server refuses another.
  var severity: LogSeverity
  var message: String
  var site: LogSite
}

/// Where in the app's code the error was logged.
enum LogSite {
  case swift(SwiftSite)
  case jvm(JVMSite)
}

/// `#fileID`, `#function` and `#line` at the call of `Crashcart.log`, which a wrapper of the app's forwards.
struct SwiftSite {
  var fileID: String
  var function: String
  var line: Int
}

/// The stack of the call of `Crashcart.log`, innermost first, past the SDK's own frames: at most 8, so a wrapper of the
/// app's and a caller R8 outlined or synthesized still leave the app's own frame in it. Under R8 the class and the
/// method are obfuscated and the file is `r8-map-id-<id>`.
struct JVMSite {
  var frames: [JVMFrame]
}

/// A `StackTraceElement`: its file is nil where Java gives none, its line nil where it is not known.
struct JVMFrame {
  var className: String
  var method: String
  var file: String?
  var line: Int?
}

/// An `ApplicationExitInfo` record, with the Java stack the SDK kept for its pid.
struct AndroidExit {
  /// The release the SDK planted in the process state summary; nil when the record holds none.
  var releaseVersion: String?
  var releaseBuild: String?
  var reason: Int
  var status: Int
  var importance: Int
  var pssKB: Int64
  var rssKB: Int64
  var at: Date
  var description: String?
  var processName: String
  var pid: Int
  /// The trace stream as Android wrote it, base64: an ANR's text dump or a native crash's tombstone protobuf.
  var traceBase64: String?
  var javaStackTrace: String?
}

/// A MetricKit diagnostic payload.
struct MetricKitDiagnostic {
  /// `jsonRepresentation()`, the bytes as Apple wrote them.
  var payloadJSON: String
}

/// Every answer but a 200, on every route of the server: App Store Connect's error shape.
struct ErrorBody: Error {
  var errors: [ErrorEntry]
}

struct ErrorEntry {
  /// The HTTP status, as text.
  var status: String
  var code: String
  var title: String
  var detail: String
  var source: ErrorSource?
  var meta: ErrorMeta?
}

/// The parameter the error is about.
struct ErrorSource {
  var parameter: String
}

struct ErrorMeta {
  var retryAfterSeconds: Int

  enum CodingKeys: String, CodingKey {
    case retryAfterSeconds = "retry_after_seconds"
  }
}
