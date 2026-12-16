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
      for setting in ["TELEGRAM_BOT_TOKEN", "TELEGRAM_CHAT_IDS"] {
        #expect(detail.contains(setting), "\(detail)")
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

/// An old message at the start of a Telegram just turned on would be one of dozens: an open finding waits until an
/// agent moves it.
@Test func whatNeedsAPersonWhileTelegramIsOffIsInNeedsAndIsNotSentOnceItIsOn() async throws {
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
        #expect(try await attention(server, token: agent).reasons == ["waiting"])
        // what begins to need a person from now on is told: a message of the time before would stand ahead of it
        try await must(server, token: agent, ["escalate", "--id", "1", "--reason", "whose crash?"])
        let messages = try await waitForMessages(telegram, 1)
        #expect(messages.map(reasonNamed) == ["escalated"])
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
        // a message of the time before would stand ahead of the new escalation's
        try await must(server, token: agent, ["escalate", "--id", "1", "--reason", "and now?"])
        let messages = try await waitForMessages(telegram, 1)
        #expect(messages.count == 1, "\(messages)")
        #expect(messages.first?.text?.contains("and now?") == true, "\(messages)")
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
