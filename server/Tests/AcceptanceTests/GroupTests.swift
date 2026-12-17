import Foundation
import Testing
import VigilHarness
import VigilWire

/// A query tool's answer, as an agent reads it.
struct Rows: Decodable {
  struct About: Decodable {
    var noData: Bool
    var cut: String?

    enum CodingKeys: String, CodingKey {
      case cut
      case noData = "no_data"
    }
  }
  struct Row: Decodable, Equatable {
    var id: Int64?
    var untrustedTitle: String?
    var outcome: String?
    var events: Int?
    var installs: Int?
    /// Estimated, beside those sampled.
    var sessions: Double?
    var sessionsSampled: Int?
    var crashed: Double?
    var crashedSampled: Int?
    var bodyKept: Bool?

    enum CodingKeys: String, CodingKey {
      case id, outcome, events, installs, sessions, crashed
      case sessionsSampled = "sessions_sampled"
      case crashedSampled = "crashed_sampled"
      case untrustedTitle = "untrusted_title"
      case bodyKept = "body_kept"
    }
  }
  var about: About
  var rows: [Row]
}

func ask(_ server: Server, token: String, _ arguments: [String]) async throws -> Rows {
  let run = try await server.run(arguments, environment: ["VIGIL_TOKEN=\(token)"])
  guard run.end == .exited(0) else {
    throw HarnessError(description: "\(arguments): \(run.end) \(run.stdout) \(run.stderr)")
  }
  return try JSONDecoder().decode(Rows.self, from: Data(run.stdout.utf8))
}

/// The project's sessions and crashed sessions sampled over the last day. The tests that ask it send launches sampled at
/// the rate 1, so each weighs 1 and the estimate is what was sampled: a row whose two differ is refused.
func sessions(_ server: Server, token: String, _ project: String = "shop") async throws -> (
  Int, Int
) {
  let rows = try await ask(server, token: token, ["timeline", "--project", project]).rows
  for row in rows
  where row.sessions != row.sessionsSampled.map(Double.init)
    || row.crashed != row.crashedSampled.map(Double.init)
  {
    throw HarnessError(
      description: "an hour's estimate is not what was sampled at weight 1: \(row)")
  }
  return (
    rows.compactMap(\.sessionsSampled).reduce(0, +), rows.compactMap(\.crashedSampled).reduce(0, +)
  )
}

func exitRecord(
  reason: Int32, importance: Int32 = 100, pid: Int32, trace: Data? = nil,
  javaStackTrace: String? = nil
) -> API.AndroidExit {
  API.AndroidExit(
    reason: Int(reason), status: 0, importance: Int(importance), pssKB: 0, rssKB: 0,
    at: at(runStartMilliseconds - 60_000 - Int64(pid)), processName: "app.vigil.e2e", pid: Int(pid),
    traceBase64: trace?.base64EncodedString(), javaStackTrace: javaStackTrace)
}

func javaCrash(pid: Int32, message: String, method: String = "load") -> API.AndroidExit {
  exitRecord(
    reason: 4, pid: pid,
    javaStackTrace: """
      java.lang.IllegalStateException: \(message)
      \tat app.shop.Cart.\(method)(Cart.kt:8)
      \tat app.shop.Main.onCreate(Main.kt:20)

      """)
}

/// Sends each exit record, then each MetricKit diagnostic, in a batch of its own from one production install, and
/// waits for the worker.
func send(
  _ server: Server, key: String, _ exits: [API.AndroidExit] = [], diagnostics: [String] = [],
  install: UUID = UUID()
) async throws {
  let batches =
    try exits.map { try makeBatch(exits: [$0], install: install) }
    + diagnostics.map { try makeBatch(diagnostics: [$0], install: install) }
  for batch in batches {
    let response = try await sendRecords(server, key: key, batch)
    guard response.status == 200 else {
      throw HarnessError(description: "a batch: \(response.status)")
    }
  }
  try await waitForTheWorker(server)
}

@Test func aLaunchIsOneSessionWhateverItsBatches() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    let install = UUID()
    let line = log(runStartMilliseconds, .info, "x")
    for start in [true, false, false] {
      #expect(
        try await sendRecords(
          server, key: key, makeBatch(start: start, logs: [line], install: install)
        ).status == 200)
    }
    #expect(try await sessions(server, token: token) == (1, 0))
  }
}

