public import Domain

/// What moves a finding.
public enum FindingEvent: Equatable, Sendable {
  case fix(commit: CommitSHA, by: TokenName)
  case dismiss(reason: String, by: TokenName)
  case reopen(by: TokenName)
  /// A deploy that brought the fix decided with no recurrence.
  case verify(byDeploy: DeployID)
  /// Its subject came back.
  case recur
}

/// The one transition of a finding: open → fixed → verified, plus dismissed, which reopen undoes; a recurrence
/// reopens a fix. No state is a dead end: an open, fixed or verified finding can be dismissed, a dismissed one
/// reopened or fixed.
public func next(_ state: FindingState, _ event: FindingEvent, now: Timestamp) throws(Refusal)
  -> FindingState
{
  switch (state, event) {
  case (.verified, .fix):
    throw .fixOfAVerifiedFinding
  case (_, .fix(let commit, let by)):
    return .fixed(commit: commit, declaredAt: now, by: by)
  case (.dismissed, .dismiss):
    throw .dismissalOfADismissedFinding
  case (_, .dismiss(let reason, let by)):
    return .dismissed(reason: reason, by: by, at: now)
  case (.dismissed, .reopen):
    return .open
  case (_, .reopen):
    throw .reopenOfAFindingNotDismissed
  case (.fixed, .verify(let deploy)):
    return .verified(byDeploy: deploy, at: now)
  case (.fixed, .recur):
    return .open
  case (_, .verify), (_, .recur):
    return state
  }
}

/// What a regression does to a dismissed finding of its subject.
public enum AfterDismissal: Equatable, Sendable {
  /// A note on the dismissed finding: it holds.
  case note
  case reopen
  /// A finding of its own.
  case openAnew
}

/// A group's dismissal holds for its group; a dismissed error_rate reopens only above the rate it was dismissed at,
/// scaled by sessions; a crash rate's opens anew.
public func afterDismissal(of dismissed: FindingEvidence, regression: Regression, sessions: Int)
  -> AfterDismissal
{
  switch dismissed {
  case .regression(let found, _, _, _):
    switch found.subject {
    case .crashRate:
      return .openAnew
    case .group(_, .errorRate):
      return hasRisen(over: dismissed, regression: regression, sessions: sessions)
        ? .reopen : .note
    case .group:
      return .note
    }
  case .ongoing:
    return .note
  }
}

/// Whether `regression`, in `sessions`, rose over the rate a finding of a rate stands for, scaled by sessions.
func hasRisen(over stood: FindingEvidence, regression: Regression, sessions: Int) -> Bool {
  guard case .regression(let found, _, let foundSessions, _) = stood else { return false }
  let expected = scaled(Double(found.after), from: foundSessions, to: sessions)
  return rose(regression.after, expected: expected)
}

/// Whether a regression that meets a finding its own deploy opened or noted before reopens it: one regression is told
/// once, so only a dismissed rate does, when a later round found it risen over the rate it was dismissed at.
public func reopensSettled(
  _ newest: (state: FindingState, evidence: FindingEvidence), regression: Regression, sessions: Int
) -> Bool {
  guard case .dismissed = newest.state else { return false }
  return newest.evidence.subject.isRate
    && hasRisen(over: newest.evidence, regression: regression, sessions: sessions)
}

/// What a verdict's regression does with the newest finding of its subject.
public enum Settlement: Equatable, Sendable {
  case openFinding
  /// It logs `recurred` on that finding.
  case logRecurrence
  /// It logs `recurred` on that dismissed finding, which reopens standing for the new rate.
  case reopen
}

/// An open or fixed finding logs the recurrence; a verified one is followed by a finding of its own, unless
/// `lacksTheFix`: a later deploy verified it, and the deploy that sees it was built without the fix; a dismissed one as `afterDismissal` says. A subject
/// with no finding opens one.
public func settlement(
  of regression: Regression, sessions: Int,
  newest: (state: FindingState, evidence: FindingEvidence), lacksTheFix: Bool
) -> Settlement {
  switch newest.state {
  case .open, .fixed:
    return .logRecurrence
  case .verified:
    return lacksTheFix ? .logRecurrence : .openFinding
  case .dismissed:
    switch afterDismissal(of: newest.evidence, regression: regression, sessions: sessions) {
    case .note: return .logRecurrence
    case .reopen: return .reopen
    case .openAnew: return .openFinding
    }
  }
}

/// A fixed finding as a deploy that brought its commit judges it.
public enum FixJudgment: Equatable, Sendable {
  case verified
  case recurred
  /// Too few sessions to tell it gone, or errors in the window that made no group: a later deploy judges it.
  case waiting
}

/// A group's error is back when it happens at all, or for error_rate when it rose over the rate before the
/// regression; a crash rate is back when it rose over the rate before the regression; either is gone after
/// `minSessions` sessions without, in a window all of whose errors were grouped: `unsymbolicated` of them were not,
/// and any may be the error the fix was for, so a window with one verifies nothing.
public func judgeFix(
  _ found: FindingEvidence, after: Exposure, groupEvents: Int, unsymbolicated: Int
) -> FixJudgment {
  let isBack: Bool
  switch found {
  case .regression(let regression, _, let sessions, _):
    let expected = scaled(regression.expected, from: sessions, to: after.sessions)
    switch regression.subject {
    case .group(_, .errorRate): isBack = rose(groupEvents, expected: expected)
    case .group: isBack = groupEvents > 0
    case .crashRate: isBack = rose(after.crashed, expected: expected)
    }
  case .ongoing:
    isBack = groupEvents > 0
  }
  if isBack {
    return .recurred
  }
  return after.sessions >= minSessions && unsymbolicated == 0 ? .verified : .waiting
}

/// A person is asked about an open or fixed finding: a verified or dismissed one asks nothing of anyone.
public func checkEscalation(of state: FindingState) throws(Refusal) {
  switch state {
  case .open, .fixed: return
  case .verified, .dismissed: throw .escalationOfAClosedFinding
  }
}

/// Of the symbol files earlier errors lacked, those that may have kept this group's errors from being read: a file
/// of a frame of the group (`named`: one that names it now, or one its declared symbol-less binary never gets), by
/// its id; and any R8 mapping when a mapping names one, since each build has
/// a mapping of its own id, so the same crash lacked another.
public func mayHaveHidden(groupNamedBy named: [DebugID], lacked: [DebugID]) -> [DebugID] {
  let isRetraced = named.contains { $0.kind == .r8Mapping }
  return lacked.filter { named.contains($0) || (isRetraced && $0.kind == .r8Mapping) }
}
