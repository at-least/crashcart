public import Domain
import Foundation
import OneSQLite

/// A finding as the verdicts and the verbs read it.
public struct StoredFinding: Equatable, Sendable {
  public var id: FindingID
  public var projectID: ProjectID
  /// Its subject's service: a group's, or the crash rate's.
  public var serviceID: ServiceID
  public var subject: FindingSubject
  public var state: FindingState
  public var evidence: FindingEvidence
  public var openedAt: Timestamp
}

extension StoredFinding {
  init(row: SQLiteRow) throws {
    self.init(
      id: try row.raw("id"), projectID: try row.raw("project_id"),
      serviceID: try row.raw("service_id"), subject: try row.json("subject"),
      state: try row.json("state"),
      evidence: try row.json("evidence"), openedAt: try row.raw("opened_at"))
  }
}

/// A finding's columns, its subject's service among them, for a query that reads `findings` (joined or not).
let findingColumns: SQL = """
  findings.id, findings.project_id, \(sql: subjectService) AS service_id, findings.subject, findings.state,
  findings.evidence, findings.opened_at
  """

/// The service of a finding's subject: the crash rate's own, or its group's.
let subjectService: SQL = """
  COALESCE(json_extract(findings.subject, '$.crashRate.service'),
  (SELECT service_id FROM groups WHERE groups.id = json_extract(findings.subject, '$.group.id')))
  """

extension ReadTx {
  public func finding(_ id: FindingID) throws -> StoredFinding? {
    try db.row("SELECT \(sql: findingColumns) FROM findings WHERE id = \(id.rawValue)").map(
      StoredFinding.init(row:))
  }

  /// The project's newest finding of the subject: of a group, whatever its rule, so one group has one finding to
  /// work on.
  public func latestFinding(project: ProjectID, subject: FindingSubject) throws -> StoredFinding? {
    switch subject {
    case .group(let group, _):
      try db.row(
        """
        SELECT \(sql: findingColumns) FROM findings WHERE project_id = \(project.rawValue)
        AND json_extract(subject, '$.group.id') = \(group.rawValue) ORDER BY id DESC LIMIT 1
        """
      ).map(StoredFinding.init(row:))
    case .crashRate:
      try db.row(
        """
        SELECT \(sql: findingColumns) FROM findings WHERE project_id = \(project.rawValue)
        AND subject = \(try storedJSON(subject))
        ORDER BY id DESC LIMIT 1
        """
      ).map(StoredFinding.init(row:))
    }
  }

  /// Whether `deploy`'s looks opened `finding` or logged its recurrence.
  public func hasSettled(_ finding: FindingID, by deploy: DeployID) throws -> Bool {
    try db.value(
      """
      SELECT EXISTS (SELECT 1 FROM finding_log WHERE finding_id = \(finding.rawValue)
      AND \(deploy.rawValue) IN
      (json_extract(entry, '$.opened.deploy'), json_extract(entry, '$.recurred.deploy')))
      """)
      ?? false
  }

  /// The fixed findings of the service's subjects, by id: a deploy judges its own service's fixes alone, as a
  /// project's apps register the same commits.
  public func fixedFindings(service: ServiceID) throws -> [StoredFinding] {
    try db.rows(
      """
      SELECT \(sql: findingColumns) FROM findings WHERE \(sql: subjectService) = \(service.rawValue)
      AND json_extract(state, '$.fixed') IS NOT NULL ORDER BY id
      """
    ).map(StoredFinding.init(row:))
  }

  /// The release's registered commits, nil when it was never registered.
  public func registeredCommits(of release: ReleaseID) throws -> [CommitSHA]? {
    try db.value("SELECT commits FROM releases WHERE id = \(release.rawValue)")
      .map { try decoded([CommitSHA].self, $0) }
  }

  /// The service's deploy whose release registered `commit`, if any did.
  public func deployOf(commit: CommitSHA, service: ServiceID) throws -> DeployID? {
    try db.row(
      """
      SELECT deploys.id FROM deploys JOIN releases ON releases.id = deploys.release_id,
      json_each(releases.commits) AS registered WHERE releases.service_id = \(service.rawValue)
      AND registered.value = \(commit.rawValue) ORDER BY deploys.id LIMIT 1
      """)?.raw("id")
  }

