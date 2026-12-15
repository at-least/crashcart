import Domain
import Foundation
import Testing

@testable import Verify

let deployedAt = Timestamp(rawValue: 1_765_400_000_000_000)
let hour: Int64 = 3_600_000_000

func at(hours: Int64) -> Timestamp {
  Timestamp(rawValue: deployedAt.rawValue + hours * hour)
}

let firstRound = Round(number: 1, from: deployedAt, installs: 3)
let secondRound = Round(number: 2, from: deployedAt, installs: 100)

func windows(
  before: (Int, Int), after: (Int, Int), groups: [GroupCount] = []
) -> Windows {
  Windows(
    round: firstRound,
    before: Exposure(sessions: before.0, crashed: before.1),
    after: Exposure(sessions: after.0, crashed: after.1), groups: groups)
}

func group(_ id: Int64, isNew: Bool = false, wasVerified: Bool = false, before: Int, after: Int)
  -> GroupCount
{
  GroupCount(
    group: GroupID(rawValue: id), isNew: isNew, wasVerified: wasVerified, before: before,
    after: after, sinceVerdict: after)
}

func verdict(_ look: Look) -> Verdict? {
  if case .decide(let verdict, _) = look { verdict } else { nil }
}

func regressions(_ look: Look) -> [Regression] {
  if case .decide(_, let evidence) = look { evidence.regressions } else { [] }
}

@Test func poissonTailValues() {
  #expect(abs(poissonTail(1, 1) - (1 - exp(-1))) <= 1e-12)
  #expect(poissonTail(0, 5) == 1)
  #expect(poissonTail(30, 3) <= 1e-15)
  #expect(poissonTail(5, 0) == 0)
}

@Test func aGroupsRateRisesWhenItDoublesAndIsUnlikely() {
  let cases: [(why: String, before: Int, after: Int, rose: Bool)] = [
    ("noise", 2, 3, false),
    ("3 expected with smoothing", 2, 30, true),
    ("within twice the old rate", 20, 30, false),
    ("unlikely by chance, but under twice the old rate", 99, 150, false),
    ("twice the old rate, but likely by chance", 2, 6, false),
    ("exactly twice the old rate, unlikely by chance", 49, 100, true),
  ]
  for c in cases {
    let look = look(
      isBaseline: false, now: at(hours: 24 * 15),
      windows: windows(
        before: (1_000, 0), after: (1_000, 0), groups: [group(1, before: c.before, after: c.after)])
    )
    #expect(
      regressions(look).map(\.subject)
        == (c.rose ? [.group(id: GroupID(rawValue: 1), rule: .errorRate)] : []),
      "\(c.why)")
  }
}

@Test func aCountUnderTheMinimumNeverRises() {
  #expect(!rose(4, expected: 0.1))
  #expect(rose(5, expected: 0.1))
}

@Test func theCrashRateIsComparedFromMinSessionsOnEachSide() {
  for (before, after) in [(minSessions, 1_000), (1_000, minSessions)] {
    let look = look(
      isBaseline: false, now: at(hours: 24 * 15),
      windows: windows(before: (before, 0), after: (after, 30)))
    #expect(regressions(look).map(\.subject) == [.crashRate], "\(before) → \(after)")
  }
  let few = look(
    isBaseline: false, now: at(hours: 24 * 15),
    windows: windows(before: (minSessions - 1, 0), after: (1_000, 30)))
  #expect(regressions(few).isEmpty)
  let cases: [(before: Int, after: Int, regressed: Bool)] = [
    (2, 3, false), (2, 30, true), (99, 150, false),
  ]
  for c in cases {
    let look = look(
      isBaseline: false, now: at(hours: 24 * 15),
      windows: windows(before: (1_000, c.before), after: (1_000, c.after)))
    #expect((verdict(look) == .regressed) == c.regressed, "\(c.before) → \(c.after)")
  }
}