@Test func aBatchSentAgainCountsItsSessionOnce() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    let batch = try makeBatch(start: true)
    #expect(try await sendRecords(server, key: key, batch).status == 200)
    #expect(try await sendRecords(server, key: key, batch).status == 200)
    #expect(try await sessions(server, token: token) == (1, 0))
  }
}

@Test func aLaunchOfAnotherEnvironmentThanProductionCountsNothingAndKeepsNoBody() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    // a debug build's, and a word this server does not know, whose batch is stored all the same
    for environment in [API.Environment.debug, API.Environment(rawValue: "a later SDK's word")] {
      let batch = try makeBatch(
        start: true, exits: [javaCrash(pid: 1, message: "x")], environment: environment)
      #expect(try await sendRecords(server, key: key, batch).status == 200)
    }
    try await waitForTheWorker(server)
    let timeline = try await ask(server, token: token, ["timeline", "--project", "shop"])
    #expect(timeline.about.noData)
    #expect(try await ask(server, token: token, ["groups", "--project", "shop"]).about.noData)
    for id in [Int64(1), 2] {
      #expect(try await event(server, token: token, id).outcome == "crash")
    }
    // the worker deletes a body after its transaction, then writes its line
    try await waitForJournal(server, #""msg":"worker: symbolicated""#, count: 2)
    let bodies = try blobFiles(server).filter { $0.hasPrefix("reports/") }
    #expect(bodies.isEmpty, "\(bodies)")
  }
}

@Test func anANRIsAHangGroupedByItsMainThread() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    let ci = try await createToken(server, "release-step", scope: "ci")
    // the dump's frame in the app's code carries its build's map id
    #expect(
      try await uploadSymbolFile(server, ci: ci, project: "shop", cartMapping(anrMapID)).status
        == 200)
    let dump = try fixture("android/anr.txt")
    let elsewhere = Data(
      String(decoding: dump, as: UTF8.self).replacingOccurrences(
        of: "at java.lang.Thread.sleep(Native method)", with: "at app.shop.Cart.wait(Cart.kt:3)"
      ).utf8)
    #expect(elsewhere != dump)
    try await send(
      server, key: key,
      [
        exitRecord(reason: 6, pid: 1, trace: dump), exitRecord(reason: 10, pid: 2, trace: dump),
        exitRecord(reason: 6, pid: 3, trace: elsewhere),
      ])
    let groups = try await ask(server, token: token, ["groups", "--project", "shop"]).rows
    #expect(groups.map(\.events) == [2, 1])
    let others = groups.filter {
      $0.untrustedTitle?.hasPrefix("ANR: Input dispatching timed out") != true
    }
    #expect(others.isEmpty, "\(groups)")
    #expect(try await sessions(server, token: token) == (0, 3))
  }
}

@Test func aVisibleKillIsACrashedSessionAndNoGroup() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    try await send(
      server, key: key,
      [
        exitRecord(reason: 3, importance: 100, pid: 1),
        exitRecord(reason: 3, importance: 400, pid: 2),
        exitRecord(reason: 10, importance: 100, pid: 3),
      ])
    #expect(try await sessions(server, token: token) == (0, 1))
    #expect(try await ask(server, token: token, ["groups", "--project", "shop"]).about.noData)
  }
}

@Test func reportsPastTheKeptOnesAreStillCounted() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    try await send(
      server, key: key, (1...5).map { javaCrash(pid: $0, message: "cart \($0) is empty") })
    let groups = try await ask(server, token: token, ["groups", "--project", "shop"]).rows
    #expect(groups.map(\.events) == [5])
    #expect(groups.map(\.installs) == [1])
    let group = try #require(groups.first?.id)
    let events = try await ask(
      server, token: token, ["events", "--project", "shop", "--group", String(group)]
    ).rows
    #expect(events.map(\.id) == [5, 4, 3, 2, 1])
    #expect(events.map(\.bodyKept) == [false, false, true, true, true])
    #expect(events.map(\.outcome) == Array(repeating: "crash", count: 5))
    try await waitForJournal(server, #""msg":"worker: symbolicated""#, count: 5)
    let bodies = try blobFiles(server).filter { $0.hasPrefix("reports/") }
    #expect(bodies.count == 3)
    #expect(try await sessions(server, token: token) == (0, 5))
  }
}

