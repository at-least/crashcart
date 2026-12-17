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

  /// The project's service of the name, adding it with the initial settings: a service is made by the first record
  /// or registration that names it, its kind told by its name (`ServiceKind(named:)`).
  public func ensureService(project: ProjectID, name: String) throws -> ServiceID {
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
    return held.id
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

  /// Stores a batch's lines as rows, each at its own time by the instance's clock.
  public func insertLines(
    _ lines: [Line], service: ServiceID, release: ReleaseID, instance: String,
    receivedAt: Timestamp
  ) throws {
    for line in lines {
      try db.execute(
        """
        INSERT INTO lines (service_id, release_id, instance, at, received_at, severity, message)
        VALUES (\(service.rawValue), \(release.rawValue), \(instance),
        \(line.at.rawValue), \(receivedAt.rawValue),
        \(line.severity.rawValue), \(line.message))
        """)
    }
  }

  /// Stores a report waiting for the worker, or answers false when its dedupe key is stored already. `loggedAt` is a
  /// logged error's own time, the client's.
  public func insertReport(
    service: ServiceID, release: ReleaseID, instance: String, at now: Timestamp, kind: ReportKind,
    dedupeKey: String, loggedAt: Timestamp?, blobKey: String, launch: ReportLaunch
  ) throws -> Bool {
    try db.execute(
      """
      INSERT INTO reports (service_id, release_id, instance, received_at, kind, dedupe_key,
      logged_at, blob_key, symbolication, launch)
      VALUES (\(service.rawValue), \(release.rawValue), \(instance), \(now.rawValue), \(kind.rawValue),
      \(dedupeKey), \(loggedAt?.rawValue), \(blobKey), \(sql: waitingLiteral), \(try storedJSON(launch)))
      ON CONFLICT (dedupe_key) DO NOTHING
      """) > 0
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

  /// The release's reports since `since` the worker has not read, or whose read failed.
  public func unreadReports(release: ReleaseID, since: Timestamp) throws -> Int {
    try db.value(
      """
      SELECT COUNT(*) FROM reports WHERE release_id = \(release.rawValue) AND received_at >= \(since.rawValue)
      AND (symbolication = \(sql: waitingLiteral) OR next_try_at IS NOT NULL)
      """) ?? 0
  }
}
