public import Domain
import Grouping
import Store

public struct GroupRow: Equatable, Sendable {
  public var id: GroupID
  /// The client's exception and message.
  public var title: String
  /// A crash, a hang or a logged error.
  public var outcome: Outcome
  public var events: Int
  public var installs: GroupInstalls
  public var firstMilliseconds: Int64
  public var lastMilliseconds: Int64
}

public struct EventsAnswer: Equatable, Sendable {
  public var events: [GroupEvent]
  /// The answer stopped at its limit: the next page is below its last id.
  public var isCut: Bool
}

/// An error that joined no group, with the symbol files its deciding frames lacked when it was read.
public struct UnsymbolicatedEvent: Equatable, Sendable {
  public var event: GroupEvent
  public var lacked: [DebugID]
}

public struct UnsymbolicatedEventsAnswer: Equatable, Sendable {
  public var events: [UnsymbolicatedEvent]
  /// The id the next page is below, when the answer stopped at its limit.
  public var cutBelow: ReportID?
}

extension Service {
  /// The project's unsymbolicated errors in the window below `beforeID`, newest first, of at most `limit` reports
  /// read.
  public func unsymbolicatedEvents(
    slug: String, window: Window, beforeID: ReportID?, limit: Int
  ) async throws(QueryRefusal) -> UnsymbolicatedEventsAnswer {
    let rows = try await query { tx in
      try tx.ungroupedErrors(
        project: try existing(slug, tx), from: window.keptFrom, to: window.to, beforeID: beforeID,
        limit: limit + 1)
    }
    let page = rows.prefix(limit)
    return UnsymbolicatedEventsAnswer(
      events: page.compactMap { row in
        // as it was read: a binary declared symbol-less since then lacked its file then
        guard case .done(let resolved) = row.symbolication,
          case .unsymbolicated(let missing) = grouped(
            resolved, appBinaries: row.appBinaries, symbolless: [])
        else { return nil }
        return UnsymbolicatedEvent(event: row.event, lacked: missing)
      }, cutBelow: rows.count > limit ? page.last?.event.id : nil)
  }

  /// The project's groups with events in the window, most events first.
  public func groups(slug: String, window: Window) async throws(QueryRefusal) -> [GroupRow] {
    try await query { tx in
      let project = try existing(slug, tx)
      return try tx.groupCounts(
        project: project, fromMinute: window.keptFrom.minute, toMinute: window.to.minute
      ).map { count in
        GroupRow(
          id: count.id, title: count.title, outcome: count.outcome, events: count.events,
          installs: try tx.groupInstalls(
            count.id, fromHour: window.keptFrom.hour, toHour: window.to.hour),
          firstMilliseconds: count.firstMinute * 60_000, lastMilliseconds: count.lastMinute * 60_000
        )
      }
    }
  }

  /// A group's events by hour.
  public func groupHours(slug: String, group: GroupID, window: Window) async throws(QueryRefusal)
    -> [GroupHour]
  {
    try await query { tx in
      try requireGroup(group, of: try existing(slug, tx), slug: slug, tx)
      return try tx.groupHours(
        group, fromMinute: window.keptFrom.minute, toMinute: window.to.minute)
    }
  }

  /// A project's sessions and crashed sessions by hour.
  public func sessionHours(slug: String, window: Window) async throws(QueryRefusal)
    -> [SessionHour]
  {
    try await query { tx in
      try tx.sessionHours(
        project: try existing(slug, tx), fromMinute: window.keptFrom.minute,
        toMinute: window.to.minute)
    }
  }

  /// A group's reports in the window below `beforeID`, newest first, at most `limit`.
  public func events(
    slug: String, group: GroupID, window: Window, beforeID: ReportID?, limit: Int
  ) async throws(QueryRefusal) -> EventsAnswer {
    let events = try await query { tx in
      try requireGroup(group, of: try existing(slug, tx), slug: slug, tx)
      return try tx.groupEvents(
        group, from: window.keptFrom, to: window.to, beforeID: beforeID, limit: limit + 1)
    }
    guard events.count > limit else {
      return EventsAnswer(events: events, isCut: false)
    }
    return EventsAnswer(events: Array(events.prefix(limit)), isCut: true)
  }

  private func existing(_ slug: String, _ tx: ReadTx) throws -> ProjectID {
    guard let project = try tx.project(slug: slug) else {
      throw QueryRefusal.noProject(slug: slug)
    }
    return project.id
  }

  private func requireGroup(_ group: GroupID, of project: ProjectID, slug: String, _ tx: ReadTx)
    throws
  {
    guard try tx.hasGroup(group, project: project) else {
      throw QueryRefusal.noGroup(group, project: slug)
    }
  }
}