@Test func sessionsToDecideValues() {
  let cases: [(sessions: Int, crashed: Int, want: Int)] = [
    (40, 0, minSessions), (minSessions - 1, 0, minSessions), (minSessions, 0, 250),
    (10_000, 99, 250), (10_000, 9, 2_500), (10_000, 0, maxSessionsToDecide),
    (1_000, 999, minSessions),
  ]
  for c in cases {
    #expect(
      sessionsToDecide(before: Exposure(sessions: c.sessions, crashed: c.crashed)) == c.want,
      "\(c.crashed) of \(c.sessions) crashed")
  }
}

@Test func aVerificationWaitsForItsSessionsOrItsDeadline() {
  let before = (10_000, 9)
  let waiting = look(
    isBaseline: false, now: at(hours: 3),
    windows: windows(before: before, after: (2_499, 0)))
  guard case .wait(let next, let found) = waiting else {
    Issue.record("\(waiting) is no wait")
    return
  }
  #expect(next == at(hours: 4))
  #expect(found.regressions.isEmpty)
  let enough = look(
    isBaseline: false, now: at(hours: 3),
    windows: windows(before: before, after: (2_500, 0)))
  #expect(verdict(enough) == .pass)
  let deadline = look(
    isBaseline: false, now: at(hours: 24 * 14),
    windows: windows(before: before, after: (400, 0)))
  #expect(verdict(deadline) == .inconclusive(reason: .deadline))
  let regressed = look(
    isBaseline: false, now: at(hours: 24 * 14),
    windows: windows(before: before, after: (400, 40)))
  #expect(verdict(regressed) == .regressed)
}

@Test func noDataIsNeverAPass() {
  let look = look(
    isBaseline: false, now: at(hours: 24 * 14),
    windows: windows(before: (5_000, 5), after: (0, 0)))
  #expect(verdict(look) == .inconclusive(reason: .noData))
}

@Test func theFirstDeployIsABaselineAndOpensNothing() {
  let look = look(
    isBaseline: true, now: deployedAt,
    windows: windows(
      before: (0, 0), after: (10, 5), groups: [group(1, isNew: true, before: 0, after: 5)]))
  #expect(verdict(look) == .inconclusive(reason: .baseline))
  #expect(regressions(look).isEmpty)
}

@Test func aNewOrReturnedErrorIsFoundAtOnceAndTheReleaseStillWaits() {
  let groups = [
    group(5, isNew: true, before: 0, after: 1), group(6, before: 1, after: 1),
    group(7, wasVerified: true, before: 2, after: 3),
  ]
  let found = [
    Regression(
      subject: .group(id: GroupID(rawValue: 5), rule: .newError), before: 0, after: 1, expected: 0),
    Regression(
      subject: .group(id: GroupID(rawValue: 7), rule: .errorReturned), before: 2, after: 3,
      expected: 0),
  ]
  let waiting = look(
    isBaseline: false, now: at(hours: 1),
    windows: windows(before: (1_000, 0), after: (10, 1), groups: groups))
  guard case .wait(let next, let evidence) = waiting else {
    Issue.record("\(waiting) is no wait")
    return
  }
  #expect(next == at(hours: 2))
  #expect(evidence.regressions == found)
  let due = look(
    isBaseline: false, now: at(hours: 24 * 14),
    windows: windows(before: (1_000, 0), after: (10, 1), groups: groups))
  #expect(verdict(due) == .regressed)
  #expect(regressions(due) == found)
}

@Test func aRoundBeginsAtTenTimesTheInstallsAndAHundredAtLeast() {
  let cases: [(installs: Int, next: Int?)] = [
    (3, 100), (9, 100), (10, 100), (11, 110), (120, 1_200), (1_000, 10_000), (1_001, nil),
    (maxCountedInstalls, nil),
  ]
  for c in cases {
    #expect(installsOfNextRound(after: c.installs) == c.next, "after \(c.installs)")
  }
  var rounds = 1
  var installs = liveInstalls
  while let next = installsOfNextRound(after: installs) {
    installs = next
    rounds += 1
  }
  #expect(rounds == 4, "a deploy has four rounds at most")
}

