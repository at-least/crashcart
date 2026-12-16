import CrashcartHarness
import CrashcartWire
import Foundation
import Testing

/// The later rounds of a deploy, each on one database whose server stops and starts again an hour of its clock later
/// at every step, so a round is always begun by one process and judged by another.

/// The distinct installs at which a release judged on few begins its second round, as the server counts them.
private let secondRoundInstalls = 100

private func installs(_ count: Int) -> [UUID] { (0..<count).map { _ in UUID() } }

/// One launch of the release from each of `installs`.
private func start(_ server: Server, key: String, version: String, from installs: [UUID])
  async throws
{
  for install in installs {
    try await sendRelease(server, key: key, version: version, start: true, install: install)
  }
}

private func kills(_ count: Int, firstPid: Int32 = 1) -> [API.AndroidExit] {
  (0..<count).map { kill(pid: firstPid + Int32($0)) }
}

/// Every finding: its number, rule and state.
private func findings(_ server: Server, _ agent: String) async throws -> [String] {
  try await work(server, token: agent, all: true).filter { $0.kind == "finding" }
    .map { "\($0.id) \($0.rule ?? "") \($0.state?.name ?? "")" }
}

private func release(_ server: Server, _ agent: String, _ version: String) async throws
  -> DeploysAnswer.Row
{
  try #require(try await deploys(server, token: agent).first { $0.version == version })
}

/// 1.0, the project's baseline, at hour 0; 2.0 at hour 1, whose 130 sessions of four installs bring `inFirst`; at hour
/// 2, with 2.0 judged, `afterFirst`, then 100 sessions of 1.0, which most users still run; at hour 3 `growth`; then
/// `more`, an hour apart.
private func secondRound(
  _ credentials: Credentials, inFirst: [API.AndroidExit] = [],
  afterFirst: @escaping (Server) async throws -> Void = { _ in },
  growth: @escaping (Server) async throws -> Void, then more: [(Server) async throws -> Void]
) async throws {
  try await hourly(
    [
      { server in
        let key = try await createProject(server, "shop")
        let ci = try await createToken(server, "release-step", scope: "ci")
        let agent = try await createToken(server, "daily-agent")
        await credentials.set(key: key, ci: ci, agent: agent)
        try await registerRelease(server, ci: ci, "1.0", [c1])
        try await launches(server, key: key, version: "1.0", count: 100, exits: kills(2))
      },
      { server in
        try await registerRelease(server, ci: await credentials.ci, "2.0", [c2, c1])
        try await launches(
          server, key: await credentials.key, version: "2.0", count: 130, exits: inFirst)
      },
      { server in
        try await afterFirst(server)
        try await launches(
          server, key: await credentials.key, version: "1.0", count: 100,
          exits: kills(2, firstPid: 10))
      },
      growth,
    ] + more)
}

/// Brings `version` from its four installs to `secondRoundInstalls`, then 120 launches of those with `exits`.
private func grow(
  _ server: Server, _ credentials: Credentials, version: String = "2.0",
  exits: [API.AndroidExit] = []
) async throws {
  let key = await credentials.key
  let later = installs(secondRoundInstalls - 4)
  try await start(server, key: key, version: version, from: later)
  for index in 0..<120 {
    try await sendRelease(
      server, key: key, version: version, start: true,
      exits: index < exits.count ? [exits[index]] : [], install: later[index % later.count])
  }
  try await waitForTheWorker(server)
}

