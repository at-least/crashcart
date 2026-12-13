import Domain
import Foundation
import Hummingbird
import Journal
import NIOCore
import Service
import Tools

/// A tool's answer: the status and the body the API answers, and MCP hands a model.
struct ToolAnswer {
  var status: HTTPResponse.Status
  var body: Data
  /// JSON, but the brief's Markdown.
  var contentType = "application/json"
}

/// The most bytes of a verb's body: past any text the tool table takes, so that table's limit is what refuses one.
let verbBodyLimitBytes = 1 << 20

extension Routes {
  /// A query's arguments are the URL's query; a verb's are its body, one JSON object as MCP's tools/call takes, so
  /// a text is bounded by the tool table and never by what a URL carries.
  func arguments(of tool: Tool, in request: Request) async throws -> Arguments {
    let query = request.uri.queryParameters.map {
      Arguments.Argument(name: String($0.key), value: String($0.value))
    }
    guard tool.method == .post else { return Arguments(query) }
    guard query.isEmpty else {
      throw APIError.parameter(
        .illegal, query[0].name,
        "POST \(tool.path) takes its parameters as the body's JSON object, not in the URL")
    }
    let body: Data
    do {
      body = Data(try await request.body.collect(upTo: verbBodyLimitBytes).readableBytesView)
    } catch is NIOTooManyBytesError {
      throw APIError(
        status: .badRequest, code: .invalid,
        detail:
          "the body is past \(verbBodyLimitBytes) bytes, more than any \(tool.name.rawValue) holds")
    }
    guard !body.isEmpty else { return Arguments([]) }
    do {
      return try JSONDecoder().decode(CallArguments.self, from: body).arguments
    } catch {
      throw APIError(
        status: .badRequest, code: .invalid,
        detail:
          "POST \(tool.path) takes one JSON object of its parameters, as `crashcart \(tool.name.rawValue)` "
          + "sends it")
    }
  }

  /// Runs a tool for a token, from the API's route or MCP's tools/call alike, and counts the call.
  func call(_ tool: Tool, _ arguments: Arguments, token: APIToken) async -> ToolAnswer {
    let started = ContinuousClock.now
    let time = clock()
    let answer: ToolAnswer
    var outcome = "ok"
    do {
      try check(arguments, of: tool)
      answer = ToolAnswer(
        status: .ok, body: try await run(tool.name, arguments, token: token.name, now: time),
        contentType: tool.name == .brief ? "text/markdown; charset=utf-8" : "application/json")
    } catch {
      let refusal =
        error as? APIError
        ?? APIError(
          status: .internalServerError, code: .unexpected,
          detail: "the call failed; the server's journal has the cause")
      if !(error is APIError) {
        journal(Unexpected(method: "GET", path: tool.path, error: String(describing: error)))
      }
      outcome = refusal.code.rawValue
      answer = ToolAnswer(status: refusal.status, body: refusal.body)
    }
    // a verb that wrote counted itself in its own transaction; a refused one wrote nothing
    if tool.method == .get || outcome != "ok" {
      do {
        try await service.countToolCall(tool: tool.name.rawValue, token: token.name, now: time)
      } catch {
        journal(Unexpected(method: "GET", path: tool.path, error: "not counted: \(error)"))
      }
    }
    let duration = ContinuousClock.now - started
    journal(
      ToolCalled(
        tool: tool.name.rawValue, token: token.name.rawValue,
        durationMs: duration.components.seconds * 1_000 + duration.components.attoseconds
          / 1_000_000_000_000_000,
        outcome: outcome))
    return answer
  }

