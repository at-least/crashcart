public import Domain
import Foundation

/// The most sessions sampled a release waits for: a crash rate this low needs no more to show a doubling.
public let maxSessionsToDecide = Sampled(records: 5_000)
/// An app reaches its users over days of review and staged rollout.
public let adoptionDeadline: Int64 = 14 * 86_400_000_000
/// A verification looks this often until it decides.
public let lookEvery: Int64 = 3_600_000_000

/// One group's events in both windows.
public struct GroupCount: Equatable, Sendable {
  public var group: GroupID
  /// The group's first production report is in the deployed release.
  public var isNew: Bool
  /// A finding of the group was verified: an event of it now is error_returned.
  public var wasVerified: Bool
  /// Its events in the service's other releases in the window before.
  public var before: WholeCount
  /// Its events in the deployed release in the window after.
  public var after: WholeCount

  public init(
    group: GroupID, isNew: Bool, wasVerified: Bool, before: WholeCount, after: WholeCount
  ) {
    self.group = group
    self.isNew = isNew
    self.wasVerified = wasVerified
    self.before = before
    self.after = after
  }
}

/// What the windows of one look held.
public struct Windows: Equatable, Sendable {
  /// The deployed release's service, whose other releases the window before reads.
  public var service: ServiceID
  public var before: Exposure
  public var after: Exposure
  /// The groups with events in the deployed release in the window after.
  public var groups: [GroupCount]
  /// The deployed release's reports of production launches in the window after the worker has not read, or whose read
  /// failed: their crashes are not yet in the counts.
  public var unread: Int
  /// The deployed release's errors in the window after that made no group.
  public var unsymbolicated: Unsymbolicated

