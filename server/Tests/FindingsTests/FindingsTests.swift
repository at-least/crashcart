import Domain
import Findings
import Testing

let now = Timestamp(rawValue: 1_765_400_000_000_000)
let agent = TokenName(rawValue: "daily-agent")
let commit = CommitSHA(rawValue: "c9c9c9c")
let group = GroupID(rawValue: 1)

@Test func eachStateMovesOrIsRefusedByEachEvent() throws {
  let fixed = FindingState.fixed(commit: commit, declaredAt: now, by: agent)
  let verified = FindingState.verified(byDeploy: DeployID(rawValue: 4), at: now)
  let dismissed = FindingState.dismissed(reason: "a tester's device", by: agent, at: now)
  #expect(try next(.open, .fix(commit: commit, by: agent), now: now) == fixed)
  #expect(try next(fixed, .verify(byDeploy: DeployID(rawValue: 4)), now: now) == verified)
  #expect(try next(fixed, .recur, now: now) == .open)
  #expect(try next(.open, .recur, now: now) == .open)
  #expect(try next(.open, .verify(byDeploy: DeployID(rawValue: 4)), now: now) == .open)
  #expect(
    try next(verified, .dismiss(reason: "a tester's device", by: agent), now: now) == dismissed)
  #expect(try next(dismissed, .reopen(by: agent), now: now) == .open)
  #expect(try next(dismissed, .fix(commit: commit, by: agent), now: now) == fixed)
  #expect(throws: Refusal.fixOfAVerifiedFinding) {
    try next(verified, .fix(commit: commit, by: agent), now: now)
  }
  #expect(throws: Refusal.reopenOfAFindingNotDismissed) {
    try next(.open, .reopen(by: agent), now: now)
  }
  #expect(throws: Refusal.dismissalOfADismissedFinding) {
    try next(dismissed, .dismiss(reason: "again", by: agent), now: now)
  }
}

func evidence(_ subject: FindingSubject, after: Int, expected: Double) -> FindingEvidence {
  .regression(
    Regression(subject: subject, before: 1, after: after, expected: expected),
    deploy: DeployID(rawValue: 2), sessions: 100)
}

@Test func aDismissedGroupReopensWhenItsRateRises() {
  let rise = Regression(
    subject: .group(id: group, rule: .errorRate), before: 1, after: 40, expected: 1)
  let again = Regression(
    subject: .group(id: group, rule: .newError), before: 0, after: 1, expected: 0)
  let untracked = FindingEvidence.untracked(
    Untracked(
      group: group, events: 1, installs: GroupInstalls(installs: 1, isAtLeast: false),
      from: Timestamp(rawValue: 0), to: Timestamp(rawValue: 1)))
  for dismissed in [evidence(.group(id: group, rule: .newError), after: 3, expected: 0), untracked]
  {
    #expect(afterDismissal(of: dismissed, regression: rise, sessions: 100) == .reopen)
    #expect(afterDismissal(of: dismissed, regression: again, sessions: 100) == .note)
  }
}

@Test func aDismissalHoldsForItsSubject() {
  let rate = evidence(.group(id: group, rule: .errorRate), after: 10, expected: 2)
  func regression(_ after: Int) -> Regression {
    Regression(subject: .group(id: group, rule: .errorRate), before: 0, after: after, expected: 1)
  }
  #expect(afterDismissal(of: rate, regression: regression(6), sessions: 100) == .note)
  #expect(afterDismissal(of: rate, regression: regression(40), sessions: 100) == .reopen)
  #expect(afterDismissal(of: rate, regression: regression(40), sessions: 400) == .note)
  let new = evidence(.group(id: group, rule: .newError), after: 3, expected: 0)
  let again = Regression(
    subject: .group(id: group, rule: .newError), before: 0, after: 1, expected: 0)
  #expect(afterDismissal(of: new, regression: again, sessions: 100) == .note)
  let crashes = evidence(.crashRate, after: 20, expected: 5)
  #expect(afterDismissal(of: crashes, regression: regression(1), sessions: 100) == .openAnew)
}

