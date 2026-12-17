// The API the SDKs send to: OneRPC reads this folder as syntax and writes VigilWire's API.generated.swift,
// VigilWireServer's API.server.generated.swift and the Android SDK's Api.generated.kt from it (Gate's
// GenerateAPI). No target compiles it.
// Until the API is frozen (server/SPEC.md section 10, stage 27) it changes freely, as no installed app sends it; from
// then a released method takes no field more, a `T?` neither (`generate` refuses it): a new kind of record is a case
// of `BatchRecord`, and any other change a method of another name.
import Foundation

/// A batch of one launch's records, sent with the project's `app` ingest key: answered once stored, or once stored
/// before (the same `batchID`).
enum SendRecords: SignedIn {
  struct Input {
    /// A lowercase UUID the SDK gives the batch when it seals it: a batch sent again is stored once.
    var batchID: String
    var launch: Launch
    /// The launch's first batch, sent by a sampled install alone: the server counts a session by it.
    var launchStart: Bool
    var records: [BatchRecord]
  }

  /// What tells vigil's answer from a 200 of something in front of it, which an SDK must not take for a stored batch:
  /// Caddy answers an empty one where no route matches.
  struct Output {
    /// The stored batch's.
    var batchID: String
    var settings: Settings
  }
}

/// What an install is to send by, asked at `start` when its last answer is older than a day or was given to another
/// release. It names the release the install runs: a production install's call counts it among the release's
/// installs, which can make the release a deploy.
enum GetSettings: SignedIn {
  struct Input {
    /// A lowercase UUID the SDK keeps for the install.
    var installID: String
    var version: String
    var build: String
    var environment: Environment
    var platform: Platform
  }

  struct Output {
    var settings: Settings
  }
}

/// The service's settings, which `service set` writes: the SDK samples, logs and times by them.
struct Settings {
  /// The share of installs that send what is no problem, in (0, 1].
  var rate: Double
  /// A line at or above it is a logged error.
  var threshold: LogSeverity
  /// By operation name, each once: an operation that runs longer is a problem.
  var budgets: [OperationBudget]
}

struct OperationBudget {
  var operation: String
  var milliseconds: Int64
}

/// What the launch that sealed the batch ran, and the settings it sent by.
struct Launch {
  /// A lowercase UUID the SDK keeps for the install.
  var installID: String
  var version: String
  var build: String
  var environment: Environment
  var osVersion: String
  var deviceModel: String
  var platform: Platform
  /// Whether the install is in the sample, decided at `rate`. An install with no settings yet is not.
  var sampled: Bool
  /// The rate the install was sampled at, which its sampled records weigh the inverse of.
  var rate: Double
  /// The threshold the launch's logged errors were sent at.
  var threshold: LogSeverity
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

/// One of the batch's records: a line, an operation, or a report of what the platform kept of a process's end or of
/// a hang, or of an error the app logged (sent the first time its launch logged one at that site).
enum BatchRecord {
  case line(LogLine)
  case operation(Operation)
  case androidExit(AndroidExit)
  case metricKitDiagnostic(MetricKitDiagnostic)
  case loggedError(LoggedError)
}

/// A line the app logged through the SDK. A sampled install sends every line; one not sampled sends a line only as
/// a problem's context.
struct LogLine {
  var at: Date
  var severity: LogSeverity
  var message: String
  var attributes: [Attribute]
  /// The operation the line was logged in, when one ran: 32 lowercase hex digits.
  var traceID: String?
  /// 16 lowercase hex digits.
  var spanID: String?
  /// The place in `records` of the problem (a report or an operation) the line is sent as the context of: it counts
  /// nothing.
  var contextOf: Int?
}

enum LogSeverity: String {
  case info, warn, error, fatal
}

/// A key the app names and its value.
struct Attribute {
  var key: String
  var value: String
}

/// A named piece of the app's work, `Vigil.operation` to its `end`: a sampled install sends each; one not sampled
/// sends a failed one, or one past its budget, once a launch for its name.
struct Operation {
  var name: String
  /// 32 lowercase hex digits.
  var traceID: String
  /// 16 lowercase hex digits.
  var spanID: String
  var parentSpanID: String?
  var start: Date
  var durationMs: Int64
  var outcome: OperationOutcome
  /// Why it failed: nil when it did not.
  var reason: String?
  var attributes: [Attribute]
  /// How many times the operation was sent for in the launch: a failure sent once a launch counts the rest here.
  var count: Int
}

enum OperationOutcome: String {
  case ok, failed
}

/// An error the app logged through the SDK at or above the launch's `threshold`: sent once a launch for each site, so
/// a loop that logs one error a hundred times is one report. The line itself is a line record too.
struct LoggedError {
  var at: Date
  /// At or above the launch's `threshold`: the server refuses one under it.
  var severity: LogSeverity
  var message: String
  /// How many times the site logged at or above the threshold in the launch: shown, and counted in nothing.
  var count: Int
  var site: LogSite
}

/// Where in the app's code the error was logged.
enum LogSite {
  case swift(SwiftSite)
  case jvm(JVMSite)
}

/// `#fileID`, `#function` and `#line` at the call of `Vigil.log`, which a wrapper of the app's forwards.
struct SwiftSite {
  var fileID: String
  var function: String
  var line: Int
}

/// The stack of the call of `Vigil.log`, innermost first, past the SDK's own frames: at most 8, so a wrapper of the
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
