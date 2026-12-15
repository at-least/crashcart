public import Domain
import Foundation
import OneDB

/// A finding as the verdicts and the verbs read it.
public struct StoredFinding: Equatable, Sendable {
  public var id: FindingID
  public var projectID: ProjectID
  public var subject: FindingSubject
  public var state: FindingState
  public var evidence: FindingEvidence
  public var openedAt: Timestamp
  /// Set while a person is asked; a fix or a closing ends it.
  public var escalation: Escalation?

  public var isEscalated: Bool { escalation != nil }
}

extension StoredFinding {
  init(row: SQLiteRow) throws {
    self.init(
      id: try row.raw("id"), projectID: try row.raw("project_id"),
      subject: try row.json("subject"),
      state: try row.json("state"),
      evidence: try row.json("evidence"), openedAt: try row.raw("opened_at"),
      escalation: try row.jsonIfAny("escalation"))
  }
}

let findingColumns: SQL = "id, project_id, subject, state, evidence, opened_at, escalation"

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

  /// The newest of the subject's findings that `deploy`'s looks opened or logged a recurrence on.
  public func latestFinding(project: ProjectID, subject: FindingSubject, settledBy deploy: DeployID)
    throws -> StoredFinding?
  {
    let ofSubject: SQL
    switch subject {
    case .group(let group, _):
      ofSubject = "json_extract(subject, '$.group.id') = \(group.rawValue)"
    case .crashRate:
      ofSubject = "subject = \(try storedJSON(subject))"
    }
    return try db.rows(
      """
      SELECT \(sql: findingColumns) FROM findings WHERE project_id = \(project.rawValue)
      AND \(sql: ofSubject) ORDER BY id DESC
      """
    ).lazy.map(StoredFinding.init(row:)).first { try hasSettled($0.id, by: deploy) }
  }

  /// The commit the finding was last declared fixed by, nil when it never was.
  public func fixCommit(of finding: FindingID) throws -> CommitSHA? {
    try db.row(
      """
      SELECT json_extract(entry, '$.moved._0.fixed.commit') AS fix FROM finding_log
      WHERE finding_id = \(finding.rawValue) AND json_extract(entry, '$.moved._0.fixed.commit') IS NOT NULL
      ORDER BY id DESC LIMIT 1
      """)?.raw("fix")
  }

  /// Whether `deploy`'s looks opened `finding` or logged its recurrence.
  public func hasSettled(_ finding: FindingID, by deploy: DeployID) throws -> Bool {
    try db.value(
      """
      SELECT EXISTS (SELECT 1 FROM findings WHERE id = \(finding.rawValue)
      AND json_extract(evidence, '$.regression.deploy') = \(deploy.rawValue))
      OR EXISTS (SELECT 1 FROM finding_log WHERE finding_id = \(finding.rawValue)
      AND json_extract(entry, '$.recurred.deploy') = \(deploy.rawValue))
      """)
      ?? false
  }

  /// The project's fixed findings, by id.
  public func fixedFindings(project: ProjectID) throws -> [StoredFinding] {
    try db.rows(
      """
      SELECT \(sql: findingColumns) FROM findings WHERE project_id = \(project.rawValue)
      AND json_extract(state, '$.fixed') IS NOT NULL ORDER BY id
      """
    ).map(StoredFinding.init(row:))
  }

  /// The findings whose fix a verdict of `deploy` verified, by id.
  public func findings(verifiedBy deploy: DeployID) throws -> [StoredFinding] {
    try db.rows(
      """
      SELECT \(sql: findingColumns) FROM findings
      WHERE json_extract(state, '$.verified.byDeploy') = \(deploy.rawValue) ORDER BY id
      """
    ).map(StoredFinding.init(row:))
  }

  /// The release's registered commits, nil when it was never registered.
  public func registeredCommits(of release: ReleaseID) throws -> [CommitSHA]? {
    try db.value("SELECT commits FROM releases WHERE id = \(release.rawValue)")
      .map { try decoded([CommitSHA].self, $0) }
  }

  /// The deploy whose release registered `commit`, if any did.
  public func deployOf(commit: CommitSHA, project: ProjectID) throws -> DeployID? {
    try db.row(
      """
      SELECT deploys.id FROM deploys JOIN releases ON releases.id = deploys.release_id,
      json_each(releases.commits) AS registered WHERE releases.project_id = \(project.rawValue)
      AND registered.value = \(commit.rawValue) ORDER BY deploys.id LIMIT 1
      """)?.raw("id")
  }

  /// The deploys whose releases registered `commit`, by id.
  public func deploys(holding commit: CommitSHA, project: ProjectID) throws -> [FixDeploy] {
    try db.rows(
      """
      SELECT deploys.id, releases.registered_at, deploys.verification FROM deploys
      JOIN releases ON releases.id = deploys.release_id, json_each(releases.commits) AS registered
      WHERE releases.project_id = \(project.rawValue) AND registered.value = \(commit.rawValue) ORDER BY deploys.id
      """
    ).map { row in
      FixDeploy(
        deploy: try row.raw("id"), registeredAt: try row.rawIfAny("registered_at"),
        verification: try row.json("verification"))
    }
  }

  /// Every finding, or those an agent can start (open and not escalated), after `after`, by id, at most `limit`.
  public func findings(all: Bool, after: FindingID?, limit: Int) throws
    -> [(StoredFinding, project: String)]
  {
    let started: SQL =
      all ? "" : "AND json_extract(state, '$.open') IS NOT NULL AND escalation IS NULL"
    return try db.rows(
      """
      SELECT findings.id, findings.project_id, findings.subject, findings.state,
      findings.evidence, findings.opened_at, findings.escalation, projects.slug FROM findings
      JOIN projects ON projects.id = findings.project_id
      WHERE findings.id > \(after?.rawValue ?? 0) \(sql: started)
      ORDER BY findings.id LIMIT \(limit)
      """
    ).map { (try StoredFinding(row: $0), try $0["slug"]) }
  }
}

