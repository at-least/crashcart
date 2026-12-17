public import Domain
import OneSQLite

/// A lines row: one batch's lines of one install, their body under `blobKey`.
public struct StoredLines: Equatable, Sendable {
  public var instance: String
  public var version: String
  public var build: String
  public var from: Timestamp
  public var to: Timestamp
  public var blobKey: String
}

extension StoredLines {
  init(row: SQLiteRow) throws {
    self.init(
      instance: try row["instance"], version: try row["version"], build: try row["build"],
      from: try row.raw("from"), to: try row.raw("to"), blobKey: try row["blob_key"])
  }
}

extension ProjectSignal {
  init(row: SQLiteRow) throws {
    self.init(slug: try row["slug"], lastBatchAt: try row.rawIfAny("last_batch_at"))
  }
}

extension ToolCallCount {
  init(row: SQLiteRow) throws {
    self.init(tool: try row["tool"], token: try row["token"], calls: try row["calls"])
  }
}

extension ReadTx {
  /// The lines rows of a project, or of one install, whose times meet [from, to], oldest first.
  public func lines(project: ProjectID, install: String?, from: Timestamp, to: Timestamp) throws
    -> [StoredLines]
  {
    try db.rows(
      """
      SELECT lines.instance, releases.version, releases.build, lines."from", lines."to",
      lines.blob_key FROM lines JOIN releases ON releases.id = lines.release_id
      WHERE lines.service_id IN (\(sql: servicesOf(project))) AND lines."to" >= \(from.rawValue)
      AND lines."from" <= \(to.rawValue)
      AND (\(install) IS NULL OR lines.instance = \(install))
      ORDER BY lines."from", lines.instance, lines.blob_key
      """
    ).map(StoredLines.init(row:))
  }

  /// Every project with its newest batch's time, by slug.
  public func projectSignals() throws -> [ProjectSignal] {
    try db.rows(
      """
      SELECT projects.slug, MAX(batches.received_at) AS last_batch_at FROM projects
      LEFT JOIN batches ON batches.project_id = projects.id GROUP BY projects.id
      ORDER BY projects.slug
      """
    ).map(ProjectSignal.init(row:))
  }

  /// Each tool's calls by token from `firstDay` on, by tool and token.
  public func toolCalls(fromDay firstDay: Int64) throws -> [ToolCallCount] {
    try db.rows(
      """
      SELECT tool, token, SUM(calls) AS calls FROM tool_days WHERE day >= \(firstDay)
      GROUP BY tool, token ORDER BY tool, token
      """
    ).map(ToolCallCount.init(row:))
  }
}

extension WriteTx {
  /// Counts one call of a tool by a token on a day (days since the epoch, UTC).
  public func countToolCall(tool: String, token: TokenName, day: Int64) throws {
    try db.execute(
      """
      INSERT INTO tool_days (day, tool, token, calls) VALUES (\(day), \(tool), \(token.rawValue), 1)
      ON CONFLICT DO UPDATE SET calls = calls + 1
      """)
  }
}
