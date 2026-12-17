public import Domain
import Foundation
import OneSQLite

public struct GroupCount: Equatable, Sendable {
  public var id: GroupID
  public var title: String
  /// A crash, a hang or a logged error.
  public var outcome: Outcome
  public var events: Int
  public var firstMinute: Int64
  public var lastMinute: Int64
}

extension GroupCount {
  init(row: SQLiteRow) throws {
    self.init(
      id: try row.raw("id"), title: try row["title"], outcome: try row.raw("outcome"),
      events: try row["events"],
      firstMinute: try row["first_minute"], lastMinute: try row["last_minute"])
  }
}

extension GroupHour {
  init(row: SQLiteRow) throws {
    self.init(hour: try row["hour"], events: try row["events"])
  }
}

extension SessionHour {
  init(row: SQLiteRow) throws {
    self.init(hour: try row["hour"], exposure: try Exposure(sums: row))
  }
}

/// The sums `Exposure(sums:)` reads, of `session_minutes` rows.
let sessionSums: SQL = """
  COALESCE(SUM(sessions_sampled), 0) AS sessions_sampled,
  COALESCE(SUM(sessions_estimated), 0.0) AS sessions_estimated,
  COALESCE(SUM(crashed_sampled), 0) AS crashed_sampled,
  COALESCE(SUM(crashed_estimated), 0.0) AS crashed_estimated
  """

extension Exposure {
  init(sums row: SQLiteRow) throws {
    self.init(
      sessions: Counted(
        sampled: Sampled(records: try row["sessions_sampled"]),
        estimated: Estimated(weight: try row["sessions_estimated"])),
      crashed: Counted(
        sampled: Sampled(records: try row["crashed_sampled"]),
        estimated: Estimated(weight: try row["crashed_estimated"])))
  }
}

extension GroupEvent {
  init(row: SQLiteRow) throws {
    self.init(
      id: try row.raw("id"), receivedAt: try row.raw("received_at"), version: try row["version"],
      build: try row["build"],
      instance: try row["instance"], bodyKept: try row["body_kept"],
      outcome: try row.raw("outcome"))
  }
}

extension ReadTx {
  /// The project's groups with events in the minutes [from, to], most events first.
  public func groupCounts(project: ProjectID, fromMinute: Int64, toMinute: Int64) throws
    -> [GroupCount]
  {
    try db.rows(
      """
      SELECT groups.id, groups.title, groups.outcome, SUM(error_minutes.count) AS events,
      MIN(error_minutes.minute) AS first_minute, MAX(error_minutes.minute) AS last_minute
      FROM error_minutes JOIN groups ON groups.id = error_minutes.group_id
      WHERE groups.service_id IN (\(sql: servicesOf(project))) AND error_minutes.minute BETWEEN \(fromMinute) AND \(toMinute)
      GROUP BY groups.id ORDER BY events DESC, groups.id
      """
    ).map(GroupCount.init(row:))
  }

  public func groupInstalls(_ group: GroupID, fromHour: Int64, toHour: Int64) throws
    -> GroupInstalls
  {
    let perHour: [Int] = try db.values(
      """
      SELECT COUNT(*) FROM group_installs WHERE group_id = \(group.rawValue)
      AND hour BETWEEN \(fromHour) AND \(toHour)
      GROUP BY hour
      """)
    let distinct =
      try db.value(
        """
        SELECT COUNT(DISTINCT instance) FROM group_installs WHERE group_id = \(group.rawValue)
        AND hour BETWEEN \(fromHour) AND \(toHour)
        """) ?? 0
    return GroupInstalls(installs: distinct, isAtLeast: perHour.contains(installsPerHour))
  }

  public func hasGroup(_ group: GroupID, project: ProjectID) throws -> Bool {
    try db.value(
      """
      SELECT EXISTS (SELECT 1 FROM groups JOIN services ON services.id = groups.service_id
      WHERE groups.id = \(group.rawValue) AND services.project_id = \(project.rawValue))
      """) ?? false
  }

  /// A group's events by hour in the minutes [from, to], oldest first.
  public func groupHours(_ group: GroupID, fromMinute: Int64, toMinute: Int64) throws -> [GroupHour]
  {
    try db.rows(
      """
      SELECT minute / 60 AS hour, SUM(count) AS events FROM error_minutes
      WHERE group_id = \(group.rawValue) AND minute BETWEEN \(fromMinute) AND \(toMinute) GROUP BY hour ORDER BY hour
      """
    ).map(GroupHour.init(row:))
  }

  /// A project's sessions and crashed sessions by hour in the minutes [from, to], oldest first.
  public func sessionHours(project: ProjectID, fromMinute: Int64, toMinute: Int64) throws
    -> [SessionHour]
  {
    try db.rows(
      """
      SELECT minute / 60 AS hour, \(sql: sessionSums) FROM session_minutes
      WHERE service_id IN (\(sql: servicesOf(project))) AND minute BETWEEN \(fromMinute) AND \(toMinute)
      GROUP BY hour ORDER BY hour
      """
    ).map(SessionHour.init(row:))
  }

  /// A group's reports received in [from, to] with an id below `beforeID`, newest first, at most `limit`.
  public func groupEvents(
    _ group: GroupID, from: Timestamp, to: Timestamp, beforeID: ReportID?, limit: Int
  ) throws -> [GroupEvent] {
    try db.rows(
      """
      SELECT reports.id, reports.received_at, releases.version, releases.build,
      reports.instance, reports.blob_key IS NOT NULL AS body_kept, groups.outcome FROM reports
      JOIN releases ON releases.id = reports.release_id JOIN groups ON groups.id = reports.group_id
      WHERE reports.group_id = \(group.rawValue)
      AND reports.received_at BETWEEN \(from.rawValue) AND \(to.rawValue)
      AND (\(beforeID?.rawValue) IS NULL OR reports.id < \(beforeID?.rawValue))
      ORDER BY reports.id DESC LIMIT \(limit)
      """
    ).map(GroupEvent.init(row:))
  }

  /// The project's errors that joined no group, received in [from, to] with an id below `beforeID`, newest first,
  /// at most `limit`: each counted launch's crash, hang or logged error the worker read, with what it read and the launch's own
  /// binaries, which say the files it lacked.
  public func ungroupedErrors(
    project: ProjectID, from: Timestamp, to: Timestamp, beforeID: ReportID?, limit: Int
  ) throws -> [(event: GroupEvent, symbolication: Symbolication, appBinaries: [String])] {
    try db.rows(
      """
      SELECT reports.id, reports.received_at, releases.version, releases.build,
      reports.instance, reports.blob_key IS NOT NULL AS body_kept, reports.symbolication,
      json_extract(reports.symbolication, '$.done._0.outcome') AS outcome, reports.launch FROM reports JOIN releases ON releases.id = reports.release_id
      WHERE reports.service_id IN (\(sql: servicesOf(project))) AND reports.group_id IS NULL
      AND json_extract(reports.symbolication, '$.done._0.outcome') IN ('crash', 'hang', 'loggedError')
      AND json_extract(reports.launch, '$.counts')
      AND reports.received_at BETWEEN \(from.rawValue) AND \(to.rawValue)
      AND (\(beforeID?.rawValue) IS NULL OR reports.id < \(beforeID?.rawValue))
      ORDER BY reports.id DESC LIMIT \(limit)
      """
    ).map { row in
      (
        try GroupEvent(row: row), try row.json("symbolication"),
        (try row.json("launch") as ReportLaunch).appBinaries
      )
    }
  }
}
