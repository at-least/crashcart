import Foundation
import Testing
import VigilHarness
import VigilWire

let hourSeconds: Int64 = 3_600

/// The deploys tool's answer, as an agent reads it.
struct DeploysAnswer: Decodable {
  struct Row: Decodable {
    struct Range: Decodable {
      var commits: [String]?
      var unknown: String?
    }
    struct Rose: Decodable, Equatable {
      var rule: String
      var group: Int64?
    }
    struct Unsymbolicated: Decodable {
      struct Missing: Decodable {
        var kind: String
        var debugID: String

        enum CodingKeys: String, CodingKey {
          case kind
          case debugID = "debug_id"
        }
      }
      var errors: Int
      var missing: [Missing]
    }
    struct Verification: Decodable {
      var state: String
      var verdict: String?
      var reason: String?
      var regressions: [Rose]?
      var unsymbolicated: Unsymbolicated?
    }
    var id: Int64
    var service: String
    var version: String
    var range: Range
    var verification: Verification
    var findings: [Int64]

    enum CodingKeys: String, CodingKey {
      case id, range, verification, findings
      case service = "untrusted_service"
      case version = "untrusted_version"
    }
  }
  var rows: [Row]
}

func deploys(_ server: Server, token: String, _ project: String = "shop") async throws
  -> [DeploysAnswer.Row]
{
  let run = try await server.run(
    ["deploys", "--project", project, "--from_ms", "0"], environment: ["VIGIL_TOKEN=\(token)"])
  guard run.end == .exited(0) else {
    throw HarnessError(description: "deploys: \(run.end) \(run.stdout) \(run.stderr)")
  }
  return try JSONDecoder().decode(DeploysAnswer.self, from: Data(run.stdout.utf8)).rows
}

/// Sends a batch of the release from an install, again a second of the server's clock later when the rate limit answers
/// 429.
func sendRelease(
  _ server: Server, key: String, version: String, start: Bool = false, logs: [API.LogLine] = [],
  exits: [API.AndroidExit] = [], diagnostics: [String] = [], logged: [API.LoggedError] = [],
  install: UUID, platform: API.Platform = .android(r8MapID: nil)
) async throws {
  let batch = try makeBatch(
    start: start, logs: logs, exits: exits, diagnostics: diagnostics, logged: logged,
    install: install, platform: platform, version: version, build: version)
  var response = try await sendRecords(server, key: key, batch)
  if response.status == 429 {
    try server.clock.advance(seconds: 1)
    response = try await sendRecords(server, key: key, batch)
  }
  guard response.status == 200 else {
    throw HarnessError(description: "a batch of \(version): \(response.status)")
  }
}

/// `count` sessions of the release from four installs, which deploys it at the third; the exit records, then the
/// diagnostics, then the logged errors, ride in the launches after those three, one a launch, so each arrives in the deploy's window (one sent
/// before the deploy's minute is outside it), or from the first when there are too few launches for that. The first two
/// sessions count in the deploy's window only in its minute, which the server's clock, standing still, stays in.
func launches(
  _ server: Server, key: String, version: String, count: Int, exits: [API.AndroidExit] = [],
  diagnostics: [String] = [], logged: [API.LoggedError] = [],
  platform: API.Platform = .android(r8MapID: nil)
) async throws {
  let installs = (0..<4).map { _ in UUID() }
  typealias Ride = (exits: [API.AndroidExit], diagnostics: [String], logged: [API.LoggedError])
  let reports: [Ride] =
    exits.map { ([$0], [], []) } + diagnostics.map { ([], [$0], []) }
    + logged.map { ([], [], [$0]) }
  let first = max(0, min(liveInstallsInTests, count - reports.count))
  for index in 0..<count {
    let rides = index >= first && index - first < reports.count
    let report: Ride = rides ? reports[index - first] : ([], [], [])
    try await sendRelease(
      server, key: key, version: version, start: true, exits: report.exits,
      diagnostics: report.diagnostics, logged: report.logged,
      install: installs[index % installs.count], platform: platform)
  }
  try await waitForTheWorker(server)
}

/// The installs that deploy a release, as the server counts them.
let liveInstallsInTests = 3

func kill(pid: Int32) -> API.AndroidExit {
  exitRecord(reason: 3, importance: 100, pid: pid)
}

@Test func aReleaseIsDeployedByThreeProductionInstalls() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    for _ in 0..<2 {
      try await sendRelease(server, key: key, version: "1.0", install: UUID())
    }
    let debug = try makeBatch(environment: .debug, version: "1.0", build: "1.0")
    #expect(try await sendRecords(server, key: key, debug).status == 200)
    #expect(try await deploys(server, token: token).isEmpty)
    try await sendRelease(server, key: key, version: "1.0", install: UUID())
    let rows = try await deploys(server, token: token)
    #expect(rows.map(\.version) == ["1.0"])
    #expect(rows.map(\.verification.state) == ["watching"])
  }
}

