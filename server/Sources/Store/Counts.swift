public import Domain
import Foundation
import OneSQLite

/// A row a write needs is gone (another process, `project delete`, removed it since it was read), or a read took too
/// long.
public enum StoreError: Error, Equatable, Sendable {
  case noRelease(ReleaseID)
  case noDeploy(DeployID)
  /// A read ran past its time limit and was interrupted.
  case timedOut(Duration)
  /// Every reader was held for the read's whole time limit, so it never ran.
  case noReader(waited: Duration)
  /// DATABASE_FAILS_WHILE's file is there: the tests' failing database.
  case failingByLever(path: String)
  /// No file is at the path a database is opened at.
  case noFile
  /// Something is at the path a new database is made at.
  case fileExists
  /// The file at the path is not SQLite's, or is empty.
  case notADatabase
  /// The database is of another schema than this code's: 0 of a file vigil did not make.
  case otherSchema(version: Int)
  /// A column holds no value of the type it stores.
  case unknownValue(column: String, type: String)
}

/// What one error adds to its group's counts, in the worker's transaction.
public struct CountedError: Sendable {
  public var group: GroupID
  /// The group's reports in the report's release, this one counted.
  public var inRelease: Int
}

extension WriteTx {
  /// The group of the fingerprint, adding it with `release` as the release of its first production report.
  public func group(
    service: ServiceID, fingerprint: String, title: String, outcome: Outcome, release: ReleaseID
  ) throws -> GroupID {
    try db.execute(
      """
      INSERT INTO groups (service_id, fingerprint, title, outcome, first_release_id)
      VALUES (\(service.rawValue), \(fingerprint), \(title), \(outcome.rawValue), \(release.rawValue))
      ON CONFLICT DO NOTHING
      """)
    guard
      let id: GroupID = try db.row(
        """
        SELECT id FROM groups WHERE service_id = \(service.rawValue) AND fingerprint = \(fingerprint)
        """)?.raw("id")
    else { preconditionFailure("the group was inserted or held in this transaction") }
    return id
  }

  public func countError(_ report: WaitingReport, in group: GroupID) throws -> CountedError {
    try db.execute(
      """
      UPDATE reports SET group_id = \(group.rawValue) WHERE id = \(report.id.rawValue)
      """)
    try db.execute(
      """
      INSERT INTO error_minutes (group_id, release_id, minute, count)
      VALUES (\(group.rawValue), \(report.releaseID.rawValue), \(report.receivedAt.minute), 1)
      ON CONFLICT DO UPDATE SET count = count + 1
      """)
    try db.execute(
      """
      INSERT INTO group_releases (group_id, release_id, events)
      VALUES (\(group.rawValue), \(report.releaseID.rawValue), 1)
      ON CONFLICT DO UPDATE SET events = events + 1
      """)
    let hour = report.receivedAt.hour
    try db.execute(
      """
      INSERT INTO group_installs (group_id, hour, instance) SELECT \(group.rawValue), \(hour), \(report.instance)
      WHERE (SELECT COUNT(*) FROM group_installs WHERE group_id = \(group.rawValue)
      AND hour = \(hour)) < \(installsPerHour)
      ON CONFLICT DO NOTHING
      """)
    for (dimension, value) in [
      ("os_version", report.launch.osVersion), ("device_model", report.launch.deviceModel),
    ] {
      try db.execute(
        """
        INSERT INTO group_shares (group_id, dimension, value, count)
        VALUES (\(group.rawValue), \(dimension), \(value), 1)
        ON CONFLICT DO UPDATE SET count = count + 1
        """)
    }
    let inRelease =
      try db.value(
        """
        SELECT events FROM group_releases WHERE group_id = \(group.rawValue)
        AND release_id = \(report.releaseID.rawValue)
        """) ?? 0
    return CountedError(group: group, inRelease: inRelease)
  }

  /// Counts an error that made no group for its release, with the symbol files it lacked, sorted; answers the
  /// release's unsymbolicated errors still counted, this one among them: those of the kept days, as the sweep takes
  /// these minutes with the others, so a release keeps three more bodies after each (no rule reads this count).
  public func countUnsymbolicated(_ report: WaitingReport, missing: [DebugID]) throws -> Int {
    try db.execute(
      """
      INSERT INTO unsymbolicated_minutes (release_id, minute, missing, count)
      VALUES (\(report.releaseID.rawValue), \(report.receivedAt.minute), \(try storedJSON(missing)), 1)
      ON CONFLICT DO UPDATE SET count = count + 1
      """)
    return try db.value(
      """
      SELECT SUM(count) FROM unsymbolicated_minutes WHERE release_id = \(report.releaseID.rawValue)
      """) ?? 0
  }

