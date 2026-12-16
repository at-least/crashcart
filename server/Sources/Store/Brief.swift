public import Domain
import Foundation
import OneDB

/// A deploy as a brief names it.
public struct BriefDeploy: Equatable, Sendable {
  public var id: DeployID
  public var release: ReleaseID
  public var version: String
  public var build: String
  public var at: Timestamp
  public var range: CommitRange
}

/// A group's line in a brief: its id, title and events.
public struct BriefGroup: Equatable, Sendable {
  public var id: GroupID
  public var title: String
  public var events: Int
}

public struct BriefGroupFacts: Sendable {
  public var title: String
  public var firstRelease: ReleaseID
  public var firstVersion: String
  public var firstBuild: String
  /// Its events by release, by release id.
  public var byRelease: [(version: String, build: String, events: Int)]
}

/// A report a brief samples.
public struct BriefReport: Equatable, Sendable {
  public var id: ReportID
  public var receivedAt: Timestamp
  /// A logged error's own time, the client's; nil for a platform's report.
  public var loggedAt: Timestamp?
  public var version: String
  public var build: String
  public var installID: String
  public var resolved: Resolved
}

public struct BriefLogEntry: Equatable, Sendable {
  public var at: Timestamp
  public var author: String
  public var entry: FindingLogEntry
}

extension ReadTx {
  /// The finding with its project's slug.
  public func findingOfProject(_ id: FindingID) throws -> (StoredFinding, project: String)? {
    try db.row(
      """
      SELECT findings.id, findings.project_id, findings.subject, findings.state, findings.evidence,
      findings.opened_at, findings.escalation, projects.slug FROM findings
      JOIN projects ON projects.id = findings.project_id WHERE findings.id = \(id.rawValue)
      """
    ).map { (try StoredFinding(row: $0), try $0["slug"]) }
  }

  /// The finding's log, oldest first.
  public func findingLog(_ id: FindingID) throws -> [BriefLogEntry] {
    try db.rows(
      """
      SELECT at, author, entry FROM finding_log WHERE finding_id = \(id.rawValue) ORDER BY id
      """
    ).map {
      BriefLogEntry(
        at: try $0.raw("at"), author: try $0["author"], entry: try $0.json("entry"))
    }
  }

  public func briefDeploy(_ id: DeployID) throws -> BriefDeploy? {
    try db.row(
      """
      SELECT deploys.id, deploys.release_id, releases.version, releases.build, deploys.at,
      deploys.range FROM deploys JOIN releases ON releases.id = deploys.release_id WHERE deploys.id = \(id.rawValue)
      """
    ).map {
      BriefDeploy(
        id: try $0.raw("id"), release: try $0.raw("release_id"), version: try $0["version"],
        build: try $0["build"],
        at: try $0.raw("at"), range: try $0.json("range"))
    }
  }

  public func briefGroup(_ group: GroupID) throws -> BriefGroupFacts? {
    guard
      let row = try db.row(
        """
        SELECT groups.title, groups.first_release_id, releases.version, releases.build FROM groups
        JOIN releases ON releases.id = groups.first_release_id WHERE groups.id = \(group.rawValue)
        """)
    else { return nil }
    let byRelease = try db.rows(
      """
      SELECT releases.version, releases.build, group_releases.events FROM group_releases
      JOIN releases ON releases.id = group_releases.release_id WHERE group_releases.group_id = \(group.rawValue)
      ORDER BY releases.id
      """
    ).map {
      (
        version: try $0["version"] as String, build: try $0["build"] as String,
        events: try $0["events"] as Int
      )
    }
    return BriefGroupFacts(
      title: try row["title"], firstRelease: try row.raw("first_release_id"),
      firstVersion: try row["version"],
      firstBuild: try row["build"], byRelease: byRelease)
  }

  /// The unsymbolicated errors still counted of the project's releases before `release`, by release and the files
  /// they lacked.
  public func unsymbolicatedBefore(_ release: ReleaseID, project: ProjectID) throws
    -> [(version: String, build: String, lacked: [DebugID], errors: Int)]
  {
    try db.rows(
      """
      SELECT releases.version, releases.build, unsymbolicated_minutes.missing,
      SUM(unsymbolicated_minutes.count) AS errors FROM unsymbolicated_minutes
      JOIN releases ON releases.id = unsymbolicated_minutes.release_id
      WHERE releases.project_id = \(project.rawValue) AND releases.id < \(release.rawValue)
      GROUP BY releases.id, unsymbolicated_minutes.missing
      ORDER BY releases.id, unsymbolicated_minutes.missing
      """
    ).map {
      (
        version: try $0["version"], build: try $0["build"],
        lacked: try $0.json("missing"), errors: try $0["errors"]
      )
    }
  }

