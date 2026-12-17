public import Domain
import Foundation
import OneSQLite
import VigilWire

/// The JSON a stored enum's column holds, through the one encoder.
func storedJSON(_ value: some Encodable) throws -> String {
  String(decoding: try OneRPCWire.encoder.encode(value), as: UTF8.self)
}

extension WriteTx {
  /// Stores a batch's id, or answers false when the project's batch is stored already.
  public func insertBatch(project: ProjectID, batchID: String, at now: Timestamp) throws -> Bool {
    try db.execute(
      """
      INSERT INTO batches (project_id, batch_id, received_at)
      VALUES (\(project.rawValue), \(batchID), \(now.rawValue))
      ON CONFLICT DO NOTHING
      """) > 0
  }

  /// The project's service of the name, with its settings, adding it with the initial ones: a service is made by the first record
  /// or registration that names it, its kind told by its name (`ServiceKind(named:)`).
  public func ensureService(project: ProjectID, name: String) throws -> StoredService {
    try db.execute(
      """
      INSERT INTO services (project_id, name, kind, settings)
      VALUES (\(project.rawValue), \(name), \(ServiceKind(named: name).rawValue),
      \(try storedJSON(ServiceSettings.initial)))
      ON CONFLICT DO NOTHING
      """)
    guard let held = try read.service(project: project, name: name) else {
      preconditionFailure("the service was inserted or held in this transaction")
    }
    return held
  }

  /// The release's id, adding the release, and the debug ids it did not hold yet.
  public func release(
    service: ServiceID, version: String, build: String, debugIDs: [DebugID]
  ) throws -> ReleaseID {
    let held: Int64? = try db.value(
      """
      SELECT id FROM releases
      WHERE service_id = \(service.rawValue) AND version = \(version) AND build = \(build)
      """)
    let id = ReleaseID(
      rawValue: try held
        ?? db.insert(
          """
          INSERT INTO releases (service_id, version, build, debug_ids)
          VALUES (\(service.rawValue), \(version), \(build), \(try storedJSON([NamedDebugID]())))
          """))
    try addDebugIDs(debugIDs.map { NamedDebugID($0, binary: nil) }, to: id)
    return id
  }

  /// Records the binaries a launch of the release listed as the app's own, once: every launch of a build lists the
  /// same.
  public func setAppBinaries(_ binaries: [String], of release: ReleaseID) throws {
    try db.execute(
      """
      UPDATE releases SET app_binaries = \(try storedJSON(binaries)) WHERE id = \(release.rawValue)
      AND app_binaries IS NULL
      """)
  }

  /// Adds a production install of the release, by its digest (`installDigest`), while it has fewer than
  /// `liveInstalls`, the rule's whole need, answering how many distinct ones it then has; nil when the install was
  /// not added.
  public func addInstall(_ digest: Int64, to release: ReleaseID) throws -> Int? {
    let added = try db.execute(
      """
      INSERT INTO release_installs (release_id, install) SELECT \(release.rawValue), \(digest)
      WHERE (SELECT COUNT(*) FROM release_installs WHERE release_id = \(release.rawValue)) < \(liveInstalls)
      ON CONFLICT DO NOTHING
      """)
    guard added > 0 else { return nil }
    return try db.value(
      """
      SELECT COUNT(*) FROM release_installs WHERE release_id = \(release.rawValue)
      """)
      ?? 0
  }

  /// Makes the release a deploy at `now`, after its service's latest deploy.
  public func insertDeploy(
    of release: ReleaseID, at now: Timestamp, range: CommitRange, verification: Verification
  ) throws -> DeployID {
    let previous: DeployID? = try db.row(
      """
      SELECT deploys.id FROM deploys JOIN releases ON releases.id = deploys.release_id
      WHERE releases.service_id = (SELECT service_id FROM releases WHERE id = \(release.rawValue))
      ORDER BY deploys.at DESC, deploys.id DESC LIMIT 1
      """)?.raw("id")
    let id = try db.insert(
      """
      INSERT INTO deploys (release_id, at, previous_id, range, verification)
      VALUES (\(release.rawValue), \(now.rawValue), \(previous?.rawValue), \(try storedJSON(range)),
      \(try storedJSON(verification)))
      """)
    return DeployID(rawValue: id)
  }

  /// Counts a session of the release in the minute `now` falls in: one sampled, and its weight.
  public func countSession(
    service: ServiceID, release: ReleaseID, at now: Timestamp, weight: Estimated
  ) throws {
    try db.execute(
      """
      INSERT INTO session_minutes (service_id, release_id, minute, sessions_sampled, sessions_estimated,
      crashed_sampled, crashed_estimated)
      VALUES (\(service.rawValue), \(release.rawValue), \(now.minute), 1, \(weight.weight), 0, 0) ON CONFLICT
      DO UPDATE SET sessions_sampled = sessions_sampled + 1,
      sessions_estimated = sessions_estimated + excluded.sessions_estimated
      """)
  }

  /// Stores a line as a row at its own time by the instance's clock, with its weight: 1/rate for a sampled install's,
  /// 0 for one sent as a problem's context (`contextOf`), which counts nothing.
  public func insertLine(
    _ line: Line, weight: Estimated, contextOf: StoredContext?, service: ServiceID,
    release: ReleaseID, instance: String, receivedAt: Timestamp
  ) throws {
    let (report, operation): (ReportID?, OperationID?) =
      switch contextOf {
      case .report(let id)?: (id, nil)
      case .operation(let id)?: (nil, id)
      case nil: (nil, nil)
      }
    try db.execute(
      """
      INSERT INTO lines (service_id, release_id, instance, at, received_at, severity, message, attributes,
      trace_id, span_id, weight, context_of_report, context_of_operation)
      VALUES (\(service.rawValue), \(release.rawValue), \(instance), \(line.at.rawValue), \(receivedAt.rawValue),
      \(line.severity.rawValue), \(line.message), \(try storedJSON(line.attributes)), \(line.span?.traceID),
      \(line.span?.spanID), \(weight.weight), \(report?.rawValue), \(operation?.rawValue))
      """)
  }

