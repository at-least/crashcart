public import Domain

/// The days the daily pass reads a group's events over, and the brief shows them for.
public let untrackedWeek: Int64 = 7 * 86_400_000_000
/// A backlog opens a few; the next wait until those are fixed or dismissed.
public let untrackedPerProject = 3

/// A group no finding named, as the daily pass reads it.
public struct UntrackedCandidate: Equatable, Sendable {
  public var week: Untracked
  /// A logged error waits behind every crash and hang.
  public var isLoggedError: Bool
  /// It has events in a release whose deploy, no baseline, is still watching: that verdict judges it.
  public var isJudgedByAWatchingDeploy: Bool

  public init(week: Untracked, isLoggedError: Bool, isJudgedByAWatchingDeploy: Bool) {
    self.week = week
    self.isLoggedError = isLoggedError
    self.isJudgedByAWatchingDeploy = isJudgedByAWatchingDeploy
  }
}

/// The groups no finding named to open findings of, crashes and hangs before logged errors and most events of the
/// week first within each, so the project holds at most `untrackedPerProject` open: any group with an event in the
/// week that no watching deploy's verdict will judge. An existing crash is an agent's work as much as a new one; the
/// cap bounds the backlog, not a threshold of age or count; and an app that logs many errors holds no crash back.
public func untrackedToOpen(_ candidates: [UntrackedCandidate], openUntracked: Int) -> [Untracked] {
  let open = candidates.filter { !$0.isJudgedByAWatchingDeploy && $0.week.events > 0 }
    .sorted {
      ($1.isLoggedError ? 1 : 0, $0.week.events, -$0.week.group.rawValue)
        > ($0.isLoggedError ? 1 : 0, $1.week.events, -$1.week.group.rawValue)
    }.map(\.week)
  return Array(open.prefix(max(0, untrackedPerProject - openUntracked)))
}
