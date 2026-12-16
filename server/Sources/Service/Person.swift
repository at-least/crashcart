public import Domain
import Findings
import Foundation
public import Store

/// A finding's reason a person is told of, or is not told of (`FindingLogEntry.untold`).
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

/// One message to a chat, and the notifications it ends.
public enum ClaimedMessage: Equatable, Sendable {
  case oneReason(DueNotification)
  /// How many findings need a person for a reason once left untold: those of these notifications, all the chat's.
  case countOfLeftUntold([DueNotification], chat: Int64)

  public var chat: Int64 {
    switch self {
    case .oneReason(let notification): notification.chat
    case .countOfLeftUntold(_, let chat): chat
    }
  }

  public var notifications: [DueNotification] {
    switch self {
    case .oneReason(let notification): [notification]
    case .countOfLeftUntold(let notifications, _): notifications
    }
  }
}

/// The messages a tick sends, and the notifications it deleted unsent as their reason passed.
public struct ClaimedNotifications: Equatable, Sendable {
  public var send: [ClaimedMessage]
  public var passed: [DueNotification]
}

/// What a tick tells a person.
public struct ToldNow: Equatable, Sendable {
  /// Those due, each in a message of its own.
  public var alone: [DueReason]
  /// Those left untold, in one message that counts their findings.
  public var counted: [DueReason]
  /// The notifications deleted unsent as their chat is no longer one Telegram is set to tell.
  public var dropped: [DueNotification]
  /// The standing reasons of those that no chat took and none now set is still to take: logged as untold, and so among
  /// `counted`.
  public var untold: [DueReason]
}

/// What a tick left untold while Telegram is off, and the notifications it deleted unsent.
public struct LeftUntold: Equatable, Sendable {
  public var reasons: [DueReason]
  public var dropped: [DueNotification]
}

/// A claimed notification is sent again this long after, when its send ended with no word.
public let notificationClaim: Int64 = 60_000_000
/// Messages of one tick, each up to Telegram's timeout, stay far inside the watchdog's 180 s.
public let messagesPerTick = 5

extension Service {
  /// Tells a person of each standing reason that is due, or that was left untold: logs it as told on the finding
  /// and queues it to each chat, in one write transaction that decides again on what it reads, written only when a read
  /// found one to tell or a notification to delete. Before that, in the same transaction, each notification unsent to a chat not
  /// among `chats` is deleted, so a message goes only to the chats now set. The log then holds the reason as told, so no
  /// later start counts it again.
  public func tellDue(chats: [Int64], now: Timestamp) async throws -> ToldNow {
    let isNothingToDo = try await store.read { tx in
      try tx.unsentNotifications().allSatisfy { chats.contains($0.chat) }
        && reasons(.due, tx, now: now).isEmpty && reasons(.leftUntold, tx, now: now).isEmpty
    }
    if isNothingToDo { return ToldNow(alone: [], counted: [], dropped: [], untold: []) }
    return try await store.write { tx in
      let dropped = try tx.read.unsentNotifications().filter { !chats.contains($0.chat) }
      let untold = try dropUnsent(dropped, tx, now: now)
      let told = ToldNow(
        alone: try reasons(.due, tx.read, now: now),
        counted: try reasons(.leftUntold, tx.read, now: now), dropped: dropped, untold: untold)
      for one in told.counted + told.alone {
        try tx.tell(one.reason, unsettled: one.unsettled, of: one.finding, chats: chats, at: now)
      }
      return told
    }
  }

  /// The person pass while Telegram is off, in one write transaction, so nothing waits unsent and Telegram turned on
  /// later sends one count of what still stands, never a message of each: each notification left unsent from a time it
  /// was on is deleted, and its reason, if it still stands, logged as untold unless another chat took it; then each
  /// reason due is logged as untold and queued nowhere. A tick that finds neither writes nothing.
  public func leaveDueUntold(now: Timestamp) async throws -> LeftUntold {
    let isNothingLeft = try await store.read { tx in
      try tx.unsentNotifications().isEmpty && reasons(.due, tx, now: now).isEmpty
    }
    if isNothingLeft { return LeftUntold(reasons: [], dropped: []) }
    return try await store.write { tx in
      let dropped = try tx.read.unsentNotifications()
      let untold = try dropUnsent(dropped, tx, now: now)
      let due = try reasons(.due, tx.read, now: now)
      try leaveUntold(due, tx, now: now)
      return LeftUntold(reasons: untold + due, dropped: dropped)
    }
  }

