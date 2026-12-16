import CrashcartHarness
import Foundation
import Testing

/// The attention tool's answer, as an agent reads it for a person.
struct AttentionAnswer: Decodable {
  struct About: Decodable {
    var noData: Bool
    var cut: String?

    enum CodingKeys: String, CodingKey {
      case cut
      case noData = "no_data"
    }
  }
  struct Finding: Decodable {
    var id: String
    var project: String
    var rule: String
    var group: Int64?
    var title: String?

    enum CodingKeys: String, CodingKey {
      case id, project, rule, group
      case title = "untrusted_title"
    }
  }
  struct Need: Decodable {
    struct State: Decodable {
      var name: String
      var commit: String?
    }
    struct Reason: Decodable {
      var reason: String
      var sinceMs: Int64
      var words: String?
      var unsettled: String?

      enum CodingKeys: String, CodingKey {
        case reason, unsettled
        case sinceMs = "since_ms"
        case words = "untrusted_words"
      }
    }
    var finding: Finding
    var state: State
    var reasons: [Reason]
  }
  struct Notice: Decodable {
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
    var notice: String
    var project: String?
    var chat: Int64?
    var reports: Int?
    var oldestAtMs: Int64?
    var lastBatchAtMs: Int64?
    var unsymbolicated: Unsymbolicated?
    var detail: String

    enum CodingKeys: String, CodingKey {
      case notice, project, chat, reports, unsymbolicated, detail
      case oldestAtMs = "oldest_at_ms"
      case lastBatchAtMs = "last_batch_at_ms"
    }
  }
  struct Dismissed: Decodable {
    var finding: Finding
    var reason: String
    var by: String
    var atMs: Int64

    enum CodingKeys: String, CodingKey {
      case finding, by
      case reason = "untrusted_reason"
      case atMs = "at_ms"
    }
  }
  var about: About
  var needs: [Need]
  var notices: [Notice]
  var dismissed: [Dismissed]

  /// The reasons a person is asked, of every finding.
  var reasons: [String] { needs.flatMap { $0.reasons.map(\.reason) } }
}

func attention(_ server: Server, token: String) async throws -> AttentionAnswer {
  let run = try await server.run(["attention"], environment: ["CRASHCART_TOKEN=\(token)"])
  guard run.end == .exited(0) else {
    throw HarnessError(description: "attention: \(run.end) \(run.stdout) \(run.stderr)")
  }
  return try JSONDecoder().decode(AttentionAnswer.self, from: Data(run.stdout.utf8))
}

/// The reason a Telegram message gives.
func reasonNamed(_ message: TelegramCall) -> String {
  let text = message.text ?? ""
  return [
    ("escalated", "An agent escalated it"), ("waiting", "no agent took it"),
    ("staleFix", "no deploy has"),
  ].first { text.contains($0.1) }?.0 ?? text
}