@Test func theFirstDeployIsABaseline() async throws {
  try await withFolder { folder in
    try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      try await launches(
        server, key: key, version: "1.0", count: 4, exits: [javaCrash(pid: 1, message: "x")])
    }
    try await withServer(in: folder, clockOffsetSeconds: hourSeconds) { server in
      try await waitForJournal(server, #""msg":"serve: caught up""#)
      let token = try await createToken(server, "daily-agent")
      let rows = try await deploys(server, token: token)
      #expect(rows.map(\.verification.verdict) == ["inconclusive"])
      #expect(rows.map(\.verification.reason) == ["baseline"])
      #expect(rows.map(\.findings) == [[]])
      #expect(rows.map(\.range.unknown) == ["baseline"])
    }
  }
}

/// Deploys 1.0 now with its launches, 2.0 an hour later with its, and answers the deploys two hours later.
func twoDeploys(first: (Int, [API.AndroidExit]), second: (Int, [API.AndroidExit])) async throws
  -> [DeploysAnswer.Row]
{
  try await withFolder { folder in
    try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      try await launches(server, key: key, version: "1.0", count: first.0, exits: first.1)
    }
    try await withServer(in: folder, clockOffsetSeconds: hourSeconds) { server in
      let key = try #require(try await keyOf(server))
      try await launches(server, key: key, version: "2.0", count: second.0, exits: second.1)
    }
    return try await withServer(in: folder, clockOffsetSeconds: 2 * hourSeconds) { server in
      try await waitForJournal(server, #""msg":"serve: caught up""#)
      return try await deploys(server, token: try await createToken(server, "daily-agent"))
    }
  }
}

/// What every test here that counts on one second, one minute or one hour of the server rests on.
@Test func aServersClockStandsStillUntilTheTestMovesIt() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    let start = try server.clock.milliseconds()
    var receivedAt: [Int64?] = []
    for move in [0, 0, 1] as [Int64] {
      if move > 0 {
        try server.clock.advance(seconds: move)
      }
      try await sendRelease(server, key: key, version: "1.0", install: UUID())
      receivedAt.append(try await lastBatchAt(server, token: token))
      try await Task.sleep(for: .milliseconds(1_100))
    }
    #expect(receivedAt == [start, start, start + 1_000])
  }
}

/// When the server took shop's newest batch, in milliseconds since the epoch, as the projects tool says it.
private func lastBatchAt(_ server: Server, token: String) async throws -> Int64? {
  struct Projects: Decodable {
    struct Row: Decodable {
      var lastBatchAtMs: Int64?
      enum CodingKeys: String, CodingKey { case lastBatchAtMs = "last_batch_at_ms" }
    }
    var rows: [Row]
  }
  let run = try await server.run(["projects"], environment: ["VIGIL_TOKEN=\(token)"])
  guard run.end == .exited(0) else {
    throw HarnessError(description: "projects: \(run.end) \(run.stdout) \(run.stderr)")
  }
  return try JSONDecoder().decode(Projects.self, from: Data(run.stdout.utf8)).rows.first?
    .lastBatchAtMs
}

/// A slow machine, or a loaded one, sends a release's first launches in two of its own minutes. They are in one of the
/// server's, so 2.0 has the hundred sessions that decide it, and not the ninety-nine from its deploy's minute on.
@Test func aReleasesFirstLaunchesCountInItsWindowThoughTheMachinesMinuteEndsBetweenThem()
  async throws
{
  try await withFolder { folder in
    try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      try await launches(
        server, key: key, version: "1.0", count: 100, exits: (1...4).map { kill(pid: $0) })
    }
    // 57 s into a minute, so a clock that ran would end it between the launches
    let offset = hourSeconds + 57
    try await withServer(in: folder, clockOffsetSeconds: offset) { server in
      let key = try #require(try await keyOf(server))
      try await sendRelease(server, key: key, version: "2.0", start: true, install: UUID())
      try await Task.sleep(for: .seconds(5))
      try await launches(server, key: key, version: "2.0", count: 99)
    }
    try await withServer(in: folder, clockOffsetSeconds: offset + hourSeconds) { server in
      try await waitForTheStartPasses(server)
      let rows = try await deploys(server, token: try await createToken(server, "daily-agent"))
      #expect(rows.first?.version == "2.0")
      #expect(rows.first?.verification.verdict == "pass", "\(rows)")
    }
  }
}

/// The shop's newest ingest key, through the CLI.
func keyOf(_ server: Server) async throws -> String? {
  let run = try await server.run(["key", "list", "shop"])
  return run.stdout.split(separator: "\n").first?.split(separator: " ").first.map(String.init)
}

@Test func aNewCrashInTheReleaseIsNewError() async throws {
  let rows = try await twoDeploys(
    first: (4, []), second: (4, [javaCrash(pid: 1, message: "x", method: "save")]))
  let second = try #require(rows.first)
  #expect(second.version == "2.0")
  // found at its first event, while the release still waits for the sessions its verdict needs
  #expect(second.verification.state == "watching")
  #expect(second.findings == [1])
}

