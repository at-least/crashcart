import Blobs
public import Domain
import Findings
import Foundation
public import Store
import Verify

/// What one daily pass did.
public struct DailyOutcome: Sendable {
  /// The ongoing findings it opened, by project.
  public var opened: [(project: String, finding: FindingID, group: GroupID)]
  public var swept: Swept
  /// The days' directories of bodies it deleted.
  public var days: Int
}

extension Service {
  /// Once a day: opens the ongoing findings, in a write transaction, then sweeps what is past its keeping, the rows
  /// in a transaction of their own before their days' files.
  public func dailyPass(now: Timestamp) async throws -> DailyOutcome {
    let weekFrom = now.adding(-ongoingWeek)
    let opened = try await store.write { tx in
      var opened: [(project: String, finding: FindingID, group: GroupID)] = []
      for project in try tx.read.projects() {
        let candidates = try tx.read.unnamedGroupWeeks(
          project: project.id, fromMinute: weekFrom.minute, toMinute: now.minute
        ).map {
          OngoingCandidate(
            week: Ongoing(
              group: $0.group, events: $0.events, installs: $0.installs, from: weekFrom, to: now),
            firstEventAt: Timestamp(rawValue: $0.firstMinute * 60_000_000),
            isInAWatchedRelease: $0.isInAWatchedRelease)
        }
        let toOpen = ongoingToOpen(
          candidates, openOngoing: try tx.read.openOngoingCount(project: project.id), now: now)
        for ongoing in toOpen {
          let finding = try tx.openOngoing(project: project.id, ongoing, by: crashcart, at: now)
          opened.append((project.slug, finding, ongoing.group))
        }
      }
      return opened
    }
    let (eventsBefore, aggregatesBefore) = sweepBounds(
      now: now, watching: try await store.read { tx in try tx.watchedDeploys() })
    let swept = try await store.write { tx in
      try tx.sweep(eventsBefore: eventsBefore, aggregatesBefore: aggregatesBefore)
    }
    let days = try blobs.deleteDays(before: eventsBefore.day)
    return DailyOutcome(opened: opened, swept: swept, days: days)
  }
}

/// Reports, lines and batches are kept from the start of the day `keptDays` ago, so a day's bodies go as one
/// directory, as are installs' hours and tool calls; the counts as long, and back to the first minute a round still watching reads.
func sweepBounds(now: Timestamp, watching: [WatchedDeploy]) -> (
  eventsBefore: Timestamp, aggregatesBefore: Timestamp
) {
  let day: Int64 = 86_400_000_000
  let events = Timestamp(rawValue: (now.day - Int64(keptDays)) * day)
  let aggregates =
    ([now.minute - Int64(keptDays) * 1_440]
    + watching.map { earliestMinuteRead(of: $0.round, lastVerdictAt: $0.lastVerdictAt) })
    .min() ?? now.minute
  return (events, Timestamp(rawValue: aggregates * 60_000_000))
}