  /// Stores an operation with its weight and whether its install was sampled, or answers nil when its trace's span
  /// is stored already. An app's operation is a root, and its origin the app's own service.
  public func insertOperation(
    _ operation: StoredOperationInput, service: ServiceID, release: ReleaseID, instance: String,
    receivedAt: Timestamp
  ) throws -> OperationID? {
    let id: Int64? = try db.value(
      """
      INSERT INTO operations (service_id, release_id, instance, trace_id, span_id, parent_span_id, name,
      started_at, received_at, duration_us, outcome, reason, attributes, count, weight, sampled,
      origin_service_id, is_root)
      VALUES (\(service.rawValue), \(release.rawValue), \(instance), \(operation.span.traceID),
      \(operation.span.spanID), \(operation.parentSpanID), \(operation.name), \(operation.startedAt.rawValue),
      \(receivedAt.rawValue), \(operation.durationMicroseconds), \(operation.outcome.rawValue),
      \(operation.reason), \(try storedJSON(operation.attributes)), \(operation.count), \(operation.weight.weight),
      \(operation.sampled), \(operation.origin.rawValue), \(operation.isRoot))
      ON CONFLICT (trace_id, span_id) DO NOTHING RETURNING id
      """)
    return id.map(OperationID.init(rawValue:))
  }

  /// Stores a report waiting for the worker, answering its id, or nil when its dedupe key is stored already.
  /// `loggedAt` is a logged error's own time, the client's.
  public func insertReport(
    service: ServiceID, release: ReleaseID, instance: String, at now: Timestamp, kind: ReportKind,
    dedupeKey: String, loggedAt: Timestamp?, blobKey: String, launch: ReportLaunch
  ) throws -> ReportID? {
    let id: Int64? = try db.value(
      """
      INSERT INTO reports (service_id, release_id, instance, received_at, kind, dedupe_key,
      logged_at, blob_key, symbolication, launch)
      VALUES (\(service.rawValue), \(release.rawValue), \(instance), \(now.rawValue), \(kind.rawValue),
      \(dedupeKey), \(loggedAt?.rawValue), \(blobKey), \(sql: waitingLiteral), \(try storedJSON(launch)))
      ON CONFLICT (dedupe_key) DO NOTHING RETURNING id
      """)
    return id.map(ReportID.init(rawValue:))
  }
}

/// The stored problem a line was sent as the context of.
public enum StoredContext: Equatable, Sendable {
  case report(ReportID)
  case operation(OperationID)
}

/// An operation as it is stored: what the batch said of it, with what ingest decided of its weight.
public struct StoredOperationInput: Equatable, Sendable {
  public var name: String
  public var span: SpanRef
  public var parentSpanID: String?
  public var startedAt: Timestamp
  public var durationMicroseconds: Int64
  public var outcome: OperationOutcome
  public var reason: String?
  public var attributes: [Attribute]
  public var count: Int
  public var weight: Estimated
  public var sampled: Bool
  public var origin: ServiceID
  public var isRoot: Bool

  public init(
    name: String, span: SpanRef, parentSpanID: String?, startedAt: Timestamp,
    durationMicroseconds: Int64, outcome: OperationOutcome, reason: String?,
    attributes: [Attribute], count: Int, weight: Estimated, sampled: Bool, origin: ServiceID,
    isRoot: Bool
  ) {
    self.name = name
    self.span = span
    self.parentSpanID = parentSpanID
    self.startedAt = startedAt
    self.durationMicroseconds = durationMicroseconds
    self.outcome = outcome
    self.reason = reason
    self.attributes = attributes
    self.count = count
    self.weight = weight
    self.sampled = sampled
    self.origin = origin
    self.isRoot = isRoot
  }
}

extension ReadTx {
  /// The binaries a launch of the release listed as the app's own, nil when none of its launches has.
  public func appBinaries(of release: ReleaseID) throws -> [String]? {
    try db.value("SELECT app_binaries FROM releases WHERE id = \(release.rawValue)").map {
      try decoded([String].self, $0)
    }
  }

  /// The reports the worker has not read.
  public func waitingReports() throws -> Int {
    try db.value(
      """
      SELECT COUNT(*) FROM reports WHERE symbolication = \(sql: waitingLiteral)
      """) ?? 0
  }

  /// The reports whose read failed, each read again when due.
  public func failedReports() throws -> Int {
    try db.value("SELECT COUNT(*) FROM reports WHERE next_try_at IS NOT NULL") ?? 0
  }

  /// The release's reports since `since` the worker has not read, or whose read failed, of production launches: a
  /// debug launch's report counts toward no rule, so its read holds no verdict back.
  public func unreadReports(release: ReleaseID, since: Timestamp) throws -> Int {
    try db.value(
      """
      SELECT COUNT(*) FROM reports WHERE release_id = \(release.rawValue) AND received_at >= \(since.rawValue)
      AND (symbolication = \(sql: waitingLiteral) OR next_try_at IS NOT NULL)
      AND json_extract(launch, '$.counts')
      """) ?? 0
  }
}