extension WriteTx {
  /// Moves a finding to `state`, logging the move by `author`; any move ends its escalation.
  public func move(
    _ finding: FindingID, to state: FindingState, by author: String, at now: Timestamp
  )
    throws
  {
    try db.execute(
      """
      UPDATE findings SET state = \(try storedJSON(state)), escalation = NULL WHERE id = \(finding.rawValue)
      """)
    try log(.moved(state), on: finding, by: author, at: now)
  }

  /// The regression a finding now stands for: a dismissed rate's reopening, which a later dismissal holds at.
  public func setEvidence(_ evidence: FindingEvidence, of finding: FindingID) throws {
    try db.execute(
      """
      UPDATE findings SET evidence = \(try storedJSON(evidence)) WHERE id = \(finding.rawValue)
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

  /// Escalates a finding: it leaves the work list until a fix or a closing.
  public func escalate(_ finding: FindingID, reason: String, by author: String, at now: Timestamp)
    throws
  {
    try db.execute(
      """
      UPDATE findings SET escalation = \(try storedJSON(Escalation(reason: reason, at: now)))
      WHERE id = \(finding.rawValue)
      """)
    try log(.escalated(reason), on: finding, by: author, at: now)
  }
}

/// A production release, as its setup gaps are computed from.
public struct ProductionRelease: Equatable, Sendable {
  public var version: String
  public var build: String
  public var isDeployed: Bool
  public var isRegistered: Bool
  public var debugIDs: [NamedDebugID]
  /// Those of `debugIDs` the project has a symbol file of.
  public var uploaded: [DebugID]
}

extension ReadTx {
  /// The project's releases a production install sent, by id.
  public func productionReleases(project: ProjectID) throws -> [ProductionRelease] {
    let uploaded = try db.rows(
      """
      SELECT kind, debug_id FROM symbol_files WHERE project_id = \(project.rawValue)
      """
    ).map { DebugID(kind: try $0.raw("kind"), id: try $0["debug_id"]) }
    return try db.rows(
      """
      SELECT releases.version, releases.build, releases.debug_ids,
      releases.registered_at IS NOT NULL AS is_registered,
      EXISTS (SELECT 1 FROM deploys WHERE deploys.release_id = releases.id) AS is_deployed
      FROM releases WHERE releases.project_id = \(project.rawValue) AND releases.installs > 0
      ORDER BY releases.id
      """
    ).map { row in
      let ids: [NamedDebugID] = try row.json("debug_ids")
      return ProductionRelease(
        version: try row["version"], build: try row["build"], isDeployed: try row["is_deployed"],
        isRegistered: try row["is_registered"], debugIDs: ids,
        uploaded: ids.map(\.debugID).filter(uploaded.contains))
    }
  }
}
