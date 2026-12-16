public import Domain
import Foundation
import OneDB

/// An open or fixed finding with what its person reasons are read from.
public struct PersonCandidate: Sendable {
  public var finding: StoredFinding
  public var project: String
  /// When it last became open: opened, reopened or recurred.
  public var openSince: Timestamp
  /// The deploys whose releases registered its fix's commit, by id.
  public var fixDeploys: [FixDeploy]
}

extension ReadTx {
  /// Every open or fixed finding, by id.
  public func personCandidates() throws -> [PersonCandidate] {
    let reopened = try storedJSON(FindingLogEntry.moved(.open))
    let rows = try db.rows(
      """
      SELECT findings.id, findings.project_id, findings.subject, findings.state, findings.evidence,
      findings.opened_at, findings.escalation, projects.slug,
      COALESCE((SELECT MAX(at) FROM finding_log WHERE finding_id = findings.id AND entry = \(reopened)),
      findings.opened_at) AS open_since FROM findings
      JOIN projects ON projects.id = findings.project_id
      WHERE json_extract(state, '$.open') IS NOT NULL OR json_extract(state, '$.fixed') IS NOT NULL
      ORDER BY findings.id
      """)
    return try rows.map { row in
      let finding = try StoredFinding(row: row)
      var fixDeploys: [FixDeploy] = []
      if case .fixed(let commit, _, _) = finding.state {
        fixDeploys = try deploys(holding: commit, project: finding.projectID)
      }
      return PersonCandidate(
        finding: finding, project: try row["slug"], openSince: try row.raw("open_since"),
        fixDeploys: fixDeploys)
    }
  }
}
