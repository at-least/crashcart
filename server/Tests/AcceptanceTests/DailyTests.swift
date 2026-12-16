import CrashcartHarness
import CrashcartWire
import Foundation
import Testing

let daySeconds: Int64 = 86_400

/// The findings the work list holds, its setup items left out.
func listedFindings(_ server: Server, token: String) async throws -> [WorkAnswer.Row] {
  try await work(server, token: token).filter { $0.kind == "finding" }
}

/// Waits until the start's passes ran.
func waitForTheStartPasses(_ server: Server) async throws {
  try await waitForJournal(server, #""msg":"serve: caught up""#)
}

/// `count` crashes of the group crashing in `method`, each in a launch of its own of `version`, from four installs.
func crashes(_ count: Int, method: String = "save", firstPid: Int32 = 1) -> [API.AndroidExit] {
  (0..<count).map { javaCrash(pid: firstPid + Int32($0), message: "x", method: method) }
}

/// In `folder`: shop deploys 1.0 now with one crash of each of `methods`' groups, a baseline that names none, and a
/// day later each group crashes `count` more times in 1.0; answers the agent's token.
func groupsThatLast(_ folder: URL, methods: [String], count: Int) async throws -> String {
  let agent = try await withServer(in: folder) { server in
    let key = try await createProject(server, "shop")
    let agent = try await createToken(server, "daily-agent")
    try await launches(
      server, key: key, version: "1.0", count: 4,
      exits: methods.enumerated().map { crashes(1, method: $1, firstPid: Int32(100 * $0))[0] })
    return agent
  }
  try await withServer(in: folder, clockOffsetSeconds: daySeconds) { server in
    let key = try #require(try await keyOf(server))
    try await launches(
      server, key: key, version: "1.0", count: methods.count * count,
      exits: methods.enumerated().flatMap {
        crashes(count, method: $1, firstPid: Int32(100 * $0 + 1))
      })
  }
  return agent
}

@Test func aGroupHittingUsersForAWeekIsOngoing() async throws {
  try await withFolder { folder in
    let agent = try await groupsThatLast(folder, methods: ["save"], count: 10)
    try await withServer(in: folder, clockOffsetSeconds: 6 * daySeconds) { server in
      try await waitForTheStartPasses(server)
      // ten reports from four installs, but the group is not a week old
      #expect(try await listedFindings(server, token: agent).isEmpty)
    }
    try await withServer(in: folder, clockOffsetSeconds: 7 * daySeconds + 2 * hourSeconds) {
      server in
      try await waitForTheStartPasses(server)
      let rows = try await listedFindings(server, token: agent)
      #expect(rows.map(\.id) == ["1"])
      #expect(rows.map(\.rule) == ["ongoing"])
      #expect(rows.map(\.group) == [1])
      let ongoing = try server.journal().filter { $0.contains(#""msg":"ongoing""#) }
      #expect(!ongoing.isEmpty)
    }
  }
}

@Test func ongoingKeepsThreeOpenPerProject() async throws {
  try await withFolder { folder in
    let agent = try await groupsThatLast(folder, methods: ["a", "b", "c", "d"], count: 10)
    try await withServer(in: folder, clockOffsetSeconds: 7 * daySeconds + 2 * hourSeconds) {
      server in
      try await waitForTheStartPasses(server)
      let rows = try await listedFindings(server, token: agent)
      #expect(rows.map(\.id) == ["1", "2", "3"])
      #expect(rows.map(\.group) == [1, 2, 3])
      let dismissed = try await verb(
        server, token: agent, ["dismiss", "--id", "2", "--reason", "a tester's device"])
      #expect(dismissed.end == .exited(0))
    }
    try await withServer(in: folder, clockOffsetSeconds: 7 * daySeconds + 3 * hourSeconds) {
      server in
      try await waitForTheStartPasses(server)
      let rows = try await listedFindings(server, token: agent)
      #expect(rows.map(\.id) == ["1", "3", "4"])
      #expect(rows.map(\.group) == [1, 3, 4])
    }
  }
}

/// In `folder`: shop deploys 1.0 now and 2.0 an hour later bringing a new crash, whose new_error is finding 1 at two
/// hours; answers the agent's token.
func findingOne(_ folder: URL) async throws -> String {
  let (key, agent) = try await withServer(in: folder) { server in
    let key = try await createProject(server, "shop")
    let agent = try await createToken(server, "daily-agent")
    try await launches(server, key: key, version: "1.0", count: 4)
    return (key, agent)
  }
  try await withServer(in: folder, clockOffsetSeconds: hourSeconds) { server in
    try await launches(server, key: key, version: "2.0", count: 4, exits: [crashG(1)])
  }
  try await withServer(in: folder, clockOffsetSeconds: 2 * hourSeconds) { server in
    try await waitForTheStartPasses(server)
    let rows = try await listedFindings(server, token: agent)
    guard rows.map(\.id) == ["1"] else {
      throw HarnessError(description: "finding 1 is not the only work: \(rows.map(\.id))")
    }
  }
  return agent
}

@Test func aFindingNoAgentTookForADayAsksForAPerson() async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withServer(in: folder, clockOffsetSeconds: 26 * hourSeconds) { server in
      try await waitForTheStartPasses(server)
      #expect(try await attention(server, token: agent).needs.isEmpty)
    }
    try await withServer(in: folder, clockOffsetSeconds: 27 * hourSeconds) { server in
      let asked = try await attention(server, token: agent)
      #expect(asked.needs.map(\.finding.id) == ["1"])
      #expect(asked.reasons == ["waiting"])
    }
  }
}

@Test func aFixNeverDeployedAsksForAPerson() async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withServer(in: folder, clockOffsetSeconds: 2 * hourSeconds) { server in
      let fixed = try await verb(
        server, token: agent,
        ["fix", "--id", "1", "--commit", "c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9"])
      #expect(fixed.end == .exited(0))
    }
    try await withServer(in: folder, clockOffsetSeconds: 6 * daySeconds + 2 * hourSeconds) {
      server in
      let asked = try await attention(server, token: agent)
      #expect(asked.needs.isEmpty)
    }
    try await withServer(in: folder, clockOffsetSeconds: 7 * daySeconds + 3 * hourSeconds) {
      server in
      let asked = try await attention(server, token: agent)
      #expect(asked.reasons == ["staleFix"])
      #expect(asked.needs.first?.state.commit == "c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9")
    }
  }
}

