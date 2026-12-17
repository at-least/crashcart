import Foundation
import Testing
import VigilHarness
import VigilWire

/// The findings tool's answer, as an agent reads it.
struct WorkAnswer: Decodable {
  struct Row: Decodable {
    struct State: Decodable {
      var name: String
      /// A dismissal's words.
      var reason: String?

      enum CodingKeys: String, CodingKey {
        case name
        case reason = "untrusted_reason"
      }
    }
    struct Gap: Decodable {
      var gap: String
      var debugID: String?
      var binary: String?
      var step: String

      enum CodingKeys: String, CodingKey {
        case gap, step
        case debugID = "debug_id"
        case binary = "untrusted_binary"
      }
    }
    var id: String
    var kind: String
    var rule: String?
    var group: Int64?
    var state: State?
    var gaps: [Gap]?
  }
  /// How many status lines stand: never the lines themselves.
  var status: String
  var rows: [Row]
}

func work(_ server: Server, token: String, all: Bool = false) async throws -> [WorkAnswer.Row] {
  let run = try await server.run(
    ["findings"] + (all ? ["--all"] : []), environment: ["VIGIL_TOKEN=\(token)"])
  guard run.end == .exited(0) else {
    throw HarnessError(description: "findings: \(run.end) \(run.stdout) \(run.stderr)")
  }
  return try JSONDecoder().decode(WorkAnswer.self, from: Data(run.stdout.utf8)).rows
}

/// A finding's state, through the work list.
func state(_ server: Server, token: String, _ id: String) async throws -> String? {
  try await work(server, token: token, all: true).first { $0.id == id }?.state?.name
}

/// Runs a verb, answering how it ended and its output.
func verb(_ server: Server, token: String, _ arguments: [String]) async throws -> Run {
  try await server.run(arguments, environment: ["VIGIL_TOKEN=\(token)"])
}

