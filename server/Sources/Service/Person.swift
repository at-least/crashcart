public import Domain
import Findings
import Foundation
public import Store

/// A finding's reason a person is told of, or is not told of as Telegram is off.
public struct DueReason: Equatable, Sendable {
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

/// What a tick left untold while Telegram is off, and the notifications it deleted unsent.
public struct LeftUntold: Equatable, Sendable {
  public var reasons: [DueReason]
  public var dropped: [DueNotification]
}

/// A claimed notification is sent again this long after, when its send ended with no word.
public let notificationClaim: Int64 = 60_000_000
/// Sends of one tick, each up to Telegram's timeout, stay far inside the watchdog's 180 s.
public let notificationsPerTick = 5

extension Service {
  /// Tells a person of each reason that stands and that the log holds neither as told nor as untold since its occasion
  /// began: logs it on the finding and queues it to each chat, in one write transaction that decides again on what it
  /// reads, written only when a read found one to tell.
  public func tellDue(chats: [Int64], now: Timestamp) async throws -> [DueReason] {
    guard !(try await store.read { tx in try dueReasons(tx, now: now) }).isEmpty else { return [] }
    return try await store.write { tx in
      let due = try dueReasons(tx.read, now: now)
      for told in due {
        try tx.tell(
          told.reason, unsettled: told.unsettled, of: told.finding, chats: chats, at: now)
      }
      return due
    }
  }

  /// The person pass while Telegram is off, in one write transaction, so nothing waits unsent and Telegram turned on
  /// later tells what comes due from then: each notification left unsent from a time it was on is deleted, and its
  /// reason, if it still stands, logged as untold unless another chat took it; then each reason due is logged as untold
  /// and queued nowhere. A tick that finds neither writes nothing.
  public func leaveDueUntold(now: Timestamp) async throws -> LeftUntold {
    let isNothingLeft = try await store.read { tx in
      try tx.unsentNotifications().isEmpty && dueReasons(tx, now: now).isEmpty
    }
    if isNothingLeft { return LeftUntold(reasons: [], dropped: []) }
    return try await store.write { tx in
      let dropped = try tx.read.unsentNotifications()
      let untold =
        try undeliveredReasons(tx.read, dropped, now: now) + dueReasons(tx.read, now: now)
      for notification in dropped {
        try tx.deleteNotification(notification.id)
      }
      for left in untold {
        try tx.leaveUntold(left.reason, unsettled: left.unsettled, of: left.finding, at: now)
      }
      return LeftUntold(reasons: untold, dropped: dropped)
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
private func dueReasons(_ tx: ReadTx, now: Timestamp) throws -> [DueReason] {
  try tx.personCandidates().flatMap { candidate in
    reasonsToTell(facts(candidate), now: now).map { dueReason($0, of: candidate) }
  }
}

/// The standing reasons the log holds as told of which a notification is among `unsent` and no chat took one. One that
/// no longer stands is left out: an untold entry now would end an occasion of it that has begun and is not due yet.
private func undeliveredReasons(_ tx: ReadTx, _ unsent: [DueNotification], now: Timestamp) throws
  -> [DueReason]
{
  try tx.personCandidates().flatMap { candidate in
    let facts = facts(candidate)
    let due = reasonsToTell(facts, now: now)
    return try standingReasons(facts, now: now).map(\.reason).filter { reason in
      try !due.contains(reason)
        && unsent.contains { $0.finding == candidate.finding.id && $0.reason == reason }
        && !tx.wasDelivered(reason, of: candidate.finding.id)
    }.map { dueReason($0, of: candidate) }
  }
}

private func dueReason(_ reason: PersonReason, of candidate: PersonCandidate) -> DueReason {
  DueReason(
    finding: candidate.finding.id, project: candidate.project, reason: reason,
    unsettled: reason == .staleFix ? unsettled(candidate) : [])
}

func facts(_ candidate: PersonCandidate) -> PersonFacts {
  PersonFacts(
    state: candidate.finding.state, openSince: candidate.openSince,
    escalation: candidate.finding.escalation, fixDeploys: candidate.fixDeploys,
    logged: candidate.logged.map { LoggedReason($0.reason, at: $0.at) })
}

/// The decided deploys that hold the commit of a candidate's fix, each with why it settled nothing.
func unsettled(_ candidate: PersonCandidate) -> [UnsettledFix] {
  guard case .fixed(_, let declaredAt, _) = candidate.finding.state else { return [] }
  return unsettledFix(candidate.fixDeploys, declaredAt: declaredAt)
}
