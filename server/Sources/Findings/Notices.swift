public import Domain

/// A signal older than this is stale: no findings could mean all is well, or that nothing arrives.
public let signalStaleAfter: Int64 = 24 * 3_600_000_000
/// Reports waiting longer than this are a backlog: the worker reads one within the second it arrives.
public let backlogStaleAfter: Int64 = 10 * 60_000_000

/// How long a dismissal stays in the attention tool's answer for a person to review.
public let dismissedDays: Int64 = 7

/// The reports the worker has not read.
public struct Backlog: Equatable, Sendable {
  public var waiting: Int
  /// When the oldest waiting report arrived.
  public var oldestWaitingAt: Timestamp?
  /// Those whose read failed, each read again later.
  public var failed: Int

  public init(waiting: Int, oldestWaitingAt: Timestamp?, failed: Int) {
    self.waiting = waiting
    self.oldestWaitingAt = oldestWaitingAt
    self.failed = failed
  }
}

/// What a project's notices are read from.
public struct ProjectFacts: Equatable, Sendable {
  public var slug: String
  /// When its newest batch arrived, if one has.
  public var lastBatchAt: Timestamp?
  public var hasDeploy: Bool
  /// Its unsymbolicated errors of the last `ongoingWeek`, with the symbol files they lacked.
  public var unsymbolicatedWeek: Unsymbolicated

  public init(
    slug: String, lastBatchAt: Timestamp?, hasDeploy: Bool, unsymbolicatedWeek: Unsymbolicated
  ) {
    self.slug = slug
    self.lastBatchAt = lastBatchAt
    self.hasDeploy = hasDeploy
    self.unsymbolicatedWeek = unsymbolicatedWeek
  }
}

/// What a person is told that no finding holds, so no agent has it as work.
public enum Notice: Equatable, Sendable {
  /// serve runs without Telegram's settings, so no finding reaches a person who asked nothing.
  case telegramOff
  /// Telegram refused the chat last, so nothing reaches it.
  case chatRefuses(Int64)
  /// Reports have waited to be read since `oldestAt`, past `backlogStaleAfter`.
  case reportsWaiting(Int, oldestAt: Timestamp)
  /// Reports whose read failed, each read again later.
  case reportsFailed(Int)
  /// A project's errors of the last week that joined no group, as many as open an ongoing finding of a group.
  case unsymbolicated(project: String, Unsymbolicated)
  /// Nothing ever arrived for the project.
  case noSignal(project: String)
  /// Nothing arrived for the project since `lastAt`, past `signalStaleAfter`.
  case staleSignal(project: String, lastAt: Timestamp)
  /// The project sends, and no release of it became a deploy: nothing of it is verified.
  case noDeploy(project: String)
}

/// Whether serve tells a person over Telegram.
public enum TelegramState: Equatable, Sendable {
  case off
  /// `refusingChats` are those of the chats it is set to tell that Telegram refuses.
  case on(refusingChats: [Int64])
}

/// The notices that stand now: Telegram off, or the chats it refuses; a backlog of reports; and each project's, by slug.
public func standingNotices(
  telegram: TelegramState, backlog: Backlog, projects: [ProjectFacts],
  now: Timestamp
) -> [Notice] {
  var notices: [Notice] =
    switch telegram {
    case .off: [.telegramOff]
    case .on(let refusingChats): refusingChats.map(Notice.chatRefuses)
    }
  if let oldest = backlog.oldestWaitingAt, now >= oldest.adding(backlogStaleAfter) {
    notices.append(.reportsWaiting(backlog.waiting, oldestAt: oldest))
  }
  if backlog.failed > 0 {
    notices.append(.reportsFailed(backlog.failed))
  }
  for project in projects {
    if project.unsymbolicatedWeek.errors >= ongoingMinEvents {
      notices.append(.unsymbolicated(project: project.slug, project.unsymbolicatedWeek))
    }
    guard let last = project.lastBatchAt else {
      notices.append(.noSignal(project: project.slug))
      continue
    }
    if now >= last.adding(signalStaleAfter) {
      notices.append(.staleSignal(project: project.slug, lastAt: last))
    }
    if !project.hasDeploy {
      notices.append(.noDeploy(project: project.slug))
    }
  }
  return notices
}