/// Each step on one database, the n-th with the clock n hours past the test's start.
func hourly(_ steps: [(Server) async throws -> Void]) async throws {
  try await withFolder { folder in
    for (hour, step) in steps.enumerated() {
      try await withServer(in: folder, clockOffsetSeconds: Int64(hour) * hourSeconds) { server in
        try await waitForJournal(server, #""msg":"serve: caught up""#)
        try await step(server)
      }
    }
  }
}

/// The tokens and the key a timeline's steps share.
actor Credentials {
  var key = ""
  var ci = ""
  var agent = ""

  func set(key: String, ci: String, agent: String) {
    self.key = key
    self.ci = ci
    self.agent = agent
  }
}

/// Registers the release `version` (build the same) of the service, the fixtures' batches' `android` unless named.
func registerRelease(
  _ server: Server, ci: String, _ version: String, _ commits: [String], service: String = "android"
) async throws {
  let response = try await server.send(
    .post, "/api/v1/releases?project=shop&service=\(service)&version=\(version)&build=\(version)",
    headers: [(name: "Authorization", value: "Bearer \(ci)")],
    body: Data(commits.joined(separator: "\n").utf8))
  guard response.status == 200 else {
    throw HarnessError(description: "register \(version): \(response.status)")
  }
}

/// A crash of the group G, whose first release is 2.0.
func crashG(_ pid: Int32) -> API.AndroidExit {
  javaCrash(pid: pid, message: "x", method: "save")
}

/// 1.0, then 2.0 with G (a new_error finding, 1), fixed by c9; 3.0 without c9, which passes, then 4.0 bringing c9 with
/// `fourth`; answers the finding's state after 3.0's verdict and after 4.0's.
func fixTimeline(
  fourth: [API.AndroidExit], then more: [(Server, Credentials) async throws -> Void] = []
)
  async throws -> [String?]
{
  let credentials = Credentials()
  var states: [String?] = []
  let steps: [(Server) async throws -> Void] = [
    { server in
      let key = try await createProject(server, "shop")
      let ci = try await createToken(server, "release-step", scope: "ci")
      let agent = try await createToken(server, "daily-agent")
      await credentials.set(key: key, ci: ci, agent: agent)
      try await registerRelease(server, ci: ci, "1.0", ["c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1"])
      try await launches(server, key: key, version: "1.0", count: 4)
    },
    { server in
      let (key, ci) = (await credentials.key, await credentials.ci)
      try await registerRelease(
        server, ci: ci, "2.0",
        ["c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2", "c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1"])
      try await launches(server, key: key, version: "2.0", count: 4, exits: [crashG(1)])
    },
    { server in
      let (key, ci, agent) = (await credentials.key, await credentials.ci, await credentials.agent)
      let fixed = try await verb(
        server, token: agent,
        ["fix", "--id", "1", "--commit", "c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9"])
      guard fixed.end == .exited(0) else {
        throw HarnessError(description: "fix 1: \(fixed.end) \(fixed.stdout)")
      }
      try await registerRelease(
        server, ci: ci, "3.0",
        ["c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8", "c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2"])
      try await launches(server, key: key, version: "3.0", count: 100)
    },
    { server in
      let (key, ci, agent) = (await credentials.key, await credentials.ci, await credentials.agent)
      states.append(try await state(server, token: agent, "1"))
      try await registerRelease(
        server, ci: ci, "4.0",
        ["c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9", "c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8c8"])
      // 3.0's 100 sessions without a crash ask 250 of 4.0 to decide
      try await launches(server, key: key, version: "4.0", count: 250, exits: fourth)
    },
    { server in
      states.append(try await state(server, token: await credentials.agent, "1"))
    },
  ]
  try await hourly(steps + more.map { step in { server in try await step(server, credentials) } })
  return states
}

/// Three installs, all of them testers', are the release's whole use: they make it a deploy, and the crash one of them
/// sends, which MetricKit marks as TestFlight's, opens a finding as any production launch's does.
@Test func aCrashFromATestFlightTesterOpensAFinding() async throws {
  let credentials = Credentials()
  let fromAppStore = #""isTestFlightApp" : false"#
  let crash = try platformCrash(1, version: "2.0").replacing(
    fromAppStore, with: #""isTestFlightApp" : true"#)
  #expect(crash.contains(#""isTestFlightApp" : true"#))
  #expect(!crash.contains(fromAppStore))
  try await hourly([
    { server in
      let key = try await createProject(server, "shop")
      let agent = try await createToken(server, "daily-agent")
      await credentials.set(key: key, ci: "", agent: agent)
      try await launches(server, key: key, version: "1.0", count: 4)
    },
    { server in
      try await launches(
        server, key: await credentials.key, version: "2.0", count: 3, diagnostics: [crash])
    },
    { server in
      let agent = await credentials.agent
      let findings = try await work(server, token: agent).filter { $0.kind != "setup" }
      #expect(findings.map(\.rule) == ["newError"])
      #expect(findings.map(\.group) == [1])
      let deployed = try await deploys(server, token: agent).first { $0.version == "2.0" }
      #expect(deployed?.findings == [1])
      let kept = try await ask(
        server, token: agent, ["events", "--project", "shop", "--group", "1", "--from_ms", "0"]
      ).rows.map(\.bodyKept)
      #expect(kept == [true])
    },
  ])
}

@Test func aFixIsVerifiedOnlyByADeployThatHoldsIt() async throws {
  let states = try await fixTimeline(fourth: [])
  #expect(states == ["fixed", "verified"])
}

/// A service's first deploy is a baseline and opens nothing, but a fix its release holds is judged at its verdict as at
/// any deploy's: judging a fix reads only the window after the deploy, which a baseline has (SPEC 6.4).
@Test func aBaselineThatHoldsAFixJudgesIt() async throws {
  let credentials = Credentials()
  var seen: [String?] = []
  try await hourly([
    { server in
      let key = try await createProject(server, "shop")
      let ci = try await createToken(server, "release-step", scope: "ci")
      let agent = try await createToken(server, "daily-agent")
      await credentials.set(key: key, ci: ci, agent: agent)
      // two installs, no deploy: G's production crash is found by the daily pass
      try await launches(server, key: key, version: "0.9", count: 2, exits: [crashG(1)])
    },
    { server in
      let (key, ci, agent) = (await credentials.key, await credentials.ci, await credentials.agent)
      seen.append(try await state(server, token: agent, "1"))
      let fixed = try await verb(server, token: agent, ["fix", "--id", "1", "--commit", c1])
      #expect(fixed.end == .exited(0), "\(fixed.stdout)")
      try await registerRelease(server, ci: ci, "1.0", [c1])
      try await launches(server, key: key, version: "1.0", count: 150)
    },
    { _ in },
    { server in
      seen.append(try await state(server, token: await credentials.agent, "1"))
      let baseline = try await deploys(server, token: await credentials.agent).first {
        $0.version == "1.0"
      }
      #expect(baseline?.findings == [])
    },
  ])
  #expect(seen == ["open", "verified"])
}

@Test func aRecurrenceInTheFixsWindowReopensIt() async throws {
  let states = try await fixTimeline(fourth: [crashG(1)])
  #expect(states == ["fixed", "open"])
}

@Test func aVerifiedErrorThatComesBackIsErrorReturned() async throws {
  let returned = WorkRows()
  let fifth = DeployRows()
  _ = try await fixTimeline(
    fourth: [],
    then: [
      { server, credentials in
        try await registerRelease(
          server, ci: await credentials.ci, "5.0",
          ["cacacacacacacacacacacacacacacacacacacaca", "c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9"])
        try await launches(
          server, key: await credentials.key, version: "5.0", count: 4, exits: [crashG(1)])
      },
      { server, credentials in
        await returned.set(try await work(server, token: await credentials.agent))
        await fifth.set(
          try await deploys(server, token: await credentials.agent).first { $0.version == "5.0" })
      },
    ])
  let rows = await returned.rows
  #expect(rows.map(\.id) == ["2"])
  #expect(rows.first?.rule == "errorReturned")
  #expect(rows.first?.group == 1)
  // opened by the deploy it came back in
  let findings = await fifth.row?.findings
  #expect(findings == [2])
}

actor WorkRows {
  var rows: [WorkAnswer.Row] = []

  func set(_ rows: [WorkAnswer.Row]) {
    self.rows = rows
  }
}

@Test func theWorkListIsWhatAnAgentCanStart() async throws {
  let credentials = Credentials()
  try await hourly([
    { server in
      let key = try await createProject(server, "shop")
      let agent = try await createToken(server, "daily-agent")
      await credentials.set(key: key, ci: "", agent: agent)
      try await launches(server, key: key, version: "1.0", count: 4)
    },
    { server in
      try await launches(
        server, key: await credentials.key, version: "2.0", count: 4,
        exits: [crashG(1), javaCrash(pid: 2, message: "y", method: "pay")])
    },
    { server in
      let agent = await credentials.agent
      let listed = try await work(server, token: agent)
      #expect(listed.map(\.id) == ["1", "2", "setup-shop"])
      #expect(listed.compactMap(\.rule) == ["newError", "newError"])
      #expect(listed.last?.gaps?.map(\.gap) == ["notRegistered", "notRegistered"])
      #expect(
        try await verb(server, token: agent, ["dismiss", "--id", "2", "--reason", "a tester"])
          .end
          == .exited(0))
      #expect(
        try await verb(
          server, token: agent,
          ["fix", "--id", "1", "--commit", "c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9"]
        ).end == .exited(0))
      #expect(try await work(server, token: agent).map(\.id) == ["setup-shop"])
      let all = try await work(server, token: agent, all: true)
      #expect(all.map(\.id) == ["1", "2", "setup-shop"])
      #expect(all.map(\.state?.name) == ["fixed", "dismissed", nil])
    },
  ])
}