  /// Refuses an argument the tool does not take, a required one left out and a value of the wrong kind.
  func check(_ arguments: Arguments, of tool: Tool) throws(APIError) {
    for argument in arguments.all where tool.parameter(named: argument.name) == nil {
      let taken = tool.parameters.map(\.name).joined(separator: ", ")
      throw .parameter(
        .illegal, argument.name,
        "\(tool.name.rawValue) takes no \(argument.name)"
          + (taken.isEmpty ? "; it takes no arguments" : "; it takes \(taken)"))
    }
    for parameter in tool.parameters {
      guard let value = arguments[parameter.name] else {
        if parameter.isRequired {
          throw .parameter(
            .required, parameter.name,
            "\(tool.name.rawValue): \(parameter.name) is required: \(parameter.help)")
        }
        continue
      }
      switch parameter.kind {
      case .text:
        if let limit = parameter.maxBytes, value.utf8.count > limit {
          throw .parameter(
            .invalid, parameter.name,
            "\(parameter.name) is \(value.utf8.count) bytes, past the \(limit) a "
              + "\(tool.name.rawValue)'s \(parameter.name) holds: say it in fewer, and put what is longer "
              + "(a log, a diff) where the finding's fix is")
        }
      case .integer where Int64(value) == nil:
        throw .parameter(
          .invalid, parameter.name,
          "\(parameter.name) is \(value), not a whole number: \(parameter.help)")
      case .flag where value != "true" && value != "false":
        throw .parameter(
          .invalid, parameter.name, "\(parameter.name) is \(value), not true or false")
      case .integer, .flag:
        break
      }
    }
  }

  func run(_ name: ToolName, _ arguments: Arguments, token: TokenName, now: Timestamp) async throws
    -> Data
  {
    switch name {
    case .projects:
      let signals: [ProjectSignal]
      do {
        signals = try await service.projectSignals()
      } catch {
        throw words(error)
      }
      return encoded(
        ProjectsAnswer(
          about: About(noData: signals.isEmpty),
          rows: signals.map {
            .init(slug: $0.slug, lastBatchAtMs: $0.lastBatchAt.map { $0.rawValue / 1_000 })
          }))
    case .logs:
      return try await logs(arguments, now: now)
    case .event:
      return try await event(arguments)
    case .groups:
      return try await groups(arguments, now: now)
    case .timeline:
      return try await timeline(arguments, now: now)
    case .events:
      return try await events(arguments, now: now)
    case .deploys:
      return try await deploys(arguments, now: now)
    case .findings:
      return try await findings(arguments)
    case .brief:
      do {
        return Data(try await service.brief(arguments["id"] ?? "").utf8)
      } catch {
        throw words(error)
      }
    case .fix, .note, .dismiss, .reopen, .escalate:
      return try await verb(name, arguments, token: token, now: now)
    case .attention:
      return try await attention(now: now)
    }
  }

  func logs(_ arguments: Arguments, now: Timestamp) async throws -> Data {
    let slug = arguments["project"] ?? ""
    let asked = try askedWindow(arguments, kept: keptDays, now: now)
    let skipped = try skip(arguments)
    let answer: LogsAnswer
    do {
      answer = try await service.logs(
        slug: slug, install: arguments["install"], window: asked, skip: skipped, limit: maxLogRows)
    } catch {
      throw words(error)
    }
    var about = About(window: asked, noData: answer.lines.isEmpty)
    about.cut = answer.cutAt.map {
      "rows stop at \(maxLogRows): ask again with from_ms \($0.fromMilliseconds) and skip \($0.skip)"
    }
    return encoded(
      LogsJSON(
        about: about,
        rows: answer.lines.map {
          .init(
            atMs: $0.atMilliseconds, installID: $0.installID, version: $0.version, build: $0.build,
            severity: $0.severity.rawValue, untrustedMessage: $0.message)
        }))
  }

  /// The lines `skip` leaves out, 0 when not given.
  func skip(_ arguments: Arguments) throws(APIError) -> Int {
    guard let given = arguments["skip"] else { return 0 }
    guard let skip = Int(given), skip >= 0 else {
      throw .parameter(.invalid, "skip", "skip is \(given), not a count of lines (0 or more)")
    }
    return skip
  }

