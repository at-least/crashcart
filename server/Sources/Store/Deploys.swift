public import Domain
import Foundation
import OneSQLite

/// A deploy whose verification looks now.
public struct DueDeploy: Equatable, Sendable {
  public var id: DeployID
  public var projectID: ProjectID
  public var serviceID: ServiceID
  public var releaseID: ReleaseID
  public var at: Timestamp
  /// The service's first deploy.
  public var isBaseline: Bool
}

/// One group's events in a look's windows.
public struct GroupWindowCount: Equatable, Sendable {
  public var group: GroupID
  /// Its first production report is in the deployed release.
  public var isNew: Bool
  /// Its newest finding no look of this deploy opened was verified by an earlier deploy, and not error_rate's.
  public var wasVerified: Bool
  public var before: Int
  public var after: Int
}

/// What a deploy's range is computed from.
public struct RangeInputs: Equatable, Sendable {
  /// The release's registered commits, newest first; nil when it was never registered.
  public var commits: [CommitSHA]?
  /// Whether a deploy came before it in the service.
  public var hasPrevious: Bool
  /// The previous deploy's release's commits, nil when it was never registered or there is none.
  public var previousCommits: [CommitSHA]?
}

extension ReadTx {
  /// The deploys still watching whose next look is due at `now`, by id.
  public func dueDeploys(now: Timestamp) throws -> [DueDeploy] {
    try db.rows(
      """
      SELECT deploys.id, services.project_id, releases.service_id, deploys.release_id, deploys.at,
      deploys.previous_id IS NULL AS is_baseline FROM deploys
      JOIN releases ON releases.id = deploys.release_id JOIN services ON services.id = releases.service_id
      WHERE json_extract(deploys.verification, '$.watching.nextLookAt') <= \(now.rawValue) ORDER BY deploys.id
      """
    ).map {
      DueDeploy(
        id: try $0.raw("id"), projectID: try $0.raw("project_id"),
        serviceID: try $0.raw("service_id"), releaseID: try $0.raw("release_id"),
        at: try $0.raw("at"),
        isBaseline: try $0["is_baseline"])
    }
  }

  /// Sessions and crashed sessions of `release` in the minutes `after`, and of the service's other releases in the
  /// minutes `before`.
  public func exposures(
    service: ServiceID, release: ReleaseID, before: ClosedRange<Int64>, after: ClosedRange<Int64>
  ) throws -> (before: Exposure, after: Exposure) {
    func exposure(where condition: SQL) throws -> Exposure {
      let row = try db.row(
        """
        SELECT \(sql: sessionSums) FROM session_minutes WHERE \(sql: condition)
        """)
      guard let row else {
        preconditionFailure(
          "an aggregate without GROUP BY answers one row, of zeros where none matched")
      }
      return try Exposure(sums: row)
    }
    return (
      try exposure(
        where: """
          service_id = \(service.rawValue) AND release_id <> \(release.rawValue)
          AND minute BETWEEN \(before.lowerBound) AND \(before.upperBound)
          """),
      try exposure(
        where: """
          release_id = \(release.rawValue) AND minute BETWEEN \(after.lowerBound) AND \(after.upperBound)
          """)
    )
  }

  /// Each group with events of `deploy`'s release in the minutes `after`, with its events in the service's other
  /// releases in the minutes `before`, by group id.
  public func groupWindowCounts(
    deploy: DeployID, release: ReleaseID, before: ClosedRange<Int64>, after: ClosedRange<Int64>
  ) throws -> [GroupWindowCount] {
    try db.rows(
      """
      SELECT groups.id, groups.first_release_id = \(release.rawValue) AS is_new,
      COALESCE((SELECT json_extract(findings.state, '$.verified.byDeploy') < \(deploy.rawValue)
      AND json_extract(findings.subject, '$.group.rule') <> 'errorRate'
      -- the build holds the fix that was verified: an old build that never did brings no return
      AND EXISTS (SELECT 1 FROM releases, json_each(releases.commits) AS registered
      WHERE releases.id = \(release.rawValue)
      AND registered.value = (SELECT json_extract(entry, '$.moved._0.fixed.commit')
      FROM finding_log WHERE finding_id = findings.id
      AND json_extract(entry, '$.moved._0.fixed.commit') IS NOT NULL ORDER BY id DESC LIMIT 1))
      FROM findings
      WHERE json_extract(findings.subject, '$.group.id') = groups.id
      -- not a finding this deploy's own regression stands for (whoever opened it): the group's state before it
      AND COALESCE(json_extract(findings.evidence, '$.regression.deploy'), 0) <> \(deploy.rawValue)
      ORDER BY findings.id DESC LIMIT 1), 0) AS was_verified,
      (SELECT COALESCE(SUM(count), 0) FROM error_minutes WHERE group_id = groups.id
      AND release_id <> \(release.rawValue)
      AND minute BETWEEN \(before.lowerBound) AND \(before.upperBound)) AS before,
      SUM(error_minutes.count) AS after FROM error_minutes
      JOIN groups ON groups.id = error_minutes.group_id
      WHERE error_minutes.release_id = \(release.rawValue)
      AND error_minutes.minute BETWEEN \(after.lowerBound) AND \(after.upperBound) GROUP BY groups.id
      ORDER BY groups.id
      """
    ).map {
      GroupWindowCount(
        group: try $0.raw("id"), isNew: try $0["is_new"], wasVerified: try $0["was_verified"],
        before: try $0["before"], after: try $0["after"])
    }
  }

