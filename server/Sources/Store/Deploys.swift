public import Domain
import Foundation
import OneDB

/// A deploy whose verification watches for its verdict.
public struct WatchedDeploy: Equatable, Sendable {
  public var id: DeployID
  public var projectID: ProjectID
  public var releaseID: ReleaseID
  /// The project's first deploy.
  public var isBaseline: Bool
  /// The round it watches, with the installs its release has now.
  public var round: Round
  /// When the round before gave its verdict, nil in the first.
  public var lastVerdictAt: Timestamp?
}

/// A deploy whose newest round gave its verdict.
public struct DecidedDeploy: Equatable, Sendable {
  public var id: DeployID
  public var isBaseline: Bool
  /// The installs its release had at that verdict.
  public var installs: Int
}

/// One group's events in a look's windows.
public struct GroupWindowCount: Equatable, Sendable {
  public var group: GroupID
  /// Its first production report is in the deployed release.
  public var isNew: Bool
  /// Its newest finding no look of this deploy opened was verified by an earlier deploy or an earlier round of this
  /// one, and not error_rate's.
  public var wasVerified: Bool
  public var before: Int
  public var after: Int
  /// The release's events since the verdict of the round before, the window after included.
  public var sinceVerdict: Int
}

/// What a deploy's range is computed from.
public struct RangeInputs: Equatable, Sendable {
  public var release: ReleaseID
  /// The release's registered commits, newest first; nil when it was never registered.
  public var commits: [CommitSHA]?
  /// Whether a deploy came before it in the project.
  public var hasPrevious: Bool
  /// The previous deploy's release's commits, nil when it was never registered or there is none.
  public var previousCommits: [CommitSHA]?
}

extension ReadTx {
  /// The deploys still watching whose next look is due at `now`, by id.
  public func dueDeploys(now: Timestamp) throws -> [WatchedDeploy] {
    try watchedDeploys(
      where: "json_extract(deploys.verification, '$.watching.nextLookAt') <= \(now.rawValue)")
  }

  /// The deploys still watching, by id.
  public func watchedDeploys() throws -> [WatchedDeploy] {
    try watchedDeploys(where: "json_extract(deploys.verification, '$.watching') IS NOT NULL")
  }

  private func watchedDeploys(where condition: SQL) throws -> [WatchedDeploy] {
    try db.rows(
      """
      SELECT deploys.id, releases.project_id, deploys.release_id, deploys.round_from, releases.installs,
      deploys.previous_id IS NULL AS is_baseline,
      json_array_length(deploys.earlier_verdicts) + 1 AS round,
      json_extract(deploys.earlier_verdicts, '$[#-1].evidence.lookedAt') AS last_verdict_at FROM deploys
      JOIN releases ON releases.id = deploys.release_id
      WHERE \(sql: condition) ORDER BY deploys.id
      """
    ).map {
      WatchedDeploy(
        id: try $0.raw("id"), projectID: try $0.raw("project_id"),
        releaseID: try $0.raw("release_id"), isBaseline: try $0["is_baseline"],
        round: Round(
          number: try $0["round"], from: try $0.raw("round_from"), installs: try $0["installs"]),
        lastVerdictAt: try $0.rawIfAny("last_verdict_at"))
    }
  }

  /// The release's deploy, when its newest round has given its verdict.
  public func decidedDeploy(of release: ReleaseID) throws -> DecidedDeploy? {
    try db.row(
      """
      SELECT id, previous_id IS NULL AS is_baseline,
      json_extract(verification, '$.decided.evidence.round.installs') AS installs FROM deploys
      WHERE release_id = \(release.rawValue) AND json_extract(verification, '$.decided') IS NOT NULL
      """
    ).map {
      DecidedDeploy(
        id: try $0.raw("id"), isBaseline: try $0["is_baseline"], installs: try $0["installs"])
    }
  }

  /// Sessions and crashed sessions of `release` in the minutes `after`, and of the project's other releases in the
  /// minutes `before`.
  public func exposures(
    project: ProjectID, release: ReleaseID, before: ClosedRange<Int64>, after: ClosedRange<Int64>
  ) throws -> (before: Exposure, after: Exposure) {
    func exposure(where condition: SQL) throws -> Exposure {
      let row = try db.row(
        """
        SELECT COALESCE(SUM(sessions), 0) AS sessions, COALESCE(SUM(crashed), 0) AS crashed
        FROM session_minutes WHERE \(sql: condition)
        """)
      return Exposure(sessions: try row?["sessions"] ?? 0, crashed: try row?["crashed"] ?? 0)
    }
    return (
      try exposure(
        where: """
          project_id = \(project.rawValue) AND release_id <> \(release.rawValue)
          AND minute BETWEEN \(before.lowerBound) AND \(before.upperBound)
          """),
      try exposure(
        where: """
          release_id = \(release.rawValue) AND minute BETWEEN \(after.lowerBound) AND \(after.upperBound)
          """)
    )
  }

