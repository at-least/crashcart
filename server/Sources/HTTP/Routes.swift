import Domain
import Foundation
import Hummingbird
import Journal
import Service
import Tools

/// The routes: each request turned into a call of Service's with the server's own values, and its result into a
/// response.
struct Routes: Sendable {
  let service: Service
  let limiter = IngestLimiter()
  let oldFormat = OldFormatRefusals()
  let version: String
  let reportsStored: @Sendable () -> Void
  /// The time now: main reads the clock and hands it here.
  let clock: @Sendable () -> Timestamp

  /// The routes of one fixed path, the tools' apart, which the table holds: another method on one is answered 405.
  static let routes: [(method: HTTPRequest.Method, path: String)] = [
    (.get, "/health"), (.post, sendRecordsPath), (.post, getSettingsPath), (.post, "/mcp"),
    (.post, "/api/v1/symbols"),
    (.post, "/api/v1/releases"), (.post, "/v1/batches"),
  ]

  /// A HEAD is answered as the GET of its path without the body, so a probe that sends one reads the status a
  /// GET would and is no refusal in the journal.
  func respond(to request: Request) async -> Response {
    guard request.method == .head else { return await respondWithBody(to: request) }
    var head = request.head
    head.method = .get
    return await respondWithBody(to: Request(head: head, body: request.body))
      .createHeadResponse()
  }

  private func respondWithBody(to request: Request) async -> Response {
    let path = request.uri.path
    do {
      switch (request.method, path) {
      case (.get, "/health"):
        return try await health()
      case (.post, sendRecordsPath), (.post, getSettingsPath):
        return try await ingest(request)
      case (.post, "/v1/batches"):
        return await refuseOldFormat(request)
      case (.post, "/mcp"):
        let token = try await token(request, scope: .agent)
        return try await naming(token: token) { try await mcp(request, token: token) }
      case (.post, "/api/v1/symbols"):
        let token = try await token(request, scope: .ci)
        return try await naming(token: token) { try await uploadSymbolFile(request) }
      case (.post, "/api/v1/releases"):
        let token = try await token(request, scope: .ci)
        return try await naming(token: token) { try await register(request) }
      default:
        if let tool = tools.first(where: { $0.path == path }),
          request.method.rawValue == tool.method.rawValue
        {
          let token = try await token(request, scope: .agent)
          let arguments = try await naming(token: token) {
            try await arguments(of: tool, in: request)
          }
          let answer = await call(tool, arguments, token: token)
          return response(
            answer.status, contentType: answer.contentType, answer.body,
            retryAfterSeconds: answer.retryAfterSeconds)
        }
        throw unrouted(request.method, path)
      }
    } catch {
      let refusal = error as? APIError ?? .unexpected(cause: String(describing: error))
      refused(request, refusal)
      return refusal.response
    }
  }

  /// A 405 for a path another method serves, else a 404.
  func unrouted(_ method: HTTPRequest.Method, _ path: String) -> APIError {
    let paths =
      Routes.routes
      + tools.map { (method: $0.method == .post ? HTTPRequest.Method.post : .get, path: $0.path) }
    let taken = paths.filter { $0.path == path }.map(\.method.rawValue)
    if !taken.isEmpty {
      return APIError(
        status: .methodNotAllowed, code: .methodNotAllowed,
        detail: "\(path) takes \(taken.joined(separator: " or ")), not \(method.rawValue)")
    }
    return APIError(
      status: .notFound, code: .notFound,
      detail:
        "nothing at \(method.rawValue) \(path): `vigil help` lists the commands, as MCP's "
        + "tools/list does")
  }

  func health() async throws -> Response {
    let backlog: (waiting: Int, failed: Int)
    do {
      backlog = try await service.backlog()
    } catch {
      throw APIError(
        status: .serviceUnavailable, code: .serviceUnavailable,
        detail: "the database does not answer; the server's journal has the cause",
        cause: String(describing: error))
    }
    let text =
      "ok, \(backlog.waiting) report\(backlog.waiting == 1 ? "" : "s") waiting"
      + (backlog.failed == 0 ? "" : ", \(backlog.failed) failed") + "\n"
    return response(.ok, contentType: "text/plain; charset=utf-8", Data(text.utf8))
  }

  /// The token a request's `Authorization: Bearer` names, if it has `scope`.
  func token(_ request: Request, scope: TokenScope) async throws -> APIToken {
    let create =
      scope == .agent ? "vigil token create <name>" : "vigil token create <name> --scope ci"
    guard let secret = bearer(request) else {
      throw APIError(
        status: .unauthorized, code: .notAuthorized,
        detail: "send a \(scope.rawValue) token as Authorization: Bearer <token> (\(create))")
    }
    guard let token = try await service.token(secret: secret) else {
      throw APIError(
        status: .unauthorized, code: .notAuthorized,
        detail: "the token is not one vigil knows: vigil token list names the tokens")
    }
    guard token.scope == scope else {
      throw APIError(
        status: .forbidden, code: .forbidden,
        detail:
          "the token \(token.name.rawValue) has scope \(token.scope.rawValue); \(request.uri.path) takes "
          + "a \(scope.rawValue) token (\(create))", token: token.name.rawValue)
    }
    return token
  }

  /// Runs `body`; a refusal or a failure of the server's it throws names `token` and `project` in the journal, so a
  /// dropped batch or a refused or failed release step is somebody's.
  func naming<T>(
    token: APIToken? = nil, project: String? = nil, _ body: () async throws -> T
  ) async throws -> T {
    do {
      return try await body()
    } catch {
      var refusal = error as? APIError ?? .unexpected(cause: String(describing: error))
      refusal.token = refusal.token ?? token?.name.rawValue
      refusal.project = refusal.project ?? project
      throw refusal
    }
  }

  func refused(_ request: Request, _ error: APIError) {
    let path = request.uri.path
    let project = error.project ?? request.uri.queryParameters["project"].map(String.init)
    if let cause = error.cause {
      journal(
        Unexpected(
          method: request.method.rawValue, path: path, error: cause, project: project,
          token: error.token))
      return
    }
    if error.status == .tooManyRequests {
      return
    }
    journal(
      Refused(
        msg: path == sendRecordsPath || path == getSettingsPath
          ? "ingest: refused" : "api: refused",
        method: request.method.rawValue,
        path: path, status: Int(error.status.code), code: error.code, detail: error.detail,
        project: project, token: error.token))
  }
}

func bearer(_ request: Request) -> String? {
  guard let header = request.headers[.authorization], header.hasPrefix("Bearer ") else {
    return nil
  }
  let secret = header.dropFirst("Bearer ".count).trimmingCharacters(in: .whitespaces)
  return secret.isEmpty ? nil : secret
}

struct Refused: JournalEvent {
  var level: JournalLevel { status >= 500 ? .error : .notice }
  var msg: String
  var method: String
  var path: String
  var status: Int
  var code: ErrorCode
  var detail: String
  /// The project the key is of, or the one the request named.
  var project: String?
  /// The token's name.
  var token: String?
}

struct Unexpected: JournalEvent {
  var level: JournalLevel { .error }
  var msg = "api: unexpected"
  var method: String
  var path: String
  var error: String
  /// As `Refused`'s: the project the key is of or the request named, and the token's name once it was read.
  var project: String?
  var token: String?
}