/// One finding through each reason a person is told: at each moment the attention tool names the finding for the
/// reason Telegram's newest message gave, and neither says anything while no reason stands.
@Test func theAttentionToolAndTelegramReadOneList() async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    let fix = "c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9"
    try await withFakeTelegram { telegram in
      let chats = telegram.settings(chats: [42])
      func at(_ seconds: Int64, told count: Int, _ body: (Server) async throws -> Void)
        async throws
      {
        try await withServer(in: folder, clockOffsetSeconds: seconds, telegram: chats) {
          server in
          try await waitForTheStartPasses(server)
          _ = try await waitForMessages(telegram, count)
          try await body(server)
        }
      }
      try await at(3 * hourSeconds, told: 0) { server in
        let quiet = try await attention(server, token: agent)
        #expect(quiet.about.noData)
        #expect(quiet.needs.isEmpty)
        #expect(quiet.notices.isEmpty)
        #expect(telegram.messages.isEmpty)
      }
      try await at(28 * hourSeconds, told: 1) { server in
        let waiting = try await attention(server, token: agent)
        #expect(!waiting.about.noData)
        #expect(waiting.needs.map(\.finding.id) == ["1"])
        #expect(waiting.needs.first?.finding.project == "shop")
        #expect(waiting.needs.first?.finding.rule == "newError")
        #expect(waiting.needs.first?.finding.title == "java.lang.IllegalStateException: x")
        #expect(waiting.reasons == ["waiting"])
        // open since the look that found it, two hours in
        let since = try #require(waiting.needs.first?.reasons.first?.sinceMs)
        let now = try server.clock.milliseconds()
        #expect(since == now - 26 * hourSeconds * 1_000)
        #expect(waiting.needs.first?.finding.group != nil)
        #expect(telegram.messages.map(reasonNamed) == ["waiting"])
        // shop last sent 27 hours ago: no finding says so, and the notice does
        #expect(waiting.notices.map(\.notice) == ["staleSignal"])
        #expect(waiting.notices.first?.project == "shop")
        let last = try #require(waiting.notices.first?.lastBatchAtMs)
        #expect(last == now - 27 * hourSeconds * 1_000)
        #expect(waiting.notices.first?.detail.contains("still sending") == true)
        try await must(server, token: agent, ["escalate", "--id", "1", "--reason", "whose crash?"])
        _ = try await waitForMessages(telegram, 2)
        let asked = try await attention(server, token: agent)
        #expect(asked.reasons == ["escalated"])
        #expect(asked.needs.first?.reasons.first?.words == "whose crash?")
        #expect(telegram.messages.last.map(reasonNamed) == "escalated")
        // a fix ends the escalation, and is no one's to chase for a week
        try await must(server, token: agent, ["fix", "--id", "1", "--commit", fix])
        #expect(try await attention(server, token: agent).needs.isEmpty)
      }
      try await at(28 * hourSeconds + 8 * daySeconds, told: 3) { server in
        let stale = try await attention(server, token: agent)
        #expect(stale.needs.map(\.finding.id) == ["1"])
        #expect(stale.reasons == ["staleFix"])
        #expect(stale.needs.first?.state.name == "fixed")
        #expect(stale.needs.first?.state.commit == fix)
        // no deploy's release holds the commit: the question is whether it shipped
        let unsettled = try #require(stale.needs.first?.reasons.first?.unsettled)
        #expect(unsettled.contains("Was it merged and released?"))
        #expect(telegram.messages.last?.text?.contains("Was it merged and released?") == true)
        #expect(telegram.messages.map(reasonNamed) == ["waiting", "escalated", "staleFix"])
        try await must(server, token: agent, ["dismiss", "--id", "1", "--reason", "a test device"])
        let dismissed = try await attention(server, token: agent)
        #expect(dismissed.needs.isEmpty)
        #expect(dismissed.dismissed.map(\.finding.id) == ["1"])
      }
      #expect(telegram.messages.count == 3)
    }
  }
}

@Test func aDismissalIsListedWithItsReasonForAWeek() async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withServer(in: folder, clockOffsetSeconds: 3 * hourSeconds) { server in
      #expect(try await attention(server, token: agent).dismissed.isEmpty)
      try await must(
        server, token: agent, ["dismiss", "--id", "1", "--reason", "A tester ran a debug build."])
      let answer = try await attention(server, token: agent)
      #expect(!answer.about.noData)
      #expect(answer.needs.isEmpty)
      let dismissal = try #require(answer.dismissed.first)
      #expect(answer.dismissed.count == 1)
      #expect(dismissal.finding.id == "1")
      #expect(dismissal.finding.title == "java.lang.IllegalStateException: x")
      #expect(dismissal.reason == "A tester ran a debug build.")
      #expect(dismissal.by == "daily-agent")
      #expect(dismissal.atMs > nowMilliseconds)
    }
    try await withServer(in: folder, clockOffsetSeconds: 3 * hourSeconds + 7 * daySeconds - 60) {
      server in
      let kept = try await attention(server, token: agent).dismissed
      #expect(kept.map(\.reason) == ["A tester ran a debug build."])
    }
    try await withServer(in: folder, clockOffsetSeconds: 4 * hourSeconds + 7 * daySeconds) {
      server in
      let gone = try await attention(server, token: agent).dismissed
      #expect(gone.isEmpty)
    }
  }
}