  /// The deploy of `release` and the one after it, the deploys whose range its registration decides.
  public func deploysRangedBy(release: ReleaseID) throws -> [DeployID] {
    try db.rows(
      """
      SELECT id FROM deploys WHERE release_id = \(release.rawValue) UNION
      SELECT id FROM deploys WHERE previous_id IN (SELECT id FROM deploys WHERE release_id = \(release.rawValue))
      ORDER BY id
      """
    ).map { try $0.raw("id") }
  }

  public func rangeInputs(of deploy: DeployID) throws -> RangeInputs {
    guard
      let row = try db.row(
        """
        SELECT releases.commits, deploys.previous_id IS NOT NULL AS has_previous,
        (SELECT previous.commits FROM deploys AS before
        JOIN releases AS previous ON previous.id = before.release_id
        WHERE before.id = deploys.previous_id) AS previous_commits
        FROM deploys JOIN releases ON releases.id = deploys.release_id WHERE deploys.id = \(deploy.rawValue)
        """)
    else { throw StoreError.noDeploy(deploy) }
    return RangeInputs(
      commits: try commits(try row["commits"]),
      hasPrevious: try row["has_previous"],
      previousCommits: try commits(try row["previous_commits"]))
  }

  /// The project's deploys made in [from, to] and each service's newest one, newest first, at most `limit`.
  public func deploys(project: ProjectID, from: Timestamp, to: Timestamp, limit: Int) throws
    -> [DeployRow]
  {
    try db.rows(
      """
      SELECT deploys.id, services.name AS service, releases.version, releases.build, deploys.at, deploys.range,
      deploys.verification, (SELECT json_group_array(id) FROM (SELECT finding_id AS id FROM finding_log
      WHERE json_extract(entry, '$.opened.deploy') = deploys.id ORDER BY finding_id))
      AS findings FROM deploys JOIN releases ON releases.id = deploys.release_id
      JOIN services ON services.id = releases.service_id
      WHERE services.project_id = \(project.rawValue)
      AND (deploys.at BETWEEN \(from.rawValue) AND \(to.rawValue) OR deploys.id =
      (SELECT max(newest.id) FROM deploys AS newest JOIN releases AS of_newest
      ON of_newest.id = newest.release_id WHERE of_newest.service_id = releases.service_id))
      ORDER BY deploys.at DESC, deploys.id DESC LIMIT \(limit)
      """
    ).map { row in
      DeployRow(
        id: try row.raw("id"), service: try row["service"], version: try row["version"],
        build: try row["build"],
        at: try row.raw("at"),
        range: try row.json("range"),
        verification: try row.json("verification"),
        findings: try row.json("findings"))
    }
  }

  private func commits(_ stored: String?) throws -> [CommitSHA]? {
    try stored.map { try decoded([CommitSHA].self, $0) }
  }
}

extension WriteTx {
  public func setVerification(_ verification: Verification, of deploy: DeployID) throws {
    try db.execute(
      """
      UPDATE deploys SET verification = \(try storedJSON(verification)) WHERE id = \(deploy.rawValue)
      """)
  }

  public func setRange(_ range: CommitRange, of deploy: DeployID) throws {
    try db.execute(
      """
      UPDATE deploys SET range = \(try storedJSON(range)) WHERE id = \(deploy.rawValue)
      """)
  }

  /// Registers the release's commits, newest first, adding the release; answers its id.
  public func register(
    service: ServiceID, version: String, build: String, commits: [CommitSHA], at now: Timestamp
  ) throws -> ReleaseID {
    let release = try self.release(service: service, version: version, build: build, debugIDs: [])
    try db.execute(
      """
      UPDATE releases SET registered_at = \(now.rawValue), commits = \(try storedJSON(commits))
      WHERE id = \(release.rawValue)
      """)
    return release
  }

  /// Opens a finding of `deploy`'s `regression` at `now`, with its first log entry: the look's `verdict`, and the deploy.
  public func openFinding(
    project: ProjectID, regression: Regression, deploy: DeployID, sessions: Counted,
    verdict: Evidence, by author: String, at now: Timestamp
  ) throws -> FindingID {
    let finding = try insertFinding(
      project: project, evidence: .regression(regression, deploy: deploy, sessions: sessions),
      at: now)
    try log(.opened(verdict, deploy: deploy), on: finding, by: author, at: now)
    return finding
  }

  /// Opens the daily pass's finding of a group no finding named.
  public func openUntracked(
    project: ProjectID, _ week: Untracked, by author: String, at now: Timestamp
  ) throws -> FindingID {
    let finding = try insertFinding(project: project, evidence: .untracked(week), at: now)
    try log(.openedUntracked(week), on: finding, by: author, at: now)
    return finding
  }

  private func insertFinding(project: ProjectID, evidence: FindingEvidence, at now: Timestamp)
    throws -> FindingID
  {
    let id = try db.insert(
      """
      INSERT INTO findings (project_id, subject, state, opened_at, evidence)
      VALUES (\(project.rawValue), \(try storedJSON(evidence.subject)), \(try storedJSON(FindingState.open)),
      \(now.rawValue), \(try storedJSON(evidence)))
      """)
    return FindingID(rawValue: id)
  }
}
