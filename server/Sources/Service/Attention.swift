public import Domain
public import Findings
import Foundation
import Store

/// A finding as the attention tool names it.
public struct FindingName: Equatable, Sendable {
  public var id: FindingID
  public var project: String
  public var subject: FindingSubject
  /// Its group's title, a client's text; nil for the crash rate, which has no group.
  public var groupTitle: String?
}

/// A finding a person is asked about now, with each standing reason.
public struct Need: Equatable, Sendable {
  public var finding: FindingName
  public var state: FindingState
  public var reasons: [Reason]

  /// A standing reason, with when its occasion began.
  public enum Reason: Equatable, Sendable {
    /// An agent asked, in these words.
    case escalated(String, since: Timestamp)
    /// Open since then, and no agent took it.
    case waiting(since: Timestamp)
    /// Its fix was declared then, and no deploy settled it: those that held its commit, each with why.
    case staleFix(since: Timestamp, unsettled: [UnsettledFix])
  }
}

/// A finding an agent dismissed, for a person to review.
public struct Dismissal: Equatable, Sendable {
  public var finding: FindingName
  public var reason: String
  public var by: TokenName
  public var at: Timestamp
}

/// What waits on a person.
public struct Attention: Equatable, Sendable {
  /// At most the limit asked for, by finding.
  public var needs: [Need]
  /// The findings that need a person, those past the limit too.
  public var needsCount: Int
  public var notices: [Notice]
  /// Those dismissed in the last `dismissedDays` days, newest first, at most the limit asked for.
  public var dismissed: [Dismissal]
  /// The findings dismissed in those days, those past the limit too.
  public var dismissedCount: Int
}

extension Service {
  /// What the attention tool answers, each list of findings at most `limit`.
  public func attention(limit: Int, now: Timestamp) async throws(QueryRefusal)
    -> Attention
  {
    try await query { tx in
      let signals = try tx.projectSignals()
      let projects = try tx.projects().map { project in
        ProjectFacts(
          slug: project.slug,
          lastBatchAt: signals.first { $0.slug == project.slug }?.lastBatchAt,
          hasDeploy: try !tx.deploys(
            project: project.id, from: Timestamp(rawValue: 0), to: now, limit: 1
          ).isEmpty,
          unsymbolicatedWeek: try tx.unsymbolicated(
            project: project.id, minutes: now.adding(-untrackedWeek).minute...now.minute))
      }
      let needs = try tx.personCandidates().filter { candidate in
        !standingReasons(facts(candidate), now: now).isEmpty
      }
      let dismissed = try tx.dismissedFindings(since: now.adding(-dismissedDays * 86_400_000_000))
      return Attention(
        needs: try needs.prefix(limit).map { candidate in
          Need(
            finding: try name(candidate.finding, project: candidate.project, tx),
            state: candidate.finding.state, reasons: reasons(candidate, now: now))
        }, needsCount: needs.count,
        notices: standingNotices(
          backlog: Backlog(
            waiting: try tx.waitingReports(), oldestWaitingAt: try tx.oldestWaitingReport(),
            failed: try tx.failedReports()), projects: projects, now: now),
        dismissed: try dismissed.prefix(limit).map { finding, project in
          guard case .dismissed(let reason, let by, let at) = finding.state else {
            preconditionFailure("dismissedFindings answers only findings whose state is dismissed")
          }
          return Dismissal(
            finding: try name(finding, project: project, tx), reason: reason, by: by, at: at)
        }, dismissedCount: dismissed.count)
    }
  }
}

/// A candidate's standing reasons, each with what a person reads of it.
private func reasons(_ candidate: PersonCandidate, now: Timestamp) -> [Need.Reason] {
  standingReasons(facts(candidate), now: now).map { standing in
    switch standing.reason {
    case .escalated:
      guard let escalation = candidate.finding.escalation else {
        preconditionFailure("standingReasons names an escalation only of a finding that holds one")
      }
      return .escalated(escalation.reason, since: standing.since)
    case .waiting: return .waiting(since: standing.since)
    case .staleFix: return .staleFix(since: standing.since, unsettled: unsettled(candidate))
    }
  }
}

private func name(_ finding: StoredFinding, project: String, _ tx: ReadTx) throws -> FindingName {
  let title: String? =
    switch finding.subject {
    case .group(let group, _): try tx.groupTitle(group)
    case .crashRate: nil
    }
  return FindingName(
    id: finding.id, project: project, subject: finding.subject, groupTitle: title)
}

func facts(_ candidate: PersonCandidate) -> PersonFacts {
  PersonFacts(
    state: candidate.finding.state, openSince: candidate.openSince,
    escalation: candidate.finding.escalation, fixDeploys: candidate.fixDeploys)
}

/// The decided deploys that hold the commit of a candidate's fix, each with why it settled nothing.
func unsettled(_ candidate: PersonCandidate) -> [UnsettledFix] {
  guard case .fixed(_, let declaredAt, _) = candidate.finding.state else { return [] }
  return unsettledFix(candidate.fixDeploys, declaredAt: declaredAt)
}
