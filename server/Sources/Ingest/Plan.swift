import Crypto
public import Domain
public import Foundation
import Reports
public import VigilWire

/// What tells one of a release's installs from another while the release is kept, which is past `keptDays`: the first
/// 8 bytes of the SHA-256 of both ids. It names no install, and an install's digests of two releases show nothing in
/// common.
public func installDigest(_ install: String, of release: ReleaseID) -> Int64 {
  let digest = SHA256.hash(data: Data("\(release.rawValue):\(install)".utf8))
  return digest.prefix(8).reduce(0) { $0 << 8 | Int64($1) }
}

/// A release as the client names it.
public struct ReleaseName: Hashable, Sendable {
  public var version: String
  public var build: String

  public init(version: String, build: String) {
    self.version = version
    self.build = build
  }
}

/// What storing a batch writes, decided from the batch alone.
public struct IngestPlan: Equatable, Sendable {
  public var batchID: String
  public var instance: String
  /// The app's service, named by the launch's platform.
  public var service: AppPlatform
  public var release: ReleaseName
  /// Only `production` counts toward deploys, sessions and rules.
  public var counts: Bool
  /// A counted batch that is its launch's first: the launch's session.
  public var startsSession: Bool
  /// The launch's debug ids of the app's own, sorted.
  public var debugIDs: [DebugID]
  /// The lines in time order.
  public var lines: [Line]
  /// The first line's time and the last's, when there are lines.
  public var lineTimes: ClosedRange<Timestamp>?
  public var reports: [PlannedReport]
  /// The lines of a severity this build does not know, skipped and counted in the batch's journal line.
  public var unreadable: Int
  /// What each report's launch said of where it ran.
  public var launch: ReportLaunch
}

public struct PlannedReport: Equatable, Sendable {
  public var kind: ReportKind
  /// The release the report names: an exit record's planted one, a diagnostic's own; the launch's when it names none.
  public var release: ReleaseName
  /// An exit record is (install, pid, time); a diagnostic is its payload's SHA-256.
  public var dedupeKey: String
  /// The body to store: the exit record as the server keeps it, the diagnostic's payload as Apple wrote it.
  public var body: Data
  /// A logged error's own time, the client's: its install's lines are read back from it. Nil for a platform's report,
  /// which a later launch sends and whose lines are read back from its arrival.
  public var loggedAt: Timestamp?
}

/// Why a batch is refused: answered 400, which tells the SDK to drop it. `parameter` is the field's path in the batch,
/// as its JSON names it (`logs[3].at`).
public enum IngestRefusal: Error, Equatable, Sendable {
  case notAUUID(parameter: String, value: String)
  /// A time past what the server counts in (Int64 microseconds). OneRPC refuses one in a body before it, so only a
  /// batch made in Swift meets it.
  case timeOutOfRange(parameter: String, date: Date)
  /// A field no batch is counted without, sent as "".
  case empty(parameter: String)
  case notBase64(parameter: String)
  /// A number the platform keeps in 32 bits (Android's reason, status, importance and pid) past them.
  case notInt32(parameter: String, value: Int)
  /// A logged error of a severity that is no error's.
  case notAnError(parameter: String, severity: String)
}

