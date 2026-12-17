public import Domain
import Foundation
import OneSQLite

/// A report the worker has not read, with what reading it takes.
public struct WaitingReport: Equatable, Sendable {
  public var id: ReportID
  public var projectID: ProjectID
  public var serviceID: ServiceID
  public var releaseID: ReleaseID
  public var instance: String
  public var receivedAt: Timestamp
  public var kind: ReportKind
  public var blobKey: String
  public var launch: ReportLaunch
  /// The reads of it that failed so far.
  public var attempts: Int
}

extension WaitingReport {
  init(row: SQLiteRow) throws {
    self.init(
      id: try row.raw("id"), projectID: try row.raw("project_id"),
      serviceID: try row.raw("service_id"), releaseID: try row.raw("release_id"),
      instance: try row["instance"], receivedAt: try row.raw("received_at"),
      kind: try row.raw("kind"),
      blobKey: try row["blob_key"], launch: try row.json("launch"), attempts: try row["attempts"])
  }
}

public struct StoredSymbolFile: Equatable, Sendable {
  public var debugID: DebugID
  public var blobKey: String
}

private let waitingReportColumns: SQL = """
  id, (SELECT project_id FROM services WHERE services.id = reports.service_id) AS project_id, service_id,
  release_id, instance, received_at, kind, blob_key, launch,
  COALESCE(\(sql: failedAttempts), 0) AS attempts
  """

/// The oldest report the worker has not read.
let waitingReport: SQL = """
  SELECT \(sql: waitingReportColumns) FROM reports WHERE symbolication = \(sql: waitingLiteral) ORDER BY id LIMIT 1
  """

/// The oldest report whose failed read is due again at `now`.
func failedReport(dueAt now: Timestamp) -> SQL {
  """
  SELECT \(sql: waitingReportColumns) FROM reports WHERE next_try_at <= \(now.rawValue) ORDER BY id LIMIT 1
  """
}

extension ReadTx {
  /// The oldest report the worker has not read, or whose failed read is due again at `now`.
  public func nextDueReport(now: Timestamp) throws -> WaitingReport? {
    let waiting = try db.row(waitingReport).map(WaitingReport.init(row:))
    let failed = try db.row(failedReport(dueAt: now)).map(WaitingReport.init(row:))
    return [waiting, failed].compactMap { $0 }.min { $0.id.rawValue < $1.id.rawValue }
  }

  /// The project's symbol files of `ids` that were uploaded, by id.
  public func symbolFiles(project: ProjectID, ids: [DebugID]) throws -> [StoredSymbolFile] {
    try ids.compactMap { id in
      try db.value(
        """
        SELECT blob_key FROM symbol_files WHERE project_id = \(project.rawValue) AND debug_id = \(id.id)
        AND kind = \(id.kind.rawValue)
        """
      ).map { StoredSymbolFile(debugID: id, blobKey: $0) }
    }
  }

  public func hasReport(_ id: ReportID) throws -> Bool {
    try db.value("SELECT EXISTS (SELECT 1 FROM reports WHERE id = \(id.rawValue))")
      ?? false
  }

  public func report(_ id: ReportID) throws -> StoredReport? {
    guard
      let row = try db.row(
        """
        SELECT reports.id, projects.slug, releases.version, releases.build, reports.instance,
        reports.received_at, reports.kind, reports.blob_key, reports.symbolication FROM reports
        JOIN services ON services.id = reports.service_id JOIN projects ON projects.id = services.project_id
        JOIN releases ON releases.id = reports.release_id WHERE reports.id = \(id.rawValue)
        """)
    else { return nil }
    return StoredReport(
      id: try row.raw("id"), project: try row["slug"], version: try row["version"],
      build: try row["build"],
      instance: try row["instance"], receivedAt: try row.raw("received_at"),
      kind: try row.raw("kind"),
      blobKey: try row["blob_key"],
      symbolication: try row.json("symbolication"))
  }

  /// The project's newest reports the worker read that joined no group and kept their bodies, newest first, at
  /// most `limit`: the unsymbolicated errors someone can still read.
  public func keptUngroupedReports(project: ProjectID, limit: Int) throws -> [(
    id: ReportID, symbolication: Symbolication
  )] {
    try db.rows(
      """
      SELECT id, symbolication FROM reports
      WHERE service_id IN (\(sql: servicesOf(project))) AND group_id IS NULL
      AND blob_key IS NOT NULL AND json_type(symbolication, '$.done') IS NOT NULL
      ORDER BY id DESC LIMIT \(limit)
      """
    ).map { row in
      (
        try row.raw("id"),
        try row.json("symbolication")
      )
    }
  }
}

extension WriteTx {
  /// Stores what the worker read of a waiting report.
  public func setSymbolication(_ symbolication: Symbolication, of report: ReportID) throws {
    let nextTryAt: Timestamp? =
      switch symbolication {
      case .failed(let failed): failed.nextTryAt
      case .waiting, .done, .raw: nil
      }
    try db.execute(
      """
      UPDATE reports SET symbolication = \(try storedJSON(symbolication)), next_try_at = \(nextTryAt?.rawValue)
      WHERE id = \(report.rawValue)
      """)
  }
}
