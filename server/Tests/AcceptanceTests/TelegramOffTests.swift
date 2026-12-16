import CrashcartHarness
import Foundation
import Testing

private func lines(_ server: Server, msg: String) throws -> [String] {
  try server.journal().filter { $0.contains("\"msg\":\"\(msg)\"") }
}

@Test(arguments: [[], ["TELEGRAM_BOT_TOKEN=", "TELEGRAM_CHAT_IDS="]])
func serveStartsWithoutTelegramsSettingsAndSaysSoInOneLine(leftOutOrEmpty: [String]) async throws {
  try await withFolder { folder in
    try await withServer(in: folder, environment: leftOutOrEmpty, telegram: .off) { server in
      try await waitForTheStartPasses(server)
      let off = try lines(server, msg: "telegram: off")
      #expect(off.count == 1, "\(off)")
      for part in [#""level":"warning""#, "TELEGRAM_BOT_TOKEN", "TELEGRAM_CHAT_IDS"] {
        #expect(off.first?.contains(part) == true, "lacks \(part): \(off)")
      }
      #expect(try await server.send(.get, "/health").status == 200)
    }
  }
}

@Test func telegramOffIsANoticeOfTheAttentionToolUntilItIsSet() async throws {
  try await withFolder { folder in
    let agent = try await withServer(in: folder, telegram: .off) { server in
      let agent = try await createToken(server, "daily-agent")
      let answer = try await attention(server, token: agent)
      #expect(answer.notices.map(\.notice) == ["telegramOff"])
      #expect(!answer.about.noData)
      let detail = try #require(answer.notices.first?.detail)
      for part in [
        "TELEGRAM_BOT_TOKEN", "TELEGRAM_CHAT_IDS", "one message then says how many findings",
      ] {
        #expect(detail.contains(part), "\(detail)")
      }
      return agent
    }
    try await withServer(in: folder) { server in
      let notices = try await attention(server, token: agent).notices.map(\.notice)
      #expect(notices == [])
      #expect(try lines(server, msg: "telegram: off") == [])
    }
  }
}

/// The message that counts what was left untold, whole: a message for each would be dozens at once after a long time off.
private func countMessage(_ count: Int) -> String {
  (count == 1
    ? "crashcart: 1 finding needs a person, for a reason no message told when it came due. Read it in the "
    : "crashcart: \(count) findings need a person, each for a reason no message told when it came due. Read them in the ")
    + "attention tool's needs:\ncrashcart attention"
}

@Test func whatNeedsAPersonWhileTelegramIsOffIsInNeedsAndCountedInOneMessageOnceItIsOn()
  async throws
{
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withServer(in: folder, clockOffsetSeconds: 28 * hourSeconds, telegram: .off) {
      server in
      try await waitForTheStartPasses(server)
      let untold = try lines(server, msg: "untold")
      #expect(untold.count == 1, "\(untold)")
      #expect(untold.first?.contains(#""reason":"waiting""#) == true, "\(untold)")
      #expect(try lines(server, msg: "told") == [])
      #expect(try await attention(server, token: agent).reasons == ["waiting"])
      let brief = try await verb(server, token: agent, ["brief", "--id", "1"]).stdout
      #expect(brief.contains("no person was told (waiting): Telegram was off"), "\(brief)")
    }
    try await withFakeTelegram { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 29 * hourSeconds, telegram: telegram.settings(chats: [42])
      ) { server in
        try await waitForTheStartPasses(server)
        #expect(telegram.messages.map(\.text) == [countMessage(1)])
        #expect(try lines(server, msg: "told") == [])
        let together = try lines(server, msg: "told together")
        #expect(together.count == 1, "\(together)")
        #expect(together.first?.contains(#""findings":[1]"#) == true, "\(together)")
        #expect(try await attention(server, token: agent).reasons == ["waiting"])
        // what begins to need a person from now on is told on its own
        try await must(server, token: agent, ["escalate", "--id", "1", "--reason", "whose crash?"])
        let messages = try await waitForMessages(telegram, 2)
        #expect(messages.dropFirst().map(reasonNamed) == ["escalated"])
      }
    }
  }
}