/// A fix judged on a window all of whose errors were grouped.
func judgeFix(_ found: FindingEvidence, after: Exposure, groupEvents: Int) -> FixJudgment {
  judgeFix(found, after: after, groupEvents: groupEvents, unsymbolicated: 0)
}

@Test func aWindowWithAnUnsymbolicatedErrorVerifiesNoFixAndStillShowsARecurrence() {
  let new = evidence(.group(id: group, rule: .newError), after: 3, expected: 0)
  let clean = Exposure(sessions: 100, crashed: 1)
  #expect(judgeFix(new, after: clean, groupEvents: 0, unsymbolicated: 1) == .waiting)
  #expect(judgeFix(new, after: clean, groupEvents: 1, unsymbolicated: 1) == .recurred)
  let crashes = evidence(.crashRate, after: 20, expected: 5)
  #expect(judgeFix(crashes, after: clean, groupEvents: 0, unsymbolicated: 1) == .waiting)
}

@Test func aFixIsJudgedOnTheDeployThatBroughtIt() {
  let new = evidence(.group(id: group, rule: .newError), after: 3, expected: 0)
  #expect(judgeFix(new, after: Exposure(sessions: 100, crashed: 0), groupEvents: 0) == .verified)
  #expect(judgeFix(new, after: Exposure(sessions: 100, crashed: 1), groupEvents: 1) == .recurred)
  #expect(judgeFix(new, after: Exposure(sessions: 99, crashed: 0), groupEvents: 0) == .waiting)
  let rate = evidence(.group(id: group, rule: .errorRate), after: 10, expected: 2)
  #expect(judgeFix(rate, after: Exposure(sessions: 100, crashed: 3), groupEvents: 3) == .verified)
  #expect(judgeFix(rate, after: Exposure(sessions: 100, crashed: 9), groupEvents: 9) == .recurred)
  let crashes = evidence(.crashRate, after: 20, expected: 5)
  #expect(
    judgeFix(crashes, after: Exposure(sessions: 100, crashed: 6), groupEvents: 0) == .verified)
  #expect(
    judgeFix(crashes, after: Exposure(sessions: 100, crashed: 20), groupEvents: 0) == .recurred)
}

@Test func onlyAnOpenOrFixedFindingIsEscalated() throws {
  try checkEscalation(of: .open)
  try checkEscalation(of: .fixed(commit: commit, declaredAt: now, by: agent))
  #expect(throws: Refusal.escalationOfAClosedFinding) {
    try checkEscalation(of: .verified(byDeploy: DeployID(rawValue: 4), at: now))
  }
  #expect(throws: Refusal.escalationOfAClosedFinding) {
    try checkEscalation(of: .dismissed(reason: "x", by: agent, at: now))
  }
}

let hourMicros: Int64 = 3_600_000_000

func facts(
  _ state: FindingState, openSince: Timestamp = now, escalation: Escalation? = nil,
  fixDeploys: [FixDeploy] = []
) -> PersonFacts {
  PersonFacts(
    state: state, openSince: openSince, escalation: escalation, fixDeploys: fixDeploys)
}

func hours(_ count: Int64) -> Timestamp {
  Timestamp(rawValue: now.rawValue + count * hourMicros)
}

/// The reasons a person is asked about a finding of `facts` at `now`.
func reasons(_ facts: PersonFacts, now: Timestamp) -> [PersonReason] {
  standingReasons(facts, now: now).map(\.reason)
}

@Test func aFindingNoAgentTookForADayWaitsForAPerson() {
  #expect(reasons(facts(.open), now: hours(24)) == [])
  #expect(reasons(facts(.open), now: hours(25)) == [.waiting])
  // reopened later, it waits a day again, from then
  #expect(reasons(facts(.open, openSince: hours(40)), now: hours(64)) == [])
  #expect(reasons(facts(.open, openSince: hours(40)), now: hours(65)) == [.waiting])
}

