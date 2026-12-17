public import Domain
import OneSQLite

extension Project {
  init(row: SQLiteRow) throws {
    self.init(id: try row.raw("id"), slug: try row["slug"])
  }
}

extension WriteTx {
  /// Adds a project, or answers nil when one has the slug.
  public func insertProject(slug: String) throws -> ProjectID? {
    guard try read.project(slug: slug) == nil else { return nil }
    return ProjectID(rawValue: try db.insert("INSERT INTO projects (slug) VALUES (\(slug))"))
  }
}

extension ReadTx {
  public func project(slug: String) throws -> Project? {
    try db.row("SELECT id, slug FROM projects WHERE slug = \(slug)").map(Project.init(row:))
  }

  /// Every project, by slug.
  public func projects() throws -> [Project] {
    try db.rows("SELECT id, slug FROM projects ORDER BY slug").map(Project.init(row:))
  }
}