public func plan(_ batch: API.SendBatch.Input) throws(IngestRefusal) -> IngestPlan {
  let launch = batch.launch
  for (parameter, value) in [("launch.version", launch.version), ("launch.build", launch.build)]
  where value.isEmpty {
    throw .empty(parameter: parameter)
  }
  let release = ReleaseName(version: launch.version, build: launch.build)
  let instance = try lowercaseUUID(launch.installID, parameter: "launch.installID")
  let counts = launch.environment == .production
  let debugIDs: [DebugID]
  let appBinaries: [String]
  let service: AppPlatform
  switch launch.platform {
  case .ios(let build):
    let executable = try lowercaseUUID(
      build.executableUUID, parameter: "launch.platform.ios.executableUUID")
    debugIDs = [DebugID(kind: .machO, id: executable)]
    appBinaries = build.appBinaries
    service = .ios
  case .android(let build):
    debugIDs = build.r8MapID.map { [DebugID(kind: .r8Mapping, id: $0)] } ?? []
    appBinaries = []
    service = .android
  }
  var lines: [Line] = []
  var unreadable = 0
  for (index, log) in batch.logs.enumerated() {
    let at = try milliseconds(log.at, parameter: "logs[\(index)].at")
    guard let severity = Severity(rawValue: log.severity.rawValue) else {
      unreadable += 1
      continue
    }
    lines.append(Line(atMilliseconds: at, severity: severity, message: log.message))
  }
  var reports: [PlannedReport] = []
  for (index, report) in batch.reports.enumerated() {
    switch report {
    case .androidExit(let exit):
      let stored = try stored(exit, parameter: "reports[\(index)].androidExit")
      reports.append(planExit(kept(stored), instance: instance, launchRelease: release))
    case .metricKitDiagnostic(let diagnostic):
      reports.append(planDiagnostic(diagnostic.payloadJSON, launchRelease: release))
    case .loggedError(let logged):
      let parameter = "reports[\(index)].loggedError"
      let kept = try stored(logged, parameter: parameter)
      reports.append(
        PlannedReport(
          kind: .loggedError, release: release,
          dedupeKey: "logged:\(instance):\(batch.batchID.lowercased()):\(index)",
          body: encoded(kept), loggedAt: Timestamp(clampingMilliseconds: kept.atMilliseconds)))
    }
  }
  let ordered = lines.enumerated().sorted {
    ($0.element.atMilliseconds, $0.offset) < ($1.element.atMilliseconds, $1.offset)
  }
  .map(\.element)
  var lineTimes: ClosedRange<Timestamp>?
  if let first = ordered.first.flatMap({ Timestamp(exactMilliseconds: $0.atMilliseconds) }),
    let last = ordered.last.flatMap({ Timestamp(exactMilliseconds: $0.atMilliseconds) })
  {
    lineTimes = first...last
  }
  return IngestPlan(
    batchID: try lowercaseUUID(batch.batchID, parameter: "batchID"), instance: instance,
    service: service, release: release, counts: counts, startsSession: counts && batch.launchStart,
    debugIDs: debugIDs, lines: ordered, lineTimes: lineTimes, reports: reports,
    unreadable: unreadable,
    launch: ReportLaunch(
      counts: counts, osVersion: launch.osVersion, deviceModel: launch.deviceModel,
      appBinaries: appBinaries))
}

/// A UUID the SDK wrote, in the lowercase the server keeps every id in.
private func lowercaseUUID(_ text: String, parameter: String) throws(IngestRefusal) -> String {
  guard let uuid = UUID(uuidString: text) else {
    throw .notAUUID(parameter: parameter, value: text)
  }
  return uuid.uuidString.lowercased()
}

/// A time as the milliseconds since the epoch the server counts in.
private func milliseconds(_ date: Date, parameter: String) throws(IngestRefusal) -> Int64 {
  guard let milliseconds = Int64(exactly: (date.timeIntervalSince1970 * 1000).rounded()),
    Timestamp(exactMilliseconds: milliseconds) != nil
  else {
    throw .timeOutOfRange(parameter: parameter, date: date)
  }
  return milliseconds
}

/// The exit record as the server keeps it, `parameter` naming it in the batch: its time in milliseconds, its trace
/// decoded and its numbers in Android's 32 bits.
private func stored(_ exit: API.AndroidExit, parameter: String) throws(IngestRefusal) -> AndroidExit
{
  func int32(_ value: Int, _ field: String) throws(IngestRefusal) -> Int32 {
    guard let narrow = Int32(exactly: value) else {
      throw .notInt32(parameter: "\(parameter).\(field)", value: value)
    }
    return narrow
  }
  var trace: Data?
  if let text = exit.traceBase64 {
    guard let bytes = Data(base64Encoded: text) else {
      throw .notBase64(parameter: "\(parameter).traceBase64")
    }
    trace = bytes
  }
  return AndroidExit(
    releaseVersion: exit.releaseVersion, releaseBuild: exit.releaseBuild,
    reason: try int32(exit.reason, "reason"), status: try int32(exit.status, "status"),
    importance: try int32(exit.importance, "importance"), pssKB: exit.pssKB, rssKB: exit.rssKB,
    atMilliseconds: try milliseconds(exit.at, parameter: "\(parameter).at"),
    description: exit.description, processName: exit.processName, pid: try int32(exit.pid, "pid"),
    trace: trace, javaStackTrace: exit.javaStackTrace)
}