@Test func anEscalationAsksForAPersonWhileItStands() {
  let asked = Escalation(reason: "whose?", at: hours(1))
  #expect(reasons(facts(.open, escalation: asked), now: hours(1)) == [.escalated])
  #expect(reasons(facts(.open, escalation: asked), now: hours(30)) == [.escalated])
  #expect(
    standingReasons(facts(.open, escalation: asked), now: hours(30)).map(\.since) == [hours(1)])
  let dismissed = FindingState.dismissed(reason: "x", by: agent, at: now)
  #expect(reasons(facts(dismissed, escalation: asked), now: hours(30)) == [])
}

@Test func aFixNoDeploySettledInAWeekIsStale() {
  let fixed = FindingState.fixed(commit: commit, declaredAt: now, by: agent)
  #expect(reasons(facts(fixed), now: hours(24 * 7 - 1)) == [])
  #expect(reasons(facts(fixed), now: hours(24 * 7)) == [.staleFix])
  let watching = FixDeploy(
    deploy: DeployID(rawValue: 3), registeredAt: now, verification: .watching(nextLookAt: now))
  #expect(reasons(facts(fixed, fixDeploys: [watching]), now: hours(24 * 8)) == [])
}

/// A deploy registered at `registered` hours whose verdict at `looked` hours saw `sessions` and `unsymbolicated`.
func decidedDeploy(
  _ id: Int64, registered: Int64?, looked: Int64, sessions: Int, unsymbolicated: Int = 0
) -> FixDeploy {
  FixDeploy(
    deploy: DeployID(rawValue: id), registeredAt: registered.map(hours),
    verification: .decided(
      verdict: .inconclusive(reason: .deadline),
      evidence: Evidence(
        lookedAt: hours(looked), before: Exposure(sessions: 0, crashed: 0),
        after: Exposure(sessions: sessions, crashed: 0), sessionsToDecide: 100, regressions: [],
        unsymbolicated: Unsymbolicated(errors: unsymbolicated, missing: []))))
}

@Test func eachDeployThatHeldAFixSaysWhyItSettledNothing() {
  let unsettled = unsettledFix(
    [
      decidedDeploy(3, registered: 2, looked: 4, sessions: 280, unsymbolicated: 2),
      decidedDeploy(4, registered: 5, looked: 6, sessions: 60),
      // registered after its verdict, which judged no fix, whatever its window held
      decidedDeploy(5, registered: 9, looked: 8, sessions: 280, unsymbolicated: 1),
      // its verdict came before the fix was declared
      decidedDeploy(6, registered: 0, looked: 0, sessions: 280),
      FixDeploy(
        deploy: DeployID(rawValue: 7), registeredAt: hours(9),
        verification: .watching(nextLookAt: hours(10))),
    ], declaredAt: hours(1))
  #expect(
    unsettled == [
      UnsettledFix(deploy: DeployID(rawValue: 3), why: .unsymbolicated(errors: 2)),
      UnsettledFix(deploy: DeployID(rawValue: 4), why: .tooFewSessions(60)),
      UnsettledFix(deploy: DeployID(rawValue: 5), why: .decidedBefore),
      UnsettledFix(deploy: DeployID(rawValue: 6), why: .decidedBefore),
    ])
  #expect(
    unsettledFixWords(unsettled, project: "shop")
      == "Deploy 3 held the commit, but its window held unsymbolicated errors, any of which may be the error it "
      + "fixed: crashcart brief --id setup-shop names the missing symbol files. Deploy 4 held the commit, but "
      + "decided on too few sessions (60 of the 100 that verify a fix). Deploys 5 and 6 were registered with the "
      + "commit after their verdicts, which judged no fix. A later deploy that holds the commit can settle it."
  )
  #expect(
    unsettledFixWords([], project: "shop")
      == "No deploy's release registered the commit. Was it merged and released?")
}

func week(_ group: Int64, events: Int, installs: Int) -> Untracked {
  Untracked(
    group: GroupID(rawValue: group), events: events,
    installs: GroupInstalls(installs: installs, isAtLeast: false), from: hours(-168), to: now)
}

