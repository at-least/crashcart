// The API the SDKs send to: OneRPC reads this folder as syntax and writes CrashcartWire's API.generated.swift, the
// server's handlers and the Android SDK's Api.generated.kt from it (server/Gate's GenerateAPI). No target compiles it.
// A field added to a batch is written `T?`: installed apps do not send it, and a batch without any other is refused.
import Foundation

/// A batch of one launch, sent with the project's ingest key: answered `{}` once stored, or once stored before (the
/// same `batchID`).
enum SendBatch: SignedIn {
  struct Input {
    /// A lowercase UUID the SDK gives the batch when it seals it: a batch sent again is stored once.
    var batchID: String
    var launch: Launch
    /// The launch's first batch: the server counts a session by it.
    var launchStart: Bool
    var logs: [Log]
    var androidExits: [AndroidExit]
    var metricKitDiagnostics: [MetricKitDiagnostic]
  }

  struct Output {}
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
  /// Only this platform's fields are set; `iosAppBinaries` is empty on Android.
  var platform: Platform
  /// The executable's LC_UUID, lowercase.
  var iosExecutableUUID: String?
  /// The bundle's binaries, since a MetricKit frame names its binary but not whose it is.
  var iosAppBinaries: [String]
  /// The R8 map id, for a build R8 processed.
  var androidR8MapID: String?
}

/// Where the build runs. Only `production` counts.
enum Environment: String {
  case debug, testflight, production
}

enum Platform: String {
  case ios, android
}

/// A line the app logged through the SDK.
struct Log {
  var at: Date?
  var severity: LogSeverity
  var message: String
}

enum LogSeverity: String {
  case info, warn, error, fatal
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
  var at: Date?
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
