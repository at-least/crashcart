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

extension StoredService {
  init(row: SQLiteRow) throws {
    self.init(
      id: try row.raw("id"), project: try row.raw("project_id"), name: try row["name"],
      kind: try row.raw("kind"), settings: try row.json("settings"))
  }
}

/// The ids of the project's services, for a query of rows a service holds: `service_id IN (\(sql: servicesOf(p)))`.
func servicesOf(_ project: ProjectID) -> SQL {
  "SELECT id FROM services WHERE project_id = \(project.rawValue)"
}

private let serviceColumns: SQL = "id, project_id, name, kind, settings"

extension WriteTx {
  public func setSettings(_ settings: ServiceSettings, of service: ServiceID) throws {
    try db.execute(
      """
      UPDATE services SET settings = \(try storedJSON(settings)) WHERE id = \(service.rawValue)
      """)
  }
}

extension ReadTx {
  public func service(project: ProjectID, name: String) throws -> StoredService? {
    try db.row(
      """
      SELECT \(sql: serviceColumns) FROM services WHERE project_id = \(project.rawValue) AND name = \(name)
      """
    ).map(StoredService.init(row:))
  }

  /// The service's name.
  public func serviceName(_ service: ServiceID) throws -> String? {
    try db.value("SELECT name FROM services WHERE id = \(service.rawValue)")
  }

  /// The project's services, by name.
  public func services(project: ProjectID) throws -> [StoredService] {
    try db.rows(
      """
      SELECT \(sql: serviceColumns) FROM services WHERE project_id = \(project.rawValue) ORDER BY name
      """
    ).map(StoredService.init(row:))
  }
}
