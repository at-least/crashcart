public import Domain
import Foundation
import OneSQLite

/// A fixed finding with the deploys whose releases registered its commit.
public struct FixedFinding: Sendable {
  public var id: FindingID
  public var projectID: ProjectID
  public var commit: CommitSHA
  public var declaredAt: Timestamp
  /// By id.
  public var deploys: [FixDeploy]
}

extension ReadTx {
  /// When the oldest report the worker has not read arrived.
  public func oldestWaitingReport() throws -> Timestamp? {
    try db.row(
      """
      SELECT MIN(received_at) AS oldest FROM reports WHERE symbolication = \(sql: waitingLiteral)
      """)?.rawIfAny("oldest")
  }

  /// Every fixed finding, by id.
  public func fixedFindings() throws -> [FixedFinding] {
    try db.rows(
      """
      SELECT \(sql: findingColumns) FROM findings WHERE json_extract(state, '$.fixed') IS NOT NULL
      ORDER BY id
      """
    ).map { row in
      let finding = try StoredFinding(row: row)
      guard case .fixed(let commit, let declaredAt, _) = finding.state else {
        preconditionFailure("the query reads only findings whose state is fixed")
      }
      return FixedFinding(
        id: finding.id, projectID: finding.projectID, commit: commit, declaredAt: declaredAt,
        deploys: try deploys(holding: commit, service: finding.serviceID))
    }
  }
}