@Test func aNewErrorIsReadSinceTheLastVerdictAndARateInItsWindowAlone() {
  let between = GroupCount(
    group: GroupID(rawValue: 1), isNew: true, wasVerified: false, before: 0, after: 0,
    sinceVerdict: 1)
  let old = GroupCount(
    group: GroupID(rawValue: 2), isNew: false, wasVerified: false, before: 0, after: 0,
    sinceVerdict: 400)
  let look = look(
    isBaseline: false, now: at(hours: 2),
    windows: windows(before: (1_000, 10), after: (1_000, 10), groups: [between, old]))
  #expect(
    regressions(look) == [
      Regression(
        subject: .group(id: GroupID(rawValue: 1), rule: .newError), before: 0, after: 1,
        expected: 0)
    ])
}

@Test func theWindowBeforeIsAsLongAsTheWindowAfter() {
  let (before, after) = windowMinutes(of: firstRound, now: at(hours: 1))
  #expect(after.count == 61)
  #expect(before.count == 61)
  #expect(before.upperBound + 1 == after.lowerBound)
}

@Test func aLateLookReadsNoFurtherBackThanOneAtTheDeadline() {
  let late = windowMinutes(of: firstRound, now: at(hours: 24 * 40))
  let onTime = windowMinutes(of: firstRound, now: at(hours: 24 * 14))
  #expect(late.before == onTime.before)
  #expect(late.after == onTime.after)
  #expect(earliestMinuteRead(of: firstRound, lastVerdictAt: nil) == onTime.before.lowerBound)
  #expect(onTime.before.count == 14 * 1_440 + 1)
}

/// By a later round the release may run most sessions, so the others' are counted over all its looks may read; and
/// what came since the verdict before is kept for it, however long ago that was.
@Test func aLaterRoundsWindowBeforeIsTheWholeFortnightAtEveryLook() {
  let first = windowMinutes(of: secondRound, now: at(hours: 1))
  let last = windowMinutes(of: secondRound, now: at(hours: 24 * 14))
  #expect(first.before == last.before)
  #expect(first.before.count == 14 * 1_440 + 1)
  #expect(first.after.count == 61)
  let near = earliestMinuteRead(of: secondRound, lastVerdictAt: at(hours: -24))
  #expect(near == first.before.lowerBound)
  let far = earliestMinuteRead(of: secondRound, lastVerdictAt: at(hours: -24 * 25))
  #expect(far == at(hours: -24 * 25).minute)
}

/// The release before has the bug the fix was for, so the window before shows no rise.
@Test func aRateWhoseFixAnEarlierRoundVerifiedIsJudgedAtTheRateBeforeItsRegression() {
  let group1 = GroupID(rawValue: 1)
  let cases: [(subject: FindingSubject, crashed: Int, events: Int, isBack: Bool)] = [
    (.crashRate, 50, 0, true), (.crashRate, 19, 0, false),
    (.group(id: group1, rule: .errorRate), 10, 50, true),
    (.group(id: group1, rule: .errorRate), 10, 19, false),
  ]
  for c in cases {
    // 5 expected in 500 sessions is 10 in 1,000
    let verified = VerifiedRate(
      finding: FindingID(rawValue: 7),
      found: Regression(subject: c.subject, before: 4, after: 25, expected: 5), sessions: 500)
    var windows = windows(
      before: (1_000, 50), after: (1_000, c.crashed),
      groups: [group(1, before: 50, after: c.events)])
    windows.round = secondRound
    let without = look(isBaseline: false, now: at(hours: 2), windows: windows)
    #expect(verdict(without) == .pass, "\(c)")
    windows.verifiedRates = [verified]
    let found = regressions(look(isBaseline: false, now: at(hours: 2), windows: windows))
    let back = Regression(
      subject: c.subject, before: 50, after: 50, expected: 10, returnOf: FindingID(rawValue: 7))
    #expect(found == (c.isBack ? [back] : []), "\(c)")
  }
}

