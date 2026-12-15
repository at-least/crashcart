public import Domain
import Foundation

/// The most sessions a release waits for: a crash rate this low needs no more to show a doubling.
public let maxSessionsToDecide = 5_000
/// A verification looks this often until it decides.
public let lookEvery: Int64 = 3_600_000_000

/// The installs at which a deploy whose last verdict was given on `installs` begins another round; nil when that is
/// more than are counted, so its last verdict is its last.
public func installsOfNextRound(after installs: Int) -> Int? {
  let wanted = max(roundMinInstalls, roundGrowth * installs)
  return wanted <= maxCountedInstalls ? wanted : nil
}

/// One group's events in both windows.
public struct GroupCount: Equatable, Sendable {
  public var group: GroupID
  /// The group's first production report is in the deployed release.
  public var isNew: Bool
  /// A finding of the group was verified: an event of it now is error_returned.
  public var wasVerified: Bool
  /// In the project's other releases in the window before.
  public var before: Int
  /// In the deployed release in the window after.
  public var after: Int
  /// In the deployed release since the verdict of the round before, the window after included; of a first round, the
  /// window after alone.
  public var sinceVerdict: Int

  public init(
    group: GroupID, isNew: Bool, wasVerified: Bool, before: Int, after: Int, sinceVerdict: Int
  ) {
    self.group = group
    self.isNew = isNew
    self.wasVerified = wasVerified
    self.before = before
    self.after = after
    self.sinceVerdict = sinceVerdict
  }
}

/// A finding of a rate whose fix an earlier round of the same deploy verified, as it was found.
public struct VerifiedRate: Equatable, Sendable {
  public var finding: FindingID
  public var found: Regression
  /// The sessions `found` counted.
  public var sessions: Int

  public init(finding: FindingID, found: Regression, sessions: Int) {
    self.finding = finding
    self.found = found
    self.sessions = sessions
  }
}

/// What the windows of one look held.
public struct Windows: Equatable, Sendable {
  /// The round they are of, with the installs the release has at the look.
  public var round: Round
  public var before: Exposure
  public var after: Exposure
  /// The groups with events in the deployed release in the window after or since the verdict of the round before.
  public var groups: [GroupCount]
  /// The rates whose fix an earlier round of this deploy verified.
  public var verifiedRates: [VerifiedRate]
  /// The deployed release's reports since the verdict of the round before the worker has not read, or whose read failed: their crashes
  /// are not yet in the counts.
  public var unread: Int
  /// The deployed release's errors since the verdict of the round before (of a first round, in the window after) that
  /// made no group.
  public var unsymbolicated: Unsymbolicated

  public init(
    round: Round, before: Exposure, after: Exposure, groups: [GroupCount],
    verifiedRates: [VerifiedRate] = [], unread: Int = 0,
    unsymbolicated: Unsymbolicated = .none
  ) {
    self.round = round
    self.before = before
    self.after = after
    self.groups = groups
    self.verifiedRates = verifiedRates
    self.unread = unread
    self.unsymbolicated = unsymbolicated
  }
}

/// What one look of a verification does.
public enum Look: Equatable, Sendable {
  /// Not yet due; the evidence's regressions are the new and returned errors seen so far, whose findings open at once.
  case wait(nextLookAt: Timestamp, Evidence)
  case decide(Verdict, Evidence)
}

/// When a verification decides at the latest: an app reaches its users over days of review and staged rollout.
public func deadline(roundFrom: Timestamp) -> Timestamp {
  roundFrom.adding(adoptionDeadline)
}

/// The minutes a look's windows cover: after from the round's first minute to the look's, ending at the deadline, so a
/// look a stopped server made late reads no further back than one made on time. Before, of the first round, as many
/// minutes just before it; of a later one all that a look at the deadline would read, whenever the look is: the release
/// may run most sessions by then, and the others' in as many minutes would be too few to give a rate.
public func windowMinutes(of round: Round, now: Timestamp) -> (
  before: ClosedRange<Int64>, after: ClosedRange<Int64>
) {
  let first = round.from.minute
  let atDeadline = deadline(roundFrom: round.from).minute
  let last = max(first, min(now.minute, atDeadline))
  let length = (round.number == 1 ? last : atDeadline) - first + 1
  return (first - length...first - 1, first...last)
}

/// The first minute any look of a round still watching reads: the window before of a look at its deadline, or the
/// verdict of the round before, where that is earlier.
public func earliestMinuteRead(of round: Round, lastVerdictAt: Timestamp?) -> Int64 {
  let before = windowMinutes(of: round, now: deadline(roundFrom: round.from)).before.lowerBound
  return min(before, lastVerdictAt?.minute ?? before)
}

/// When a round first looks: an hour after it begins, as at the deploy its release has three sessions.
public func firstLook(roundFrom: Timestamp) -> Timestamp {
  roundFrom.adding(lookEvery)
}

