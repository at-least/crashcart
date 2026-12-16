public import Domain

/// The days the daily pass reads a group's events over, and the brief shows them for.
public let untrackedWeek: Int64 = 7 * 86_400_000_000
/// A backlog opens a few; the next wait until those are fixed or dismissed.
public let untrackedPerProject = 3

/// A group no finding named, as the daily pass reads it.
public struct UntrackedCandidate: Equatable, Sendable {
  public var week: Untracked
  /// It has events in a release whose deploy, no baseline, is still watching: that verdict judges it.
  public var isJudgedByAWatchingDeploy: Bool

  public init(week: Untracked, isJudgedByAWatchingDeploy: Bool) {
    self.week = week
    self.isJudgedByAWatchingDeploy = isJudgedByAWatchingDeploy
  }
}

/// The groups no finding named to open findings of, most events of the week first, so the project holds at most
/// `untrackedPerProject` open: any group with an event in the week that no watching deploy's verdict will judge. An
/// existing crash is an agent's work as much as a new one; the cap bounds the backlog, not a threshold of age or count.
public func untrackedToOpen(_ candidates: [UntrackedCandidate], openUntracked: Int) -> [Untracked] {
  let open = candidates.filter { !$0.isJudgedByAWatchingDeploy && $0.week.events > 0 }.map(\.week)
    .sorted { ($0.events, -$0.group.rawValue) > ($1.events, -$1.group.rawValue) }
  return Array(open.prefix(max(0, untrackedPerProject - openUntracked)))
}
