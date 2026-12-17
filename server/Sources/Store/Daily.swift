public import Domain
import Foundation
import OneSQLite

/// A group no finding named, with its counts over a week.
public struct GroupWeek: Equatable, Sendable {
  public var group: GroupID
  public var events: Int
  public var installs: GroupInstalls
  /// A crash, a hang or a logged error.
  public var outcome: Outcome
  /// It has events in a release whose deploy, no baseline, is still watching.
  public var isJudgedByAWatchingDeploy: Bool
}

/// What one sweep deleted.
public struct Swept: Equatable, Sendable {
  public var reports: Int
  public var operations: Int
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
      SELECT groups.id, groups.outcome, (SELECT SUM(count) FROM error_minutes WHERE group_id = groups.id
      AND minute BETWEEN \(fromMinute) AND \(toMinute)) AS events,
      EXISTS (SELECT 1 FROM error_minutes JOIN deploys ON deploys.release_id = error_minutes.release_id
      WHERE error_minutes.group_id = groups.id AND deploys.previous_id IS NOT NULL
      AND json_extract(deploys.verification, '$.watching') IS NOT NULL) AS judged
      FROM groups WHERE groups.service_id IN (\(sql: servicesOf(project))) AND NOT EXISTS (SELECT 1 FROM findings
      WHERE json_extract(findings.subject, '$.group.id') = groups.id)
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
        outcome: try row.raw("outcome"), isJudgedByAWatchingDeploy: try row["judged"])
    }
  }

  /// The project's open untracked findings.
  public func openUntrackedCount(project: ProjectID) throws -> Int {
    try db.value(
      """
      SELECT COUNT(*) FROM findings WHERE project_id = \(project.rawValue)
      AND json_extract(subject, '$.group.rule') = 'untracked'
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
  /// Deletes reports, operations, lines and batches that arrived before `eventsBefore`; the counts of the minutes before
  /// `aggregatesBefore` (installs by its hour) and the tool calls of the days before its day. A body's file is left for
  /// its day's directory to take.
  public func sweep(eventsBefore: Timestamp, aggregatesBefore: Timestamp) throws -> Swept {
    // lines first: a context line goes with its report or operation by cascade, which `execute` does not count
    let lines = try db.execute("DELETE FROM lines WHERE received_at < \(eventsBefore.rawValue)")
    let reports = try db.execute("DELETE FROM reports WHERE received_at < \(eventsBefore.rawValue)")
    let operations = try db.execute(
      "DELETE FROM operations WHERE received_at < \(eventsBefore.rawValue)")
    let batches = try db.execute("DELETE FROM batches WHERE received_at < \(eventsBefore.rawValue)")
    let minute = aggregatesBefore.minute
    let minutes =
      try db.execute("DELETE FROM session_minutes WHERE minute < \(minute)")
      + db.execute("DELETE FROM error_minutes WHERE minute < \(minute)")
      + db.execute("DELETE FROM unsymbolicated_minutes WHERE minute < \(minute)")
    try db.execute("DELETE FROM group_installs WHERE hour < \(aggregatesBefore.hour)")
    try db.execute("DELETE FROM tool_days WHERE day < \(aggregatesBefore.day)")
    return Swept(
      reports: reports, operations: operations, lines: lines, batches: batches, minutes: minutes)
  }
}
