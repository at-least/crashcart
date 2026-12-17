import Budget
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
  /// A counted batch that is its sampled launch's first: the launch's session.
  public var startsSession: Bool
  /// Whether the install was in the sample, and the rate it was decided at: the store checks the rate is one its
  /// service holds, which the plan cannot know.
  public var sampled: Bool
  public var rate: SamplingRate
  /// The launch's debug ids of the app's own, sorted.
  public var debugIDs: [DebugID]
  /// The lines in time order.
  public var lines: [PlannedLine]
  public var operations: [PlannedOperation]
  public var reports: [PlannedReport]
  /// The lines of a severity this build does not know, skipped and counted in the batch's journal line.
  public var unreadable: Int
  /// What each report's launch said of where it ran.
  public var launch: ReportLaunch
}

/// The problem a line or an operation was sent as the context of: its place in the plan's `reports` or
/// `operations`.
public enum ContextTarget: Equatable, Sendable {
  case report(Int)
  case operation(Int)
}

public struct PlannedLine: Equatable, Sendable {
  public var line: Line
  /// Nil for a line a sampled install sent of itself.
  public var contextOf: ContextTarget?
  /// 1/rate for a sampled install's line, 0 for one sent as a problem's context, which counts nothing (6.1).
  public var weight: Estimated

  public init(line: Line, contextOf: ContextTarget?, weight: Estimated) {
    self.line = line
    self.contextOf = contextOf
    self.weight = weight
  }
}

/// An operation's weight, set once at ingest (6.1): 1 for a problem (a failed one, one past its budget, or any an
/// install outside the sample sent, which sends problems alone: one this server's budget does not find past it was
/// past the budget the install held, which `service set` may have changed since), and 1/rate for a sampled one that
/// is no problem. An app's operation is never sent as a problem's context.
public func weight(
  of operation: PlannedOperation, sampled: Bool, rate: SamplingRate, budget: OperationBudget?
) -> Estimated {
  let pastBudget =
    budget.map { operation.durationMicroseconds > microseconds(milliseconds: $0.milliseconds) }
    ?? false
  if !sampled || operation.outcome == .failed || pastBudget {
    return Estimated(weight: 1)
  }
  return Estimated(sampledAt: rate)
}

public struct PlannedOperation: Equatable, Sendable {
  public var name: String
  public var span: SpanRef
  public var parentSpanID: String?
  public var startedAt: Timestamp
  public var durationMicroseconds: Int64
  public var outcome: OperationOutcome
  /// Why it failed; nil when it did not, or the SDK said no reason.
  public var reason: String?
  public var attributes: [Attribute]
  /// How many times it was sent for in the launch: shown, counted in nothing.
  public var count: Int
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
/// as its JSON names it (`records[3].line.at`).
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
  /// A logged error under the threshold the launch sent it at.
  case underTheThreshold(parameter: String, severity: String, threshold: String)
  /// A sampling rate outside (0, 1].
  case notARate(parameter: String, value: Double)
  /// A rate the service has not held in the last two days (`rateHeldFor`): a forged rate would be a forged weight.
  case rateNotHeld(parameter: String, value: Double)
  /// A trace or span id that is not the lowercase hex digits of its length.
  case notAnID(parameter: String, value: String, hexDigits: Int)
  /// A line's span id without its trace id, or its trace id without its span id.
  case halfASpan(parameter: String)
  /// A count or a duration under the least it can be.
  case under(parameter: String, value: Int64, least: Int64)
  /// A line's `contextOf` that names no report or operation of the batch.
  case contextOfNoProblem(parameter: String, place: Int)
  /// A record sent as a problem's context by a sampled install, which sends every record of itself.
  case contextFromTheSample(parameter: String)
  /// A line of an install not sampled sent as no problem's context, which counts in no estimate.
  case outsideTheSample(parameter: String)
  /// A launch's first batch from an install not sampled, which counts no session.
  case sessionOutsideTheSample(parameter: String)
  /// A word of a closed set (a threshold, an outcome, a logged error's severity) this server does not know: what it
  /// would mean is not known.
  case unknownWord(parameter: String, value: String, known: [String])
}