  /// The other groups first seen in `release`, most events first, at most `limit`.
  public func groupsFirstSeen(in release: ReleaseID, besides group: GroupID, limit: Int) throws
    -> [BriefGroup]
  {
    try briefGroups(
      """
      SELECT groups.id, groups.title, COALESCE(SUM(group_releases.events), 0) AS events FROM groups
      LEFT JOIN group_releases ON group_releases.group_id = groups.id
      WHERE groups.first_release_id = \(release.rawValue) AND groups.id <> \(group.rawValue) GROUP BY groups.id
      ORDER BY events DESC, groups.id LIMIT \(limit)
      """)
  }

  /// The crash and hang groups with events in `release`, most first, at most `limit`: a crash rate's brief lists them,
  /// and a logged error ends no session.
  public func crashGroupsOfRelease(_ release: ReleaseID, limit: Int) throws -> [BriefGroup] {
    try briefGroups(
      """
      SELECT groups.id, groups.title, group_releases.events FROM group_releases
      JOIN groups ON groups.id = group_releases.group_id WHERE group_releases.release_id = \(release.rawValue)
      AND groups.outcome IN ('crash', 'hang')
      ORDER BY group_releases.events DESC, groups.id LIMIT \(limit)
      """)
  }

  private func briefGroups(_ sql: SQL) throws -> [BriefGroup] {
    try db.rows(sql).map {
      BriefGroup(id: try $0.raw("id"), title: try $0["title"], events: try $0["events"])
    }
  }

  /// The project's findings of the subject before `finding` (for a group, of any rule), newest first.
  public func earlierFindings(
    project: ProjectID, subject: FindingSubject, before finding: FindingID, limit: Int
  ) throws -> [StoredFinding] {
    let match: SQL =
      switch subject {
      case .group(let group, _): "json_extract(subject, '$.group.id') = \(group.rawValue)"
      case .crashRate: "subject = \(try storedJSON(FindingSubject.crashRate))"
      }
    return try db.rows(
      """
      SELECT \(sql: findingColumns) FROM findings
      WHERE project_id = \(project.rawValue) AND id < \(finding.rawValue) AND \(sql: match)
      ORDER BY id DESC LIMIT \(limit)
      """
    ).map(StoredFinding.init(row:))
  }

  /// The group's events by OS version and by device model, most first, at most `limit`.
  public func shares(of group: GroupID, limit: Int) throws -> [(
    dimension: String, value: String, count: Int
  )] {
    try db.rows(
      """
      SELECT dimension, value, count FROM group_shares WHERE group_id = \(group.rawValue)
      ORDER BY count DESC, dimension, value LIMIT \(limit)
      """
    ).map { (dimension: try $0["dimension"], value: try $0["value"], count: try $0["count"]) }
  }

  /// The group's first read report and its newest `newest`, oldest first.
  public func sampleReports(of group: GroupID, newest: Int) throws -> [BriefReport] {
    let read: SQL = """
      SELECT reports.id, reports.received_at, reports.logged_at, releases.version, releases.build,
      reports.install_id, reports.symbolication FROM reports JOIN releases ON releases.id = reports.release_id
      WHERE reports.group_id = \(group.rawValue) AND json_extract(reports.symbolication, '$.done') IS NOT NULL
      """
    let rows =
      try db.rows("\(sql: read) ORDER BY reports.id LIMIT 1")
      + db.rows("\(sql: read) ORDER BY reports.id DESC LIMIT \(newest)")
    var seen: [ReportID] = []
    var reports: [BriefReport] = []
    for row in try rows.sorted(by: { try ($0["id"] as Int64) < ($1["id"] as Int64) }) {
      let id: ReportID = try row.raw("id")
      guard !seen.contains(id),
        case .done(let resolved) = try row.json("symbolication") as Symbolication
      else { continue }
      seen.append(id)
      reports.append(
        BriefReport(
          id: id, receivedAt: try row.raw("received_at"), loggedAt: try row.rawIfAny("logged_at"),
          version: try row["version"],
          build: try row["build"],
          installID: try row["install_id"], resolved: resolved))
    }
    return reports
  }
}
