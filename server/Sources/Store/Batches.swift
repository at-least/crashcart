import CrashcartWire
public import Domain
import Foundation
import OneDB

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

  /// The release's id, adding the release, and the debug ids it did not hold yet.
  public func release(
    project: ProjectID, version: String, build: String, debugIDs: [DebugID]
  ) throws -> ReleaseID {
    let held: Int64? = try db.value(
      """
      SELECT id FROM releases
      WHERE project_id = \(project.rawValue) AND version = \(version) AND build = \(build)
      """)
    let id = ReleaseID(
      rawValue: try held
        ?? db.insert(
          """
          INSERT INTO releases (project_id, version, build, debug_ids, installs)
          VALUES (\(project.rawValue), \(version), \(build), \(try storedJSON([NamedDebugID]())), 0)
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
  /// `maxCountedInstalls`, answering how many distinct ones it then has; nil when the install was not added.
  public func addInstall(_ digest: Int64, to release: ReleaseID) throws -> Int? {
    let added = try db.execute(
      """
      INSERT INTO release_installs (release_id, install) SELECT \(release.rawValue), \(digest)
      WHERE (SELECT installs FROM releases WHERE id = \(release.rawValue)) < \(maxCountedInstalls)
      ON CONFLICT DO NOTHING
      """)
    guard added > 0 else { return nil }
    try db.execute(
      "UPDATE releases SET installs = installs + 1 WHERE id = \(release.rawValue)")
    return try read.installs(of: release)
  }

  /// Makes the release a deploy at `now`, after the project's latest deploy.
  public func insertDeploy(
    of release: ReleaseID, project: ProjectID, at now: Timestamp, range: CommitRange,
    verification: Verification
  ) throws -> DeployID {
    let previous: DeployID? = try db.row(
      """
      SELECT deploys.id FROM deploys JOIN releases ON releases.id = deploys.release_id
      WHERE releases.project_id = \(project.rawValue) ORDER BY deploys.at DESC, deploys.id DESC LIMIT 1
      """)?.raw("id")
    let id = try db.insert(
      """
      INSERT INTO deploys (release_id, at, previous_id, range, round_from, verification, earlier_verdicts)
      VALUES (\(release.rawValue), \(now.rawValue), \(previous?.rawValue), \(try storedJSON(range)),
      \(now.rawValue), \(try storedJSON(verification)), \(try storedJSON([EarlierVerdict]())))
      """)
    return DeployID(rawValue: id)
  }

  /// Counts a session of the release in the minute `now` falls in.
  public func countSession(project: ProjectID, release: ReleaseID, at now: Timestamp) throws {
    try db.execute(
      """
      INSERT INTO session_minutes (project_id, release_id, minute, sessions, crashed)
      VALUES (\(project.rawValue), \(release.rawValue), \(now.minute), 1, 0) ON CONFLICT
      DO UPDATE SET sessions = sessions + 1
      """)
  }

  public func insertLines(
    project: ProjectID, release: ReleaseID, install: String, from: Timestamp, to: Timestamp,
    receivedAt: Timestamp, blobKey: String
  ) throws {
    try db.execute(
      """
      INSERT INTO lines (project_id, release_id, install_id, "from", "to", received_at, blob_key)
      VALUES (\(project.rawValue), \(release.rawValue), \(install), \(from.rawValue), \(to.rawValue),
      \(receivedAt.rawValue), \(blobKey))
      """)
  }

  /// Stores a report waiting for the worker, or answers false when its dedupe key is stored already.
  public func insertReport(
    project: ProjectID, release: ReleaseID, install: String, at now: Timestamp, kind: ReportKind,
    dedupeKey: String, blobKey: String, launch: ReportLaunch
  ) throws -> Bool {
    try db.execute(
      """
      INSERT INTO reports (project_id, release_id, install_id, received_at, kind, dedupe_key,
      blob_key, symbolication, launch)
      VALUES (\(project.rawValue), \(release.rawValue), \(install), \(now.rawValue), \(kind.rawValue),
      \(dedupeKey), \(blobKey), \(sql: waitingLiteral), \(try storedJSON(launch)))
      ON CONFLICT (dedupe_key) DO NOTHING
      """) > 0
  }
}

extension ReadTx {
  /// The release's distinct production installs, counted to `maxCountedInstalls`.
  public func installs(of release: ReleaseID) throws -> Int {
    guard
      let installs: Int = try db.value(
        "SELECT installs FROM releases WHERE id = \(release.rawValue)")
    else { throw StoreError.noRelease(release) }
    return installs
  }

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
