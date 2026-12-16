import Blobs
public import Domain
import Findings
import Foundation
public import Store
import Verify

/// What one daily pass did.
public struct DailyOutcome: Sendable {
  /// The untracked findings it opened, by project.
  public var opened: [(project: String, finding: FindingID, group: GroupID)]
  public var swept: Swept
  /// The days' directories of bodies it deleted.
  public var days: Int
}

extension Service {
  /// Once a day: opens the untracked findings, in a write transaction, then sweeps what is past its keeping, the rows
  /// in a transaction of their own before their days' files.
  public func dailyPass(now: Timestamp) async throws -> DailyOutcome {
    let weekFrom = now.adding(-untrackedWeek)
    let opened = try await store.write { tx in
      var opened: [(project: String, finding: FindingID, group: GroupID)] = []
      for project in try tx.read.projects() {
        let candidates = try tx.read.unnamedGroupWeeks(
          project: project.id, fromMinute: weekFrom.minute, toMinute: now.minute
        ).map {
          UntrackedCandidate(
            week: Untracked(
              group: $0.group, events: $0.events, installs: $0.installs, from: weekFrom, to: now),
            isLoggedError: $0.outcome == .loggedError,
            isJudgedByAWatchingDeploy: $0.isJudgedByAWatchingDeploy)
        }
        let toOpen = untrackedToOpen(
          candidates, openUntracked: try tx.read.openUntrackedCount(project: project.id))
        for week in toOpen {
          let finding = try tx.openUntracked(project: project.id, week, by: crashcart, at: now)
          opened.append((project.slug, finding, week.group))
        }
      }
      return opened
    }
    let (eventsBefore, aggregatesBefore) = sweepBounds(
      now: now, watching: try await store.read { tx in try tx.watchingDeploys() })
    let swept = try await store.write { tx in
      try tx.sweep(eventsBefore: eventsBefore, aggregatesBefore: aggregatesBefore)
    }
    let days = try blobs.deleteDays(before: eventsBefore.day)
    return DailyOutcome(opened: opened, swept: swept, days: days)
  }
}

/// Reports, lines and batches are kept from the start of the day `keptDays` ago, so a day's bodies go as one
/// directory; the counts as long, and back to the first minute a deploy still watching reads.
func sweepBounds(now: Timestamp, watching: [Timestamp]) -> (
  eventsBefore: Timestamp, aggregatesBefore: Timestamp
) {
  let day: Int64 = 86_400_000_000
  let events = Timestamp(rawValue: (now.day - Int64(keptDays)) * day)
  let aggregates =
    ([now.minute - Int64(keptDays) * 1_440] + watching.map(earliestMinuteRead))
    .min() ?? now.minute
  return (events, Timestamp(rawValue: aggregates * 60_000_000))
}
