public import Domain

/// `ongoing` reads the last week: a group that hit fewer installs or reports than these is one person's bad day.
public let ongoingWeek: Int64 = 7 * 86_400_000_000
public let ongoingMinInstalls = 3
public let ongoingMinEvents = 10
/// A backlog opens a few; the next wait until those are fixed or dismissed.
public let ongoingPerProject = 3

/// A group no finding named, as the daily pass reads it.
public struct OngoingCandidate: Equatable, Sendable {
  public var week: Ongoing
  /// Its earliest counted event.
  public var firstEventAt: Timestamp
  /// It has events in a release whose deploy is still watching: that verdict judges it.
  public var isInAWatchedRelease: Bool

  public init(week: Ongoing, firstEventAt: Timestamp, isInAWatchedRelease: Bool) {
    self.week = week
    self.firstEventAt = firstEventAt
    self.isInAWatchedRelease = isInAWatchedRelease
  }
}

/// The groups that kept hitting users for a week to open findings of, most reports first, so the project holds at
/// most `ongoingPerProject` open: a group a week old at least, with `ongoingMinEvents` reports from
/// `ongoingMinInstalls` installs over the week, that no watched release's verdict will judge.
public func ongoingToOpen(_ candidates: [OngoingCandidate], openOngoing: Int, now: Timestamp)
  -> [Ongoing]
{
  let weekAgo = now.adding(-ongoingWeek)
  let hitting = candidates.filter {
    $0.firstEventAt <= weekAgo && !$0.isInAWatchedRelease
      && $0.week.events >= ongoingMinEvents && $0.week.installs.installs >= ongoingMinInstalls
  }.map(\.week).sorted {
    ($0.events, -$0.group.rawValue) > ($1.events, -$1.group.rawValue)
  }
  return Array(hitting.prefix(max(0, ongoingPerProject - openOngoing)))
}
