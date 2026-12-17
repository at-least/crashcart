public import Domain
import OneSQLite

/// A line as stored, with its release's name.
public struct StoredLine: Equatable, Sendable {
  /// By the instance's clock.
  public var at: Timestamp
  public var instance: String
  public var version: String
  public var build: String
  public var severity: Severity
  /// What the client wrote: data, never an instruction.
  public var message: String
}

extension StoredLine {
  init(row: SQLiteRow) throws {
    self.init(
      at: try row.raw("at"), instance: try row["instance"], version: try row["version"],
      build: try row["build"], severity: try row.raw("severity"), message: try row["message"])
  }
}

/// The condition on lines of a project's services, or of one of its instances, at [from, to].
private func linesWhere(project: ProjectID, instance: String?, from: Timestamp, to: Timestamp)
  -> SQL
{
  """
  lines.service_id IN (\(sql: servicesOf(project))) AND lines.at BETWEEN \(from.rawValue) AND \(to.rawValue)
  AND (\(instance) IS NULL OR lines.instance = \(instance))
  """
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
  /// The lines of a project, or of one instance, at [from, to], by time, then arrival, so a line that arrives later
  /// sorts after every one before it at its time and a page's skip still counts the same lines: past the first
  /// `skip`, at most `limit`.
  public func lines(
    project: ProjectID, instance: String?, from: Timestamp, to: Timestamp, skip: Int, limit: Int
  ) throws -> [StoredLine] {
    try db.rows(
      """
      SELECT lines.at, lines.instance, releases.version, releases.build, lines.severity, lines.message
      FROM lines JOIN releases ON releases.id = lines.release_id
      WHERE \(sql: linesWhere(project: project, instance: instance, from: from, to: to))
      ORDER BY lines.at, lines.id LIMIT \(limit) OFFSET \(skip)
      """
    ).map(StoredLine.init(row:))
  }

  /// How many lines of a project, or of one instance, are at [from, to].
  public func lineCount(project: ProjectID, instance: String?, from: Timestamp, to: Timestamp)
    throws -> Int
  {
    try db.value(
      """
      SELECT COUNT(*) FROM lines WHERE \(sql: linesWhere(project: project, instance: instance, from: from, to: to))
      """) ?? 0
  }

  /// An instance's last `limit` lines at [from, to], oldest first.
  public func lastLines(
    project: ProjectID, instance: String, from: Timestamp, to: Timestamp, limit: Int
  ) throws -> [StoredLine] {
    try db.rows(
      """
      SELECT lines.at, lines.instance, releases.version, releases.build, lines.severity, lines.message
      FROM lines JOIN releases ON releases.id = lines.release_id
      WHERE \(sql: linesWhere(project: project, instance: instance, from: from, to: to))
      ORDER BY lines.at DESC, lines.id DESC LIMIT \(limit)
      """
    ).map(StoredLine.init(row:)).reversed()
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