/// Finds seven new errors, more than a tick sends messages, and leaves each untold while Telegram is off.
private func sevenLeftUntold(_ folder: URL) async throws -> String {
  let agent = try await newErrors(
    folder, exits: (0..<7).map { javaCrash(pid: Int32($0 + 1), message: "x", method: "m\($0)") })
  try await withServer(in: folder, clockOffsetSeconds: 28 * hourSeconds, telegram: .off) {
    server in
    try await waitForTheStartPasses(server)
    let untold = try lines(server, msg: "untold")
    guard untold.count == 7 else {
      throw HarnessError(description: "serve left untold \(untold), not seven findings")
    }
  }
  return agent
}

@Test func whatWasLeftUntoldIsCountedOnceForEachChatWithoutTheFindingsResolvedMeanwhile()
  async throws
{
  try await withFolder { folder in
    let agent = try await sevenLeftUntold(folder)
    try await withServer(in: folder, clockOffsetSeconds: 29 * hourSeconds, telegram: .off) {
      server in
      try await must(server, token: agent, ["dismiss", "--id", "1", "--reason", "a tester's"])
    }
    try await withFakeTelegram { telegram in
      for hour in [30, 31] as [Int64] {
        try await withServer(
          in: folder, clockOffsetSeconds: hour * hourSeconds,
          telegram: telegram.settings(chats: [7, 42])
        ) { server in
          try await waitForTheStartPasses(server)
          // the second start sends nothing more
          #expect(telegram.messages.map(\.chat) == [7, 42], "at hour \(hour)")
          #expect(telegram.messages.map(\.text) == [countMessage(6), countMessage(6)])
        }
      }
    }
  }
}

/// A count Telegram did not take is sent again as any message is, and counts what needs a person by then.
@Test func aCountTelegramDidNotTakeIsSentAgainAndCountsAnew() async throws {
  try await withFolder { folder in
    let agent = try await sevenLeftUntold(folder)
    try await withFakeTelegram(sends: [(42, .serverError)]) { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 29 * hourSeconds, telegram: telegram.settings(chats: [42])
      ) { server in
        #expect(try await waitForSends(server, 1) == ["42 failed"])
        #expect(telegram.messages.map(\.text) == [countMessage(7)])
        try await must(server, token: agent, ["dismiss", "--id", "1", "--reason", "a tester's"])
      }
    }
    try await withFakeTelegram { telegram in
      for minutes in [2, 4] as [Int64] {
        try await withServer(
          in: folder, clockOffsetSeconds: 29 * hourSeconds + minutes * 60,
          telegram: telegram.settings(chats: [42])
        ) { server in
          try await waitForTheStartPasses(server)
          #expect(
            telegram.messages.map(\.text) == [countMessage(6)], "\(minutes) minutes after the first"
          )
        }
      }
    }
  }
}

/// Telegram went off before it took the count: the findings are left untold again, and the next start with it on counts
/// them.
@Test func aCountLeftUnsentWhenTelegramGoesOffIsSentOnceItIsOnAgain() async throws {
  try await withFolder { folder in
    _ = try await sevenLeftUntold(folder)
    try await withFakeTelegram(sends: [(42, .serverError)]) { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 29 * hourSeconds, telegram: telegram.settings(chats: [42])
      ) { server in
        let sent = try await waitForSends(server, 1)
        #expect(sent == ["42 failed"])
      }
    }
    try await withServer(in: folder, clockOffsetSeconds: 30 * hourSeconds, telegram: .off) {
      server in
      try await waitForTheStartPasses(server)
      #expect(try lines(server, msg: "telegram: dropped").count == 7)
      #expect(try lines(server, msg: "untold").count == 7)
    }
    try await withFakeTelegram { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 31 * hourSeconds, telegram: telegram.settings(chats: [42])
      ) { server in
        try await waitForTheStartPasses(server)
        #expect(telegram.messages.map(\.text) == [countMessage(7)])
      }
    }
  }
}