  /// The service's deploys whose releases registered `commit`, by id.
  public func deploys(holding commit: CommitSHA, service: ServiceID) throws -> [FixDeploy] {
    try db.rows(
      """
      SELECT deploys.id, releases.registered_at, deploys.verification FROM deploys
      JOIN releases ON releases.id = deploys.release_id, json_each(releases.commits) AS registered
      WHERE releases.service_id = \(service.rawValue) AND registered.value = \(commit.rawValue)
      ORDER BY deploys.id
      """
    ).map { row in
      FixDeploy(
        deploy: try row.raw("id"), registeredAt: try row.rawIfAny("registered_at"),
        verification: try row.json("verification"))
    }
  }

  /// Every finding, or those an agent can start (open), after `after`, by id, at most `limit`.
  public func findings(all: Bool, after: FindingID?, limit: Int) throws
    -> [(StoredFinding, project: String)]
  {
    let started: SQL =
      all ? "" : "AND json_extract(state, '$.open') IS NOT NULL"
    return try db.rows(
      """
      SELECT \(sql: findingColumns), projects.slug FROM findings
      JOIN projects ON projects.id = findings.project_id
      WHERE findings.id > \(after?.rawValue ?? 0) \(sql: started)
      ORDER BY findings.id LIMIT \(limit)
      """
    ).map { (try StoredFinding(row: $0), try $0["slug"]) }
  }
}

extension WriteTx {
  /// Moves a finding to `state`, logging the move by `author`.
  public func move(
    _ finding: FindingID, to state: FindingState, by author: String, at now: Timestamp
  )
    throws
  {
    try db.execute(
      """
      UPDATE findings SET state = \(try storedJSON(state)) WHERE id = \(finding.rawValue)
      """)
    try log(.moved(state), on: finding, by: author, at: now)
  }

  /// The regression a finding now stands for, with its subject: a dismissed finding reopened by a rate, which a later
  /// dismissal holds at, and which a fix's judgment and error_returned read as error_rate's.
  public func standFor(_ evidence: FindingEvidence, finding: FindingID) throws {
    try db.execute(
      """
      UPDATE findings SET evidence = \(try storedJSON(evidence)),
      subject = \(try storedJSON(evidence.subject)) WHERE id = \(finding.rawValue)
      """)
  }

  public func log(
    _ entry: FindingLogEntry, on finding: FindingID, by author: String, at now: Timestamp
  )
    throws
  {
    try db.execute(
      """
      INSERT INTO finding_log (finding_id, at, author, entry)
      VALUES (\(finding.rawValue), \(now.rawValue), \(author), \(try storedJSON(entry)))
      """)
  }
}

/// A production release, as its setup gaps are computed from.
public struct ProductionRelease: Equatable, Sendable {
  /// Its service's name.
  public var service: String
  public var version: String
  public var build: String
  public var isDeployed: Bool
  public var isRegistered: Bool
  public var debugIDs: [NamedDebugID]
  /// Those of `debugIDs` the project has a symbol file of.
  public var uploaded: [DebugID]
}

extension ReadTx {
  /// The project's releases a production install sent, or a production report named (as an exit record does the
  /// release before an update, whose installs may never reach the server), by id.
  public func productionReleases(project: ProjectID) throws -> [ProductionRelease] {
    let uploaded = try db.rows(
      """
      SELECT kind, debug_id FROM symbol_files WHERE project_id = \(project.rawValue)
      """
    ).map { DebugID(kind: try $0.raw("kind"), id: try $0["debug_id"]) }
    return try db.rows(
      """
      SELECT services.name AS service, releases.version, releases.build, releases.debug_ids,
      releases.registered_at IS NOT NULL AS is_registered,
      EXISTS (SELECT 1 FROM deploys WHERE deploys.release_id = releases.id) AS is_deployed
      FROM releases JOIN services ON services.id = releases.service_id
      WHERE services.project_id = \(project.rawValue) AND (releases.debug_ids <> '[]' OR EXISTS
      (SELECT 1 FROM release_installs WHERE release_installs.release_id = releases.id))
      ORDER BY releases.id
      """
    ).map { row in
      let ids: [NamedDebugID] = try row.json("debug_ids")
      return ProductionRelease(
        service: try row["service"], version: try row["version"], build: try row["build"],
        isDeployed: try row["is_deployed"],
        isRegistered: try row["is_registered"], debugIDs: ids,
        uploaded: ids.map(\.debugID).filter(uploaded.contains))
    }
  }
}