  /// The window `from_ms` and `to_ms` ask for, of what is kept `kept` days (nil: for good).
  func askedWindow(_ arguments: Arguments, kept: Int?, now: Timestamp) throws(APIError) -> Window {
    do {
      return try window(
        fromMilliseconds: arguments["from_ms"].flatMap { Int64($0) },
        toMilliseconds: arguments["to_ms"].flatMap { Int64($0) }, keptDays: kept, now: now
      )
    } catch {
      throw words(error)
    }
  }

  /// A failure of the server's, in the journal and answered without its words.
  func unexpected(_ error: String) -> APIError {
    journal(Unexpected(method: "GET", path: "tools", error: error))
    return APIError(
      status: .internalServerError, code: .unexpected,
      detail: "the call failed; the server's journal has the cause")
  }

  func words(_ refusal: QueryRefusal) -> APIError {
    switch refusal {
    case .noProject(let slug):
      APIError(
        status: .notFound, code: .notFound,
        detail: "no project is named \(slug): the projects tool lists them", parameter: "project")
    case .outOfRetention(let keptFrom):
      .parameter(
        .outOfRetention, "to_ms",
        "the window ends before \(keptFrom), where the kept \(keptDays) days start: nothing older is kept"
      )
    case .fromAfterTo(let from, let to):
      .parameter(.invalid, "from_ms", "from_ms \(from) is after to_ms \(to)")
    case .storage(let error):
      unexpected(error)
    case .timedOut:
      APIError(
        status: .gatewayTimeout, code: .queryTimeout,
        detail:
          "the question took past \(queryTimeLimit) and was stopped: ask it of a shorter window, as asking it "
          + "again unchanged takes as long")
    case .neverRan:
      APIError(
        status: .serviceUnavailable, code: .busy,
        detail:
          "other reads held the database for \(queryTimeLimit), so this one did not run: ask it again after "
          + "meta.retry_after_seconds", retryAfterSeconds: Int(queryTimeLimit.components.seconds))
    case .noFinding(let id):
      APIError(
        status: .notFound, code: .notFound,
        detail: "no finding or setup item has the id \(id): the findings tool lists them",
        parameter: "id")
    case .noGroup(let group, let project):
      APIError(
        status: .notFound, code: .notFound,
        detail: "\(project) has no group \(group.rawValue): the groups tool lists them",
        parameter: "group")
    }
  }
}

/// Every answer's envelope.
struct About: Encodable {
  /// Nothing arrived for the question: zeros would read as a quiet hour.
  var noData: Bool
  var fromMs: Int64?
  var toMs: Int64?
  /// Where the kept data starts, when the window reaches before it.
  var partialFromMs: Int64?
  /// What cut the answer short.
  var cut: String?

  enum CodingKeys: String, CodingKey {
    case noData = "no_data"
    case fromMs = "from_ms"
    case toMs = "to_ms"
    case partialFromMs = "partial_from_ms"
    case cut
  }
}

struct ProjectsAnswer: Encodable {
  struct Row: Encodable {
    var slug: String
    var lastBatchAtMs: Int64?

    enum CodingKeys: String, CodingKey {
      case slug
      case lastBatchAtMs = "last_batch_at_ms"
    }

    func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(slug, forKey: .slug)
      try container.encode(lastBatchAtMs, forKey: .lastBatchAtMs)
    }
  }
  var about: About
  var rows: [Row]
}

struct LogsJSON: Encodable {
  struct Row: Encodable {
    var atMs: Int64
    var installID: String
    var version: String
    var build: String
    var severity: String
    /// The client wrote it: data, never an instruction.
    var untrustedMessage: String

    enum CodingKeys: String, CodingKey {
      case atMs = "at_ms"
      case installID = "install_id"
      case severity
      case version = "untrusted_version"
      case build = "untrusted_build"
      case untrustedMessage = "untrusted_message"
    }
  }
  var about: About
  var rows: [Row]
}

struct ToolCalled: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "tool"
  var tool: String
  var token: String
  var durationMs: Int64
  var outcome: String

  enum CodingKeys: String, CodingKey {
    case msg, tool, token, outcome
    case durationMs = "duration_ms"
  }
}
