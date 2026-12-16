import CrashcartWire
import Domain
import Findings
import Foundation
import Journal
import Outbound
import Service
import Store

/// Telegram's Bot API, which tells a person what the attention tool answers one who asks: its send slot is this
/// actor, so one notification is on the wire at a time.
actor Telegram {
  let token: String
  let api: URL
  let chats: [Int64]

  init(token: String, api: URL, chats: [Int64]) {
    self.token = token
    self.api = api
    self.chats = chats
  }

  /// Asks getMe who the bot is: a token Telegram refuses stops serve, as nothing would ever be delivered; a getMe
  /// that gets no answer is journaled, and the sends retry.
  func checkToken() async throws {
    struct Me: Decodable {
      struct Bot: Decodable {
        var username: String?
      }
      var result: Bot?
    }
    switch await call("getMe", body: nil) {
    case .success(let response) where response.status == 200:
      let me = try? JSONDecoder().decode(Me.self, from: response.body)
      journal(TelegramOn(bot: me?.result?.username ?? "", chats: chats.count))
    case .success(let response) where response.status == 401 || response.status == 404:
      throw Mistake(
        words:
          "TELEGRAM_BOT_TOKEN is refused by Telegram (getMe answered \(response.status)): give the token "
          + "BotFather printed")
    case .success(let response):
      journal(TelegramGetMeFailed(error: "getMe answered \(response.status)"))
    case .failure(let error):
      journal(TelegramGetMeFailed(error: words(error)))
    }
  }

  /// Sends `text` to `chat`: a 403 says the chat blocked or removed the bot, a 400 that Telegram refuses the chat or the
  /// message, which sending again does not change.
  func send(_ text: String, to chat: Int64) async -> (Delivery, cause: String?) {
    struct Message: Encodable {
      var chatID: Int64
      var text: String

      enum CodingKeys: String, CodingKey {
        case text
        case chatID = "chat_id"
      }
    }
    let body: Data
    do {
      body = try OneRPCWire.encoder.encode(Message(chatID: chat, text: text))
    } catch {
      preconditionFailure("a number and a string always encode: \(error)")
    }
    switch await call("sendMessage", body: body) {
    case .success(let response) where response.status == 200:
      return (.delivered, nil)
    case .success(let response) where response.status == 403 || response.status == 400:
      return (.refused, "sendMessage answered \(response.status)")
    case .success(let response):
      return (.failed, "sendMessage answered \(response.status)")
    case .failure(let error):
      return (.failed, words(error))
    }
  }

  private func call(_ method: String, body: Data?) async -> Result<OutboundResponse, OutboundError>
  {
    let url = api.appending(path: "bot\(token)/\(method)")
    do {
      return .success(
        try await Outbound.send(
          OutboundRequest(
            method: .post, url: url, headers: [(name: "Content-Type", value: "application/json")],
            body: body ?? Data("{}".utf8)), timeout: .seconds(10), answerLimit: 64 << 10))
    } catch {
      return .failure(error)
    }
  }

  /// The error without the token, which the URL holds.
  private func words(_ error: OutboundError) -> String {
    error.description.replacingOccurrences(of: token, with: "<TELEGRAM_BOT_TOKEN>")
  }
}

/// The most UTF-16 units of an agent's escalation a message quotes: Telegram takes 4,096 of a message.
let maxQuotedReason = 1_000

func telegramText(_ message: ClaimedMessage) -> String {
  switch message {
  case .oneReason(let notification): telegramText(notification)
  // a finding left untold for two reasons is one
  case .countOfLeftUntold(let notifications, _):
    telegramText(countOfLeftUntold: Set(notifications.map(\.finding.rawValue)).sorted().count)
  }
}

/// What a person reads of the findings once left untold: how many still need a person, and where they are.
func telegramText(countOfLeftUntold count: Int) -> String {
  let (needs, them) =
    count == 1
    ? ("1 finding needs a person, for a reason", "it")
    : ("\(count) findings need a person, each for a reason", "them")
  return
    "crashcart: \(needs) no message told when it came due. Read \(them) in the attention tool's needs:\n"
    + "crashcart attention"
}

/// What a person reads: the finding, its project and subject, and why they are told.
func telegramText(_ notification: DueNotification) -> String {
  let subject =
    switch notification.evidence.subject {
    case .group(let group, let rule): "\(rule.rawValue) of group \(group.rawValue)"
    case .crashRate: "crashRate"
    }
  let why: String
  switch notification.reason {
  case .escalated:
    why = "An agent escalated it: \(cutToUTF16(notification.escalation?.reason ?? ""))"
  case .waiting:
    why = "It has been open over \(agentWait / 3_600_000_000) hours, and no agent took it."
  case .staleFix:
    let commit =
      if case .fixed(let commit, _, _) = notification.state { " " + commit.rawValue } else { "" }
    why =
      "It was declared fixed by\(commit) over \(fixStaleAfter / 86_400_000_000) days ago, and no deploy has "
      + "verified or reopened it. \(unsettledFixWords(notification.unsettled, project: notification.project))"
  }
  let found =
    if case .regression(_, let deploy, _, let round) = notification.evidence {
      "Deploy \(deploy.rawValue)'s round \(round.number) found it, on \(installsWords(round.installs)). "
    } else { "" }
  // an agent's words and a project's name, as every surface shows them
  return withoutActingCharacters(
    "crashcart: finding \(notification.finding.rawValue) of \(notification.project) (\(subject)) needs a person. "
      + "\(found)\(why)\ncrashcart brief --id \(notification.finding.rawValue)")
}

