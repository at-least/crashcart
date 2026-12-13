public import Domain
import Findings
import Foundation
public import Store

/// A person told of a finding's reason.
public struct Told: Equatable, Sendable {
  public var finding: FindingID
  public var project: String
  public var reason: PersonReason
  /// Of a stale fix: the deploys that held its commit and settled nothing.
  var unsettled: [UnsettledFix]
}

/// How a chat took a notification.
public enum Delivery: String, Encodable, Equatable, Sendable {
  case delivered
  /// Telegram refused the chat (it blocked or removed the bot) or the message: sending again changes nothing.
  case refused
  /// No answer, or another refusal: the notification is sent again once its claim ends.
  case failed
}

/// The notifications a tick sends, and those it deleted unsent as their reason passed.
public struct ClaimedNotifications: Equatable, Sendable {
  public var send: [DueNotification]
  public var passed: [DueNotification]
}

/// A claimed notification is sent again this long after, when its send ended with no word.
public let notificationClaim: Int64 = 60_000_000
/// Sends of one tick, each up to Telegram's timeout, stay far inside the watchdog's 180 s.
public let notificationsPerTick = 5

extension Service {
  /// Tells a person of each reason that stands with none told since its occasion began: logs it on the finding and
  /// queues it to each chat, in one write transaction that decides again on what it reads, written only when a read
  /// found one to tell.
  public func personPass(chats: [Int64], now: Timestamp) async throws -> [Told] {
    guard !(try await store.read { tx in try dueTells(tx, now: now) }).isEmpty else { return [] }
    return try await store.write { tx in
      let due = try dueTells(tx.read, now: now)
      for told in due {
        try tx.tell(
          told.reason, unsettled: told.unsettled, of: told.finding, chats: chats, at: now)
      }
      return due
    }
  }

  /// Claims at most `notificationsPerTick` of the notifications due, each due again `notificationClaim` later unless
  /// its delivery is recorded first, and deletes unsent those whose reason no longer stands (the finding moved since a
  /// person was to be told); a tick with none due writes nothing.
  public func claimNotifications(now: Timestamp) async throws -> ClaimedNotifications {
    guard try await store.read({ tx in try tx.hasDueNotification(now: now) }) else {
      return ClaimedNotifications(send: [], passed: [])
    }
    return try await store.write { tx in
      let due = try tx.read.dueNotifications(now: now, limit: notificationsPerTick)
      let standing = try tx.read.personCandidates().map { candidate in
        (
          finding: candidate.finding.id, reasons: standingReasons(facts(candidate), now: now),
          unsettled: unsettled(candidate)
        )
      }
      var claimed = ClaimedNotifications(send: [], passed: [])
      for var notification in due {
        let candidate = standing.first { $0.finding == notification.finding }
        if candidate?.reasons.contains(where: { $0.reason == notification.reason }) == true {
          try tx.claim(notification.id, until: now.adding(notificationClaim))
          notification.unsettled = candidate?.unsettled ?? []
          claimed.send.append(notification)
        } else {
          try tx.deleteNotification(notification.id)
          claimed.passed.append(notification)
        }
      }
      return claimed
    }
  }

  public func record(_ delivery: Delivery, of notification: DueNotification, now: Timestamp)
    async throws
  {
    switch delivery {
    case .delivered:
      try await store.write { tx in
        try tx.delivered(notification.id, chat: notification.chat, at: now)
      }
    case .refused:
      try await store.write { tx in
        try tx.refused(notification.id, chat: notification.chat, at: now)
      }
    case .failed:
      break
    }
  }
}

/// The reasons to tell now, by finding.
private func dueTells(_ tx: ReadTx, now: Timestamp) throws -> [Told] {
  try tx.personCandidates().flatMap { candidate in
    reasonsToTell(facts(candidate), now: now).map {
      Told(
        finding: candidate.finding.id, project: candidate.project, reason: $0,
        unsettled: $0 == .staleFix ? unsettled(candidate) : [])
    }
  }
}

func facts(_ candidate: PersonCandidate) -> PersonFacts {
  PersonFacts(
    state: candidate.finding.state, openSince: candidate.openSince,
    escalation: candidate.finding.escalation, fixDeploys: candidate.fixDeploys,
    told: candidate.told.map { ToldAt($0.reason, at: $0.at) })
}

/// The decided deploys that hold the commit of a candidate's fix, each with why it settled nothing.
func unsettled(_ candidate: PersonCandidate) -> [UnsettledFix] {
  guard case .fixed(_, let declaredAt, _) = candidate.finding.state else { return [] }
  return unsettledFix(candidate.fixDeploys, declaredAt: declaredAt)
}