  public init(
    service: ServiceID, before: Exposure, after: Exposure, groups: [GroupCount], unread: Int = 0,
    unsymbolicated: Unsymbolicated = .none
  ) {
    self.service = service
    self.before = before
    self.after = after
    self.groups = groups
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
public func deadline(deployedAt: Timestamp) -> Timestamp {
  deployedAt.adding(adoptionDeadline)
}

/// The minutes a look's windows cover: after from the deploy's minute to the look's, ending at the deadline, so a
/// look a stopped server made late reads no further back than one made on time; before as many minutes just before
/// the deploy's.
public func windowMinutes(deployedAt: Timestamp, now: Timestamp) -> (
  before: ClosedRange<Int64>, after: ClosedRange<Int64>
) {
  let first = deployedAt.minute
  let last = max(first, min(now, deadline(deployedAt: deployedAt)).minute)
  let length = last - first + 1
  return (first - length...first - 1, first...last)
}

/// The first minute any look of a deploy still watching reads: the window before of a look at its deadline.
public func earliestMinuteRead(deployedAt: Timestamp) -> Int64 {
  windowMinutes(deployedAt: deployedAt, now: deadline(deployedAt: deployedAt)).before.lowerBound
}

/// When a deploy's verification first looks: an hour after it, as at the deploy its release has three sessions.
public func firstLook(deployedAt: Timestamp) -> Timestamp {
  deployedAt.adding(lookEvery)
}

/// One look at a deploy's verification: a service's first deploy is a baseline; otherwise the release waits for
/// `sessionsToDecide` sessions or its deadline, and then the rules judge it. A new or returned error holds at its
/// first event, so a look while waiting answers those it sees, for their findings to open before the verdict. A window
/// with unsymbolicated errors never passes: what the rules found in it stands, and where they found nothing, what
/// those errors are is still unknown.
public func look(isBaseline: Bool, deployedAt: Timestamp, now: Timestamp, windows: Windows) -> Look
{
  let need = sessionsToDecide(before: windows.before)
  func evidence(_ regressions: [Regression]) -> Evidence {
    Evidence(
      lookedAt: now, before: windows.before, after: windows.after, sessionsToDecide: need,
      regressions: regressions, unsymbolicated: windows.unsymbolicated)
  }
  if isBaseline {
    return .decide(.inconclusive(reason: .baseline), evidence([]))
  }
  // a verdict before its window's crashes are read would pass a release that crashed
  let isDue =
    (windows.after.sessions.sampled >= need && windows.unread == 0)
    || now >= deadline(deployedAt: deployedAt)
  let firstEvents = windows.groups.compactMap(firstEventRegression)
  guard isDue else {
    return .wait(nextLookAt: now.adding(lookEvery), evidence(firstEvents))
  }
  let regressions = firstEvents + errorRates(windows) + crashRate(windows)
  if !regressions.isEmpty {
    return .decide(.regressed, evidence(regressions))
  }
  if windows.after.sessions.sampled == .zero {
    return .decide(.inconclusive(reason: .noData), evidence([]))
  }
  if windows.after.sessions.sampled >= need {
    guard windows.before.sessions.sampled >= minSessions else {
      return .decide(.inconclusive(reason: .tooFewBefore), evidence([]))
    }
    let verdict: Verdict =
      windows.unsymbolicated.errors == 0 ? .pass : .inconclusive(reason: .unsymbolicated)
    return .decide(verdict, evidence([]))
  }
  return .decide(.inconclusive(reason: .deadline), evidence([]))
}

/// new_error and error_returned hold at a group's first event, so each look may decide on them.
func firstEventRegression(_ group: GroupCount) -> Regression? {
  guard group.after.problems > 0 else { return nil }
  if group.wasVerified {
    return Regression(
      subject: .group(id: group.group, rule: .errorReturned), before: group.before.problems,
      after: group.after.problems, expected: 0)
  }
  if group.isNew {
    return Regression(
      subject: .group(id: group.group, rule: .newError), before: 0, after: group.after.problems,
      expected: 0)
  }
  return nil
}

/// A group's count rose over what its count before predicts over the estimated sessions: its count is whole, as every
/// problem is sent, so its exposure is the whole's estimate (6.3).
func errorRates(_ windows: Windows) -> [Regression] {
  guard windows.before.sessions.sampled > .zero, windows.after.sessions.sampled > .zero else {
    return []
  }
  return windows.groups.compactMap { group in
    guard !group.isNew, !group.wasVerified else { return nil }
    let expected = smoothedExpectation(
      events: group.before, before: windows.before.sessions.estimated,
      after: windows.after.sessions.estimated)
    guard rose(group.after, expected: expected) else { return nil }
    return Regression(
      subject: .group(id: group.group, rule: .errorRate), before: group.before.problems,
      after: group.after.problems, expected: expected.count)
  }
}

/// Crashed sessions rose over the window before's smoothed rate, with `minSessions` on each side: the sampled
/// installs' sessions and their crashes, one population (6.3).
func crashRate(_ windows: Windows) -> [Regression] {
  let before = windows.before
  let after = windows.after
  guard before.sessions.sampled >= minSessions, after.sessions.sampled >= minSessions else {
    return []
  }
  let expected = smoothedExpectation(
    crashed: before.crashed.sampled, before: before.sessions.sampled, after: after.sessions.sampled)
  guard rose(after.crashed.sampled, expected: expected) else { return [] }
  return [
    Regression(
      subject: .crashRate(service: windows.service), before: before.crashed.sampled.records,
      after: after.crashed.sampled.records, expected: expected.count)
  ]
}

/// The sessions in which a doubled crash rate would show `roseMinCount` crashes, held between `minSessions` and
/// `maxSessionsToDecide`; `minSessions` when the window before has too few to give a rate.
public func sessionsToDecide(before: Exposure) -> Sampled {
  guard before.sessions.sampled >= minSessions else { return minSessions }
  let rate = smoothedRate(crashed: before.crashed.sampled, of: before.sessions.sampled)
  let sessions = (Double(roseMinCount) / (roseRatio * rate)).rounded(.up)
  let held = Int(min(sessions, Double(maxSessionsToDecide.records)))
  return min(max(minSessions, Sampled(records: held)), maxSessionsToDecide)
}
