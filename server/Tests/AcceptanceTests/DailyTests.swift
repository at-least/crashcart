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

/// Waits until the fake Telegram took `count` messages, at most 20 s.
func waitForMessages(_ telegram: FakeTelegram, _ count: Int) async throws -> [TelegramCall] {
  for _ in 0..<400 {
    if telegram.messages.count >= count {
      return telegram.messages
    }
    try await Task.sleep(for: .milliseconds(50))
  }
  throw HarnessError(description: "Telegram took \(telegram.taken), not \(count) messages")
}

@Test func aFindingNoAgentTookForADayIsToldToAPerson() async throws {
  try await withFolder { folder in
    _ = try await findingOne(folder)
    try await withFakeTelegram { telegram in
      let chats = telegram.settings(chats: [42])
      try await withServer(in: folder, clockOffsetSeconds: 26 * hourSeconds, telegram: chats) {
        server in
        try await waitForTheStartPasses(server)
        #expect(telegram.messages.isEmpty)
      }
      try await withServer(in: folder, clockOffsetSeconds: 27 * hourSeconds, telegram: chats) {
        server in
        let messages = try await waitForMessages(telegram, 1)
        #expect(messages.map(\.chat) == [42])
        let text = try #require(messages.first?.text)
        #expect(text.contains("finding 1 of shop"))
        #expect(text.contains("open over 25 hours"))
        let told = try server.journal().filter { $0.contains(#""msg":"told""#) }
        #expect(told.count == 1)
        #expect(told.first?.contains(#""reason":"waiting""#) == true, "\(told)")
      }
    }
  }
}

@Test func aFixNeverDeployedIsToldToAPerson() async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withServer(in: folder, clockOffsetSeconds: 2 * hourSeconds) { server in
      let fixed = try await verb(
        server, token: agent,
        ["fix", "--id", "1", "--commit", "c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9"])
      #expect(fixed.end == .exited(0))
    }
    try await withFakeTelegram { telegram in
      let chats = telegram.settings(chats: [42, -1_001])
      try await withServer(
        in: folder, clockOffsetSeconds: 6 * daySeconds + 2 * hourSeconds, telegram: chats
      ) { server in
        try await waitForTheStartPasses(server)
        #expect(telegram.messages.isEmpty)
      }
      try await withServer(
        in: folder, clockOffsetSeconds: 7 * daySeconds + 3 * hourSeconds, telegram: chats
      ) { _ in
        let messages = try await waitForMessages(telegram, 2)
        #expect(messages.compactMap(\.chat).sorted() == [-1_001, 42])
        let unsaid = messages.filter {
          $0.text?.contains("declared fixed by c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9c9") != true
        }
        #expect(unsaid.isEmpty, "\(messages)")
      }
    }
  }
}