/// The window before shows the rise as well: it is told once.
@Test func aRateThatIsBackAndRoseOverTheWindowBeforeIsOneRegression() {
  var both = windows(before: (1_000, 10), after: (1_000, 50))
  both.round = secondRound
  both.verifiedRates = [
    VerifiedRate(
      finding: FindingID(rawValue: 7),
      found: Regression(subject: .crashRate, before: 4, after: 25, expected: 5), sessions: 500)
  ]
  let found = regressions(look(isBaseline: false, now: at(hours: 2), windows: both))
  #expect(found.map(\.returnOf) == [FindingID(rawValue: 7)])
}

@Test func aLaterRoundComparesNoRateWithTooFewSessionsBefore() {
  var few = windows(
    before: (minSessions - 1, 0), after: (1_000, 10), groups: [group(1, before: 0, after: 60)])
  let first = look(isBaseline: false, now: at(hours: 2), windows: few)
  #expect(verdict(first) == .regressed)
  few.round = secondRound
  let later = look(isBaseline: false, now: at(hours: 2), windows: few)
  #expect(verdict(later) == .inconclusive(reason: .tooFewBefore))
}

@Test func aRangeIsTheCommitsNewerThanThePreviousDeploys() {
  let sha = { (text: String) in CommitSHA(rawValue: text) }
  #expect(commitRange(commits: [sha("c3")], previous: .none) == .unknown(reason: .baseline))
  #expect(
    commitRange(
      commits: [sha("c5"), sha("c4"), sha("c3")],
      previous: .deployed(commits: [sha("c3"), sha("c2")]))
      == .known(commits: [sha("c5"), sha("c4")]))
  #expect(
    commitRange(commits: nil, previous: .deployed(commits: [sha("c3")]))
      == .unknown(reason: .notRegistered))
  #expect(
    commitRange(commits: [sha("c5")], previous: .deployed(commits: nil))
      == .unknown(reason: .notRegistered))
  #expect(
    commitRange(commits: [sha("c5"), sha("c4")], previous: .deployed(commits: [sha("c3")]))
      == .unknown(reason: .previousCommitMissing))
}

@Test func aVerdictWaitsWhileItsWindowHasUnreadReports() {
  let unread = Windows(
    round: firstRound,
    before: Exposure(sessions: 1_000, crashed: 10), after: Exposure(sessions: 1_000, crashed: 0),
    groups: [], unread: 1)
  let early = look(isBaseline: false, now: at(hours: 2), windows: unread)
  #expect(verdict(early) == nil)
  let late = look(
    isBaseline: false, now: at(hours: 24 * 14), windows: unread)
  #expect(verdict(late) == .pass)
}

@Test func aReleaseComparedWithTooFewSessionsBeforeIsNoPass() {
  let few = look(
    isBaseline: false, now: at(hours: 2),
    windows: windows(before: (99, 0), after: (300, 30)))
  #expect(verdict(few) == .inconclusive(reason: .tooFewBefore))
  let enough = look(
    isBaseline: false, now: at(hours: 2),
    windows: windows(before: (1_000, 10), after: (300, 2)))
  #expect(verdict(enough) == .pass)
}

@Test func aWindowWithUnsymbolicatedErrorsNeverPasses() {
  let lacked = Unsymbolicated(errors: 2, missing: [DebugID(kind: .elf, id: "ab")])
  func decided(before: (Int, Int), after: (Int, Int), groups: [GroupCount] = []) -> Look {
    var windows = windows(before: before, after: after, groups: groups)
    windows.unsymbolicated = lacked
    return look(isBaseline: false, now: at(hours: 2), windows: windows)
  }
  // every other rule would pass it
  let clean = decided(before: (1_000, 10), after: (300, 2))
  #expect(verdict(clean) == .inconclusive(reason: .unsymbolicated))
  guard case .decide(_, let evidence) = clean else { return }
  #expect(evidence.unsymbolicated == lacked)
  // what the rules do find stands, and so does a reason that already keeps it from passing
  let regressed = decided(
    before: (1_000, 10), after: (300, 2), groups: [group(1, isNew: true, before: 0, after: 1)])
  #expect(verdict(regressed) == .regressed)
  #expect(
    verdict(decided(before: (99, 0), after: (300, 2))) == .inconclusive(reason: .tooFewBefore))
}