/// 1.0 with the untracked cap filled, then 2.0 rising (finding 4, errorRate of G, dismissed at 10 in 100 sessions),
/// 3.0 quiet, 4.0 rising over 3.0 but not over the dismissed rate, 5.0 rising over both, then `more`; answers finding
/// 4's state before each release after 1.0 and after the last step, and 4.0's deploy.
func dismissedRate(more: [(Server, Credentials) async throws -> Void] = []) async throws -> (
  [String?], DeploysAnswer.Row?
) {
  let credentials = Credentials()
  var seen: [String?] = []
  var fourth: DeploysAnswer.Row?
  try await hourly(
    [
      { server in
        let key = try await createProject(server, "shop")
        let agent = try await createToken(server, "daily-agent")
        await credentials.set(key: key, ci: "", agent: agent)
        try await rateRelease(server, credentials, "1.0", 1, kills: 3)
        try await fillTheUntrackedCap(server, credentials)
      },
      { server in try await rateRelease(server, credentials, "2.0", 10, seen: &seen) },
      { server in
        let dismissed = try await verb(
          server, token: await credentials.agent,
          ["dismiss", "--id", "4", "--reason", "a retry storm we accept"])
        guard dismissed.end == .exited(0) else {
          throw HarnessError(description: "dismiss 4: \(dismissed.end) \(dismissed.stdout)")
        }
        try await rateRelease(server, credentials, "3.0", 0, kills: 4)
      },
      { server in try await rateRelease(server, credentials, "4.0", 6, seen: &seen) },
      { server in try await rateRelease(server, credentials, "5.0", 40, seen: &seen) },
      { server in
        let agent = await credentials.agent
        seen.append(try await state(server, token: agent, "4"))
        fourth = try await deploys(server, token: agent).first { $0.version == "4.0" }
      },
    ] + more.map { step in { server in try await step(server, credentials) } } + [
      { server in seen.append(try await state(server, token: await credentials.agent, "4")) }
    ])
  return (seen, fourth)
}