@Test func anEscalationTellsAPersonOnceAndLeavesTheWorkList() async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withFakeTelegram(sends: [(7, .blocked)]) { telegram in
      let chats = telegram.settings(chats: [7, 42])
      try await withServer(in: folder, clockOffsetSeconds: 3 * hourSeconds, telegram: chats) {
        server in
        try await waitForTheStartPasses(server)
        let escalated = try await verb(
          server, token: agent, ["escalate", "--id", "1", "--reason", "whose crash is this?"])
        #expect(escalated.end == .exited(0))
        #expect(try await listedFindings(server, token: agent).isEmpty)
        let messages = try await waitForMessages(telegram, 2)
        #expect(messages.compactMap(\.chat).sorted() == [7, 42])
        let unsaid = messages.filter { $0.text?.contains("whose crash is this?") != true }
        #expect(unsaid.isEmpty, "\(messages)")
        // more passes tell nothing more
        try await Task.sleep(for: .seconds(3))
        #expect(telegram.messages.count == 2)
        let sent = try server.journal().filter { $0.contains(#""msg":"telegram: sent""#) }
        let refused = sent.filter { $0.contains(#""delivery":"refused""#) }
        #expect(refused.count == 1, "\(sent)")
      }
      try await withServer(in: folder, clockOffsetSeconds: 4 * hourSeconds, telegram: chats) {
        server in
        try await waitForTheStartPasses(server)
        try await Task.sleep(for: .seconds(2))
        #expect(telegram.messages.count == 2)
        let told = try server.journal().filter { $0.contains(#""msg":"told""#) }
        #expect(told.isEmpty)
      }
    }
  }
}

@Test func aNotificationWhoseReasonPassedIsNotSent() async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    // the escalation's send fails, and its notification waits for its claim's end
    try await withFakeTelegram(sends: [(42, .serverError)]) { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 3 * hourSeconds,
        telegram: telegram.settings(chats: [42])
      ) { server in
        try await waitForTheStartPasses(server)
        let escalated = try await verb(
          server, token: agent, ["escalate", "--id", "1", "--reason", "whose crash is this?"])
        #expect(escalated.end == .exited(0))
        try await waitForJournal(server, #""delivery":"failed""#)
        let dismissed = try await verb(
          server, token: agent, ["dismiss", "--id", "1", "--reason", "a tester's device"])
        #expect(dismissed.end == .exited(0))
      }
    }
    try await withFakeTelegram { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 3 * hourSeconds + 120,
        telegram: telegram.settings(chats: [42])
      ) { server in
        try await waitForJournal(server, #""msg":"telegram: passed""#)
        #expect(telegram.messages.isEmpty)
      }
    }
  }
}

/// The message quotes the escalation that stands at its send, so one queued for the first would say the second's words
/// beside the second's own.
@Test func anEscalationMadeAgainBeforeItsMessageIsSentIsOneMessage() async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withFakeTelegram(sends: [(42, .serverError)]) { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 3 * hourSeconds, telegram: telegram.settings(chats: [42])
      ) { server in
        try await waitForTheStartPasses(server)
        for (count, reason) in [(1, "whose crash?"), (2, "and now?")] {
          try server.clock.advance(seconds: 1)
          try await must(server, token: agent, ["escalate", "--id", "1", "--reason", reason])
          _ = try await waitForSends(server, count)
        }
      }
    }
    try await withFakeTelegram { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 3 * hourSeconds + 120,
        telegram: telegram.settings(chats: [42])
      ) { server in
        try await waitForTheStartPasses(server)
        let messages = telegram.messages
        #expect(messages.count == 1, "\(messages)")
        #expect(messages.first?.text?.contains("and now?") == true, "\(messages)")
      }
    }
  }
}

@Test(arguments: [GetMeAnswer.unauthorized, .notFound])
func aTokenTelegramRefusesStopsServe(getMe: GetMeAnswer) async throws {
  try await withFakeTelegram(getMe: getMe) { telegram in
    try await withServer { server in
      let refused = try await server.run(
        ["serve"],
        environment: telegram.settings(chats: [42]).environment + ["LISTEN_ADDR=127.0.0.1:0"])
      #expect(refused.end == .exited(2))
      #expect(
        refused.stderr.contains("TELEGRAM_BOT_TOKEN is refused by Telegram"), "\(refused.stderr)")
      #expect(!refused.stderr.contains("123:fake"), "\(refused.stderr)")
    }
  }
}