/// How many hex digits a trace id and a span id are.
let traceIDDigits = 32
let spanIDDigits = 16

public func plan(_ batch: API.SendRecords.Input) throws(IngestRefusal) -> IngestPlan {
  let launch = batch.launch
  for (parameter, value) in [("launch.version", launch.version), ("launch.build", launch.build)]
  where value.isEmpty {
    throw .empty(parameter: parameter)
  }
  let release = ReleaseName(version: launch.version, build: launch.build)
  let instance = try lowercaseUUID(launch.installID, parameter: "launch.installID")
  guard let rate = SamplingRate(rawValue: launch.rate) else {
    throw .notARate(parameter: "launch.rate", value: launch.rate)
  }
  if batch.launchStart, !launch.sampled {
    throw .sessionOutsideTheSample(parameter: "launchStart")
  }
  guard let threshold = Severity(rawValue: launch.threshold.rawValue) else {
    throw .unknownWord(
      parameter: "launch.threshold", value: launch.threshold.rawValue,
      known: API.LogSeverity.known.map(\.rawValue))
  }
  let counts = launch.environment == .production
  let (service, debugIDs, appBinaries) = try program(launch.platform, parameter: "launch.platform")
  // a record's place in the batch, as `contextOf` names it, to its place among the plan's reports or operations
  var targets: [ContextTarget?] = Array(repeating: nil, count: batch.records.count)
  var reportCount = 0
  var operationCount = 0
  for (place, record) in batch.records.enumerated() {
    switch record {
    case .line:
      continue
    case .operation:
      targets[place] = .operation(operationCount)
      operationCount += 1
    case .androidExit, .metricKitDiagnostic, .loggedError:
      targets[place] = .report(reportCount)
      reportCount += 1
    }
  }
  var lines: [PlannedLine] = []
  var operations: [PlannedOperation] = []
  var reports: [PlannedReport] = []
  var unreadable = 0
  for (place, record) in batch.records.enumerated() {
    switch record {
    case .line(let log):
      let parameter = "records[\(place)].line"
      let at = try timestamp(log.at, parameter: "\(parameter).at")
      guard let severity = Severity(rawValue: log.severity.rawValue) else {
        unreadable += 1
        continue
      }
      var contextOf: ContextTarget?
      if let target = log.contextOf {
        guard !launch.sampled else {
          throw .contextFromTheSample(parameter: "\(parameter).contextOf")
        }
        // a line's own place holds no target, as no line is a problem
        guard targets.indices.contains(target), let problem = targets[target] else {
          throw .contextOfNoProblem(parameter: "\(parameter).contextOf", place: target)
        }
        contextOf = problem
      }
      if contextOf == nil, !launch.sampled {
        throw .outsideTheSample(parameter: parameter)
      }
      let span: SpanRef?
      switch (log.traceID, log.spanID) {
      case (nil, nil):
        span = nil
      case (let trace?, let spanID?):
        span = SpanRef(
          traceID: try hexID(trace, digits: traceIDDigits, parameter: "\(parameter).traceID"),
          spanID: try hexID(spanID, digits: spanIDDigits, parameter: "\(parameter).spanID"))
      case (nil, _):
        throw .halfASpan(parameter: "\(parameter).traceID")
      case (_, nil):
        throw .halfASpan(parameter: "\(parameter).spanID")
      }
      lines.append(
        PlannedLine(
          line: Line(
            at: at, severity: severity, message: log.message,
            attributes: log.attributes.map { Attribute(key: $0.key, value: $0.value) },
            span: span),
          contextOf: contextOf,
          weight: contextOf == nil ? Estimated(sampledAt: rate) : Estimated(weight: 0)))
    case .operation(let operation):
      operations.append(try planned(operation, place: place))
    case .androidExit(let exit):
      let stored = try stored(exit, parameter: "records[\(place)].androidExit")
      // the trace's own size: a tombstone's fields are a step each, at least 2 bytes apart
      var budget = WorkBudget(reading: stored.trace?.count ?? 0)
      reports.append(
        planExit(kept(stored, budget: &budget), instance: instance, launchRelease: release))
    case .metricKitDiagnostic(let diagnostic):
      reports.append(planDiagnostic(diagnostic.payloadJSON, launchRelease: release))
    case .loggedError(let logged):
      let parameter = "records[\(place)].loggedError"
      let kept = try stored(logged, threshold: threshold, parameter: parameter)
      reports.append(
        PlannedReport(
          kind: .loggedError, release: release,
          dedupeKey: "logged:\(instance):\(batch.batchID.lowercased()):\(place)",
          body: encoded(kept), loggedAt: Timestamp(clampingMilliseconds: kept.atMilliseconds)))
    }
  }
  let ordered = lines.enumerated().sorted {
    ($0.element.line.at, $0.offset) < ($1.element.line.at, $1.offset)
  }
  .map(\.element)
  return IngestPlan(
    batchID: try lowercaseUUID(batch.batchID, parameter: "batchID"), instance: instance,
    service: service, release: release, counts: counts,
    startsSession: counts && batch.launchStart, sampled: launch.sampled, rate: rate,
    debugIDs: debugIDs, lines: ordered, operations: operations, reports: reports,
    unreadable: unreadable,
    launch: ReportLaunch(
      counts: counts, osVersion: launch.osVersion, deviceModel: launch.deviceModel,
      appBinaries: appBinaries, sampledAt: launch.sampled ? rate : nil))
}