@Test func anEscalationAsksForAPersonAndLeavesTheWorkList() async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withServer(in: folder, clockOffsetSeconds: 3 * hourSeconds) { server in
      try await waitForTheStartPasses(server)
      let escalated = try await verb(
        server, token: agent, ["escalate", "--id", "1", "--reason", "whose crash is this?"])
      #expect(escalated.end == .exited(0))
      #expect(try await listedFindings(server, token: agent).isEmpty)
      let asked = try await attention(server, token: agent)
      #expect(asked.reasons == ["escalated"])
      #expect(asked.needs.first?.reasons.first?.words == "whose crash is this?")
      // a dismissal ends it
      try await must(
        server, token: agent, ["dismiss", "--id", "1", "--reason", "a tester's device"])
      #expect(try await attention(server, token: agent).needs.isEmpty)
    }
  }
}

@Test func theSweepDeletesAReportPastRetention() async throws {
  try await withFolder { folder in
    func sendCrashWithLines(_ server: Server, key: String, pid: Int32) async throws {
      let batch = try makeBatch(
        logs: [log(nowMilliseconds, .error, "checkout failed")],
        exits: [javaCrash(pid: pid, message: "x")])
      #expect(try await sendBatch(server, key: key, batch).status == 200)
      try await waitForTheWorker(server)
    }
    let (key, agent) = try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      try await sendCrashWithLines(server, key: key, pid: 1)
      return (key, try await createToken(server, "daily-agent"))
    }
    let first = try await withServer(in: folder, clockOffsetSeconds: daySeconds) { server in
      try await sendCrashWithLines(server, key: key, pid: 2)
      return try blobFiles(server)
    }
    #expect(first.count == 4)
    try await withServer(in: folder, clockOffsetSeconds: 31 * daySeconds) { server in
      try await waitForTheStartPasses(server)
      let gone = try await server.run(
        ["event", "--id", "1"], environment: ["CRASHCART_TOKEN=\(agent)"])
      #expect(try errors(Data(gone.stdout.utf8)).map(\.code) == ["NOT_FOUND"])
      #expect(try await event(server, token: agent, 2).symbolication == "done")
      // the first day's report body and lines file went with their day's directories
      let left = try blobFiles(server)
      #expect(left.count == 2)
      #expect(Set(left).isSubset(of: Set(first)))
      let sweeps = try server.journal().filter { $0.contains(#""msg":"sweep""#) }
      let sweep = try #require(sweeps.first)
      for deleted in [#""reports":1"#, #""lines":1"#, #""batches":1"#, #""days":2"#] {
        #expect(sweep.contains(deleted), "\(sweep)")
      }
    }
  }
}

@Test func theSweepKeepsWhatAVerificationReads() async throws {
  try await withFolder { folder in
    let key = try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      try await launches(server, key: key, version: "1.0", count: 100)
      return key
    }
    try await withServer(in: folder, clockOffsetSeconds: daySeconds) { server in
      try await launches(server, key: key, version: "2.0", count: 4)
    }
    // 2.0 waited out its deadline while serve was stopped: the start's sweep runs before its look, which reads the
    // window before its deploy, 33 days back
    try await withServer(in: folder, clockOffsetSeconds: 33 * daySeconds) { server in
      try await waitForTheStartPasses(server)
      let verdicts = try server.journal().filter { $0.contains(#""msg":"verdict""#) }
      #expect(verdicts.count == 1)
      #expect(verdicts.first?.contains(#""before_sessions":100"#) == true, "\(verdicts)")
      #expect(verdicts.first?.contains(#""reason":"deadline""#) == true, "\(verdicts)")
    }
  }
}

@Test func aDeployIsLookedAtWhileServeRuns() async throws {
  try await withFolder { folder in
    try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      try await launches(server, key: key, version: "1.0", count: 3)
    }
    // the deploy's first look is an hour after it, which comes while serve runs
    try await withServer(in: folder, clockOffsetSeconds: hourSeconds - 1) { server in
      try await waitForTheStartPasses(server)
      let verdicts = try server.journal().filter { $0.contains(#""msg":"verdict""#) }
      #expect(verdicts.isEmpty, "\(verdicts)")
      try server.clock.advance(seconds: 1)
      try await waitForJournal(server, #""msg":"verdict""#)
    }
  }
}

@Test func aFailedReadIsReadAgainAMinuteLaterWhileServeRuns() async throws {
  try await withFolder { folder in
    let file = folder.appending(path: "blobs/symbols/1/elf/\(libcrasher)")
    let agent = try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      let ci = try await createToken(server, "release-step", scope: "ci")
      #expect(
        try await uploadSymbolFile(
          server, ci: ci, project: "shop", fixture("symbolicate/libcrasher.so")
        ).status == 200)
      try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
      #expect(
        try await sendBatch(server, key: key, makeBatch(exits: [try nativeCrash(pid: 7)])).status
          == 200)
      try await waitForJournal(server, #""msg":"worker: failed""#)
      return try await createToken(server, "daily-agent")
    }
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    // the read is due again a minute after it failed, which comes while serve runs
    try await withServer(in: folder, clockOffsetSeconds: 59) { server in
      try await waitForTheStartPasses(server)
      #expect(try await event(server, token: agent, 1).symbolication == "failed")
      try server.clock.advance(seconds: 1)
      try await waitForJournal(server, #""msg":"worker: symbolicated""#)
      #expect(try await event(server, token: agent, 1).symbolication == "done")
    }
  }
}

/// Waits until serve fed the watchdog `count` times, at most 20 s.
private func waitForWatchdog(_ notify: FakeNotifySocket, _ count: Int) async throws {
  for _ in 0..<400 {
    if notify.taken.count(where: { $0 == "WATCHDOG=1" }) >= count {
      return
    }
    try await Task.sleep(for: .milliseconds(50))
  }
  throw HarnessError(description: "serve told systemd \(notify.taken), not \(count) WATCHDOG=1")
}

@Test func serveTellsSystemdItIsReadyAndFeedsTheWatchdog() async throws {
  try await withFolder { folder in
    try await withFakeNotifySocket(in: folder) { notify in
      try await withServer(in: folder, environment: ["NOTIFY_SOCKET=\(notify.path)"]) { server in
        try await waitForTheStartPasses(server)
        try await waitForWatchdog(notify, 2)
        #expect(notify.taken.contains("READY=1"))
      }
    }
  }
}

/// The reasons a person is asked, of every finding, as the attention tool answers them.
func askedReasons(_ server: Server, _ credentials: Credentials) async throws -> [String] {
  try await attention(server, token: await credentials.agent).reasons
}

@Test func aFixADeployBroughtButCouldNotSettleAsksForAPerson() async throws {
  let credentials = Credentials()
  var asked: [[String]] = []
  try await timeline(
    findingOneOfTwo(credentials) { server in
      try await must(server, token: await credentials.agent, ["fix", "--id", "1", "--commit", c9])
      try await registerRelease(server, ci: await credentials.ci, "3.0", [c9, c2])
      // fewer than MinSessions: 3.0 holds c9 and decides at its deadline without settling it
      try await launches(server, key: await credentials.key, version: "3.0", count: 60)
    } + [
      (
        8 * daySeconds,
        { server in
          // 3.0 still watches, and may yet settle the fix
          asked.append(try await askedReasons(server, credentials))
        }
      ),
      (16 * daySeconds, { server in asked.append(try await askedReasons(server, credentials)) }),
    ])
  #expect(asked == [[], ["staleFix"]], "\(asked)")
}

@Test func aFixRegisteredAfterItsDeploysVerdictAsksForAPerson() async throws {
  let credentials = Credentials()
  var asked: [String] = []
  try await timeline(
    findingOneOfTwo(credentials) { server in
      try await must(server, token: await credentials.agent, ["fix", "--id", "1", "--commit", c9])
      // 3.0 decides before any registration names its commits, so it judges no fix
      try await launches(server, key: await credentials.key, version: "3.0", count: 110)
    } + [
      (
        3 * hourSeconds,
        { server in
          try await registerRelease(server, ci: await credentials.ci, "3.0", [c9, c2])
        }
      ),
      (9 * daySeconds, { server in asked = try await askedReasons(server, credentials) }),
    ])
  #expect(asked == ["staleFix"], "\(asked)")
}

@Test func aStaleFixSaysWhichDeploysHeldItAndWhyNoneSettledIt() async throws {
  let credentials = Credentials()
  try await withFolder { folder in
    let steps =
      findingOneOfTwo(credentials) { server in
        try await must(
          server, token: await credentials.agent, ["fix", "--id", "1", "--commit", c9])
        // 3.0 and 4.0 hold c9 and have the sessions, but a library whose file was never uploaded crashes in each
        try await registerRelease(server, ci: await credentials.ci, "3.0", [c9, c2])
        try await launches(
          server, key: await credentials.key, version: "3.0", count: 110,
          exits: [try nativeCrash(pid: 7)])
      } + [
        (
          3 * hourSeconds,
          { server in
            try await registerRelease(server, ci: await credentials.ci, "4.0", [ca, c9])
            try await launches(
              server, key: await credentials.key, version: "4.0", count: 110,
              exits: [try nativeCrash(pid: 8)])
          }
        ),
        (4 * hourSeconds, { _ in }),
      ]
    for (offset, step) in steps {
      try await withServer(in: folder, clockOffsetSeconds: offset) { server in
        try await waitForTheStartPasses(server)
        try await step(server)
      }
    }
    try await withServer(in: folder, clockOffsetSeconds: 2 * hourSeconds + 8 * daySeconds) {
      server in
      try await waitForTheStartPasses(server)
      let asked = try await attention(server, token: await credentials.agent)
      let needs = try #require(asked.needs.first?.reasons.first?.unsettled)
      let brief = try await brief(server, token: await credentials.agent, "1")
      let held =
        "Deploys 3 and 4 held the commit, but their windows held unsymbolicated errors, any of which may be "
        + "the error it fixed: crashcart brief --id setup-shop names the missing symbol files."
      for (surface, text) in [("the attention tool", needs), ("the brief", brief)] {
        #expect(text.contains(held), "\(surface): \(text)")
        #expect(!text.contains("Was it merged and released?"), "\(surface): \(text)")
      }
    }
  }
}

/// `count` crashes of the group crashing in `method`, a launch each of `version`, from `installs` in turn.
func crashes(
  _ server: Server, key: String, version: String = "1.0", method: String, count: Int,
  installs: [UUID], firstPid: Int32
) async throws {
  for index in 0..<count {
    try await sendRelease(
      server, key: key, version: version, start: true,
      exits: [javaCrash(pid: firstPid + Int32(index), message: "x", method: method)],
      install: installs[index % installs.count])
  }
  try await waitForTheWorker(server)
}

/// Ongoing needs at least 3 installs and 10 reports over the week: a group of exactly both is found, one an install or
/// a report short is not.
@Test func anOngoingGroupHasThreeInstallsAndTenReportsAtLeast() async throws {
  try await withFolder { folder in
    let installs = (0..<3).map { _ in UUID() }
    // three groups, each first seen today: enough, one install short, one report short
    let groups: [(method: String, installs: [UUID], reports: Int)] = [
      ("enough", installs, 10), ("twoInstalls", Array(installs.prefix(2)), 10),
      ("nineReports", installs, 9),
    ]
    let agent = try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      // 1.0's deploy, a baseline decided at its first look, so no watched release holds the groups
      try await launches(server, key: key, version: "1.0", count: 4)
      for (index, group) in groups.enumerated() {
        try await crashes(
          server, key: key, method: group.method, count: 1, installs: group.installs,
          firstPid: Int32(1_000 * index))
      }
      return try await createToken(server, "daily-agent")
    }
    try await withServer(in: folder, clockOffsetSeconds: daySeconds) { server in
      try await waitForTheStartPasses(server)
      let key = try #require(try await keyOf(server))
      for (index, group) in groups.enumerated() {
        try await crashes(
          server, key: key, method: group.method, count: group.reports, installs: group.installs,
          firstPid: Int32(1_000 * index + 1))
      }
    }
    try await withServer(in: folder, clockOffsetSeconds: 7 * daySeconds + 2 * hourSeconds) {
      server in
      try await waitForTheStartPasses(server)
      let rows = try await listedFindings(server, token: agent)
      #expect(rows.map(\.rule) == ["ongoing"])
      #expect(rows.map(\.group) == [1])
    }
  }
}

/// A group with an event in a release whose deploy still watches waits for that verdict, which judges it.
@Test func anOngoingGroupWaitsWhileAWatchedReleaseHasIt() async throws {
  try await withFolder { folder in
    let agent = try await groupsThatLast(folder, methods: ["save"], count: 10)
    // a day before the group is a week old, 2.0 deploys with one crash of it, and watches past that week
    try await withServer(in: folder, clockOffsetSeconds: 6 * daySeconds) { server in
      let key = try #require(try await keyOf(server))
      try await launches(
        server, key: key, version: "2.0", count: 4, exits: crashes(1, method: "save", firstPid: 500)
      )
    }
    try await withServer(in: folder, clockOffsetSeconds: 7 * daySeconds + 2 * hourSeconds) {
      server in
      try await waitForTheStartPasses(server)
      #expect(try await listedFindings(server, token: agent).isEmpty)
    }
  }
}