  /// Claims the notifications due of at most `messagesPerTick` messages, each due again `notificationClaim` later
  /// unless its delivery is recorded first, and deletes unsent those whose reason no longer stands (the finding moved
  /// since a person was to be told); a tick with none due writes nothing. A chat's notifications of reasons once left
  /// untold are one message, which counts the findings that still stand.
  public func claimNotifications(now: Timestamp) async throws -> ClaimedNotifications {
    guard try await store.read({ tx in try tx.hasDueNotification(now: now) }) else {
      return ClaimedNotifications(send: [], passed: [])
    }
    return try await store.write { tx in
      let candidates = try tx.read.personCandidates().map { candidate in
        let facts = facts(candidate)
        return (
          finding: candidate.finding.id,
          tellings: standingReasons(facts, now: now).map {
            (reason: $0.reason, telling: telling(of: $0, facts))
          },
          unsettled: unsettled(candidate)
        )
      }
      var alone: [DueNotification] = []
      var counted: [DueNotification] = []
      var passed: [DueNotification] = []
      for var notification in try tx.read.dueNotifications(now: now) {
        let candidate = candidates.first { $0.finding == notification.finding }
        guard let candidate,
          let standing = candidate.tellings.first(where: { $0.reason == notification.reason })
        else {
          try tx.deleteNotification(notification.id)
          passed.append(notification)
          continue
        }
        notification.unsettled = candidate.unsettled
        if standing.telling == .counted {
          counted.append(notification)
        } else {
          alone.append(notification)
        }
      }
      let counts = Set(counted.map(\.chat)).sorted().map { chat in
        ClaimedMessage.countOfLeftUntold(counted.filter { $0.chat == chat }, chat: chat)
      }
      let claimed = Array((counts + alone.map(ClaimedMessage.oneReason)).prefix(messagesPerTick))
      for notification in claimed.flatMap(\.notifications) {
        try tx.claim(notification.id, until: now.adding(notificationClaim))
      }
      return ClaimedNotifications(send: claimed, passed: passed)
    }
  }

  public func record(_ delivery: Delivery, of message: ClaimedMessage, now: Timestamp) async throws
  {
    let notifications = message.notifications.map(\.id)
    switch delivery {
    case .delivered:
      try await store.write { tx in
        try tx.delivered(notifications, chat: message.chat, at: now)
      }
    case .refused:
      try await store.write { tx in
        try tx.refused(notifications, chat: message.chat, at: now)
      }
    case .failed:
      break
    }
  }
}

/// Deletes `dropped` unsent, and logs as untold, and answers, the standing reasons that lose their last message by it.
private func dropUnsent(_ dropped: [DueNotification], _ tx: WriteTx, now: Timestamp) throws
  -> [DueReason]
{
  for notification in dropped {
    try tx.deleteNotification(notification.id)
  }
  let untold = try undeliveredReasons(tx.read, dropped, now: now)
  try leaveUntold(untold, tx, now: now)
  return untold
}

private func leaveUntold(_ reasons: [DueReason], _ tx: WriteTx, now: Timestamp) throws {
  for left in reasons {
    try tx.leaveUntold(left.reason, unsettled: left.unsettled, of: left.finding, at: now)
  }
}

/// The standing reasons of every finding of which a person was told as `wanted` says, by finding.
private func reasons(_ wanted: Telling, _ tx: ReadTx, now: Timestamp) throws -> [DueReason] {
  try tx.personCandidates().flatMap { candidate in
    Findings.reasons(wanted, facts(candidate), now: now).map { dueReason($0, of: candidate) }
  }
}

/// The standing reasons the log holds as told of which a notification is among `dropped`, none is still queued and no
/// chat took one. One that no longer stands is left out: an untold entry now would end an occasion of it that has begun
/// and is not due yet.
private func undeliveredReasons(_ tx: ReadTx, _ dropped: [DueNotification], now: Timestamp) throws
  -> [DueReason]
{
  let queued = try tx.unsentNotifications()
  return try tx.personCandidates().flatMap { candidate in
    let facts = facts(candidate)
    let due = Findings.reasons(.due, facts, now: now)
    return try standingReasons(facts, now: now).map(\.reason).filter { reason in
      try !due.contains(reason)
        && dropped.contains { $0.finding == candidate.finding.id && $0.reason == reason }
        && !queued.contains { $0.finding == candidate.finding.id && $0.reason == reason }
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
    logged: candidate.logged.map { LoggedReason($0.reason, isTold: $0.isTold, at: $0.at) })
}

/// The decided deploys that hold the commit of a candidate's fix, each with why it settled nothing.
func unsettled(_ candidate: PersonCandidate) -> [UnsettledFix] {
  guard case .fixed(_, let declaredAt, _) = candidate.finding.state else { return [] }
  return unsettledFix(candidate.fixDeploys, declaredAt: declaredAt)
}
