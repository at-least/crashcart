import CrashcartHarness
import CrashcartWire
import Foundation
import Testing

/// Each step on one database, its server's clock `offset` seconds past the test's start, once the start's passes ran.
func timeline(_ steps: [(offset: Int64, step: (Server) async throws -> Void)]) async throws {
  try await withFolder { folder in
    for (offset, step) in steps {
      try await withServer(in: folder, clockOffsetSeconds: offset) { server in
        try await waitForTheStartPasses(server)
        try await step(server)
      }
    }
  }
}

let c1 = "c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1"
let c2 = "c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2"
let c8 = "c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8"
let c9 = "c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9"
let ca = "cacacacacacacacacacacacacacacacacacacaca"

/// Runs a verb, throwing when it is refused.
func must(_ server: Server, token: String, _ arguments: [String]) async throws {
  let run = try await verb(server, token: token, arguments)
  guard run.end == .exited(0) else {
    throw HarnessError(description: "\(arguments): \(run.end) \(run.stdout) \(run.stderr)")
  }
}

/// 1.0 at hour 0; 2.0 at hour 1 bringing G, whose new_error is finding 1 at hour 2, where `atTwo` runs.
func findingOneOfTwo(
  _ credentials: Credentials, atTwo: @escaping (Server) async throws -> Void
) -> [(offset: Int64, step: (Server) async throws -> Void)] {
  [
    (
      0,
      { server in
        let key = try await createProject(server, "shop")
        let ci = try await createToken(server, "release-step", scope: "ci")
        let agent = try await createToken(server, "daily-agent")
        await credentials.set(key: key, ci: ci, agent: agent)
        try await registerRelease(server, ci: ci, "1.0", [c1])
        try await launches(server, key: key, version: "1.0", count: 4)
      }
    ),
    (
      hourSeconds,
      { server in
        try await registerRelease(server, ci: await credentials.ci, "2.0", [c2, c1])
        try await launches(
          server, key: await credentials.key, version: "2.0", count: 4, exits: [crashG(1)])
      }
    ),
    (2 * hourSeconds, atTwo),
  ]
}

@Test func aReturnIsFiledUnderTheDeployItCameBackIn() async throws {
  let credentials = Credentials()
  let seen = DeployRows()
  let listed = WorkRows()
  try await timeline(
    findingOneOfTwo(credentials) { server in
      try await must(server, token: await credentials.agent, ["fix", "--id", "1", "--commit", c9])
      try await registerRelease(server, ci: await credentials.ci, "3.0", [c8, c2])
      try await launches(server, key: await credentials.key, version: "3.0", count: 100)
    } + [
      (
        3 * hourSeconds,
        { server in
          try await registerRelease(server, ci: await credentials.ci, "4.0", [c9, c8])
          // 3.0's 100 sessions without a crash ask 250 of 4.0 to decide
          try await launches(server, key: await credentials.key, version: "4.0", count: 250)
        }
      ),
      (
        4 * hourSeconds,
        { server in
          // 2.0 still watches, its window holding G's first crash: the return is 5.0's alone
          guard try await state(server, token: await credentials.agent, "1") == "verified" else {
            throw HarnessError(description: "finding 1 is not verified by 4.0")
          }
          try await registerRelease(server, ci: await credentials.ci, "5.0", [ca, c9])
          try await launches(
            server, key: await credentials.key, version: "5.0", count: 8,
            exits: (1...5).map { crashG(Int32($0)) })
        }
      ),
      (5 * hourSeconds, { _ in }),
      (
        16 * 24 * hourSeconds,
        { server in
          let agent = await credentials.agent
          await listed.set(try await listedFindings(server, token: agent))
          let rows = try await deploys(server, token: agent)
          await seen.set(rows.first { $0.version == "5.0" })
          await seen.setSecond(rows.first { $0.version == "2.0" })
        }
      ),
    ])
  let fifth = await seen.row
  #expect(fifth?.findings == [2])
  #expect(fifth?.verification.regressions == [.init(rule: "errorReturned", group: 1)])
  #expect(await seen.second?.findings == [1])
  #expect(await listed.rows.map(\.id) == ["2"])
  #expect(await listed.rows.map(\.rule) == ["errorReturned"])
}