/// Three crashes of each of three groups but G in 1.0, more than G's: the daily pass opens their untracked findings,
/// 1 to 3, and the cap of three open holds G back, so the rise of G's rate opens a finding of its own, error_rate's.
func fillTheUntrackedCap(_ server: Server, _ credentials: Credentials) async throws {
  let others = ["load", "pay", "sync"].enumerated().flatMap { index, method in
    (0..<3).map { javaCrash(pid: Int32(1_000 * (index + 1) + $0), message: "x", method: method) }
  }
  try await launches(
    server, key: await credentials.key, version: "1.0", count: others.count, exits: others)
}

/// A release's 100 launches, `g` of them crashing in G and `kills` killed while seen.
func rateRelease(
  _ server: Server, _ credentials: Credentials, _ version: String, _ g: Int, kills: Int = 0
) async throws {
  let items = (0..<g).map { crashG(Int32($0 + 1)) } + (0..<kills).map { kill(pid: Int32(100 + $0)) }
  try await launches(
    server, key: await credentials.key, version: version, count: 100, exits: items)
}

/// The same, after noting finding 4's state in `seen`.
func rateRelease(
  _ server: Server, _ credentials: Credentials, _ version: String, _ g: Int,
  seen: inout [String?]
) async throws {
  seen.append(try await state(server, token: await credentials.agent, "4"))
  try await rateRelease(server, credentials, version, g)
}