  /// Counts the session the report ended as crashed, with that session's weight, so crashed over sessions is a rate
  /// whichever of the two is read.
  public func countCrashedSession(_ report: WaitingReport, weight: Estimated) throws {
    try db.execute(
      """
      INSERT INTO session_minutes (service_id, release_id, minute, sessions_sampled, sessions_estimated,
      crashed_sampled, crashed_estimated)
      VALUES (\(report.serviceID.rawValue), \(report.releaseID.rawValue), \(report.receivedAt.minute), 0, 0, 1,
      \(weight.weight))
      ON CONFLICT DO UPDATE SET crashed_sampled = crashed_sampled + 1,
      crashed_estimated = crashed_estimated + excluded.crashed_estimated
      """)
  }

  /// Forgets the report's body: its file is deleted once the transaction commits.
  public func dropBody(of report: ReportID) throws {
    try db.execute("UPDATE reports SET blob_key = NULL WHERE id = \(report.rawValue)")
  }

  public func keepInstall(_ install: String, project: ProjectID, day: Int64) throws {
    try db.execute(
      """
      INSERT INTO kept_installs (project_id, day, install_id) VALUES (\(project.rawValue), \(day), \(install))
      ON CONFLICT DO NOTHING
      """)
  }

  /// Adds debug ids of the app's own to the release, those it held kept; an id held without its binary's name takes
  /// the name a later report gives it.
  public func addDebugIDs(_ ids: [NamedDebugID], to release: ReleaseID) throws {
    guard
      let stored: String = try db.value(
        "SELECT debug_ids FROM releases WHERE id = \(release.rawValue)")
    else { throw StoreError.noRelease(release) }
    let held = try decoded([NamedDebugID].self, stored)
    var all = held
    for id in ids.sorted() {
      if let index = all.firstIndex(where: { $0.debugID == id.debugID }) {
        all[index].binary = all[index].binary ?? id.binary
      } else {
        all.append(id)
      }
    }
    all.sort()
    if all != held {
      try db.execute(
        """
        UPDATE releases SET debug_ids = \(try storedJSON(all)) WHERE id = \(release.rawValue)
        """)
    }
  }
}

extension ReadTx {
  /// The installs a project keeps the lines and bodies of on a day.
  public func keptInstalls(project: ProjectID, day: Int64) throws -> [String] {
    try db.values(
      """
      SELECT install_id FROM kept_installs WHERE project_id = \(project.rawValue) AND day = \(day)
      """)
  }

  /// The release's unsymbolicated errors in the minutes, with every symbol file they lacked.
  public func unsymbolicated(release: ReleaseID, minutes: ClosedRange<Int64>) throws
    -> Unsymbolicated
  {
    let rows = try db.rows(
      """
      SELECT missing, SUM(count) AS errors FROM unsymbolicated_minutes
      WHERE release_id = \(release.rawValue)
      AND minute BETWEEN \(minutes.lowerBound) AND \(minutes.upperBound) GROUP BY missing ORDER BY missing
      """)
    // lookup: stored sorted below
    var missing: Set<DebugID> = []
    var errors = 0
    for row in rows {
      missing.formUnion(try row.json("missing") as [DebugID])
      errors += try row["errors"] as Int
    }
    return Unsymbolicated(errors: errors, missing: missing.sorted())
  }

  /// The unsymbolicated errors of every release of the project in the minutes, with every symbol file they lacked.
  public func unsymbolicated(project: ProjectID, minutes: ClosedRange<Int64>) throws
    -> Unsymbolicated
  {
    let rows = try db.rows(
      """
      SELECT missing, SUM(count) AS errors FROM unsymbolicated_minutes
      JOIN releases ON releases.id = unsymbolicated_minutes.release_id
      WHERE releases.service_id IN (\(sql: servicesOf(project)))
      AND minute BETWEEN \(minutes.lowerBound) AND \(minutes.upperBound) GROUP BY missing ORDER BY missing
      """)
    // lookup: stored sorted below
    var missing: Set<DebugID> = []
    var errors = 0
    for row in rows {
      missing.formUnion(try row.json("missing") as [DebugID])
      errors += try row["errors"] as Int
    }
    return Unsymbolicated(errors: errors, missing: missing.sorted())
  }

  /// The release's unsymbolicated errors that arrived in `time`'s hour and keep their bodies: the read reports of an
  /// error that have a body and no group.
  public func keptUnsymbolicatedBodies(of release: ReleaseID, inHourOf time: Timestamp) throws
    -> Int
  {
    let start = time.hour * 3_600_000_000
    return try db.value(
      """
      SELECT COUNT(*) FROM reports WHERE group_id IS NULL AND received_at >= \(start)
      AND received_at < \(start + 3_600_000_000) AND release_id = \(release.rawValue) AND blob_key IS NOT NULL
      AND json_extract(symbolication, '$.done') IS NOT NULL
      """) ?? 0
  }

  /// The group's reports that arrived in `time`'s hour and keep their bodies.
  public func keptBodies(of group: GroupID, inHourOf time: Timestamp) throws -> Int {
    let start = time.hour * 3_600_000_000
    return try db.value(
      """
      SELECT COUNT(*) FROM reports WHERE group_id = \(group.rawValue) AND blob_key IS NOT NULL
      AND received_at >= \(start) AND received_at < \(start + 3_600_000_000)
      """) ?? 0
  }
}
