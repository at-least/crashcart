import Domain
import Findings
import Testing

private let quiet = Backlog(waiting: 0, oldestWaitingAt: nil, failed: 0)

private func sending(_ slug: String, secondsAgo: Int64 = 60, hasDeploy: Bool = true)
  -> ProjectFacts
{
  ProjectFacts(
    slug: slug, lastBatchAt: now.adding(-secondsAgo * 1_000_000), hasDeploy: hasDeploy,
    unsymbolicatedWeek: .none)
}

@Test func aProjectThatSendsAndWasDeployedHasNoNotice() {
  #expect(
    standingNotices(
      telegram: .on(refusingChats: []), backlog: quiet, projects: [sending("shop")], now: now
    )
      == [])
}

@Test func reportsWaitingLessThanTenMinutesAreNoBacklog() {
  func notices(minutes: Int64) -> [Notice] {
    standingNotices(
      telegram: .on(refusingChats: []),
      backlog: Backlog(
        waiting: 3, oldestWaitingAt: now.adding(-minutes * 60_000_000), failed: 0),
      projects: [], now: now)
  }
  #expect(notices(minutes: 9) == [])
  #expect(
    notices(minutes: 10) == [.reportsWaiting(3, oldestAt: now.adding(-10 * 60_000_000))])
}

@Test func aSignalIsStaleFromADayOld() {
  func notices(secondsAgo: Int64) -> [Notice] {
    standingNotices(
      telegram: .on(refusingChats: []), backlog: quiet,
      projects: [sending("shop", secondsAgo: secondsAgo)],
      now: now)
  }
  #expect(notices(secondsAgo: 24 * 3_600 - 1) == [])
  #expect(
    notices(secondsAgo: 24 * 3_600) == [
      .staleSignal(project: "shop", lastAt: now.adding(-24 * 3_600_000_000))
    ])
}

@Test func unsymbolicatedErrorsAreANoticeOnceTheyWouldOpenAnOngoingFinding() {
  let library = DebugID(kind: .elf, id: "c0ffee")
  func notices(errors: Int) -> [Notice] {
    var shop = sending("shop")
    shop.unsymbolicatedWeek = Unsymbolicated(errors: errors, missing: [library])
    return standingNotices(
      telegram: .on(refusingChats: []), backlog: quiet, projects: [shop], now: now)
  }
  #expect(notices(errors: ongoingMinEvents - 1) == [])
  #expect(
    notices(errors: ongoingMinEvents) == [
      .unsymbolicated(
        project: "shop", Unsymbolicated(errors: ongoingMinEvents, missing: [library]))
    ])
}

@Test func theNoticesStandInOneOrderTheServersFirstThenEachProjects() {
  let never = ProjectFacts(
    slug: "new", lastBatchAt: nil, hasDeploy: false, unsymbolicatedWeek: .none)
  let cases: [(telegram: TelegramState, notices: [Notice])] = [
    (.on(refusingChats: [7, 42]), [.chatRefuses(7), .chatRefuses(42)]), (.off, [.telegramOff]),
  ]
  for (telegram, first) in cases {
    #expect(
      standingNotices(
        telegram: telegram, backlog: Backlog(waiting: 0, oldestWaitingAt: nil, failed: 2),
        // a project nothing arrived for has no deploy either, and one notice says so
        projects: [never, sending("shop", hasDeploy: false)], now: now)
        == first + [.reportsFailed(2), .noSignal(project: "new"), .noDeploy(project: "shop")])
  }
}
