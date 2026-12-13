public import Domain
import Foundation
import OneDB

extension ReadTx {
  /// The chats whose last refusal is newer than their last delivery, by chat.
  public func refusingChats() throws -> [Int64] {
    try db.values(
      """
      SELECT chat FROM chats WHERE last_refused_at IS NOT NULL
      AND last_refused_at > COALESCE(last_delivered_at, 0) ORDER BY chat
      """)
  }

  /// When the oldest report the worker has not read arrived.
  public func oldestWaitingReport() throws -> Timestamp? {
    try db.row(
      """
      SELECT MIN(received_at) AS oldest FROM reports WHERE symbolication = \(sql: waitingLiteral)
      """)?.rawIfAny("oldest")
  }

  public func groupTitle(_ group: GroupID) throws -> String? {
    try db.value("SELECT title FROM groups WHERE id = \(group.rawValue)")
  }

  /// The findings dismissed at `since` or later, the newest dismissal first, each with its project's slug.
  public func dismissedFindings(since: Timestamp) throws -> [(StoredFinding, project: String)] {
    try db.rows(
      """
      SELECT findings.id, findings.project_id, findings.subject, findings.state, findings.evidence,
      findings.opened_at, findings.escalation, projects.slug FROM findings
      JOIN projects ON projects.id = findings.project_id
      WHERE json_extract(state, '$.dismissed.at') >= \(since.rawValue)
      ORDER BY json_extract(state, '$.dismissed.at') DESC, findings.id DESC
      """
    ).map { (try StoredFinding(row: $0), try $0["slug"]) }
  }
}