/// One look at a deploy's verification: a project's first deploy is a baseline; otherwise the round waits for
/// `sessionsToDecide` sessions or its deadline, and then the rules judge it. A new or returned error holds at its
/// first event, so a look while waiting answers those it sees, for their findings to open before the verdict. A window
/// with unsymbolicated errors never passes: what the rules found in it stands, and where they found nothing, what
/// those errors are is still unknown.
public func look(isBaseline: Bool, now: Timestamp, windows: Windows) -> Look {
  let need = sessionsToDecide(before: windows.before)
  func evidence(_ regressions: [Regression]) -> Evidence {
    Evidence(
      round: windows.round, lookedAt: now, before: windows.before, after: windows.after,
      sessionsToDecide: need,
      regressions: regressions, unsymbolicated: windows.unsymbolicated)
  }
  if isBaseline {
    return .decide(.inconclusive(reason: .baseline), evidence([]))
  }
  // a verdict before its window's crashes are read would pass a release that crashed
  let isDue =
    (windows.after.sessions >= need && windows.unread == 0)
    || now >= deadline(roundFrom: windows.round.from)
  let firstEvents = windows.groups.compactMap(firstEventRegression)
  guard isDue else {
    return .wait(nextLookAt: now.adding(lookEvery), evidence(firstEvents))
  }
  let returned = returnedRates(windows)
  // a rate back over what it was before its regression is told as that, whatever the window before makes of it
  let rates = (errorRates(windows) + crashRate(windows)).filter { rate in
    !returned.contains { $0.subject == rate.subject }
  }
  let regressions = firstEvents + returned + rates
  if !regressions.isEmpty {
    return .decide(.regressed, evidence(regressions))
  }
  if windows.after.sessions == 0 {
    return .decide(.inconclusive(reason: .noData), evidence([]))
  }
  if windows.after.sessions >= need {
    guard windows.before.sessions >= minSessions else {
      return .decide(.inconclusive(reason: .tooFewBefore), evidence([]))
    }
    let verdict: Verdict =
      windows.unsymbolicated.errors == 0 ? .pass : .inconclusive(reason: .unsymbolicated)
    return .decide(verdict, evidence([]))
  }
  return .decide(.inconclusive(reason: .deadline), evidence([]))
}

/// new_error and error_returned hold at a group's first event since the verdict of the round before, so each look may
/// decide on them.
func firstEventRegression(_ group: GroupCount) -> Regression? {
  guard group.sinceVerdict > 0 else { return nil }
  if group.wasVerified {
    return Regression(
      subject: .group(id: group.group, rule: .errorReturned), before: group.before,
      after: group.sinceVerdict, expected: 0)
  }
  if group.isNew {
    return Regression(
      subject: .group(id: group.group, rule: .newError), before: 0, after: group.sinceVerdict,
      expected: 0)
  }
  return nil
}

/// A rate whose fix an earlier round of this deploy verified, risen over what it was before its regression. The window
/// before cannot tell it: the releases without the fix, whose sessions are in it, had the same rate.
func returnedRates(_ windows: Windows) -> [Regression] {
  windows.verifiedRates.compactMap { verified in
    let expected = scaled(
      verified.found.expected, from: verified.sessions, to: windows.after.sessions)
    let (before, after): (Int, Int)
    switch verified.found.subject {
    case .crashRate:
      (before, after) = (windows.before.crashed, windows.after.crashed)
    case .group(let id, _):
      guard let group = windows.groups.first(where: { $0.group == id }) else { return nil }
      (before, after) = (group.before, group.after)
    }
    guard rose(after, expected: expected) else { return nil }
    return Regression(
      subject: verified.found.subject, before: before, after: after, expected: expected,
      returnOf: verified.finding)
  }
}

/// A group's count rose over what its count before predicts, scaled by sessions (+1 smoothed: a group absent before
/// is not infinitely surprising). A later round asks `minSessions` of the window before, as by then the release may
/// run nearly every session, and a few before predict nothing for many after.
func errorRates(_ windows: Windows) -> [Regression] {
  guard windows.before.sessions >= (windows.round.number == 1 ? 1 : minSessions),
    windows.after.sessions > 0
  else { return [] }
  return windows.groups.compactMap { group in
    guard !group.isNew, !group.wasVerified else { return nil }
    let expected =
      Double(group.before + 1) / Double(windows.before.sessions) * Double(windows.after.sessions)
    guard rose(group.after, expected: expected) else { return nil }
    return Regression(
      subject: .group(id: group.group, rule: .errorRate), before: group.before,
      after: group.after, expected: expected)
  }
}

/// Crashed sessions rose over the window before's smoothed rate, with `minSessions` on each side.
func crashRate(_ windows: Windows) -> [Regression] {
  guard windows.before.sessions >= minSessions, windows.after.sessions >= minSessions else {
    return []
  }
  let expected = smoothedRate(windows.before) * Double(windows.after.sessions)
  guard rose(windows.after.crashed, expected: expected) else { return [] }
  return [
    Regression(
      subject: .crashRate, before: windows.before.crashed, after: windows.after.crashed,
      expected: expected)
  ]
}

/// The window before's crash rate, +1 smoothed so a window with no crash still shows a doubling.
func smoothedRate(_ before: Exposure) -> Double {
  Double(before.crashed + 1) / Double(max(before.sessions, 1))
}

/// The sessions in which a doubled crash rate would show `roseMinCount` crashes, held between `minSessions` and
/// `maxSessionsToDecide`; `minSessions` when the window before has too few to give a rate.
public func sessionsToDecide(before: Exposure) -> Int {
  guard before.sessions >= minSessions else { return minSessions }
  let sessions = (Double(roseMinCount) / (roseRatio * smoothedRate(before))).rounded(.up)
  return min(max(minSessions, Int(min(sessions, Double(maxSessionsToDecide)))), maxSessionsToDecide)
}