/// No finding left untold still needs a person, at the start or by the time the count is sent again: nothing is sent.
@Test(arguments: [true, false])
func noCountIsSentWhereNothingLeftUntoldNeedsAPerson(isResolvedBeforeItIsOn: Bool) async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withServer(in: folder, clockOffsetSeconds: 28 * hourSeconds, telegram: .off) {
      server in
      try await waitForTheStartPasses(server)
      #expect(try lines(server, msg: "untold").count == 1)
      if isResolvedBeforeItIsOn {
        try await must(server, token: agent, ["dismiss", "--id", "1", "--reason", "a tester's"])
      }
    }
    if !isResolvedBeforeItIsOn {
      try await withFakeTelegram(sends: [(42, .serverError)]) { telegram in
        try await withServer(
          in: folder, clockOffsetSeconds: 29 * hourSeconds,
          telegram: telegram.settings(chats: [42])
        ) { server in
          #expect(try await waitForSends(server, 1) == ["42 failed"])
          try await must(server, token: agent, ["dismiss", "--id", "1", "--reason", "a tester's"])
        }
      }
    }
    try await withFakeTelegram { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 30 * hourSeconds, telegram: telegram.settings(chats: [42])
      ) { server in
        try await waitForTheStartPasses(server)
        #expect(telegram.messages == [])
        #expect(try lines(server, msg: "told together") == [])
        let passed = try lines(server, msg: "telegram: passed")
        #expect(passed.count == (isResolvedBeforeItIsOn ? 0 : 1), "\(passed)")
      }
    }
  }
}

/// A refusal ends the count as it ends any message, for every finding it counts.
@Test func aCountAChatRefusesIsNotSentAgain() async throws {
  try await withFolder { folder in
    _ = try await sevenLeftUntold(folder)
    try await withFakeTelegram(sends: [(42, .blocked)]) { telegram in
      for minutes in [0, 2] as [Int64] {
        try await withServer(
          in: folder, clockOffsetSeconds: 29 * hourSeconds + minutes * 60,
          telegram: telegram.settings(chats: [42])
        ) { server in
          try await waitForTheStartPasses(server)
          #expect(telegram.messages.map(\.text) == [countMessage(7)], "\(minutes) minutes on")
        }
      }
    }
  }
}

@Test func aFindingLeftUntoldForTwoReasonsIsCountedOnce() async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withServer(in: folder, clockOffsetSeconds: 2 * hourSeconds, telegram: .off) {
      server in
      try await must(server, token: agent, ["fix", "--id", "1", "--commit", c9])
      try await must(server, token: agent, ["escalate", "--id", "1", "--reason", "is it out?"])
    }
    try await withServer(in: folder, clockOffsetSeconds: 8 * daySeconds, telegram: .off) {
      server in
      try await waitForTheStartPasses(server)
      #expect(try await attention(server, token: agent).reasons == ["escalated", "staleFix"])
    }
    try await withFakeTelegram { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 8 * daySeconds + hourSeconds,
        telegram: telegram.settings(chats: [42])
      ) { server in
        try await waitForTheStartPasses(server)
        #expect(telegram.messages.map(\.text) == [countMessage(1)])
      }
    }
  }
}

/// A stale fix left untold is no one's to chase while a deploy that holds its commit watches, and was told to no one
/// when that deploy settles nothing.
@Test func aReasonLeftUntoldThatStandsAgainLaterIsCountedThen() async throws {
  let credentials = Credentials()
  try await withFolder { folder in
    let steps =
      findingOneOfTwo(credentials) { server in
        try await must(
          server, token: await credentials.agent, ["fix", "--id", "1", "--commit", c9])
      } + [
        (
          8 * daySeconds,
          { server in
            #expect(try lines(server, msg: "untold").count == 1)
            // fewer than MinSessions: 3.0 holds c9 and decides at its deadline without settling it
            try await registerRelease(server, ci: await credentials.ci, "3.0", [c9, c2])
            try await launches(server, key: await credentials.key, version: "3.0", count: 60)
          }
        )
      ]
    for (offset, step) in steps {
      try await withServer(in: folder, clockOffsetSeconds: offset, telegram: .off) { server in
        try await waitForTheStartPasses(server)
        try await step(server)
      }
    }
    try await withFakeTelegram { telegram in
      for (days, sent) in [(9, []), (23, [countMessage(1)])] as [(Int64, [String])] {
        try await withServer(
          in: folder, clockOffsetSeconds: days * daySeconds,
          telegram: telegram.settings(chats: [42])
        ) { server in
          try await waitForTheStartPasses(server)
          #expect(telegram.messages.map(\.text) == sent, "at day \(days)")
        }
      }
    }
  }
}