/// G crashes once in 1.0, the baseline, and the daily pass opens its untracked finding, 1, which an agent dismisses as
/// rare; 2.0 is quiet, and 3.0 crashes in G thirty times in 100 sessions: the rise reopens 1.
@Test func aDismissedUntrackedGroupReopensWhenItsRateRises() async throws {
  let credentials = Credentials()
  var seen: [String?] = []
  try await hourly([
    { server in
      let key = try await createProject(server, "shop")
      let agent = try await createToken(server, "daily-agent")
      await credentials.set(key: key, ci: "", agent: agent)
      try await rateRelease(server, credentials, "1.0", 1, kills: 3)
    },
    { server in
      let agent = await credentials.agent
      seen.append(try await state(server, token: agent, "1"))
      let dismissed = try await verb(
        server, token: agent, ["dismiss", "--id", "1", "--reason", "one crash, a rare device"])
      #expect(dismissed.end == .exited(0), "\(dismissed.stdout)")
      try await rateRelease(server, credentials, "2.0", 0, kills: 4)
    },
    { server in
      seen.append(try await state(server, token: await credentials.agent, "1"))
      try await rateRelease(server, credentials, "3.0", 30)
    },
    { server in seen.append(try await state(server, token: await credentials.agent, "1")) },
  ])
  #expect(seen == ["open", "dismissed", "open"])
}

@Test func aDismissedRateReopensOnlyAboveItsRate() async throws {
  let (seen, fourth) = try await dismissedRate()
  // 4 dismissed at 2.0's rate; 4.0 rose over 3.0 but not over that rate; 5.0 rose over both
  #expect(seen == [nil, "dismissed", "dismissed", "open", "open"])
  #expect(fourth?.verification.regressions?.contains(.init(rule: "errorRate", group: 1)) == true)
}

@Test func aRateDismissedAgainHoldsAtTheRateItReopenedAt() async throws {
  let seventh = DeployRows()
  let (seen, _) = try await dismissedRate(more: [
    { server, credentials in
      let dismissed = try await verb(
        server, token: await credentials.agent,
        ["dismiss", "--id", "4", "--reason", "the storm is worse, and still accepted"])
      #expect(dismissed.end == .exited(0), "\(dismissed.stdout)")
      // four seen kills make 100 sessions enough to decide 7.0
      try await rateRelease(server, credentials, "6.0", 0, kills: 4)
    },
    // 30 in 100 rises over 6.0's none and over 2.0's dismissed 10, not over the 40 it reopened at
    { server, credentials in try await rateRelease(server, credentials, "7.0", 30) },
    { server, credentials in
      await seventh.set(
        try await deploys(server, token: await credentials.agent).first { $0.version == "7.0" })
    },
  ])
  #expect(seen.last == "dismissed")
  let regressions = await seventh.row?.verification.regressions
  #expect(
    regressions?.contains(.init(rule: "errorRate", group: 1)) == true,
    "\(String(describing: regressions))")
}

actor DeployRows {
  var row: DeploysAnswer.Row?
  var second: DeploysAnswer.Row?

  func set(_ row: DeploysAnswer.Row?) {
    self.row = row
  }

  func setSecond(_ row: DeploysAnswer.Row?) {
    second = row
  }
}

@Test func aFixOfADeployedCommitIsRefused() async throws {
  let credentials = Credentials()
  try await hourly([
    { server in
      let key = try await createProject(server, "shop")
      let ci = try await createToken(server, "release-step", scope: "ci")
      let agent = try await createToken(server, "daily-agent")
      await credentials.set(key: key, ci: ci, agent: agent)
      try await registerRelease(server, ci: ci, "1.0", ["c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1"])
      try await launches(server, key: key, version: "1.0", count: 4)
    },
    { server in
      try await registerRelease(
        server, ci: await credentials.ci, "2.0",
        ["c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2", "c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1"])
      try await launches(
        server, key: await credentials.key, version: "2.0", count: 4, exits: [crashG(1)])
    },
    { server in
      let agent = await credentials.agent
      for deployed in [
        "c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1", "c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2",
      ] {
        let refused = try await verb(
          server, token: agent, ["fix", "--id", "1", "--commit", deployed])
        #expect(refused.end == .exited(2), "\(deployed)")
        #expect(try errors(Data(refused.stdout.utf8)).map(\.code) == ["STATE_ERROR"])
      }
      #expect(try await state(server, token: agent, "1") == "open")
      let short = try await verb(server, token: agent, ["fix", "--id", "1", "--commit", "c9c9c9c"])
      #expect(try errors(Data(short.stdout.utf8)).map(\.code) == ["PARAMETER_ERROR.INVALID"])
      let fixed = try await verb(
        server, token: agent,
        ["fix", "--id", "1", "--commit", "c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9"])
      #expect(fixed.end == .exited(0))
      #expect(try await state(server, token: agent, "1") == "fixed")
    },
  ])
}

