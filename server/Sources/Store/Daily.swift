public import Domain
import Foundation
import OneDB

/// A group no finding named, with its counts over a week.
public struct GroupWeek: Equatable, Sendable {
  public var group: GroupID
  public var events: Int
  public var installs: GroupInstalls
  /// Its earliest counted minute.
  public var firstMinute: Int64
  /// It has events in a release whose deploy is still watching.
  public var isInAWatchedRelease: Bool
}

/// What one sweep deleted.
public struct Swept: Equatable, Sendable {
  public var reports: Int
  public var lines: Int
  public var batches: Int
  public var minutes: Int
}

extension ReadTx {
  /// The project's groups no finding named with events in the minutes from `fromMinute` to `toMinute`, by id.
  public func unnamedGroupWeeks(project: ProjectID, fromMinute: Int64, toMinute: Int64) throws
    -> [GroupWeek]
  {
    try db.rows(
      """
      SELECT groups.id, (SELECT SUM(count) FROM error_minutes WHERE group_id = groups.id
      AND minute BETWEEN \(fromMinute) AND \(toMinute)) AS events,
      (SELECT MIN(minute) FROM error_minutes WHERE group_id = groups.id) AS first_minute,
      EXISTS (SELECT 1 FROM error_minutes JOIN deploys ON deploys.release_id = error_minutes.release_id
      WHERE error_minutes.group_id = groups.id
      AND json_extract(deploys.verification, '$.watching') IS NOT NULL) AS in_watched
      FROM groups WHERE groups.project_id = \(project.rawValue) AND NOT EXISTS (SELECT 1 FROM findings
      WHERE findings.project_id = groups.project_id
      AND json_extract(findings.subject, '$.group.id') = groups.id)
      AND EXISTS (SELECT 1 FROM error_minutes WHERE group_id = groups.id
      AND minute BETWEEN \(fromMinute) AND \(toMinute))
      ORDER BY groups.id
      """
    ).map { row in
      GroupWeek(
        group: try row.raw("id"), events: try row["events"],
        installs: try groupInstalls(
          try row.raw("id"), fromHour: fromMinute.floorDivided(by: 60),
          toHour: toMinute.floorDivided(by: 60)),
        firstMinute: try row["first_minute"], isInAWatchedRelease: try row["in_watched"])
    }
  }

  /// The project's open ongoing findings.
  public func openOngoingCount(project: ProjectID) throws -> Int {
    try db.value(
      """
      SELECT COUNT(*) FROM findings WHERE project_id = \(project.rawValue)
      AND json_extract(subject, '$.group.rule') = 'ongoing'
      AND json_extract(state, '$.open') IS NOT NULL
      """) ?? 0
  }

  /// When each deploy still watching was made, oldest first.
  public func watchingDeploys() throws -> [Timestamp] {
    try db.rows(
      """
      SELECT at FROM deploys WHERE json_extract(verification, '$.watching') IS NOT NULL
      ORDER BY at
      """
    ).map { try $0.raw("at") }
  }
}

extension WriteTx {
  /// Deletes reports, lines and batches that arrived before `eventsBefore` and the kept installs of the days before
  /// its day; the counts of the minutes before `aggregatesBefore` (installs by its hour) and the tool calls of the
  /// days before its day. A body's file is left for its day's directory to take.
  public func sweep(eventsBefore: Timestamp, aggregatesBefore: Timestamp) throws -> Swept {
    let reports = try db.execute("DELETE FROM reports WHERE received_at < \(eventsBefore.rawValue)")
    let lines = try db.execute("DELETE FROM lines WHERE received_at < \(eventsBefore.rawValue)")
    let batches = try db.execute("DELETE FROM batches WHERE received_at < \(eventsBefore.rawValue)")
    try db.execute("DELETE FROM kept_installs WHERE day < \(eventsBefore.day)")
    let minute = aggregatesBefore.minute
    let minutes =
      try db.execute("DELETE FROM session_minutes WHERE minute < \(minute)")
      + db.execute("DELETE FROM error_minutes WHERE minute < \(minute)")
      + db.execute("DELETE FROM unsymbolicated_minutes WHERE minute < \(minute)")
    try db.execute("DELETE FROM group_installs WHERE hour < \(aggregatesBefore.hour)")
    try db.execute("DELETE FROM tool_days WHERE day < \(aggregatesBefore.day)")
    return Swept(reports: reports, lines: lines, batches: batches, minutes: minutes)
  }
}
