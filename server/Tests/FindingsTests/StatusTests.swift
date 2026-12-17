import Domain
import Findings
import Testing

private let quiet = Backlog(waiting: 0, oldestWaitingAt: nil, failed: 0)

private func sending(
  _ slug: String, secondsAgo: Int64 = 60, hasDeploy: Bool = true, fixes: [FixFacts] = [],
  setupGaps: Int = 0
) -> ProjectFacts {
  ProjectFacts(
    slug: slug, lastBatchAt: now.adding(-secondsAgo * 1_000_000), hasDeploy: hasDeploy,
    unsymbolicatedWeek: .none, fixes: fixes, setupGaps: setupGaps)
}

@Test func aProjectThatSendsAndWasDeployedHasNoStatusLine() {
  #expect(standingStatus(backlog: quiet, projects: [sending("shop")], now: now) == [])
}

@Test func reportsWaitingLessThanTenMinutesAreNoBacklog() {
  func lines(minutes: Int64) -> [StatusLine] {
    standingStatus(
      backlog: Backlog(
        waiting: 3, oldestWaitingAt: now.adding(-minutes * 60_000_000), failed: 0),
      projects: [], now: now)
  }
  #expect(lines(minutes: 9) == [])
  #expect(lines(minutes: 10) == [.reportsWaiting(3, oldestAt: now.adding(-10 * 60_000_000))])
}

@Test func aSignalIsStaleFromADayOld() {
  func lines(secondsAgo: Int64) -> [StatusLine] {
    standingStatus(backlog: quiet, projects: [sending("shop", secondsAgo: secondsAgo)], now: now)
  }
  #expect(lines(secondsAgo: 24 * 3_600 - 1) == [])
  #expect(
    lines(secondsAgo: 24 * 3_600) == [
      .staleSignal(project: "shop", lastAt: now.adding(-24 * 3_600_000_000))
    ])
}

@Test func oneUnsymbolicatedErrorOfTheWeekIsAStatusLine() {
  let library = DebugID(kind: .elf, id: "c0ffee")
  func lines(errors: Int) -> [StatusLine] {
    var shop = sending("shop")
    shop.unsymbolicatedWeek = Unsymbolicated(errors: errors, missing: errors > 0 ? [library] : [])
    return standingStatus(backlog: quiet, projects: [shop], now: now)
  }
  #expect(lines(errors: 0) == [])
  #expect(
    lines(errors: 1) == [
      .unsymbolicated(project: "shop", Unsymbolicated(errors: 1, missing: [library]))
    ])
}

@Test func aFixNoDeploySettledInAWeekIsAStatusLineWhileNoneThatHoldsItWatches() {
  let declared = Timestamp(rawValue: now.rawValue - 7 * 86_400_000_000)
  let decided = FixDeploy(
    deploy: DeployID(rawValue: 3), registeredAt: nil,
    verification: .decided(
      verdict: .inconclusive(reason: .deadline),
      evidence: Evidence(
        lookedAt: declared.adding(-1), before: Exposure(sessions: .whole(0), crashed: .whole(0)),
        after: Exposure(sessions: .whole(0), crashed: .whole(0)),
        sessionsToDecide: Sampled(records: 100), regressions: [],
        unsymbolicated: .none)))
  let watching = FixDeploy(
    deploy: DeployID(rawValue: 4), registeredAt: now, verification: .watching(nextLookAt: now))
  func lines(declaredAt: Timestamp, _ deploys: [FixDeploy]) -> [StatusLine] {
    standingStatus(
      backlog: quiet,
      projects: [
        sending(
          "shop",
          fixes: [
            FixFacts(
              finding: FindingID(rawValue: 1), commit: commit, declaredAt: declaredAt,
              deploys: deploys)
          ])
      ], now: now)
  }
  #expect(lines(declaredAt: declared.adding(1), [decided]) == [])
  #expect(
    lines(declaredAt: declared, [decided]) == [
      .unsettledFix(
        project: "shop", finding: FindingID(rawValue: 1), commit: commit, declaredAt: declared,
        [UnsettledFix(deploy: DeployID(rawValue: 3), why: .decidedBefore)])
    ])
  #expect(lines(declaredAt: declared, [decided, watching]) == [])
}

@Test func theStatusLinesStandInOneOrderTheServersFirstThenEachProjects() {
  let never = ProjectFacts(
    slug: "new", lastBatchAt: nil, hasDeploy: false, unsymbolicatedWeek: .none, fixes: [],
    setupGaps: 0)
  let stale = FixFacts(
    finding: FindingID(rawValue: 2), commit: commit,
    declaredAt: Timestamp(rawValue: now.rawValue - 8 * 86_400_000_000), deploys: [])
  #expect(
    standingStatus(
      backlog: Backlog(waiting: 0, oldestWaitingAt: nil, failed: 2),
      // a project nothing arrived for has no deploy either, and one line says so
      projects: [never, sending("shop", hasDeploy: false, fixes: [stale], setupGaps: 2)], now: now)
      == [
        .reportsFailed(2), .noSignal(project: "new"), .noDeploy(project: "shop"),
        .unsettledFix(
          project: "shop", finding: FindingID(rawValue: 2), commit: commit,
          declaredAt: stale.declaredAt, []),
        .setupGap(project: "shop", gaps: 2),
      ])
}