@Test func aMissingSymbolFileIsAGapFromTheFirstBatch() async throws {
  try await withServer { server in
    _ = try await createProject(server, "probe")
    let key = try await createProject(server, "shop")
    let probeKey = try #require(
      try await server.run(["key", "list", "probe"]).stdout.split(separator: " ").first.map(
        String.init))
    let ci = try await createToken(server, "release-step", scope: "ci")
    let agent = try await createToken(server, "daily-agent")
    let uuid = "3aa44474-dc71-3f3c-aded-94c8db9fbbbb"
    let ios = API.Platform.ios(
      executableUUID: try #require(UUID(uuidString: uuid)), appBinaries: ["MXProbe"])
    let other = API.Platform.ios(executableUUID: UUID(), appBinaries: ["MXProbe"])
    #expect(
      try await sendRecords(
        server, key: probeKey, makeBatch(environment: .debug, platform: other)
      )
      .status == 200)
    #expect(try await sendRecords(server, key: probeKey, makeBatch(platform: ios)).status == 200)
    // the worker adds a library a native crash's frames name in the app's own folder
    #expect(
      try await sendRecords(server, key: key, makeBatch(exits: [try nativeCrash(pid: 7)])).status
        == 200)
    try await waitForTheWorker(server)
    let gaps = try await work(server, token: agent).filter { $0.kind == "setup" }
    #expect(gaps.map(\.id) == ["setup-probe", "setup-shop"])
    let debugIDs = gaps.map { $0.gaps?.compactMap(\.debugID) }
    #expect(debugIDs == [[uuid], [libcrasher]])
    for (project, file) in [("probe", "ios/MXProbe.dwarf"), ("shop", "symbolicate/libcrasher.so")] {
      #expect(
        try await uploadSymbolFile(server, ci: ci, project: project, fixture(file)).status == 200)
    }
    #expect(try await work(server, token: agent).isEmpty)
  }
}

@Test func theSetupItemRefusesEveryVerb() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let agent = try await createToken(server, "daily-agent")
    #expect(
      try await sendRecords(server, key: key, makeBatch(exits: [try nativeCrash(pid: 7)])).status
        == 200)
    try await waitForTheWorker(server)
    #expect(try await work(server, token: agent).map(\.id) == ["setup-shop"])
    for arguments in [
      ["fix", "--commit", "c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9"], ["note", "--text", "x"],
      ["dismiss", "--reason", "x"],
      ["reopen", "--reason", "x"],
    ] {
      let refused = try await verb(server, token: agent, arguments + ["--id", "setup-shop"])
      #expect(refused.end == .exited(2), "\(arguments)")
      let error = try #require(try errors(Data(refused.stdout.utf8)).first)
      #expect(error.code == "STATE_ERROR")
      #expect(error.detail.contains("leaves the list when the missing symbol file is uploaded"))
      #expect(
        error.detail.contains("vigil-admin binary declare shop <binary> --reason"),
        "\(error.detail)")
    }
    #expect(try await work(server, token: agent).map(\.id) == ["setup-shop"])
    let unknown = try await verb(
      server, token: agent, ["note", "--id", "setup-nope", "--text", "x"])
    #expect(try errors(Data(unknown.stdout.utf8)).map(\.code) == ["NOT_FOUND"])
  }
}