  /// Each group with events of `deploy`'s release from the minute `since` (the round before's verdict, or the first of
  /// `after`) to the last of `after`, with those in the minutes `after` and those in the project's other releases in
  /// the minutes `before`, by group id.
  public func groupWindowCounts(
    project: ProjectID, deploy: DeployID, release: ReleaseID, before: ClosedRange<Int64>,
    after: ClosedRange<Int64>, since: Int64
  ) throws -> [GroupWindowCount] {
    try db.rows(
      """
      SELECT groups.id, groups.first_release_id = \(release.rawValue) AS is_new,
      COALESCE((SELECT json_extract(findings.state, '$.verified.byDeploy') <= \(deploy.rawValue)
      AND json_extract(findings.subject, '$.group.rule') <> 'errorRate'
      -- the build holds the fix that was verified: an old build that never did brings no return
      AND EXISTS (SELECT 1 FROM releases, json_each(releases.commits) AS registered
      WHERE releases.id = \(release.rawValue)
      AND registered.value = (SELECT json_extract(entry, '$.moved._0.fixed.commit')
      FROM finding_log WHERE finding_id = findings.id
      AND json_extract(entry, '$.moved._0.fixed.commit') IS NOT NULL ORDER BY id DESC LIMIT 1))
      FROM findings
      WHERE findings.project_id = groups.project_id
      AND json_extract(findings.subject, '$.group.id') = groups.id
      AND COALESCE(json_extract(findings.evidence, '$.regression.deploy'), 0) <> \(deploy.rawValue)
      ORDER BY findings.id DESC LIMIT 1), 0) AS was_verified,
      (SELECT COALESCE(SUM(count), 0) FROM error_minutes WHERE group_id = groups.id
      AND release_id <> \(release.rawValue)
      AND minute BETWEEN \(before.lowerBound) AND \(before.upperBound)) AS before,
      SUM(CASE WHEN error_minutes.minute >= \(after.lowerBound) THEN error_minutes.count ELSE 0 END) AS after,
      SUM(error_minutes.count) AS since_verdict FROM error_minutes
      JOIN groups ON groups.id = error_minutes.group_id
      WHERE groups.project_id = \(project.rawValue) AND error_minutes.release_id = \(release.rawValue)
      AND error_minutes.minute BETWEEN \(since) AND \(after.upperBound) GROUP BY groups.id
      ORDER BY groups.id
      """
    ).map {
      GroupWindowCount(
        group: try $0.raw("id"), isNew: try $0["is_new"], wasVerified: try $0["was_verified"],
        before: try $0["before"], after: try $0["after"], sinceVerdict: try $0["since_verdict"])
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
        SELECT deploys.release_id, releases.commits, deploys.previous_id IS NOT NULL AS has_previous,
        (SELECT previous.commits FROM deploys AS before
        JOIN releases AS previous ON previous.id = before.release_id
        WHERE before.id = deploys.previous_id) AS previous_commits
        FROM deploys JOIN releases ON releases.id = deploys.release_id WHERE deploys.id = \(deploy.rawValue)
        """)
    else { throw StoreError.noDeploy(deploy) }
    return RangeInputs(
      release: try row.raw("release_id"), commits: try commits(try row["commits"]),
      hasPrevious: try row["has_previous"],
      previousCommits: try commits(try row["previous_commits"]))
  }

  /// The project's deploys made in [from, to] and its newest one, newest first, at most `limit`.
  public func deploys(project: ProjectID, from: Timestamp, to: Timestamp, limit: Int) throws
    -> [DeployRow]
  {
    try db.rows(
      """
      SELECT deploys.id, releases.version, releases.build, deploys.at, deploys.range,
      deploys.verification, deploys.round_from, deploys.earlier_verdicts, (SELECT json_group_array(id) FROM (SELECT findings.id FROM findings
      WHERE json_extract(findings.evidence, '$.regression.deploy') = deploys.id ORDER BY findings.id))
      AS findings FROM deploys JOIN releases ON releases.id = deploys.release_id
      WHERE releases.project_id = \(project.rawValue)
      AND (deploys.at BETWEEN \(from.rawValue) AND \(to.rawValue) OR deploys.id =
      (SELECT max(newest.id) FROM deploys AS newest JOIN releases AS of_newest
      ON of_newest.id = newest.release_id WHERE of_newest.project_id = releases.project_id))
      ORDER BY deploys.at DESC, deploys.id DESC LIMIT \(limit)
      """
    ).map { row in
      DeployRow(
        id: try row.raw("id"), version: try row["version"], build: try row["build"],
        at: try row.raw("at"),
        range: try row.json("range"),
        verification: try row.json("verification"), roundFrom: try row.raw("round_from"),
        earlierVerdicts: try row.json("earlier_verdicts"),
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

  /// Begins a decided deploy's next round at `now`: its verdict joins the earlier ones, and it watches again.
  public func beginRound(of deploy: DeployID, at now: Timestamp, nextLookAt: Timestamp) throws {
    try db.execute(
      """
      UPDATE deploys SET
      earlier_verdicts = json_insert(earlier_verdicts, '$[#]', json(json_extract(verification, '$.decided'))),
      round_from = \(now.rawValue), verification = \(try storedJSON(Verification.watching(nextLookAt: nextLookAt)))
      WHERE id = \(deploy.rawValue)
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
    project: ProjectID, version: String, build: String, commits: [CommitSHA], at now: Timestamp
  ) throws -> ReleaseID {
    let release = try self.release(project: project, version: version, build: build, debugIDs: [])
    try db.execute(
      """
      UPDATE releases SET registered_at = \(now.rawValue), commits = \(try storedJSON(commits))
      WHERE id = \(release.rawValue)
      """)
    return release
  }

  /// Opens a finding at `now` with its first log entry.
  public func openFinding(
    project: ProjectID, evidence: FindingEvidence, verdict: Evidence, by author: String,
    at now: Timestamp
  ) throws -> FindingID {
    let finding = try insertFinding(project: project, evidence: evidence, at: now)
    try log(.opened(verdict), on: finding, by: author, at: now)
    return finding
  }

  /// Opens the daily pass's finding of a group that kept hitting users for a week.
  public func openOngoing(
    project: ProjectID, _ ongoing: Ongoing, by author: String, at now: Timestamp
  ) throws -> FindingID {
    let finding = try insertFinding(project: project, evidence: .ongoing(ongoing), at: now)
    try log(.openedOngoing(ongoing), on: finding, by: author, at: now)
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