/// The same of a message Telegram did not take before it went off: kept, those of a long outage would all be sent at
/// once, months old. A chat that took its message makes the finding's log right as it is; one that refused it does not.
@Test(
  arguments: [
    ([42], [(42, .serverError)], true),
    ([7, 42], [(42, .serverError)], false),
    ([7, 42], [(7, .blocked), (42, .serverError)], true),
  ] as [(chats: [Int64], sends: [(chat: Int64, answer: SendAnswer)], isUntold: Bool)])
func aMessageLeftUnsentWhenTelegramGoesOffIsDroppedAndUntoldUnlessAnotherChatTookIt(
  chats: [Int64], sends: [(chat: Int64, answer: SendAnswer)], isUntold: Bool
) async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withFakeTelegram(sends: sends) { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 3 * hourSeconds, telegram: telegram.settings(chats: chats)
      ) { server in
        try await waitForTheStartPasses(server)
        try await must(server, token: agent, ["escalate", "--id", "1", "--reason", "whose crash?"])
        _ = try await waitForSends(server, chats.count)
      }
    }
    try await withServer(in: folder, clockOffsetSeconds: 4 * hourSeconds, telegram: .off) {
      server in
      try await waitForTheStartPasses(server)
      let dropped = try lines(server, msg: "telegram: dropped")
      #expect(dropped.count == 1, "\(dropped)")
      #expect(dropped.first?.contains(#""chat":42"#) == true, "\(dropped)")
      #expect(try lines(server, msg: "untold").count == (isUntold ? 1 : 0))
      let brief = try await verb(server, token: agent, ["brief", "--id", "1"]).stdout
      #expect(brief.contains("no person was told (escalated)") == isUntold, "\(brief)")
      #expect(try await attention(server, token: agent).reasons == ["escalated"])
    }
    try await withFakeTelegram { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 5 * hourSeconds, telegram: telegram.settings(chats: [42])
      ) { server in
        try await waitForTheStartPasses(server)
        let count = isUntold ? [countMessage(1)] : []
        #expect(telegram.messages.map(\.text) == count)
        // the message of the time before would stand ahead of the new escalation's
        try server.clock.advance(seconds: 1)
        try await must(server, token: agent, ["escalate", "--id", "1", "--reason", "and now?"])
        let messages = try await waitForMessages(telegram, count.count + 1)
        #expect(messages.count == count.count + 1, "\(messages)")
        #expect(messages.last?.text?.contains("and now?") == true, "\(messages)")
      }
    }
  }
}

/// The finding was reopened since the message: an untold entry of the old wait would end the new one before it is due.
@Test func aMessageDroppedForAReasonThatPassedEndsNoLaterOccasionOfIt() async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withFakeTelegram(sends: [(42, .serverError)]) { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 28 * hourSeconds, telegram: telegram.settings(chats: [42])
      ) { server in
        #expect(try await waitForSends(server, 1) == ["42 failed"])
        try server.clock.advance(seconds: 1)
        try await must(server, token: agent, ["dismiss", "--id", "1", "--reason", "a tester's"])
        try await must(server, token: agent, ["reopen", "--id", "1", "--reason", "a user's too"])
      }
    }
    try await withServer(in: folder, clockOffsetSeconds: 29 * hourSeconds, telegram: .off) {
      server in
      try await waitForTheStartPasses(server)
      #expect(try lines(server, msg: "telegram: dropped").count == 1)
      #expect(try lines(server, msg: "untold") == [])
    }
    try await withFakeTelegram { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 54 * hourSeconds, telegram: telegram.settings(chats: [42])
      ) { _ in
        let messages = try await waitForMessages(telegram, 1)
        #expect(messages.map(reasonNamed) == ["waiting"])
      }
    }
  }
}