@Test func untrackedGroupsOpenMostEventsFirstThreeAtATime() {
  let candidates = [
    // one event of one install is enough
    UntrackedCandidate(
      week: week(1, events: 1, installs: 1), isLoggedError: false, isJudgedByAWatchingDeploy: false),
    UntrackedCandidate(
      week: week(2, events: 0, installs: 0), isLoggedError: false, isJudgedByAWatchingDeploy: false),
    UntrackedCandidate(
      week: week(3, events: 50, installs: 5), isLoggedError: false, isJudgedByAWatchingDeploy: true),
    UntrackedCandidate(
      week: week(4, events: 10, installs: 5), isLoggedError: false, isJudgedByAWatchingDeploy: false
    ),
    UntrackedCandidate(
      week: week(5, events: 10, installs: 2), isLoggedError: false, isJudgedByAWatchingDeploy: false
    ),
    UntrackedCandidate(
      week: week(6, events: 11, installs: 1), isLoggedError: false, isJudgedByAWatchingDeploy: false
    ),
  ]
  #expect(untrackedToOpen(candidates, openUntracked: 0).map(\.group.rawValue) == [6, 4, 5])
  #expect(untrackedToOpen(candidates, openUntracked: 2).map(\.group.rawValue) == [6])
  #expect(untrackedToOpen(candidates, openUntracked: 3).isEmpty)
  #expect(
    untrackedToOpen(Array(candidates.prefix(2)), openUntracked: 0).map(\.group.rawValue) == [1])
}

@Test func theDailyRuleOpensCrashesBeforeLoggedErrors() {
  let candidates = [
    UntrackedCandidate(
      week: week(1, events: 500, installs: 9), isLoggedError: true, isJudgedByAWatchingDeploy: false
    ),
    UntrackedCandidate(
      week: week(2, events: 2, installs: 1), isLoggedError: false, isJudgedByAWatchingDeploy: false),
    UntrackedCandidate(
      week: week(3, events: 40, installs: 3), isLoggedError: true, isJudgedByAWatchingDeploy: false),
  ]
  #expect(untrackedToOpen(candidates, openUntracked: 0).map(\.group.rawValue) == [2, 1, 3])
  #expect(untrackedToOpen(candidates, openUntracked: 2).map(\.group.rawValue) == [2])
}

@Test func aRegressionMeetsTheNewestFindingOfItsSubject() {
  let rate = evidence(.group(id: group, rule: .errorRate), after: 10, expected: 2)
  let regression = Regression(
    subject: .group(id: group, rule: .errorRate), before: 0, after: 40, expected: 1)
  let verified = FindingState.verified(byDeploy: DeployID(rawValue: 3), at: now)
  let dismissed = FindingState.dismissed(reason: "x", by: agent, at: now)
  func settled(_ state: FindingState, sessions: Int = 100) -> Settlement {
    settlement(of: regression, sessions: sessions, newest: (state, rate))
  }
  #expect(settled(.open) == .logRecurrence)
  #expect(settled(.fixed(commit: commit, declaredAt: now, by: agent)) == .logRecurrence)
  #expect(settled(verified) == .openFinding)
  #expect(settled(dismissed) == .reopen)
  #expect(settled(dismissed, sessions: 400) == .logRecurrence)
}

@Test func anEarlierErrorMayBeAGroupOnlyByAFileThatNamesItNow() {
  let library = DebugID(kind: .elf, id: "ebd996")
  let mapping = DebugID(kind: .r8Mapping, id: "aa")
  let earlierMapping = DebugID(kind: .r8Mapping, id: "bb")
  let otherLibrary = DebugID(kind: .elf, id: "c0ffee")
  #expect(mayHaveHidden(groupNamedBy: [library], lacked: [library, otherLibrary]) == [library])
  // each build's mapping has an id of its own: an earlier build's crash lacked another
  #expect(
    mayHaveHidden(groupNamedBy: [mapping], lacked: [earlierMapping, otherLibrary])
      == [earlierMapping])
  #expect(mayHaveHidden(groupNamedBy: [library], lacked: [earlierMapping, otherLibrary]) == [])
  #expect(mayHaveHidden(groupNamedBy: [], lacked: [library, earlierMapping]) == [])
}