@Test func anExitRecordWithAJavaStackIsACrashGroupedByIt() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    try await send(
      server, key: key,
      [
        javaCrash(pid: 1, message: "cart 1 is empty"),
        // killed for memory while its crash dialog showed: still the crash its stack says
        exitRecord(
          reason: 3, importance: 400, pid: 2,
          javaStackTrace:
            "java.lang.IllegalStateException: cart 2 is empty\n\tat app.shop.Cart.load(Cart.kt:9)\n"
            + "\tat app.shop.Main.onCreate(Main.kt:20)\n"),
        javaCrash(pid: 3, message: "cart 3 is empty", method: "save"),
      ])
    let groups = try await ask(server, token: token, ["groups", "--project", "shop"]).rows
    #expect(groups.map(\.events) == [2, 1])
    #expect(
      groups.map(\.untrustedTitle) == [
        "java.lang.IllegalStateException: cart 1 is empty",
        "java.lang.IllegalStateException: cart 3 is empty",
      ])
    #expect(try await sessions(server, token: token) == (0, 3))
  }
}

@Test func aQuestionSaysNoDataAndRefusesWhatIsNotKept() async throws {
  try await withServer { server in
    let key = try await createProject(server, "shop")
    let token = try await createToken(server, "daily-agent")
    try await send(server, key: key, [javaCrash(pid: 1, message: "x")])
    let group = try #require(
      try await ask(server, token: token, ["groups", "--project", "shop"]).rows.first?.id)
    let longAgo = String(runStartMilliseconds - 40 * 86_400_000)
    let hourAgo = String(runStartMilliseconds - 7_200_000)
    let questions = [
      ["groups", "--project", "shop"], ["timeline", "--project", "shop"],
      ["timeline", "--project", "shop", "--group", String(group)],
      ["events", "--project", "shop", "--group", String(group)],
    ]
    for question in questions {
      let quiet = try await ask(
        server, token: token, question + ["--from_ms", hourAgo, "--to_ms", hourAgo])
      #expect(quiet.about.noData, "\(question)")
      #expect(quiet.rows.isEmpty, "\(question)")
      let old = try await server.run(
        question + ["--to_ms", longAgo], environment: ["VIGIL_TOKEN=\(token)"])
      #expect(old.end == .exited(2), "\(question)")
      #expect(try errors(Data(old.stdout.utf8)).map(\.code) == ["PARAMETER_ERROR.OUT_OF_RETENTION"])
    }
    let other = try await server.run(
      ["events", "--project", "shop", "--group", "99"], environment: ["VIGIL_TOKEN=\(token)"])
    #expect(try errors(Data(other.stdout.utf8)).map(\.code) == ["NOT_FOUND"])
  }
}

/// An answer with every receive time left out, which differs between runs.
func timeless(_ text: String) throws -> String {
  let parsed = try JSONSerialization.jsonObject(with: Data(text.utf8))
  func strip(_ value: Any) -> Any {
    if let object = value as? [String: Any] {
      return object.filter { !$0.key.hasSuffix("_ms") && $0.key != "cut" }.mapValues(strip)
    }
    if let array = value as? [Any] {
      return array.map(strip)
    }
    return value
  }
  return String(
    decoding: try JSONSerialization.data(withJSONObject: strip(parsed), options: .sortedKeys),
    as: UTF8.self)
}

@Test func answersAndRowIdsAreTheSameInTwoProcesses() async throws {
  var answers: [[String]] = []
  for _ in 0..<2 {
    answers.append(
      try await withServer { server in
        let key = try await createProject(server, "shop")
        let token = try await createToken(server, "daily-agent")
        let install = try #require(UUID(uuidString: "0F8E2D4C-1B6A-4E7F-9C3D-2A5B8E1F6C70"))
        try await send(
          server, key: key,
          [
            javaCrash(pid: 1, message: "a"), javaCrash(pid: 2, message: "b", method: "save"),
            exitRecord(reason: 6, pid: 3, trace: try fixture("android/anr.txt")),
            javaCrash(pid: 4, message: "c"), exitRecord(reason: 3, pid: 5),
          ], install: install)
        var texts: [String] = []
        for question in [
          ["groups", "--project", "shop"], ["timeline", "--project", "shop"],
          ["timeline", "--project", "shop", "--group", "1"],
          ["events", "--project", "shop", "--group", "1"], ["event", "--id", "3"],
        ] {
          let run = try await server.run(question, environment: ["VIGIL_TOKEN=\(token)"])
          texts.append(try timeless(run.stdout))
        }
        return texts
      })
  }
  #expect(answers[0] == answers[1])
  #expect(answers[0][0].contains(#""id":1"#))
}