@Test func aFixIsJudgedOnlyByABuildThatHoldsIt() async throws {
  let credentials = Credentials()
  var states: [String?] = []
  try await timeline(
    findingOneOfTwo(credentials) { server in
      try await must(server, token: await credentials.agent, ["fix", "--id", "1", "--commit", c9])
      // 3.0 brings c9 to three installs, too few to decide soon
      try await registerRelease(server, ci: await credentials.ci, "3.0", [c9, c2])
      try await launches(server, key: await credentials.key, version: "3.0", count: 3)
    } + [
      (
        3 * hourSeconds,
        { server in
          // an old build, without c9, reaches its third install after it, and the 100 sessions it decides on
          try await registerRelease(server, ci: await credentials.ci, "2.1", [c8, c2])
          try await launches(server, key: await credentials.key, version: "2.1", count: 100)
        }
      ),
      (
        4 * hourSeconds,
        { server in
          states.append(try await state(server, token: await credentials.agent, "1"))
          let rows = try await deploys(server, token: await credentials.agent)
          states.append(rows.first { $0.version == "2.1" }?.verification.state)
        }
      ),
    ])
  // 2.1 decided, and left the fix for a build that holds it
  #expect(states == ["fixed", "decided"])
}

@Test func aVerdictWaitsForTheReportsOfItsWindow() async throws {
  let credentials = Credentials()
  let folder = Folder()
  var seen: [String?] = []
  try await timeline([
    (
      0,
      { server in
        let key = try await createProject(server, "shop")
        let ci = try await createToken(server, "release-step", scope: "ci")
        let agent = try await createToken(server, "daily-agent")
        await credentials.set(key: key, ci: ci, agent: agent)
        guard
          try await uploadSymbolFile(
            server, ci: ci, project: "shop", fixture("symbolicate/libcrasher.so")
          ).status == 200
        else { throw HarnessError(description: "the symbol file was refused") }
        let file = server.folder.appending(path: "blobs/symbols/1/elf/\(libcrasher)")
        await folder.set(file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        try await launches(server, key: key, version: "1.0", count: 4)
      }
    ),
    (
      hourSeconds,
      { server in
        try await launches(
          server, key: await credentials.key, version: "2.0", count: 104,
          exits: [try nativeCrash(pid: 7)])
        let health = try await server.send(.get, "/health")
        seen.append(String(decoding: health.body, as: UTF8.self))
      }
    ),
    (
      2 * hourSeconds,
      { server in
        // the crash is unread, so 2.0's 104 sessions decide nothing yet
        let rows = try await deploys(server, token: await credentials.agent)
        seen.append(rows.first { $0.version == "2.0" }?.verification.state)
        try FileManager.default.setAttributes(
          [.posixPermissions: 0o644], ofItemAtPath: try #require(await folder.url).path)
      }
    ),
    (3 * hourSeconds, { server in try await waitForTheFailedReads(server) }),
    (
      4 * hourSeconds,
      { server in
        let rows = try await deploys(server, token: await credentials.agent)
        let second = rows.first { $0.version == "2.0" }
        seen.append(second?.verification.verdict)
        seen.append(second?.findings.map(String.init).joined(separator: ","))
      }
    ),
  ])
  #expect(seen == ["ok, 0 reports waiting, 1 failed\n", "watching", "regressed", "1"])
}

actor Folder {
  var url: URL?

  func set(_ url: URL) {
    self.url = url
  }
}

@Test func aRecurrenceEndsAnEscalation() async throws {
  let credentials = Credentials()
  let listed = WorkRows()
  try await timeline(
    findingOneOfTwo(credentials) { server in
      let agent = await credentials.agent
      try await must(server, token: agent, ["fix", "--id", "1", "--commit", c9])
      try await must(server, token: agent, ["escalate", "--id", "1", "--reason", "is c9 enough?"])
      try await registerRelease(server, ci: await credentials.ci, "3.0", [c9, c2])
      try await launches(
        server, key: await credentials.key, version: "3.0", count: 100, exits: [crashG(1)])
    } + [
      (
        3 * hourSeconds,
        { server in
          await listed.set(try await listedFindings(server, token: await credentials.agent))
        }
      )
    ])
  // the recurrence reopened it: a move, which ends its escalation, so it is work again
  #expect(await listed.rows.map(\.id) == ["1"])
  #expect(await listed.rows.map(\.state?.name) == ["open"])
}

@Test func aRateThatRisesAgainAfterItsFixIsAFindingOfItsOwn() async throws {
  let credentials = Credentials()
  let listed = WorkRows()
  func release(_ version: String, _ commits: [String], g: Int, kills: Int) -> (Server) async throws
    -> Void
  {
    { server in
      try await registerRelease(server, ci: await credentials.ci, version, commits)
      try await rateRelease(server, credentials, version, g, kills: kills)
    }
  }
  try await timeline([
    (
      0,
      { server in
        let key = try await createProject(server, "shop")
        let ci = try await createToken(server, "release-step", scope: "ci")
        let agent = try await createToken(server, "daily-agent")
        await credentials.set(key: key, ci: ci, agent: agent)
        try await release("1.0", [c1], g: 1, kills: 3)(server)
        try await fillTheUntrackedCap(server, credentials)
      }
    ),
    // G rises: errorRate, finding 4
    (hourSeconds, release("2.0", [c2, c1], g: 10, kills: 0)),
    (
      2 * hourSeconds,
      { server in
        try await must(
          server, token: await credentials.agent, ["fix", "--id", "4", "--commit", c9])
        try await release("3.0", [c9, c2], g: 0, kills: 4)(server)
      }
    ),
    // 3.0 verifies the fix; G rises again in 4.0
    (3 * hourSeconds, release("4.0", [ca, c9], g: 10, kills: 0)),
    (
      4 * hourSeconds,
      { server in
        await listed.set(try await work(server, token: await credentials.agent, all: true))
      }
    ),
  ])
  let rows = await listed.rows.filter { $0.kind == "finding" && $0.group == 1 }
  #expect(rows.map(\.id) == ["4", "5"])
  #expect(rows.map(\.state?.name) == ["verified", "open"])
  // a rate's fix leaves the group's usual rate, so its rise again is error_rate's, not error_returned's
  #expect(rows.map(\.rule) == ["errorRate", "errorRate"])
}

@Test func aFixIsNotVerifiedOnFewerThanMinSessions() async throws {
  let credentials = Credentials()
  var states: [String?] = []
  try await timeline(
    findingOneOfTwo(credentials) { server in
      try await must(server, token: await credentials.agent, ["fix", "--id", "1", "--commit", c9])
      try await registerRelease(server, ci: await credentials.ci, "3.0", [c9, c2])
      try await launches(server, key: await credentials.key, version: "3.0", count: 60)
    } + [
      (
        16 * 24 * hourSeconds,
        { server in
          let rows = try await deploys(server, token: await credentials.agent)
          states.append(rows.first { $0.version == "3.0" }?.verification.reason)
          states.append(try await state(server, token: await credentials.agent, "1"))
        }
      )
    ])
  // 3.0 decided at its deadline on 60 sessions without G: too few to call the fix verified
  #expect(states == ["deadline", "fixed"])
}

/// Each finding of the project as `<id>:<rule>:<state>`, through the work list.
func findingStates(_ server: Server, token: String) async throws -> [String] {
  try await work(server, token: token, all: true).filter { $0.kind == "finding" }.map {
    "\($0.id):\($0.rule ?? "-"):\($0.state?.name ?? "-")"
  }
}

@Test func aReturnInAnOlderDeployStillWatchingOpensNothing() async throws {
  let credentials = Credentials()
  var seen: [[String]] = []
  try await timeline(
    findingOneOfTwo(credentials) { server in
      try await must(server, token: await credentials.agent, ["fix", "--id", "1", "--commit", c9])
      // 3.0 holds the fix too, so only the verification's order keeps its crash from being a return
      try await registerRelease(server, ci: await credentials.ci, "3.0", [c9, c8, c2])
      try await launches(server, key: await credentials.key, version: "3.0", count: 8)
    } + [
      (
        3 * hourSeconds,
        { server in
          try await registerRelease(server, ci: await credentials.ci, "4.0", [c9, c8])
          try await launches(server, key: await credentials.key, version: "4.0", count: 250)
        }
      ),
      (
        4 * hourSeconds,
        { server in
          // 4.0 verified the fix; 3.0, deployed before it, still watches and now crashes in G
          try await launches(
            server, key: await credentials.key, version: "3.0", count: 8,
            exits: crashes(3, method: "save", firstPid: 900))
        }
      ),
      (
        5 * hourSeconds,
        { server in seen.append(try await findingStates(server, token: await credentials.agent)) }
      ),
    ])
  #expect(seen == [["1:newError:verified"]])
}

@Test func anOldBuildWithoutTheFixOpensNoReturn() async throws {
  let credentials = Credentials()
  var seen: [[String]] = []
  try await timeline(
    findingOneOfTwo(credentials) { server in
      try await must(server, token: await credentials.agent, ["fix", "--id", "1", "--commit", c9])
      try await registerRelease(server, ci: await credentials.ci, "3.0", [c9, c2])
      try await launches(server, key: await credentials.key, version: "3.0", count: 110)
    } + [
      (
        3 * hourSeconds,
        { server in
          // 3.0 verified the fix; old build 2.1, which never held c9, deploys and crashes in G
          try await registerRelease(server, ci: await credentials.ci, "2.1", [c8, c2])
          try await launches(
            server, key: await credentials.key, version: "2.1", count: 8,
            exits: crashes(3, method: "save", firstPid: 600))
        }
      ),
      (
        4 * hourSeconds,
        { server in seen.append(try await findingStates(server, token: await credentials.agent)) }
      ),
    ])
  #expect(seen == [["1:newError:verified"]])
}

@Test func aGroupCrashingInTwoLiveReleasesHasOneFinding() async throws {
  let credentials = Credentials()
  var seen: [[String]] = []
  try await timeline([
    (
      0,
      { server in
        let key = try await createProject(server, "shop")
        let ci = try await createToken(server, "release-step", scope: "ci")
        let agent = try await createToken(server, "daily-agent")
        await credentials.set(key: key, ci: ci, agent: agent)
        try await registerRelease(server, ci: ci, "1.0", [c1])
        try await launches(server, key: key, version: "1.0", count: 40)
      }
    ),
    (
      hourSeconds,
      { server in
        try await registerRelease(server, ci: await credentials.ci, "2.0", [c2, c1])
        try await launches(server, key: await credentials.key, version: "2.0", count: 4)
      }
    ),
    (
      2 * hourSeconds,
      { server in
        // G's first report is 3.0's, which opens new_error; 2.0 still watches and crashes in G too
        try await registerRelease(server, ci: await credentials.ci, "3.0", [c8, c2])
        try await launches(
          server, key: await credentials.key, version: "3.0", count: 8,
          exits: crashes(2, method: "save", firstPid: 700))
        try await launches(
          server, key: await credentials.key, version: "2.0", count: 16,
          exits: crashes(8, method: "save", firstPid: 800))
      }
    ),
    (
      15 * daySeconds,
      { server in seen.append(try await findingStates(server, token: await credentials.agent)) }
    ),
  ])
  // the start at day 15 looks at 2.0 first, whose deadline's error_rate is the group's one finding; 3.0's new_error
  // then logs its recurrence there
  #expect(seen == [["1:errorRate:open"]])
}

@Test func aRisingGroupWithAnUntrackedFindingHasOneFinding() async throws {
  let credentials = Credentials()
  var seen: [[String]] = []
  try await timeline([
    (
      0,
      { server in
        let key = try await createProject(server, "shop")
        let ci = try await createToken(server, "release-step", scope: "ci")
        let agent = try await createToken(server, "daily-agent")
        await credentials.set(key: key, ci: ci, agent: agent)
        try await registerRelease(server, ci: ci, "1.0", [c1])
        try await launches(
          server, key: key, version: "1.0", count: 4, exits: crashes(1, firstPid: 1))
      }
    ),
    (
      daySeconds,
      { server in
        try await launches(
          server, key: await credentials.key, version: "1.0", count: 40,
          exits: crashes(10, firstPid: 10))
      }
    ),
    (
      7 * daySeconds + 2 * hourSeconds,
      { server in
        // G crashed in 1.0, the baseline, and the daily pass opened its untracked finding; then it rises in 2.0
        seen.append(try await findingStates(server, token: await credentials.agent))
        try await registerRelease(server, ci: await credentials.ci, "2.0", [c2, c1])
        try await launches(
          server, key: await credentials.key, version: "2.0", count: 20,
          exits: crashes(15, firstPid: 100))
      }
    ),
    (
      22 * daySeconds,
      { server in seen.append(try await findingStates(server, token: await credentials.agent)) }
    ),
  ])
  #expect(seen == [["1:untracked:open"], ["1:untracked:open"]])
}

/// A deploy settles a regression with its subject's finding once: G's first report is 3.0's, 2.0's verdict opens G's
/// error_rate, and 3.0, deployed after it, sees G as new at each hourly look; its first look logs `recurred` on the
/// error_rate finding, and its later looks, which see the same G again, log nothing.
@Test func aWatchingDeployLogsARecurrenceOnce() async throws {
  let credentials = Credentials()
  let installs = (0..<2).map { _ in UUID() }
  var recurrences: [Int] = []
  var states: [String] = []
  func countRecurrences(_ server: Server) async throws {
    states = try await findingStates(server, token: await credentials.agent)
    let notes = try await brief(server, token: await credentials.agent, "1")
    recurrences.append(notes.components(separatedBy: "recurred: ").count - 1)
  }
  try await timeline([
    (
      0,
      { server in
        let key = try await createProject(server, "shop")
        let ci = try await createToken(server, "release-step", scope: "ci")
        let agent = try await createToken(server, "daily-agent")
        await credentials.set(key: key, ci: ci, agent: agent)
        try await registerRelease(server, ci: ci, "1.0", [c1])
        try await launches(server, key: key, version: "1.0", count: 8)
      }
    ),
    (
      hourSeconds,
      { server in
        let key = await credentials.key
        try await registerRelease(server, ci: await credentials.ci, "2.0", [c2, c1])
        try await registerRelease(server, ci: await credentials.ci, "3.0", [c8, c2])
        // two installs of 3.0 bring G first, too few to deploy it
        for (index, install) in installs.enumerated() {
          try await sendRelease(
            server, key: key, version: "3.0", start: true, exits: [crashG(Int32(900 + index))],
            install: install)
        }
        try await launches(
          server, key: key, version: "2.0", count: 200,
          exits: crashes(120, method: "save", firstPid: 100))
      }
    ),
    (
      2 * hourSeconds,
      { server in
        // 2.0's first look decided: G's error_rate is finding 1; a third install deploys 3.0
        try await sendRelease(
          server, key: await credentials.key, version: "3.0", start: true, exits: [crashG(902)],
          install: UUID())
        try await waitForTheWorker(server)
      }
    ),
    (3 * hourSeconds, countRecurrences),
    (4 * hourSeconds, countRecurrences),
    (5 * hourSeconds, countRecurrences),
  ])
  #expect(states == ["1:errorRate:open"])
  #expect(recurrences == [1, 1, 1])
}
