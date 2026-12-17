public import Domain
public import Foundation
import OneSQLite

extension IngestKey {
  init(row: SQLiteRow) throws {
    self.init(
      key: try row["key"], projectID: try row.raw("project_id"), kind: try row.raw("kind"),
      createdAt: try row.raw("created_at"))
  }
}

extension APIToken {
  init(row: SQLiteRow) throws {
    self.init(
      name: try row.raw("name"), scope: try row.raw("scope"), createdAt: try row.raw("created_at"))
  }
}

extension WriteTx {
  public func insertIngestKey(
    _ key: String, project: ProjectID, kind: IngestKeyKind, at now: Timestamp
  ) throws {
    try db.execute(
      """
      INSERT INTO ingest_keys (key, project_id, kind, created_at)
      VALUES (\(key), \(project.rawValue), \(kind.rawValue), \(now.rawValue))
      """)
  }

  /// Answers whether a key was there to delete.
  public func deleteIngestKey(_ key: String) throws -> Bool {
    try db.execute("DELETE FROM ingest_keys WHERE key = \(key)") > 0
  }

  /// Adds a token by its hash, or answers false when one has the name.
  public func insertAPIToken(name: TokenName, hash: Data, scope: TokenScope, at now: Timestamp)
    throws -> Bool
  {
    try db.execute(
      """
      INSERT INTO api_tokens (name, hash, scope, created_at)
      VALUES (\(name.rawValue), \(hash), \(scope.rawValue), \(now.rawValue))
      ON CONFLICT (name) DO NOTHING
      """) > 0
  }

  public func deleteAPIToken(name: TokenName) throws -> Bool {
    try db.execute("DELETE FROM api_tokens WHERE name = \(name.rawValue)") > 0
  }

  /// Declares the project's binary symbol-less, answering false when it is declared already.
  public func declareSymbolless(
    _ name: String, project: ProjectID, reason: String, at time: Timestamp
  ) throws -> Bool {
    try db.execute(
      """
      INSERT INTO symbolless_binaries (project_id, name, reason, declared_at)
      VALUES (\(project.rawValue), \(name), \(reason), \(time.rawValue)) ON CONFLICT DO NOTHING
      """) > 0
  }

  /// Takes the declaration back, answering false when the binary was not declared.
  public func undeclareSymbolless(_ name: String, project: ProjectID) throws -> Bool {
    try db.execute(
      """
      DELETE FROM symbolless_binaries WHERE project_id = \(project.rawValue) AND name = \(name)
      """) > 0
  }

  /// Deletes the project and, by its foreign keys, every row of it.
  public func deleteProject(_ project: ProjectID) throws {
    try db.execute("DELETE FROM projects WHERE id = \(project.rawValue)")
  }
}

extension ReadTx {
  /// The project's declared symbol-less binaries, by name.
  public func symbollessBinaries(project: ProjectID) throws -> [SymbollessBinary] {
    try db.rows(
      """
      SELECT name, reason, declared_at FROM symbolless_binaries WHERE project_id = \(project.rawValue)
      ORDER BY name
      """
    ).map {
      SymbollessBinary(
        name: try $0["name"], reason: try $0["reason"], declaredAt: try $0.raw("declared_at"))
    }
  }

  /// The project the key is of, and the key's kind.
  public func project(ingestKey: String) throws -> (Project, kind: IngestKeyKind)? {
    try db.row(
      """
      SELECT projects.id, projects.slug, ingest_keys.kind FROM projects
      JOIN ingest_keys ON ingest_keys.project_id = projects.id WHERE ingest_keys.key = \(ingestKey)
      """
    ).map { (try Project(row: $0), try $0.raw("kind")) }
  }

  /// A project's keys, oldest first.
  public func ingestKeys(of project: ProjectID) throws -> [IngestKey] {
    try db.rows(
      """
      SELECT key, project_id, kind, created_at FROM ingest_keys WHERE project_id = \(project.rawValue)
      ORDER BY created_at, rowid
      """
    ).map(IngestKey.init(row:))
  }

  public func apiToken(hash: Data) throws -> APIToken? {
    try db.row("SELECT name, scope, created_at FROM api_tokens WHERE hash = \(hash)").map(
      APIToken.init(row:))
  }

  /// Every token, by name.
  public func apiTokens() throws -> [APIToken] {
    try db.rows("SELECT name, scope, created_at FROM api_tokens ORDER BY name").map(
      APIToken.init(row:))
  }
}