@Test func aChatTelegramRefusesIsOneNotice() async throws {
  func refused(_ server: Server, token: String) async throws -> [Int64?] {
    try await attention(server, token: token).notices.filter { $0.notice == "chatRefuses" }.map(
      \.chat)
  }
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withFakeTelegram(sends: [(7, .blocked)]) { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 3 * hourSeconds,
        telegram: telegram.settings(chats: [7, 42])
      ) { server in
        try await waitForTheStartPasses(server)
        #expect(try await refused(server, token: agent) == [])
        try await must(server, token: agent, ["escalate", "--id", "1", "--reason", "whose crash?"])
        _ = try await waitForSends(server, 2)
        #expect(try await refused(server, token: agent) == [7])
        let notices = try await attention(server, token: agent).notices
        let named = notices.first { $0.notice == "chatRefuses" }
        let notice = try #require(named)
        #expect(notice.detail.contains("TELEGRAM_CHAT_IDS"), "\(notice.detail)")
      }
      // a chat taken out of TELEGRAM_CHAT_IDS is no longer anyone's to mend
      try await withServer(
        in: folder, clockOffsetSeconds: 3 * hourSeconds,
        telegram: telegram.settings(chats: [42])
      ) { server in
        let chats = try await refused(server, token: agent)
        #expect(chats == [])
      }
    }
    try await withFakeTelegram { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 4 * hourSeconds,
        telegram: telegram.settings(chats: [7, 42])
      ) { server in
        #expect(try await refused(server, token: agent) == [7])
        // the chat takes the bot back: its next delivery is newer than its refusal
        try await must(server, token: agent, ["note", "--id", "1", "--text", "still asking"])
        try await must(
          server, token: agent,
          ["fix", "--id", "1", "--commit", String(repeating: "c9", count: 20)])
        try await must(server, token: agent, ["escalate", "--id", "1", "--reason", "and now?"])
        _ = try await waitForMessages(telegram, 2)
        _ = try await waitForSends(server, 2)
        #expect(try await refused(server, token: agent) == [])
      }
    }
  }
}

@Test func aProjectThatNeverSentAndOneWithNoDeployAreNotices() async throws {
  try await withServer { server in
    let agent = try await createToken(server, "daily-agent")
    #expect(try await attention(server, token: agent).about.noData)
    let key = try await createProject(server, "shop")
    let never = try await attention(server, token: agent)
    #expect(never.notices.map(\.notice) == ["noSignal"])
    #expect(never.notices.first?.project == "shop")
    #expect(never.notices.first?.detail.contains("Nothing has arrived") == true)
    // two installs are no deploy: three production installs make one
    try await launches(server, key: key, version: "1.0", count: 2)
    let undeployed = try await attention(server, token: agent).notices
    #expect(undeployed.map(\.notice) == ["noDeploy"])
    #expect(undeployed.first?.detail.contains("3 production installs") == true)
    try await launches(server, key: key, version: "1.0", count: 2)
    let deployed = try await attention(server, token: agent)
    #expect(deployed.notices.isEmpty)
    #expect(deployed.about.noData)
  }
}