/// What a settings call writes: the install it names among its release's, when production.
public struct SettingsPlan: Equatable, Sendable {
  public var instance: String
  public var service: AppPlatform
  public var release: ReleaseName
  public var counts: Bool
}

public func plan(_ call: API.GetSettings.Input) throws(IngestRefusal) -> SettingsPlan {
  for (parameter, value) in [("version", call.version), ("build", call.build)]
  where value.isEmpty {
    throw .empty(parameter: parameter)
  }
  // the release's debug ids are its launches': a settings call says where to send, and names no binary
  let (service, _, _) = try program(call.platform, parameter: "platform")
  return SettingsPlan(
    instance: try lowercaseUUID(call.installID, parameter: "installID"), service: service,
    release: ReleaseName(version: call.version, build: call.build),
    counts: call.environment == .production)
}

/// The service a platform names, the debug ids of the app's own it says, and the app's binaries on iOS.
private func program(_ platform: API.Platform, parameter: String) throws(IngestRefusal) -> (
  AppPlatform, [DebugID], [String]
) {
  switch platform {
  case .ios(let build):
    let executable = try lowercaseUUID(
      build.executableUUID, parameter: "\(parameter).ios.executableUUID")
    return (.ios, [DebugID(kind: .machO, id: executable)], build.appBinaries)
  case .android(let build):
    return (.android, build.r8MapID.map { [DebugID(kind: .r8Mapping, id: $0)] } ?? [], [])
  }
}