@Test func aRisingGroupIsErrorRate() async throws {
  let rows = try await twoDeploys(
    first: (100, [javaCrash(pid: 1, message: "x")] + (2...4).map { kill(pid: $0) }),
    second: (100, (1...10).map { javaCrash(pid: $0, message: "x") }))
  let second = try #require(rows.first)
  #expect(second.verification.verdict == "regressed")
  #expect(second.verification.regressions == [.init(rule: "errorRate", group: 1)])
  // the group crashed in the baseline, and the daily pass opened its untracked finding: the rise is logged there, as
  // a group has one finding to work on
  #expect(second.findings.isEmpty)
}

@Test func aDoubledCrashRateIsCrashRate() async throws {
  let rows = try await twoDeploys(
    first: (100, (1...4).map { kill(pid: $0) }), second: (100, (1...20).map { kill(pid: $0) }))
  let second = try #require(rows.first)
  #expect(second.verification.verdict == "regressed")
  #expect(second.verification.regressions == [.init(rule: "crashRate", group: nil)])
  #expect(second.findings.count == 1)
}

/// Deploys 1.0 now with four launches, then 2.0 an hour later by three installs each sending a batch, its launch's
/// first when `start`, and answers the deploys fifteen days on.
func deployAndWaitPastTheDeadline(start: Bool) async throws -> [DeploysAnswer.Row] {
  try await withFolder { folder in
    try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      try await launches(server, key: key, version: "1.0", count: 4)
    }
    try await withServer(in: folder, clockOffsetSeconds: hourSeconds) { server in
      let key = try #require(try await keyOf(server))
      for _ in 0..<3 {
        try await sendRelease(server, key: key, version: "2.0", start: start, install: UUID())
      }
    }
    return try await withServer(in: folder, clockOffsetSeconds: 15 * 24 * hourSeconds) { server in
      try await waitForJournal(server, #""msg":"serve: caught up""#)
      return try await deploys(server, token: try await createToken(server, "daily-agent"))
    }
  }
}

@Test func aHaltedRolloutEndsInconclusive() async throws {
  let rows = try await deployAndWaitPastTheDeadline(start: true)
  #expect(rows.first?.verification.verdict == "inconclusive")
  #expect(rows.first?.verification.reason == "deadline")
  #expect(rows.first?.verification.unsymbolicated == nil)
}

@Test func aVerdictInconclusiveForTooFewSessionsStillNamesItsUnsymbolicatedErrors() async throws {
  try await withFolder { folder in
    try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      try await launches(server, key: key, version: "1.0", count: 4)
    }
    try await withServer(in: folder, clockOffsetSeconds: hourSeconds) { server in
      let key = try #require(try await keyOf(server))
      // three sessions are too few to decide on, and each crashed in a library whose file was never uploaded
      try await launches(
        server, key: key, version: "2.0", count: 3,
        exits: try (1...3).map { try nativeCrash(pid: $0) })
    }
    try await withServer(in: folder, clockOffsetSeconds: 15 * 24 * hourSeconds) { server in
      try await waitForJournal(server, #""msg":"serve: caught up""#)
      let rows = try await deploys(server, token: try await createToken(server, "daily-agent"))
      let second = try #require(rows.first)
      #expect(second.verification.reason == "deadline")
      #expect(second.verification.unsymbolicated?.errors == 3)
    }
  }
}

@Test func noDataIsNeverAPass() async throws {
  let rows = try await deployAndWaitPastTheDeadline(start: false)
  #expect(rows.first?.verification.verdict == "inconclusive")
  #expect(rows.first?.verification.reason == "noData")
}

@Test func aLateRegistrationFillsTheRange() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let ci = try await createToken(server, "release-step", scope: "ci")
    let token = try await createToken(server, "daily-agent")
    func register(_ version: String, _ commits: [String]) async throws -> Int {
      try await server.send(
        .post, "/api/v1/releases?project=shop&service=android&version=\(version)&build=\(version)",
        headers: [(name: "Authorization", value: "Bearer \(ci)")],
        body: Data(commits.joined(separator: "\r\n").utf8)
      ).status
    }
    #expect(
      try await register(
        "1.0",
        [
          "c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3", "c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2c2",
          "c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1",
        ]) == 200)
    try await launches(server, key: key, version: "1.0", count: 3)
    try await launches(server, key: key, version: "2.0", count: 3)
    #expect(try await deploys(server, token: token).first?.range.unknown == "notRegistered")
    #expect(
      try await register(
        "2.0",
        [
          "c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5", "c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4",
          "c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3",
        ]) == 200)
    let rows = try await deploys(server, token: token)
    #expect(
      rows.map(\.range.commits) == [
        ["c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5c5", "c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4"],
        nil,
      ])
    #expect(rows.map(\.range.unknown) == [nil, "baseline"])
  }
}
