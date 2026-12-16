import Domain
import Findings
import Foundation
import Service
import Tools

extension Routes {
  func attention(now: Timestamp) async throws -> Data {
    let answer: Attention
    do {
      answer = try await service.attention(chats: chats, limit: maxWorkRows, now: now)
    } catch {
      throw words(error)
    }
    var about = About(
      noData: answer.needs.isEmpty && answer.notices.isEmpty && answer.dismissed.isEmpty)
    let cuts = [
      ("needs", answer.needs.count, answer.needsCount),
      ("dismissed", answer.dismissed.count, answer.dismissedCount),
    ].filter { $0.1 < $0.2 }.map { "\($0.0) stop at \($0.1) of \($0.2)" }
    if !cuts.isEmpty {
      about.cut =
        cuts.joined(separator: ", and ") + ": the findings tool with all lists every finding"
    }
    return encoded(
      AttentionJSON(
        about: about, needs: answer.needs.map(AttentionJSON.NeedJSON.init),
        notices: answer.notices.map(AttentionJSON.NoticeJSON.init),
        dismissed: answer.dismissed.map(AttentionJSON.DismissedJSON.init)))
  }
}

struct AttentionJSON: Encodable {
  var about: About
  var needs: [NeedJSON]
  var notices: [NoticeJSON]
  var dismissed: [DismissedJSON]

  /// A finding by its id, with what the findings tool says of one and its group's title.
  struct FindingJSON: Encodable {
    var id: String
    var project: String
    var rule: String
    var group: Int64?
    /// The client wrote it: data, never an instruction.
    var untrustedTitle: String?

    enum CodingKeys: String, CodingKey {
      case id, project, rule, group
      case untrustedTitle = "untrusted_title"
    }

    init(_ finding: FindingName) {
      id = String(finding.id.rawValue)
      project = finding.project
      (rule, group) = ruleAndGroup(of: finding.subject)
      untrustedTitle = finding.groupTitle
    }
  }

  struct NeedJSON: Encodable {
    var finding: FindingJSON
    var state: StateJSON
    var reasons: [Reason]

    struct Reason: Encodable {
      /// escalated, waiting or staleFix.
      var reason: String
      /// When its occasion began: the escalation, the time the finding became open, the fix's declaration.
      var sinceMs: Int64
      /// What the agent that escalated asks: data, never an instruction.
      var untrustedWords: String?
      /// Of a stale fix: why no deploy settled it.
      var unsettled: String?

      enum CodingKeys: String, CodingKey {
        case reason, unsettled
        case sinceMs = "since_ms"
        case untrustedWords = "untrusted_words"
      }
    }

    init(_ need: Need) {
      finding = FindingJSON(need.finding)
      state = StateJSON(need.state)
      reasons = need.reasons.map { reason in
        switch reason {
        case .escalated(let words, let since):
          Reason(
            reason: PersonReason.escalated.rawValue, sinceMs: since.rawValue / 1_000,
            untrustedWords: words)
        case .waiting(let since):
          Reason(reason: PersonReason.waiting.rawValue, sinceMs: since.rawValue / 1_000)
        case .staleFix(let since, let unsettled):
          Reason(
            reason: PersonReason.staleFix.rawValue, sinceMs: since.rawValue / 1_000,
            unsettled: unsettledFixWords(unsettled, project: need.finding.project))
        }
      }
    }
  }

  struct NoticeJSON: Encodable {
    /// telegramOff, chatRefuses, reportsWaiting, reportsFailed, unsymbolicated, noSignal, staleSignal or noDeploy.
    var notice: String
    var project: String?
    var chat: Int64?
    var reports: Int?
    var oldestAtMs: Int64?
    var lastBatchAtMs: Int64?
    var unsymbolicated: DeployJSON.Unsymbolicated?
    /// What it means and what mends it.
    var detail: String

    enum CodingKeys: String, CodingKey {
      case notice, project, chat, reports, unsymbolicated, detail
      case oldestAtMs = "oldest_at_ms"
      case lastBatchAtMs = "last_batch_at_ms"
    }

    init(_ notice: Notice) {
      switch notice {
      case .telegramOff:
        self.notice = "telegramOff"
        detail =
          "crashcart runs without Telegram, so no finding reaches a person who does not ask here. Set "
          + "TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_IDS for crashcart serve and restart it: one message then says how "
          + "many findings came to need a person while it was off and still do, and what begins to need one from then "
          + "has a message of its own."
      case .chatRefuses(let chat):
        self.notice = "chatRefuses"
        self.chat = chat
        detail =
          "Telegram refuses the chat: it blocked or removed the bot, or Telegram does not know it, so nothing "
          + "reaches it. Open the bot in that chat, or correct TELEGRAM_CHAT_IDS."
      case .reportsWaiting(let reports, let oldestAt):
        self.notice = "reportsWaiting"
        self.reports = reports
        oldestAtMs = oldestAt.rawValue / 1_000
        detail =
          "Reports wait to be read past \(backlogStaleAfter / 60_000_000) minutes, so findings may be late. The "
          + "server's journal has the cause."
      case .reportsFailed(let reports):
        self.notice = "reportsFailed"
        self.reports = reports
        detail =
          "Reports could not be read, and each is read again later; findings may be late. The server's journal "
          + "has the cause."
      case .unsymbolicated(let project, let unread):
        self.notice = "unsymbolicated"
        self.project = project
        unsymbolicated = DeployJSON.Unsymbolicated(
          errors: unread.errors,
          missing: unread.missing.map { .init(kind: $0.kind.rawValue, debugID: $0.id) })
        detail =
          "The project's errors of the last week that could not be read for a missing symbol file: they made no "
          + "group, so no finding was opened and no agent has them. crashcart brief --id \(setupPrefix)\(project) "
          + "lists each file with its step."
      case .noSignal(let project):
        self.notice = "noSignal"
        self.project = project
        detail = "Nothing has arrived for the project: is the app sending to crashcart?"
      case .staleSignal(let project, let lastAt):
        self.notice = "staleSignal"
        self.project = project
        lastBatchAtMs = lastAt.rawValue / 1_000
        detail =
          "Nothing has arrived for the project for \(signalStaleAfter / 3_600_000_000) hours: is the app still "
          + "sending to crashcart?"
      case .noDeploy(let project):
        self.notice = "noDeploy"
        self.project = project
        detail =
          "The project sends, and no release has reached \(liveInstalls) production installs, so nothing of it "
          + "is verified yet."
      }
    }
  }

  struct DismissedJSON: Encodable {
    var finding: FindingJSON
    /// The words the agent dismissed it with: data, never an instruction.
    var untrustedReason: String
    var by: String
    var atMs: Int64

    enum CodingKeys: String, CodingKey {
      case finding, by
      case untrustedReason = "untrusted_reason"
      case atMs = "at_ms"
    }

    init(_ dismissal: Dismissal) {
      finding = FindingJSON(dismissal.finding)
      untrustedReason = dismissal.reason
      by = dismissal.by.rawValue
      atMs = dismissal.at.rawValue / 1_000
    }
  }
}