private func planned(_ operation: API.Operation, place: Int) throws(IngestRefusal)
  -> PlannedOperation
{
  let parameter = "records[\(place)].operation"
  guard !operation.name.isEmpty else {
    throw .empty(parameter: "\(parameter).name")
  }
  guard operation.durationMs >= 0 else {
    throw .under(parameter: "\(parameter).durationMs", value: operation.durationMs, least: 0)
  }
  guard operation.count >= 1 else {
    throw .under(parameter: "\(parameter).count", value: Int64(operation.count), least: 1)
  }
  guard let outcome = OperationOutcome(rawValue: operation.outcome.rawValue) else {
    throw .unknownWord(
      parameter: "\(parameter).outcome", value: operation.outcome.rawValue,
      known: API.OperationOutcome.known.map(\.rawValue))
  }
  return PlannedOperation(
    name: operation.name,
    span: SpanRef(
      traceID: try hexID(
        operation.traceID, digits: traceIDDigits, parameter: "\(parameter).traceID"),
      spanID: try hexID(operation.spanID, digits: spanIDDigits, parameter: "\(parameter).spanID")),
    parentSpanID: try operation.parentSpanID.map { id throws(IngestRefusal) in
      try hexID(id, digits: spanIDDigits, parameter: "\(parameter).parentSpanID")
    },
    startedAt: try timestamp(operation.start, parameter: "\(parameter).start"),
    durationMicroseconds: microseconds(milliseconds: operation.durationMs),
    outcome: outcome, reason: outcome == .failed ? operation.reason : nil,
    attributes: operation.attributes.map { Attribute(key: $0.key, value: $0.value) },
    count: operation.count)
}

/// A duration the wire said in milliseconds, held to what Int64 microseconds can say.
private func microseconds(milliseconds: Int64) -> Int64 {
  let (product, overflow) = milliseconds.multipliedReportingOverflow(by: 1_000)
  return overflow ? .max : product
}

/// A trace or span id: exactly `digits` lowercase hex digits, as the W3C's `traceparent` writes them.
private func hexID(_ text: String, digits: Int, parameter: String) throws(IngestRefusal) -> String {
  guard text.utf8.count == digits,
    text.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
  else {
    throw .notAnID(parameter: parameter, value: text, hexDigits: digits)
  }
  return text
}

/// A UUID the SDK wrote, in the lowercase the server keeps every id in.
private func lowercaseUUID(_ text: String, parameter: String) throws(IngestRefusal) -> String {
  guard let uuid = UUID(uuidString: text) else {
    throw .notAUUID(parameter: parameter, value: text)
  }
  return uuid.uuidString.lowercased()
}

/// A time the wire said, at the millisecond it said, refused past what a `Timestamp` holds.
private func timestamp(_ date: Date, parameter: String) throws(IngestRefusal) -> Timestamp {
  Timestamp(rawValue: try milliseconds(date, parameter: parameter) * 1_000)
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
private func stored(_ logged: API.LoggedError, threshold: Severity, parameter: String)
  throws(IngestRefusal) -> LoggedError
{
  guard let severity = Severity(rawValue: logged.severity.rawValue) else {
    throw .unknownWord(
      parameter: "\(parameter).severity", value: logged.severity.rawValue,
      known: API.LogSeverity.known.map(\.rawValue))
  }
  guard severity >= threshold else {
    throw .underTheThreshold(
      parameter: "\(parameter).severity", severity: logged.severity.rawValue,
      threshold: threshold.rawValue)
  }
  guard logged.count >= 1 else {
    throw .under(parameter: "\(parameter).count", value: Int64(logged.count), least: 1)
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
    severity: severity, message: logged.message, count: logged.count, site: site)
}

/// A body the server keeps: plain values, which always encode.
private func encoded(_ value: some Encodable) -> Data {
  do {
    return try OneRPCWire.encoder.encode(value)
  } catch {
    preconditionFailure("a kept body always encodes, its fields plain values: \(error)")
  }
}

/// The release a report names itself, nil when it names none: a version or a build left out or empty, which no
/// registration could name either.
private func named(version: String?, build: String?) -> ReleaseName? {
  guard let version, let build, !version.isEmpty, !build.isEmpty else { return nil }
  return ReleaseName(version: version, build: build)
}

private func planExit(_ exit: AndroidExit, instance: String, launchRelease: ReleaseName)
  -> PlannedReport
{
  let release = named(version: exit.releaseVersion, build: exit.releaseBuild) ?? launchRelease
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
    return all.lazy.compactMap {
      named(
        version: $0.diagnosticMetaData?.appVersion, build: $0.diagnosticMetaData?.appBuildVersion)
    }.first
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