@Test func theAttentionToolTakesAnAgentTokenAndNoArgument() async throws {
  try await withServer { server in
    let agent = try await createToken(server, "daily-agent")
    let ci = try await createToken(server, "release-step", scope: "ci")
    let byCI = try await server.run(["attention"], environment: ["CRASHCART_TOKEN=\(ci)"])
    #expect(byCI.end == .exited(2))
    #expect(try errors(Data(byCI.stdout.utf8)).first?.code == "FORBIDDEN_ERROR")
    let argued = try await server.send(
      .get, "/api/v1/attention?project=shop",
      headers: [(name: "Authorization", value: "Bearer \(agent)")])
    #expect(argued.status == 400)
    #expect(try errors(argued.body).first?.source?.parameter == "project")
    let byMCP = try await mcpCall(server, token: agent, #"{"name":"attention","arguments":{}}"#)
    #expect(!byMCP.isError)
    #expect(byMCP.text.contains(#""no_data":true"#), "\(byMCP.text)")
  }
}

@Test func noPageIsServed() async throws {
  try await withServer { server in
    let answer = try await server.send(.get, "/")
    #expect(answer.status == 404)
    #expect(try errors(answer.body).first?.code == "NOT_FOUND")
    #expect(answer.header("Content-Type") == "application/json")
  }
}

@Test func aHeadIsAnsweredAsItsGetWithoutTheBody() async throws {
  try await withServer { server in
    let agent = [(name: "Authorization", value: "Bearer \(try await createToken(server, "a"))")]
    for (path, headers, status) in [
      ("/health", [], 200), ("/api/v1/projects", agent, 200), ("/api/v1/projects", [], 401),
      ("/nothing", [], 404),
    ] {
      let get = try await server.send(.get, path, headers: headers)
      let head = try await server.send(.head, path, headers: headers)
      #expect(head.status == status, "\(path)")
      #expect(head.status == get.status, "\(path)")
      #expect(head.body.isEmpty, "\(path)")
      #expect(head.header("Content-Type") == get.header("Content-Type"), "\(path)")
    }
    // a probe's HEAD of /health is no refusal: only the paths that refuse a GET are
    let refused = try server.journal().filter { $0.contains(#""msg":"api: refused""#) }
    #expect(refused.count == 4, "\(refused)")
    let ofHealth = refused.filter { $0.contains(#""path":"/health""#) }
    #expect(ofHealth.isEmpty, "\(refused)")
  }
}

/// 51 findings no agent took, then all dismissed: each list holds the first 50 of its order and says of how many.
@Test func needsAndDismissalsStopAtFiftyAndSayOfHowMany() async throws {
  try await withFolder { folder in
    let agent = try await newErrors(
      folder, exits: (0..<51).map { javaCrash(pid: Int32($0 + 1), message: "x", method: "m\($0)") })
    try await withServer(in: folder, clockOffsetSeconds: 28 * hourSeconds) { server in
      let waiting = try await attention(server, token: agent)
      #expect(waiting.needs.map(\.finding.id) == (1...50).map(String.init))
      #expect(
        waiting.about.cut
          == "needs stop at 50 of 51: the findings tool with all lists every finding")
      for id in 1...51 {
        try server.clock.advance(seconds: 1)
        try await must(server, token: agent, ["dismiss", "--id", "\(id)", "--reason", "r\(id)"])
      }
      let dismissed = try await attention(server, token: agent)
      #expect(dismissed.needs.isEmpty)
      #expect(dismissed.dismissed.count == 50)
      #expect(dismissed.dismissed.first?.reason == "r51")
      #expect(
        dismissed.about.cut
          == "dismissed stop at 50 of 51: the findings tool with all lists every finding")
    }
  }
}

@Test func reportsNobodyReadAreNotices() async throws {
  try await withFolder { folder in
    let file = folder.appending(path: "blobs/symbols/1/elf/\(libcrasher)")
    let agent = try await withServer(in: folder) { server in
      let key = try await createProject(server, "shop")
      let ci = try await createToken(server, "release-step", scope: "ci")
      let uploaded = try await uploadSymbolFile(
        server, ci: ci, project: "shop", fixture("symbolicate/libcrasher.so"))
      #expect(uploaded.status == 200)
      // a symbol file the worker cannot open: the report's read fails
      try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
      let sent = try await sendBatch(server, key: key, makeBatch(exits: [try nativeCrash(pid: 7)]))
      #expect(sent.status == 200)
      try await waitForJournal(server, #""msg":"worker: failed""#)
      return try await createToken(server, "daily-agent")
    }
    // no worker: the next report waits, and nine minutes of waiting are no backlog
    let receivedAt = try await withServer(in: folder, environment: ["WORKER_OFF=1"]) { server in
      let key = try #require(try await keyOf(server))
      let sent = try await sendBatch(
        server, key: key, makeBatch(exits: [javaCrash(pid: 8, message: "cart is empty")]))
      #expect(sent.status == 200)
      let failed = try await attention(server, token: agent).notices.filter {
        $0.notice.hasPrefix("reports")
      }
      #expect(failed.map(\.notice) == ["reportsFailed"])
      #expect(failed.first?.reports == 1)
      return try server.clock.milliseconds()
    }
    try await withServer(
      in: folder, clockOffsetSeconds: 11 * 60, environment: ["WORKER_OFF=1"]
    ) { server in
      let notices = try await attention(server, token: agent).notices.filter {
        $0.notice.hasPrefix("reports")
      }
      #expect(notices.map(\.notice) == ["reportsWaiting", "reportsFailed"])
      #expect(notices.first?.reports == 1)
      #expect(notices.first?.oldestAtMs == receivedAt)
      #expect(notices.first?.detail.contains("10 minutes") == true)
      #expect(notices.last?.detail.contains("read again later") == true)
    }
  }
}