/// A finding the daily pass opened, dismissed, then reopened by a later release's rate, has a brief: the reopening
/// deploy's look, which the finding now stands for.
@Test func anUntrackedFindingReopenedByARateHasABrief() async throws {
  let credentials = Credentials()
  var brief: Run?
  try await hourly([
    { server in
      let key = try await createProject(server, "shop")
      let agent = try await createToken(server, "daily-agent")
      await credentials.set(key: key, ci: "", agent: agent)
      try await rateRelease(server, credentials, "1.0", 1, kills: 3)
    },
    { server in
      let dismissed = try await verb(
        server, token: await credentials.agent, ["dismiss", "--id", "1", "--reason", "rare"])
      #expect(dismissed.end == .exited(0), "\(dismissed.stdout)")
      try await rateRelease(server, credentials, "2.0", 0, kills: 4)
    },
    { server in try await rateRelease(server, credentials, "3.0", 30) },
    { server in
      #expect(try await state(server, token: await credentials.agent, "1") == "open")
      brief = try await verb(server, token: await credentials.agent, ["brief", "--id", "1"])
    },
  ])
  #expect(brief?.end == .exited(0), "\(brief?.stdout ?? "") \(brief?.stderr ?? "")")
}

/// A regression finding reopened by a later deploy's rate is briefed with that deploy and its own look, never the
/// first deploy's look beside the later deploy.
@Test func aReopenedFindingsBriefPairsTheReopeningDeployWithItsLook() async throws {
  var brief = ""
  _ = try await dismissedRate(more: [
    { server, credentials in
      brief = try await verb(server, token: await credentials.agent, ["brief", "--id", "4"]).stdout
    }
  ])
  // "Deploy N at <at>, looked at <lookedAt>": a deploy's look is never before it
  let line = try #require(
    brief.split(separator: "\n").first { $0.hasPrefix("Deploy ") }, "\(brief)")
  let words = line.split(separator: " ")
  let at = words[3].trimmingCharacters(in: CharacterSet(charactersIn: ","))
  let looked = words[6].trimmingCharacters(in: CharacterSet(charactersIn: ":"))
  #expect(looked >= at, "\(line)")
}

/// A deploy that opened a finding still settled it after another deploy's rate reopened it: its later looks log no
/// recurrence of the finding it opened itself, and the deploys tool lists the finding under it, as the brief says.
@Test func aWatchingDeployLogsNoRecurrenceOfTheFindingItOpened() async throws {
  let credentials = Credentials()
  var brief = ""
  var opened: [String: [Int64]] = [:]
  try await hourly([
    { server in
      let key = try await createProject(server, "shop")
      let agent = try await createToken(server, "daily-agent")
      await credentials.set(key: key, ci: "", agent: agent)
      try await rateRelease(server, credentials, "1.0", 0, kills: 3)
    },
    { server in
      try await launches(
        server, key: await credentials.key, version: "2.0", count: 4, exits: [crashG(1)])
    },
    { server in
      let agent = await credentials.agent
      let dismissed = try await verb(
        server, token: agent, ["dismiss", "--id", "1", "--reason", "rare"])
      #expect(dismissed.end == .exited(0), "\(dismissed.stdout)")
      try await rateRelease(server, credentials, "1.0", 0)
    },
    { server in
      try await launches(
        server, key: await credentials.key, version: "3.0", count: 400,
        exits: (0..<60).map { crashG(Int32($0 + 1)) })
    },
    { _ in },
    { _ in },
    { server in
      brief = try await verb(server, token: await credentials.agent, ["brief", "--id", "1"]).stdout
      for row in try await deploys(server, token: await credentials.agent) {
        opened[row.version] = row.findings
      }
    },
  ])
  let notes = try #require(brief.split(separator: "## Notes").last.map(String.init), "\(brief)")
  #expect(notes.contains("opened by deploy 2's look"), "\(notes)")
  #expect(opened["2.0"] == [1], "\(opened)")
  #expect(opened["3.0"]?.contains(1) == false, "\(opened)")
  #expect(!notes.contains("recurred: deploy 2's"), "\(notes)")
}
