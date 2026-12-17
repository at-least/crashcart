public import Domain
public import Findings
import Foundation
import Store

extension Service {
  /// The status lines that stand now, which the status tool answers and the work list counts.
  public func status(now: Timestamp) async throws(QueryRefusal) -> [StatusLine] {
    try await query { tx in try readStatus(tx, now: now) }
  }
}

/// The status lines that stand now, read in `tx`.
func readStatus(_ tx: ReadTx, now: Timestamp) throws -> [StatusLine] {
  let signals = try tx.projectSignals()
  let fixed = try tx.fixedFindings()
  let projects = try tx.projects().map { project in
    ProjectFacts(
      slug: project.slug,
      lastBatchAt: signals.first { $0.slug == project.slug }?.lastBatchAt,
      hasDeploy: try !tx.deploys(
        project: project.id, from: Timestamp(rawValue: 0), to: now, limit: 1
      ).isEmpty,
      unsymbolicatedWeek: try tx.unsymbolicated(
        project: project.id, minutes: now.adding(-untrackedWeek).minute...now.minute),
      fixes: fixed.filter { $0.projectID == project.id }.map {
        FixFacts(finding: $0.id, commit: $0.commit, declaredAt: $0.declaredAt, deploys: $0.deploys)
      },
      setupGaps: try setupGaps(of: project.id, tx).count)
  }
  return standingStatus(
    backlog: Backlog(
      waiting: try tx.waitingReports(), oldestWaitingAt: try tx.oldestWaitingReport(),
      failed: try tx.failedReports()), projects: projects, now: now)
}
