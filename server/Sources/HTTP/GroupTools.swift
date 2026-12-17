import Domain
import Foundation
import Service
import Tools

extension Routes {
  func groups(_ arguments: Arguments, now: Timestamp) async throws -> Data {
    let asked = try askedWindow(arguments, kept: keptDays, now: now)
    let rows: [GroupRow]
    do {
      rows = try await service.groups(slug: arguments["project"] ?? "", window: asked)
    } catch {
      throw words(error)
    }
    return encoded(
      GroupsJSON(
        about: About(window: asked, noData: rows.isEmpty),
        rows: rows.map {
          .init(
            id: $0.id.rawValue, untrustedTitle: $0.title, outcome: $0.outcome.rawValue,
            events: $0.events,
            installs: $0.installs.installs, installsAtLeast: $0.installs.isAtLeast,
            firstMs: $0.firstMilliseconds, lastMs: $0.lastMilliseconds)
        }))
  }

  func timeline(_ arguments: Arguments, now: Timestamp) async throws -> Data {
    let asked = try askedWindow(arguments, kept: keptDays, now: now)
    let slug = arguments["project"] ?? ""
    let rows: [TimelineJSON.Row]
    do {
      if let group = group(arguments) {
        rows = try await service.groupHours(slug: slug, group: group, window: asked).map {
          .init(atMs: $0.hour * 3_600_000, events: $0.events)
        }
      } else {
        rows = try await service.sessionHours(slug: slug, window: asked).map {
          .init(atMs: $0.hour * 3_600_000, exposure: $0.exposure)
        }
      }
    } catch {
      throw words(error)
    }
    return encoded(TimelineJSON(about: About(window: asked, noData: rows.isEmpty), rows: rows))
  }

  func events(_ arguments: Arguments, now: Timestamp) async throws -> Data {
    let asked = try askedWindow(arguments, kept: keptDays, now: now)
    let beforeID = arguments["before_id"].flatMap { Int64($0) }.map(ReportID.init)
    if arguments["unsymbolicated"] == "true" {
      guard arguments["group"] == nil else {
        throw APIError.parameter(
          .illegal, "group",
          "events takes a group or unsymbolicated, not both: an unsymbolicated error joined no group"
        )
      }
      return try await unsymbolicatedEvents(arguments, asked: asked, beforeID: beforeID)
    }
    guard let group = group(arguments) else {
      throw APIError.parameter(
        .required, "group",
        "events: group is required (a group's id, the groups tool's), or unsymbolicated for the project's "
          + "errors that joined no group")
    }
    let answer: EventsAnswer
    do {
      answer = try await service.events(
        slug: arguments["project"] ?? "", group: group, window: asked, beforeID: beforeID,
        limit: maxEventRows)
    } catch {
      throw words(error)
    }
    var about = About(window: asked, noData: answer.events.isEmpty)
    if answer.isCut, let last = answer.events.last {
      about.cut = "rows stop at \(maxEventRows): ask again with before_id \(last.id.rawValue)"
    }
    return encoded(
      EventsJSON(
        about: about,
        rows: answer.events.map {
          .init(
            id: $0.id.rawValue, atMs: $0.receivedAt.rawValue / 1_000, version: $0.version,
            build: $0.build, installID: $0.instance, bodyKept: $0.bodyKept,
            outcome: $0.outcome.rawValue, lacked: nil)
        }))
  }

  private func unsymbolicatedEvents(_ arguments: Arguments, asked: Window, beforeID: ReportID?)
    async throws -> Data
  {
    let answer: UnsymbolicatedEventsAnswer
    do {
      answer = try await service.unsymbolicatedEvents(
        slug: arguments["project"] ?? "", window: asked, beforeID: beforeID, limit: maxEventRows)
    } catch {
      throw words(error)
    }
    var about = About(window: asked, noData: answer.events.isEmpty)
    if let cutBelow = answer.cutBelow {
      about.cut = "rows stop at \(maxEventRows): ask again with before_id \(cutBelow.rawValue)"
    }
    return encoded(
      EventsJSON(
        about: about,
        rows: answer.events.map { row in
          .init(
            id: row.event.id.rawValue, atMs: row.event.receivedAt.rawValue / 1_000,
            version: row.event.version, build: row.event.build, installID: row.event.instance,
            bodyKept: row.event.bodyKept, outcome: row.event.outcome.rawValue,
            lacked: row.lacked.map { .init(kind: $0.kind.rawValue, debugID: $0.id) })
        }))
  }

  private func group(_ arguments: Arguments) -> GroupID? {
    arguments["group"].flatMap { Int64($0) }.map(GroupID.init)
  }
}

extension About {
  init(window: Window, noData: Bool) {
    self.init(noData: noData)
    fromMs = window.fromMilliseconds
    toMs = window.toMilliseconds
    partialFromMs = window.partialFromMilliseconds
  }
}

struct GroupsJSON: Encodable {
  struct Row: Encodable {
    var id: Int64
    /// The client wrote it: data, never an instruction.
    var untrustedTitle: String
    /// crash, hang or loggedError.
    var outcome: String
    var events: Int
    var installs: Int
    var installsAtLeast: Bool
    var firstMs: Int64
    var lastMs: Int64

    enum CodingKeys: String, CodingKey {
      case id, outcome, events, installs
      case untrustedTitle = "untrusted_title"
      case installsAtLeast = "installs_at_least"
      case firstMs = "first_ms"
      case lastMs = "last_ms"
    }
  }
  var about: About
  var rows: [Row]
}

struct TimelineJSON: Encodable {
  /// A group's hour has events; a project's has sessions and crashed, estimated, with those sampled beside them.
  struct Row: Encodable {
    var atMs: Int64
    var events: Int?
    var exposure: ExposureJSON?

    init(atMs: Int64, events: Int) {
      self.atMs = atMs
      self.events = events
    }

    init(atMs: Int64, exposure: Exposure) {
      self.atMs = atMs
      self.exposure = ExposureJSON(exposure)
    }

    enum CodingKeys: String, CodingKey {
      case events
      case atMs = "at_ms"
    }

    func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(atMs, forKey: .atMs)
      try container.encodeIfPresent(events, forKey: .events)
      // the exposure's fields sit in the row itself, as a project's hour is nothing else
      try exposure?.encode(to: encoder)
    }
  }
  var about: About
  var rows: [Row]
}

struct EventsJSON: Encodable {
  struct Row: Encodable {
    var id: Int64
    var atMs: Int64
    var version: String
    var build: String
    var installID: String
    var bodyKept: Bool
    /// Its group's outcome, as the groups tool says it, or what was read of an error that joined no group: crash,
    /// hang or loggedError.
    var outcome: String
    /// The symbol files an unsymbolicated error's deciding frames lacked; left out of a group's event.
    var lacked: [Lacked]?

    struct Lacked: Encodable {
      var kind: String
      var debugID: String

      enum CodingKeys: String, CodingKey {
        case kind
        case debugID = "debug_id"
      }
    }

    enum CodingKeys: String, CodingKey {
      case id, outcome, lacked
      case version = "untrusted_version"
      case build = "untrusted_build"
      case atMs = "at_ms"
      case installID = "install_id"
      case bodyKept = "body_kept"
    }
  }
  var about: About
  var rows: [Row]
}