@Test func aGetMeThatGetsNoAnswerIsJournaledAndServeRuns() async throws {
  try await withFolder { folder in
    try await withFakeTelegram(getMe: .none) { telegram in
      try await withServer(in: folder, telegram: telegram.settings(chats: [42])) { server in
        try await waitForTheStartPasses(server)
        let failed = try server.journal().filter { $0.contains(#""msg":"telegram: getMe failed""#) }
        #expect(!failed.isEmpty)
        #expect(try await server.send(.get, "/health").status == 200)
      }
    }
  }
}

/// The `telegram: sent` lines of serve's journal, each as `<chat> <delivery>`.
func sends(_ server: Server) throws -> [String] {
  struct Sent: Decodable {
    var msg: String
    var chat: Int64?
    var delivery: String?
  }
  return try server.journal().compactMap { line in
    let sent = try JSONDecoder().decode(Sent.self, from: Data(line.utf8))
    guard sent.msg == "telegram: sent", let chat = sent.chat, let delivery = sent.delivery else {
      return nil
    }
    return "\(chat) \(delivery)"
  }
}

/// The machine's time, in seconds, at which serve wrote its first journal line that holds `text`.
func journaledAt(_ server: Server, _ text: String) throws -> TimeInterval {
  struct Line: Decodable { var time: String }
  guard let line = try server.journal().first(where: { $0.contains(text) }) else {
    throw HarnessError(description: "no journal line holds \(text): \(try server.journal())")
  }
  let time = try JSONDecoder().decode(Line.self, from: Data(line.utf8)).time
  return try Date(time, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    .timeIntervalSince1970
}

/// Waits until serve's journal holds `count` sends, at most 20 s.
func waitForSends(_ server: Server, _ count: Int) async throws -> [String] {
  for _ in 0..<400 {
    let sent = try sends(server)
    if sent.count >= count {
      return sent
    }
    try await Task.sleep(for: .milliseconds(50))
  }
  throw HarnessError(description: "serve sent \(try sends(server)), not \(count) messages")
}

/// A 400 or a 403 ends a notification as the chat's refusal; a 500, a 429 or no answer leaves it, and the tick's sends
/// after it, to the claim's end, when it is sent again.
@Test func eachTelegramAnswerEndsOrKeepsItsNotification() async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    let chats: [Int64] = [1, 2, 3, 6]
    var seen: [[String]] = []
    let phases: [(minutes: Int64, sends: [(chat: Int64, answer: SendAnswer)], count: Int)] = [
      (0, [(1, .badRequest), (2, .blocked), (3, .serverError)], 3),
      (2, [(3, .tooManyRequests)], 1),
      (4, [(3, .none)], 1),
      (6, [], 2),
    ]
    for phase in phases {
      try await withFakeTelegram(sends: phase.sends) { telegram in
        try await withServer(
          in: folder, clockOffsetSeconds: 3 * hourSeconds + phase.minutes * 60,
          telegram: telegram.settings(chats: chats)
        ) { server in
          if phase.minutes == 0 {
            try await waitForTheStartPasses(server)
            try await must(server, token: agent, ["escalate", "--id", "1", "--reason", "whose?"])
          }
          seen.append(try await waitForSends(server, phase.count))
        }
      }
    }
    #expect(
      seen == [
        ["1 refused", "2 refused", "3 failed"], ["3 failed"], ["3 failed"],
        ["3 delivered", "6 delivered"],
      ])
  }
}

/// A redirect is an answer like any other failure: serve's client goes nowhere the answer names.
@Test func aRedirectTelegramAnswersIsFollowedNowhere() async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withFakeTelegram(sends: [(42, .redirected)]) { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 3 * hourSeconds, telegram: telegram.settings(chats: [42])
      ) { server in
        try await waitForTheStartPasses(server)
        try await must(server, token: agent, ["escalate", "--id", "1", "--reason", "whose?"])
        let sent = try await waitForSends(server, 1)
        #expect(sent == ["42 failed"])
        #expect(telegram.taken.map(\.method) == ["getMe", "sendMessage"])
      }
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

/// The `told` lines of serve's journal, each its finding and reason.
func toldLines(_ server: Server) throws -> [String] {
  try server.journal().filter { $0.contains(#""msg":"told""#) }
}

@Test func aFixADeployBroughtButCouldNotSettleIsToldToAPerson() async throws {
  let credentials = Credentials()
  var told: [String] = []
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
          told += try toldLines(server)
        }
      ),
      (16 * daySeconds, { server in told += try toldLines(server) }),
    ])
  #expect(told.count == 1, "\(told)")
  #expect(told.first?.contains(#""reason":"staleFix""#) == true, "\(told)")
}

