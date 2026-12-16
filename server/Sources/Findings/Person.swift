public import Domain

/// Past the daily agent run: a finding that run has not reached is not yet a person's.
public let agentWait: Int64 = 25 * 3_600_000_000
/// A fix no deploy has settled by then was likely merged under another commit, never merged, or brought by a deploy
/// that could not judge it (too few sessions, unsymbolicated errors in its window, or registered after its verdict).
public let fixStaleAfter: Int64 = 7 * 86_400_000_000

/// What the person reasons of a finding are read from.
public struct PersonFacts: Equatable, Sendable {
  public var state: FindingState
  /// When it last became open: opened, reopened or recurred.
  public var openSince: Timestamp
  public var escalation: Escalation?
  /// The deploys whose releases registered the commit of its fix, by id.
  public var fixDeploys: [FixDeploy]
  /// The reasons a person was told of, or not told of as Telegram was off, oldest first.
  public var logged: [LoggedReason]

  public init(
    state: FindingState, openSince: Timestamp, escalation: Escalation?, fixDeploys: [FixDeploy],
    logged: [LoggedReason]
  ) {
    self.state = state
    self.openSince = openSince
    self.escalation = escalation
    self.fixDeploys = fixDeploys
    self.logged = logged
  }
}

/// The finding's log says at `at` that a person was told of `reason`, or was not as Telegram was off: either ends the
/// occasion, so a reason is told once and Telegram turned on sends no old message.
public struct LoggedReason: Equatable, Sendable {
  public var reason: PersonReason
  public var at: Timestamp

  public init(_ reason: PersonReason, at: Timestamp) {
    self.reason = reason
    self.at = at
  }
}

/// A reason a person is asked about a finding now, and when its occasion began: a person is told once an occasion.
public struct StandingReason: Equatable, Sendable {
  public var reason: PersonReason
  public var since: Timestamp
}

/// The one list of reasons the attention tool and Telegram read: an escalation of an open or fixed finding; an open finding no
/// agent took within `agentWait`; a fix no deploy settled within `fixStaleAfter`, while none that could still watches.
public func standingReasons(_ facts: PersonFacts, now: Timestamp) -> [StandingReason] {
  var reasons: [StandingReason] = []
  switch facts.state {
  case .open:
    if let escalation = facts.escalation {
      reasons.append(StandingReason(reason: .escalated, since: escalation.at))
    } else if now >= facts.openSince.adding(agentWait) {
      reasons.append(StandingReason(reason: .waiting, since: facts.openSince))
    }
  case .fixed(_, let declaredAt, _):
    if let escalation = facts.escalation {
      reasons.append(StandingReason(reason: .escalated, since: escalation.at))
    }
    if !isFixWatched(facts.fixDeploys), now >= declaredAt.adding(fixStaleAfter) {
      reasons.append(StandingReason(reason: .staleFix, since: declaredAt))
    }
  case .verified, .dismissed:
    break
  }
  return reasons
}

/// Whether a deploy that holds a fix's commit still watches, and may yet settle it.
public func isFixWatched(_ deploys: [FixDeploy]) -> Bool {
  deploys.contains { if case .watching = $0.verification { true } else { false } }
}

/// The decided deploys among those that hold the commit of a fix declared at `declaredAt`, each with why its verdict
/// settled nothing: one that judged the fix left it for too few sessions or for unsymbolicated errors, as `judgeFix`
/// does; one decided before the fix was declared, or before its release was registered, judged none.
public func unsettledFix(_ deploys: [FixDeploy], declaredAt: Timestamp) -> [UnsettledFix] {
  deploys.compactMap { held in
    guard case .decided(_, let evidence) = held.verification else { return nil }
    let why: UnsettledFix.Why
    if evidence.lookedAt < declaredAt || (held.registeredAt.map { $0 > evidence.lookedAt } ?? true)
    {
      why = .decidedBefore
    } else if evidence.unsymbolicated.errors > 0 {
      why = .unsymbolicated(errors: evidence.unsymbolicated.errors)
    } else if evidence.after.sessions < minSessions {
      why = .tooFewSessions(evidence.after.sessions)
    } else {
      why = .decidedBefore
    }
    return UnsettledFix(deploy: held.deploy, round: evidence.round.number, why: why)
  }
}

/// The standing reasons the log does not hold, as told or as untold, since their occasion began.
public func reasonsToTell(_ facts: PersonFacts, now: Timestamp) -> [PersonReason] {
  standingReasons(facts, now: now).filter { standing in
    !facts.logged.contains { $0.reason == standing.reason && $0.at >= standing.since }
  }.map(\.reason)
}
