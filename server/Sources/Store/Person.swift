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
  /// When the log says a person was told, or was not (an `untold` entry), by reason, oldest first.
  public var logged: [(reason: PersonReason, isTold: Bool, at: Timestamp)]
}

/// A notification due to a chat, with what its text says.
public struct DueNotification: Equatable, Sendable {
  public var id: Int64
  public var chat: Int64
  public var reason: PersonReason
  public var finding: FindingID
  public var project: String
  public var evidence: FindingEvidence
  public var state: FindingState
  public var escalation: Escalation?
  /// Of a stale fix, filled at the claim: the deploys that held its commit and settled nothing.
  public var unsettled: [UnsettledFix] = []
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
      let logged = try db.rows(
        """
        SELECT at, entry FROM finding_log WHERE finding_id = \(finding.id.rawValue)
        AND (json_extract(entry, '$.told') IS NOT NULL OR json_extract(entry, '$.untold') IS NOT NULL) ORDER BY id
        """
      ).compactMap { row -> (reason: PersonReason, isTold: Bool, at: Timestamp)? in
        switch try row.json("entry") as FindingLogEntry {
        case .told(let reason, _): (reason, true, try row.raw("at"))
        case .untold(let reason, _): (reason, false, try row.raw("at"))
        case .opened, .openedOngoing, .note, .moved, .escalated, .recurred: nil
        }
      }
      return PersonCandidate(
        finding: finding, project: try row["slug"], openSince: try row.raw("open_since"),
        fixDeploys: fixDeploys, logged: logged)
    }
  }
}

extension ReadTx {
  /// Whether a notification is due at `now`.
  public func hasDueNotification(now: Timestamp) throws -> Bool {
    try db.value(
      """
      SELECT EXISTS (SELECT 1 FROM notifications WHERE sent_at IS NULL AND due_at <= \(now.rawValue))
      """) ?? false
  }

  /// Every notification neither delivered nor refused, due or claimed, by id.
  public func unsentNotifications() throws -> [DueNotification] {
    try dueNotifications(now: Timestamp(rawValue: .max))
  }

  /// Whether a chat took a notification of `reason` since the finding's log last said a person was told of it. A
  /// refusal ends a notification too, so a chat's last delivery says whether it took it.
  public func wasDelivered(_ reason: PersonReason, of finding: FindingID) throws -> Bool {
    try db.value(
      """
      SELECT EXISTS (SELECT 1 FROM notifications JOIN chats ON chats.chat = notifications.chat
      WHERE finding_id = \(finding.rawValue) AND reason = \(reason.rawValue) AND sent_at >= (
      SELECT MAX(at) FROM finding_log WHERE finding_id = \(finding.rawValue)
      AND json_extract(entry, '$.told._0') = \(reason.rawValue)) AND last_delivered_at >= sent_at)
      """) ?? false
  }

  /// The notifications due at `now`, by id.
  public func dueNotifications(now: Timestamp) throws -> [DueNotification] {
    let rows = try db.rows(
      """
      SELECT notifications.id AS notification, notifications.chat, notifications.reason,
      findings.id, findings.project_id, findings.subject, findings.state, findings.evidence,
      findings.opened_at, findings.escalation, projects.slug FROM notifications
      JOIN findings ON findings.id = notifications.finding_id
      JOIN projects ON projects.id = findings.project_id
      WHERE notifications.sent_at IS NULL AND notifications.due_at <= \(now.rawValue) ORDER BY notifications.id
      """)
    return try rows.map { row in
      let finding = try StoredFinding(row: row)
      return DueNotification(
        id: try row["notification"], chat: try row["chat"], reason: try row.raw("reason"),
        finding: finding.id,
        project: try row["slug"], evidence: finding.evidence, state: finding.state,
        escalation: finding.escalation)
    }
  }
}

extension WriteTx {
  /// Logs that a person is told of `reason`, and queues it to each chat in place of one still unsent there: a message's
  /// words are the finding's as it stands at the send, so both would say the same.
  public func tell(
    _ reason: PersonReason, unsettled: [UnsettledFix], of finding: FindingID, chats: [Int64],
    at now: Timestamp
  ) throws {
    try log(.told(reason, unsettled: unsettled), on: finding, by: "crashcart", at: now)
    for chat in chats {
      try db.execute(
        """
        DELETE FROM notifications WHERE finding_id = \(finding.rawValue) AND reason = \(reason.rawValue)
        AND chat = \(chat) AND sent_at IS NULL
        """)
      try db.execute(
        """
        INSERT INTO notifications (finding_id, reason, chat, due_at)
        VALUES (\(finding.rawValue), \(reason.rawValue), \(chat), \(now.rawValue))
        """)
      try db.execute("INSERT INTO chats (chat) VALUES (\(chat)) ON CONFLICT DO NOTHING")
    }
  }

  /// Logs that no person is told of `reason`, for a cause `FindingLogEntry.untold` gives.
  public func leaveUntold(
    _ reason: PersonReason, unsettled: [UnsettledFix], of finding: FindingID, at now: Timestamp
  ) throws {
    try log(.untold(reason, unsettled: unsettled), on: finding, by: "crashcart", at: now)
  }

  /// Claims a notification: it is not due again before `until`, so a send that ends with no word is sent again then,
  /// at least once.
  public func claim(_ notification: Int64, until: Timestamp) throws {
    try db.execute(
      """
      UPDATE notifications SET due_at = \(until.rawValue) WHERE id = \(notification)
      """)
  }

  /// Deletes a notification that is not to be sent: its reason passed, Telegram is off, or its chat is no longer set.
  public func deleteNotification(_ notification: Int64) throws {
    try db.execute("DELETE FROM notifications WHERE id = \(notification)")
  }

  /// The chat took the message that told it of `notifications`.
  public func delivered(_ notifications: [Int64], chat: Int64, at now: Timestamp) throws {
    try end(notifications, at: now)
    try db.execute(
      """
      UPDATE chats SET last_delivered_at = \(now.rawValue) WHERE chat = \(chat)
      """)
  }

  /// Telegram refused the chat or the message: the notifications it told of are done, and the chat says so.
  public func refused(_ notifications: [Int64], chat: Int64, at now: Timestamp) throws {
    try end(notifications, at: now)
    try db.execute(
      """
      UPDATE chats SET last_refused_at = \(now.rawValue) WHERE chat = \(chat)
      """)
  }

  private func end(_ notifications: [Int64], at now: Timestamp) throws {
    for notification in notifications {
      try db.execute(
        """
        UPDATE notifications SET sent_at = \(now.rawValue) WHERE id = \(notification)
        """)
    }
  }
}