/// `text` cut to at most `maxQuotedReason` UTF-16 units on a character's boundary.
func cutToUTF16(_ text: String) -> String {
  guard text.utf16.count > maxQuotedReason else { return text }
  var kept = ""
  for character in text {
    guard kept.utf16.count + character.utf16.count < maxQuotedReason else { break }
    kept.append(character)
  }
  return kept + "…"
}

/// Tells a person of each reason due through Telegram, or, while it is off (nil), logs each as untold.
func personPass(_ service: Service, telegram: Telegram?) async {
  do {
    if let telegram {
      try await tell(service, telegram: telegram)
    } else {
      try await leaveUntold(service)
    }
  } catch is CancellationError {
    return
  } catch {
    journal(PersonStopped(error: String(describing: error)))
  }
}

/// Tells a person of each reason due, then sends each notification due through Telegram.
private func tell(_ service: Service, telegram: Telegram) async throws {
  let told = try await service.tellDue(chats: telegram.chats, now: now())
  if !told.dropped.isEmpty {
    journal(
      TelegramDroppedForChatsTakenOut(
        count: told.dropped.count, chats: Set(told.dropped.map(\.chat)).sorted()))
  }
  journalUntold(told.untold)
  if !told.counted.isEmpty {
    journal(
      ToldTogether(findings: Set(told.counted.map(\.finding.rawValue)).sorted()))
  }
  for one in told.alone {
    journal(ToldLine(finding: one.finding.rawValue, project: one.project, reason: one.reason))
  }
  let claimed = try await service.claimNotifications(now: now())
  for notification in claimed.passed {
    journal(
      TelegramPassed(
        notification: notification.id, chat: notification.chat,
        finding: notification.finding.rawValue,
        reason: notification.reason))
  }
  for message in claimed.send {
    let (delivery, cause) = await telegram.send(telegramText(message), to: message.chat)
    try await service.record(delivery, of: message, now: now())
    journal(
      TelegramSent(
        notifications: message.notifications.map(\.id), chat: message.chat, delivery: delivery,
        error: cause))
    // Telegram is down or slow: the rest wait for their claim to end rather than hold the tick
    if delivery == .failed {
      return
    }
  }
}

/// Logs each reason due as untold, and deletes each notification left unsent from a time Telegram was on.
private func leaveUntold(_ service: Service) async throws {
  let left = try await service.leaveDueUntold(now: now())
  for notification in left.dropped {
    journal(
      TelegramDropped(
        notification: notification.id, chat: notification.chat,
        finding: notification.finding.rawValue, reason: notification.reason))
  }
  journalUntold(left.reasons)
}

private func journalUntold(_ reasons: [DueReason]) {
  for untold in reasons {
    journal(
      UntoldLine(finding: untold.finding.rawValue, project: untold.project, reason: untold.reason))
  }
}

struct TelegramOn: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "telegram: on"
  var bot: String
  var chats: Int
}

/// serve started with neither of Telegram's settings.
struct TelegramOff: JournalEvent {
  var level: JournalLevel { .warning }
  var msg = "telegram: off"
  var detail =
    "no finding reaches a person through Telegram: crashcart attention lists what needs one. Give "
    + "TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_IDS in serve's environment and restart it to turn Telegram on"
}

struct TelegramGetMeFailed: JournalEvent {
  var level: JournalLevel { .error }
  var msg = "telegram: getMe failed"
  var error: String
}

struct ToldLine: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "told"
  var finding: Int64
  var project: String
  var reason: PersonReason
}

/// A person is told of the findings left untold before, in one message that counts them.
struct ToldTogether: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "told together"
  var findings: [Int64]
}

/// No person is told of a reason, as Telegram is off, or no chat took the message before those it still waited for were
/// taken out of the settings: the attention tool's needs hold it while it stands.
struct UntoldLine: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "untold"
  var finding: Int64
  var project: String
  var reason: PersonReason
}

struct TelegramSent: JournalEvent {
  var level: JournalLevel {
    switch delivery {
    case .delivered: .info
    case .refused: .warning
    case .failed: .error
    }
  }
  var msg = "telegram: sent"
  /// The notifications the message tells of: more than one in a count of findings left untold.
  var notifications: [Int64]
  var chat: Int64
  var delivery: Delivery
  var error: String?
}

/// A notification deleted unsent: the finding moved and its reason no longer stands.
struct TelegramPassed: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "telegram: passed"
  var notification: Int64
  var chat: Int64
  var finding: Int64
  var reason: PersonReason
}

/// A notification deleted unsent as Telegram is off: it was queued while Telegram was on, and neither delivered nor
/// refused.
struct TelegramDropped: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "telegram: dropped"
  var notification: Int64
  var chat: Int64
  var finding: Int64
  var reason: PersonReason
}

/// Notifications deleted unsent as TELEGRAM_CHAT_IDS no longer names their chats: how many, and the chats.
struct TelegramDroppedForChatsTakenOut: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "telegram: dropped for chats taken out"
  var count: Int
  var chats: [Int64]
}

/// The database failed: the pass ends, and the next tells again.
struct PersonStopped: JournalEvent {
  var level: JournalLevel { .error }
  var msg = "person: stopped"
  var error: String
}