@Test func aRateThatRisesOnlyAmongTheLaterInstallsOpensAFinding() async throws {
  let credentials = Credentials()
  let rows = DeployRows()
  let listed = WorkRows()
  var brief = ""
  try await secondRound(
    credentials,
    afterFirst: { server in
      let agent = await credentials.agent
      let first = try await release(server, agent, "2.0")
      guard first.verification.verdict == "pass" else {
        throw HarnessError(description: "2.0's first verdict: \(first.verification)")
      }
    },
    growth: { server in
      try await grow(server, credentials, exits: kills(25, firstPid: 100))
      try await waitForJournal(server, #""round_of":2"#)
      await rows.set(try await release(server, await credentials.agent, "2.0"))
    },
    then: [
      { server in
        let agent = await credentials.agent
        await rows.setSecond(try await release(server, agent, "2.0"))
        await listed.set(try await listedFindings(server, token: agent))
        brief = try await verb(server, token: agent, ["brief", "--id", "1"]).stdout
        try await waitForJournal(server, #""deploy":2,"findings":[1],"installs":100"#)
      }
    ])
  let watching = try #require(await rows.row)
  #expect(watching.verification.state == "watching")
  #expect(watching.verification.round == 2)
  #expect(watching.earlierVerdicts.map(\.verdict) == ["pass"])
  #expect(watching.earlierVerdicts.map(\.installs) == [4])
  let judged = try #require(await rows.second)
  #expect(judged.verification.verdict == "regressed")
  #expect(judged.verification.regressions == [.init(rule: "crashRate", group: nil)])
  #expect(judged.verification.round == 2)
  #expect(judged.verification.installs == secondRoundInstalls)
  #expect(judged.earlierVerdicts.map(\.verdict) == ["pass"], "a later verdict takes none back")
  #expect(judged.findings == [1])
  #expect(await listed.rows.map(\.rule) == ["crashRate"])
  #expect(brief.contains("round 2 of its verification"))
  #expect(brief.contains("on 100 installs"))
}

/// The crash comes once, after the first verdict and before the installs have grown: the second round finds it at its
/// first look, with no other of it and before its own verdict.
@Test func aNewCrashAfterAVerdictIsFoundAtTheNextRoundsFirstLook() async throws {
  let credentials = Credentials()
  let listed = WorkRows()
  var before: [String] = []
  var state: String?
  try await secondRound(
    credentials,
    afterFirst: { server in
      try await sendRelease(
        server, key: await credentials.key, version: "2.0", start: true, exits: [crashG(1)],
        install: UUID())
      try await waitForTheWorker(server)
    },
    growth: { server in
      before = try await listedFindings(server, token: await credentials.agent).map(\.id)
      // to 100 installs exactly, with too few sessions in the round to judge it
      try await start(
        server, key: await credentials.key, version: "2.0",
        from: installs(secondRoundInstalls - 5))
    },
    then: [
      { server in
        let agent = await credentials.agent
        state = try await release(server, agent, "2.0").verification.state
        await listed.set(try await listedFindings(server, token: agent))
      }
    ])
  #expect(before == [], "no look reads a decided deploy until its installs have grown")
  #expect(state == "watching")
  #expect(await listed.rows.map(\.rule) == ["newError"])
}

@Test func growthUnderTheFloorAndABatchSentAgainBeginNoRound() async throws {
  let credentials = Credentials()
  var rounds: [[Int]] = []
  try await secondRound(
    credentials,
    growth: { server in
      let (key, agent) = (await credentials.key, await credentials.agent)
      let later = installs(secondRoundInstalls - 5)
      try await start(server, key: key, version: "2.0", from: later)
      rounds.append([try await release(server, agent, "2.0").verification.round])
      // the same installs again, and a new one's batch twice: it begins one round
      try await start(server, key: key, version: "2.0", from: Array(later.prefix(5)))
      rounds.append([try await release(server, agent, "2.0").verification.round])
      let last = try makeBatch(start: true, version: "2.0", build: "2.0")
      for _ in 0..<2 {
        #expect(try await sendBatch(server, key: key, last).status == 200)
      }
      let begun = try server.journal().filter { $0.contains(#""round_of":2"#) }
      rounds.append([try await release(server, agent, "2.0").verification.round, begun.count])
    }, then: [])
  #expect(rounds == [[1], [1], [2, 1]])
}

/// Installs that came before the first verdict are ones it was given on: the round after needs ten times them.
@Test func growthBeforeTheFirstVerdictIsPartOfIt() async throws {
  let credentials = Credentials()
  let seen = DeployRows()
  try await hourly([
    { server in
      let key = try await createProject(server, "shop")
      let agent = try await createToken(server, "daily-agent")
      await credentials.set(key: key, ci: "", agent: agent)
      try await launches(server, key: key, version: "1.0", count: 100, exits: kills(2))
      // the baseline is judged with nothing before it, however many run it
      try await start(server, key: key, version: "1.0", from: installs(2))
    },
    { server in
      let key = await credentials.key
      try await start(server, key: key, version: "2.0", from: installs(120))
      try await start(server, key: key, version: "1.0", from: installs(secondRoundInstalls))
      await seen.setSecond(try await release(server, await credentials.agent, "1.0"))
    },
    { server in
      try await start(server, key: await credentials.key, version: "2.0", from: installs(10))
      await seen.set(try await release(server, await credentials.agent, "2.0"))
    },
  ])
  let judged = try #require(await seen.row)
  #expect(judged.verification.state == "decided")
  #expect(judged.verification.round == 1)
  #expect(judged.verification.installs == 120)
  let baseline = try #require(await seen.second)
  #expect(baseline.verification.reason == "baseline")
  #expect(baseline.verification.round == 1)
}

/// 3.0 reaches testers while 2.0 is in its second round: 2.0's goes on to its verdict, and 3.0 has its first.
@Test func aNewerReleaseEndsNoRound() async throws {
  let credentials = Credentials()
  let rows = DeployRows()
  try await secondRound(
    credentials,
    growth: { server in
      try await grow(server, credentials)
      try await launches(server, key: await credentials.key, version: "3.0", count: 3)
    },
    then: [
      { server in
        let agent = await credentials.agent
        await rows.set(try await release(server, agent, "2.0"))
        await rows.setSecond(try await release(server, agent, "3.0"))
      }
    ])
  #expect(await rows.row?.verification.round == 2)
  #expect(await rows.row?.verification.verdict == "pass")
  #expect(await rows.row?.findings == [])
  #expect(await rows.second?.verification.state == "watching")
  #expect(await rows.second?.verification.round == 1)
}

/// 2.0 brings G, 3.0 its fix, which 3.0's first verdict verifies on four installs; among the later ones G is back.
@Test func aFixTheFirstVerdictVerifiedIsSeenToFailInTheNextRound() async throws {
  let credentials = Credentials()
  var states: [String?] = []
  let listed = WorkRows()
  try await timeline(
    findingOneOfTwo(credentials) { server in
      try await must(server, token: await credentials.agent, ["fix", "--id", "1", "--commit", c9])
      try await registerRelease(server, ci: await credentials.ci, "3.0", [c9, c2])
      try await launches(server, key: await credentials.key, version: "3.0", count: 130)
    } + [
      (
        3 * hourSeconds,
        { server in
          let (key, agent) = (await credentials.key, await credentials.agent)
          states.append(try await state(server, token: agent, "1"))
          try await sendRelease(
            server, key: key, version: "3.0", start: true, exits: [crashG(9)], install: UUID())
          try await start(server, key: key, version: "3.0", from: installs(secondRoundInstalls))
          try await waitForTheWorker(server)
        }
      ),
      (
        4 * hourSeconds,
        { server in
          let agent = await credentials.agent
          states.append(try await state(server, token: agent, "1"))
          await listed.set(try await listedFindings(server, token: agent))
        }
      ),
    ])
  #expect(states == ["verified", "verified"])
  #expect(await listed.rows.map(\.id) == ["2"])
  #expect(await listed.rows.map(\.rule) == ["errorReturned"])
}

/// 2.0 raises the crash rate, 3.0 brings its fix, which its first verdict verifies on four installs. Among the later
/// ones the rate is what 2.0's was, so no rise over the releases before: it is back over the rate before 2.0.
@Test func aRateWhoseFixTheFirstVerdictVerifiedIsSeenToFailInTheNextRound() async throws {
  let credentials = Credentials()
  var states: [String?] = []
  let rows = DeployRows()
  var brief = ""
  try await secondRound(
    credentials, inFirst: kills(30, firstPid: 200),
    afterFirst: { server in
      try await must(server, token: await credentials.agent, ["fix", "--id", "1", "--commit", c9])
      try await registerRelease(server, ci: await credentials.ci, "3.0", [c9, c2])
      try await launches(server, key: await credentials.key, version: "3.0", count: 130)
    },
    growth: { server in
      states.append(try await state(server, token: await credentials.agent, "1"))
      try await grow(server, credentials, version: "3.0", exits: kills(30, firstPid: 300))
    },
    then: [
      { server in
        let agent = await credentials.agent
        states.append(try await state(server, token: agent, "1"))
        await rows.set(try await release(server, agent, "3.0"))
        brief = try await verb(server, token: agent, ["brief", "--id", "2"]).stdout
      }
    ])
  #expect(states == ["verified", "verified"])
  #expect(await rows.row?.verification.verdict == "regressed")
  #expect(await rows.row?.findings == [2])
  #expect(brief.contains("Expected is the rate before finding 1"), "\(brief)")
}

/// 3.0 holds the fix, and its first verdict logs a rise over a quiet window before on the finding it then verifies, as
/// the rate stays under twice what it was before 2.0. The return its second round sees is told, whatever it logged.
@Test func aReturnIsToldThoughItsDeployLoggedARiseBeforeItVerifiedTheFix() async throws {
  let credentials = Credentials()
  var seen: [[String]] = []
  try await hourly([
    { server in
      let key = try await createProject(server, "shop")
      let ci = try await createToken(server, "release-step", scope: "ci")
      let agent = try await createToken(server, "daily-agent")
      await credentials.set(key: key, ci: ci, agent: agent)
      try await registerRelease(server, ci: ci, "1.0", [c1])
      try await launches(server, key: key, version: "1.0", count: 100, exits: kills(10))
    },
    { server in
      let (key, ci) = (await credentials.key, await credentials.ci)
      try await registerRelease(server, ci: ci, "2.0", [c2, c1])
      try await launches(
        server, key: key, version: "2.0", count: 130, exits: kills(40, firstPid: 100))
    },
    { server in
      let (key, agent) = (await credentials.key, await credentials.agent)
      seen.append(try await findings(server, agent))
      try await must(server, token: agent, ["fix", "--id", "1", "--commit", c9])
      try await launches(
        server, key: key, version: "1.0", count: 100, exits: kills(2, firstPid: 800))
    },
    { server in
      let (key, ci) = (await credentials.key, await credentials.ci)
      try await registerRelease(server, ci: ci, "3.0", [c9, c2])
      try await launches(
        server, key: key, version: "3.0", count: 130, exits: kills(14, firstPid: 200))
    },
    { server in
      seen.append(try await findings(server, await credentials.agent))
      try await launches(
        server, key: await credentials.key, version: "1.0", count: 100,
        exits: kills(2, firstPid: 900))
    },
    { server in
      try await grow(server, credentials, version: "3.0", exits: kills(100, firstPid: 300))
    },
    { server in seen.append(try await findings(server, await credentials.agent)) },
  ])
  #expect(
    seen == [
      ["1 crashRate open"], ["1 crashRate verified"],
      ["1 crashRate verified", "2 crashRate open"],
    ])
}

/// 3.0 is registered only after its first verdict, so its second round judges the fix: on what came between the two,
/// which the sweep holds for as long as the round watches, and by an error of then that made no group.
@Test(arguments: [
  (crash: "grouped", growthAtDay: 0, lookAfterDays: 0, state: "open"),
  (crash: "grouped", growthAtDay: 20, lookAfterDays: 11, state: "open"),
  (crash: "unsymbolicated", growthAtDay: 0, lookAfterDays: 0, state: "fixed"),
])
func aFixIsJudgedByWhatCameSinceTheLastVerdict(
  _ c: (crash: String, growthAtDay: Int64, lookAfterDays: Int64, state: String)
) async throws {
  let credentials = Credentials()
  var states: [String?] = []
  let growthAt = 4 * hourSeconds + c.growthAtDay * daySeconds
  let lookAt = growthAt + hourSeconds + c.lookAfterDays * daySeconds
  try await timeline(
    findingOneOfTwo(credentials) { server in
      try await must(server, token: await credentials.agent, ["fix", "--id", "1", "--commit", c9])
      try await launches(server, key: await credentials.key, version: "3.0", count: 130)
    } + [
      (
        3 * hourSeconds,
        { server in
          let key = await credentials.key
          try await registerRelease(server, ci: await credentials.ci, "3.0", [c9, c2])
          let exit =
            c.crash == "grouped" ? crashG(9) : obfuscatedCrash(pid: 7, mapID: otherMapID)
          try await sendRelease(
            server, key: key, version: "3.0", start: true, exits: [exit], install: UUID())
          try await waitForTheWorker(server)
          states.append(try await state(server, token: await credentials.agent, "1"))
        }
      ),
      (
        growthAt,
        { server in
          try await start(
            server, key: await credentials.key, version: "3.0",
            from: installs(secondRoundInstalls - 5))
        }
      ),
      (
        lookAt,
        { server in
          // the hundred sessions the round decides on, once the day's sweep has run: of those that grew the installs
          // only the ones of the minute the round began in are in its window, however fast the machine sent them
          try await start(
            server, key: await credentials.key, version: "3.0",
            from: Array(repeating: UUID(), count: 100))
        }
      ),
      (
        lookAt + hourSeconds,
        { server in
          states.append(try await state(server, token: await credentials.agent, "1"))
        }
      ),
    ])
  #expect(states == ["fixed", c.state])
}

/// 2.0's rate was dismissed, then 3.0's own: 2.0's second round sees the rate that was accepted of it.
@Test func aDismissedRateIsToldNoSecondTimePastANewerDeploysFinding() async throws {
  let credentials = Credentials()
  var seen: [[String]] = []
  try await secondRound(
    credentials, inFirst: kills(30, firstPid: 200),
    afterFirst: { server in
      try await must(
        server, token: await credentials.agent, ["dismiss", "--id", "1", "--reason", "accepted"])
    },
    growth: { server in
      try await launches(
        server, key: await credentials.key, version: "3.0", count: 130,
        exits: kills(15, firstPid: 500))
    },
    then: [
      { server in
        let agent = await credentials.agent
        seen.append(try await findings(server, agent))
        try await must(server, token: agent, ["dismiss", "--id", "2", "--reason", "accepted"])
        try await grow(server, credentials, exits: kills(45, firstPid: 300))
      },
      { server in seen.append(try await findings(server, await credentials.agent)) },
    ])
  #expect(
    seen == [
      ["1 crashRate dismissed", "2 crashRate open"],
      ["1 crashRate dismissed", "2 crashRate dismissed"],
    ])
}

/// 2.0 raised the rate and 4.0's first verdict verified its fix, which 3.0, between them and growing on, was built
/// without: its second round sees the rate, and there is no new work in it.
@Test func anOlderDeploysRoundOpensNothingOfWhatALaterOneFixed() async throws {
  let credentials = Credentials()
  var seen: [[String]] = []
  let rows = DeployRows()
  try await secondRound(
    credentials, inFirst: kills(30, firstPid: 200),
    afterFirst: { server in
      let (key, ci) = (await credentials.key, await credentials.ci)
      try await must(server, token: await credentials.agent, ["fix", "--id", "1", "--commit", c9])
      try await registerRelease(server, ci: ci, "3.0", [c8, c2])
      try await launches(server, key: key, version: "3.0", count: 130)
    },
    growth: { server in
      let (key, ci) = (await credentials.key, await credentials.ci)
      try await registerRelease(server, ci: ci, "4.0", [c9, c8, c2])
      try await launches(server, key: key, version: "4.0", count: 250)
    },
    then: [
      { server in
        seen.append(try await findings(server, await credentials.agent))
        try await grow(server, credentials, version: "3.0", exits: kills(60, firstPid: 300))
      },
      { server in
        let agent = await credentials.agent
        seen.append(try await findings(server, agent))
        await rows.set(try await release(server, agent, "3.0"))
      },
    ])
  #expect(seen == [["1 crashRate verified"], ["1 crashRate verified"]])
  #expect(await rows.row?.verification.round == 2)
  #expect(await rows.row?.verification.verdict == "regressed")
}

/// A finding a person is asked about stays asked about, and the same one, when the next round sees its rate again.
@Test func anEscalatedFindingIsLeftAsItIsByItsDeploysNextRound() async throws {
  let credentials = Credentials()
  var items: [String] = []
  try await secondRound(
    credentials, inFirst: kills(30, firstPid: 200),
    afterFirst: { server in
      try await must(
        server, token: await credentials.agent, ["escalate", "--id", "1", "--reason", "which?"])
    },
    growth: { server in try await grow(server, credentials, exits: kills(115, firstPid: 300)) },
    then: [
      { server in
        let agent = await credentials.agent
        guard try await release(server, agent, "2.0").verification.verdict == "regressed" else {
          throw HarnessError(description: "2.0's second round did not see the rate")
        }
        items = try await findings(server, agent)
        items += try await listedFindings(server, token: agent).map(\.id)
        let brief = try await verb(server, token: agent, ["brief", "--id", "1"]).stdout
        items += [brief.contains("Escalated at") ? "asked" : "not asked"]
      }
    ])
  #expect(items == ["1 crashRate open", "asked"])
}

/// A crash of the time between the rounds whose read fails is in no count yet, so the round gives no verdict.
@Test func aRoundWaitsForAReportOfTheTimeSinceTheLastVerdict() async throws {
  let credentials = Credentials()
  let rows = DeployRows()
  try await secondRound(
    credentials,
    afterFirst: { server in
      #expect(
        try await uploadSymbolFile(
          server, ci: await credentials.ci, project: "shop", fixture("symbolicate/libcrasher.so")
        ).status == 200)
      let file = server.folder.appending(path: "blobs/symbols/1/elf/\(libcrasher)")
      try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
      let exits = [try nativeCrash(pid: 7)]
      try await sendRelease(
        server, key: await credentials.key, version: "2.0", start: true, exits: exits,
        install: UUID())
      try await waitForJournal(server, #""msg":"worker: failed""#)
    },
    growth: { server in try await grow(server, credentials) },
    then: [
      { server in await rows.set(try await release(server, await credentials.agent, "2.0")) }
    ])
  #expect(await rows.row?.verification.round == 2)
  #expect(await rows.row?.verification.state == "watching")
}

/// A crash rate the first verdict found and a person accepted stays dismissed while the second round sees the same
/// rate, and reopens, the same finding, when it sees a higher one.
@Test(arguments: [(again: 45, state: "dismissed"), (again: 115, state: "open")])
func aDismissedRateMeetsItsDeploysNextRound(_ c: (again: Int, state: String)) async throws {
  let credentials = Credentials()
  var found: [String] = []
  var brief = ""
  try await secondRound(
    credentials, inFirst: kills(30, firstPid: 200),
    afterFirst: { server in
      try await must(
        server, token: await credentials.agent, ["dismiss", "--id", "1", "--reason", "accepted"])
    },
    growth: { server in
      try await grow(server, credentials, exits: kills(c.again, firstPid: 300))
    },
    then: [
      { server in
        let agent = await credentials.agent
        found = try await findings(server, agent)
        brief = try await verb(server, token: agent, ["brief", "--id", "1"]).stdout
      }
    ])
  #expect(found == ["1 crashRate \(c.state)"])
  // it stands for the look whose rate it stands for
  let round = c.state == "open" ? 2 : 1
  #expect(brief.contains("round \(round) of its verification"), "\(brief)")
}