/// The logged error as the server keeps it, `parameter` naming it in the batch.
private func stored(_ logged: API.LoggedError, parameter: String) throws(IngestRefusal)
  -> LoggedError
{
  guard let severity = Severity(rawValue: logged.severity.rawValue),
    severity == .error || severity == .fatal
  else {
    throw .notAnError(parameter: "\(parameter).severity", severity: logged.severity.rawValue)
  }
  let site: LoggedError.Site
  switch logged.site {
  case .swift(let swift):
    site = .swift(SourceFrame(fileID: swift.fileID, function: swift.function, line: swift.line))
  case .jvm(let jvm):
    guard !jvm.frames.isEmpty else {
      throw .empty(parameter: "\(parameter).site.jvm.frames")
    }
    // Java writes an unknown line as a negative number
    site = .jvm(
      jvm.frames.map {
        LoggedError.JVMFrame(
          className: $0.className, method: $0.method, file: $0.file,
          line: $0.line.flatMap { $0 >= 0 ? $0 : nil })
      })
  }
  return LoggedError(
    atMilliseconds: try milliseconds(logged.at, parameter: "\(parameter).at"),
    severity: severity, message: logged.message, site: site)
}

/// A body the server keeps: plain values, which always encode.
private func encoded(_ value: some Encodable) -> Data {
  do {
    return try OneRPCWire.encoder.encode(value)
  } catch {
    preconditionFailure("a kept body always encodes, its fields plain values: \(error)")
  }
}

private func planExit(_ exit: AndroidExit, instance: String, launchRelease: ReleaseName)
  -> PlannedReport
{
  var release = launchRelease
  if let version = exit.releaseVersion, let build = exit.releaseBuild {
    release = ReleaseName(version: version, build: build)
  }
  let body: Data
  do {
    body = try OneRPCWire.encoder.encode(exit)
  } catch {
    preconditionFailure("an exit record always encodes, its fields plain values: \(error)")
  }
  return PlannedReport(
    kind: .androidExit, release: release,
    dedupeKey: "exit:\(instance):\(exit.pid):\(exit.atMilliseconds)", body: body, loggedAt: nil)
}

/// The fields of a MetricKit payload ingest reads: the app version and build its first diagnostic names.
private struct DiagnosticPayload: Decodable {
  struct Diagnostic: Decodable {
    struct MetaData: Decodable {
      var appVersion: String?
      var appBuildVersion: String?
    }
    var diagnosticMetaData: MetaData?
  }
  var crashDiagnostics: [Diagnostic]?
  var hangDiagnostics: [Diagnostic]?
  var cpuExceptionDiagnostics: [Diagnostic]?
  var diskWriteExceptionDiagnostics: [Diagnostic]?
  var appLaunchDiagnostics: [Diagnostic]?

  var release: ReleaseName? {
    let all = [
      crashDiagnostics, hangDiagnostics, cpuExceptionDiagnostics, diskWriteExceptionDiagnostics,
      appLaunchDiagnostics,
    ].compactMap { $0 }.flatMap { $0 }
    for diagnostic in all {
      if let version = diagnostic.diagnosticMetaData?.appVersion,
        let build = diagnostic.diagnosticMetaData?.appBuildVersion
      {
        return ReleaseName(version: version, build: build)
      }
    }
    return nil
  }
}

private func planDiagnostic(_ payloadJSON: String, launchRelease: ReleaseName) -> PlannedReport {
  let body = Data(payloadJSON.utf8)
  // a payload whose fields cannot be read is still stored: the worker reports what it cannot read
  let named = (try? JSONDecoder().decode(DiagnosticPayload.self, from: body))?.release
  let digest = lowercaseHex(SHA256.hash(data: body))
  return PlannedReport(
    kind: .metricKitDiagnostic, release: named ?? launchRelease, dedupeKey: "diagnostic:\(digest)",
    body: body, loggedAt: nil)
}