@Test func aFixRegisteredAfterItsDeploysVerdictIsToldToAPerson() async throws {
  let credentials = Credentials()
  var told: [String] = []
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
      (9 * daySeconds, { server in told += try toldLines(server) }),
    ])
  #expect(told.count == 1, "\(told)")
  #expect(told.first?.contains(#""reason":"staleFix""#) == true, "\(told)")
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
    try await withFakeTelegram { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 2 * hourSeconds + 8 * daySeconds,
        telegram: telegram.settings(chats: [42])
      ) { server in
        try await waitForTheStartPasses(server)
        let message = try #require(try await waitForMessages(telegram, 1).first?.text)
        let asked = try await attention(server, token: await credentials.agent)
        let needs = try #require(asked.needs.first?.reasons.first?.unsettled)
        let brief = try await brief(server, token: await credentials.agent, "1")
        let held =
          "Deploys 3 and 4 held the commit, but their windows held unsymbolicated errors, any of which may be "
          + "the error it fixed: crashcart brief --id setup-shop names the missing symbol files."
        for (surface, text) in [
          ("Telegram", message), ("the attention tool", needs), ("the brief", brief),
        ] {
          #expect(text.contains(held), "\(surface): \(text)")
          #expect(!text.contains("Was it merged and released?"), "\(surface): \(text)")
        }
        // the log keeps what a person was told
        #expect(brief.contains("a person was told (staleFix). Deploys 3 and 4 held"), "\(brief)")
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

@Test func anEscalationsWordsAreCutInTelegramsMessage() async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withFakeTelegram { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 3 * hourSeconds,
        telegram: telegram.settings(chats: [42])
      ) { server in
        try await waitForTheStartPasses(server)
        // each 🧨 is two UTF-16 units: the cut falls on a character, never inside one
        let reason = "why " + String(repeating: "🧨", count: 2_000)
        let escalated = try await verb(
          server, token: agent, ["escalate", "--id", "1", "--reason", reason])
        #expect(escalated.end == .exited(0), "\(escalated.stdout)")
        let message = try #require(try await waitForMessages(telegram, 1).first?.text)
        let line = message.split(separator: "\n").first { $0.contains("why ") }
        let quoted = try #require(line)
        let words = String(quoted[try #require(quoted.range(of: "why ")).lowerBound...])
        #expect(words.hasSuffix("🧨…"), "\(words.suffix(8))")
        #expect(words.utf16.count <= 1_000, "\(words.utf16.count)")
        #expect(words.utf16.count >= 998, "\(words.utf16.count)")
        #expect(message.utf16.count < 4_096)
        #expect(message.contains("crashcart brief --id 1"))
        #expect(message.contains("Deploy 2's round 1 found it, on 4 installs. "), "\(message)")
      }
    }
  }
}

@Test func aTelegramThatSaysNothingFailsItsSendAtTheTimeLimitAndThePassesGoOn() async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withFakeNotifySocket(in: folder) { notify in
      try await withFakeTelegram(sends: [(7, .held), (42, .held)]) { telegram in
        try await withServer(
          in: folder, clockOffsetSeconds: 3 * hourSeconds,
          environment: ["NOTIFY_SOCKET=\(notify.path)"],
          telegram: telegram.settings(chats: [7, 42])
        ) { server in
          try await waitForTheStartPasses(server)
          let escalated = try await verb(
            server, token: agent, ["escalate", "--id", "1", "--reason", "whose crash is this?"])
          #expect(escalated.end == .exited(0))
          let sent = try await waitForSends(server, 1)
          // by serve's own lines: the command above may answer seconds after serve began the send
          let held =
            try journaledAt(server, #""msg":"telegram: sent""#)
            - journaledAt(server, #""msg":"told""#)
          // one send waits out the time limit; the other waits for its claim's end, not for a wait of its own
          #expect(sent.count == 1, "\(sent)")
          #expect(sent.first?.hasSuffix(" failed") == true, "\(sent)")
          #expect(held > 8, "\(held) s")
          let line = try server.journal().first { $0.contains(#""msg":"telegram: sent""#) }
          #expect(line?.contains("did not answer within 10") == true, "\(line ?? "")")
          #expect(line?.contains("123:fake") == false, "\(line ?? "")")
          #expect(telegram.messages.count == 1)
          try await waitForWatchdog(notify, notify.taken.count { $0 == "WATCHDOG=1" } + 1)
          #expect(try await server.send(.get, "/health").status == 200)
        }
      }
    }
  }
}