/// The message of an escalation waits for chat 42 when 42 is taken out of the settings. It is untold only where no chat
/// took it and no chat still set is to take it: 7 took it, is to take it now, or refused it.
@Test(
  arguments: [
    (.delivered, [7], [], false), (.delivered, [9], [], false),
    (.serverError, [7], ["7 escalated"], false), (.blocked, [7], ["7 " + countMessage(1)], true),
  ] as [(chat7: SendAnswer, nowSet: [Int64], sentNow: [String], isUntold: Bool)])
func aMessageQueuedForAChatTakenOutOfTheSettingsIsDroppedAndCountedInOneLine(
  chat7: SendAnswer, nowSet: [Int64], sentNow: [String], isUntold: Bool
) async throws {
  try await withFolder { folder in
    let agent = try await findingOne(folder)
    try await withFakeTelegram(sends: [(7, chat7), (42, .serverError)]) { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 3 * hourSeconds,
        telegram: telegram.settings(chats: [7, 42])
      ) { server in
        try await waitForTheStartPasses(server)
        try await must(server, token: agent, ["escalate", "--id", "1", "--reason", "whose crash?"])
        // the first send that fails ends the tick, with 42's message queued in either case
        _ = try await waitForSends(server, chat7 == .serverError ? 1 : 2)
      }
    }
    try await withFakeTelegram { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 3 * hourSeconds + 120,
        telegram: telegram.settings(chats: nowSet)
      ) { server in
        try await waitForTheStartPasses(server)
        let sent = telegram.messages.map { "\($0.chat ?? 0) \(reasonNamed($0))" }
        #expect(sent == sentNow)
        let dropped = try lines(server, msg: "telegram: dropped for chats taken out")
        #expect(dropped.count == 1, "\(dropped)")
        for part in [#""count":1"#, #""chats":[42]"#] {
          #expect(dropped.first?.contains(part) == true, "lacks \(part): \(dropped)")
        }
        #expect(try lines(server, msg: "untold").count == (isUntold ? 1 : 0))
        let naming = try server.journal().filter { $0.contains("123:fake") }
        #expect(naming == [], "a line names the token")
      }
    }
  }
}

/// Every chat was replaced before one took a message: the log must not say that a person was told, and the chats now
/// set are told how many findings wait.
@Test func whatOnlyChatsTakenOutWereToTakeIsLeftUntoldAndCountedToTheChatsNowSet() async throws {
  try await withFolder { folder in
    let agent = try await newErrors(
      folder, exits: (0..<3).map { javaCrash(pid: Int32($0 + 1), message: "x", method: "m\($0)") })
    try await withFakeTelegram(sends: [(42, .serverError)]) { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 28 * hourSeconds, telegram: telegram.settings(chats: [42])
      ) { server in
        let sent = try await waitForSends(server, 1)
        #expect(sent == ["42 failed"])
      }
    }
    try await withFakeTelegram { telegram in
      try await withServer(
        in: folder, clockOffsetSeconds: 28 * hourSeconds + 120,
        telegram: telegram.settings(chats: [7])
      ) { server in
        try await waitForTheStartPasses(server)
        #expect(telegram.messages.map(\.chat) == [7])
        #expect(telegram.messages.map(\.text) == [countMessage(3)])
        let dropped = try lines(server, msg: "telegram: dropped for chats taken out")
        #expect(dropped.count == 1, "\(dropped)")
        #expect(dropped.first?.contains(#""count":3"#) == true, "\(dropped)")
        #expect(try lines(server, msg: "untold").count == 3)
        let brief = try await verb(server, token: agent, ["brief", "--id", "1"]).stdout
        #expect(brief.contains("no person was told (waiting)"), "\(brief)")
      }
    }
  }
}
