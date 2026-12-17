public import Domain

/// A fix no deploy has settled by then was likely merged under another commit, never merged, or brought by a deploy
/// that could not judge it (too few sessions, unsymbolicated errors in its window, or registered after its verdict).
public let fixStaleAfter: Int64 = 7 * 86_400_000_000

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
    } else if evidence.after.sessions.sampled < minSessions {
      why = .tooFewSessions(evidence.after.sessions.sampled)
    } else {
      why = .decidedBefore
    }
    return UnsettledFix(deploy: held.deploy, why: why)
  }
}
