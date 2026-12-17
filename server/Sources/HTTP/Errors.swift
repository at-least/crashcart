import Domain
import Foundation
import Hummingbird
import VigilWire
import VigilWireServer

/// What a caller branches on: the one list of the codes, which server/SPEC.md section 5.3 points to.
enum ErrorCode: String, Encodable {
  case invalid = "PARAMETER_ERROR.INVALID"
  case illegal = "PARAMETER_ERROR.ILLEGAL"
  case required = "PARAMETER_ERROR.REQUIRED"
  case outOfRetention = "PARAMETER_ERROR.OUT_OF_RETENTION"
  case notAuthorized = "NOT_AUTHORIZED"
  case forbidden = "FORBIDDEN_ERROR"
  case notFound = "NOT_FOUND"
  case methodNotAllowed = "METHOD_NOT_ALLOWED"
  case state = "STATE_ERROR"
  case unsupportedMediaType = "UNSUPPORTED_MEDIA_TYPE"
  case unexpected = "UNEXPECTED_ERROR"
  case serviceUnavailable = "SERVICE_UNAVAILABLE"
  case queryTimeout = "QUERY_TIMEOUT"
  case busy = "BUSY"
}

/// A refusal in the one error shape: `errors[]` of status, code, title, detail, `source.parameter` and
/// `meta.retry_after_seconds`, in the body, since MCP hands a model the body alone.
struct APIError: Error {
  var status: HTTPResponse.Status
  var code: ErrorCode
  /// What to change, in the caller's words.
  var detail: String
  var parameter: String?
  var retryAfterSeconds: Int?
  /// Whose request it was, for the journal's line alone: the token's name, and the project an ingest key is of.
  var token: String?
  var project: String?
  /// A failure of the server's own, never sent: the one `api: unexpected` line the route that answers it writes, with
  /// its method and path, which no `words` that makes the refusal knows.
  var cause: String?

  static func parameter(_ code: ErrorCode, _ name: String, _ detail: String) -> APIError {
    APIError(status: .badRequest, code: code, detail: detail, parameter: name)
  }

  /// The one error shape, sdk/swift/Schema/v1's `ErrorBody`, which the SDKs' generated client reads.
  var errorBody: API.ErrorBody {
    API.ErrorBody(errors: [
      API.ErrorEntry(
        status: String(status.code), code: code.rawValue, title: status.reasonPhrase,
        detail: detail, source: parameter.map { API.ErrorSource(parameter: $0) },
        meta: retryAfterSeconds.map { API.ErrorMeta(retryAfterSeconds: $0) })
    ])
  }

  var body: Data { encoded(errorBody) }

  var response: Response {
    HTTP.response(
      status, contentType: "application/json", body, retryAfterSeconds: retryAfterSeconds)
  }
}

/// JSON through the one encoder; every answer's types are plain values, so encoding cannot fail. Every JSON the
/// server answers passes here, so no text of a client's or an agent's in one holds a character acted on rather than
/// shown, whichever field carries it.
func encoded(_ value: some Encodable) -> Data {
  do {
    return shownJSON(try OneRPCWire.encoder.encode(value))
  } catch {
    preconditionFailure("an answer of plain values always encodes: \(error)")
  }
}

/// `json` with a question mark for each acting character of its strings, written raw or as an escape (`\u001b`,
/// `\r`), which a reader that decodes the JSON would print as the character. Outside its strings JSON holds none.
func shownJSON(_ json: Data) -> Data {
  let bytes = Array(json)
  var shown: [UInt8] = []
  shown.reserveCapacity(bytes.count)
  var index = 0
  while index < bytes.count {
    guard bytes[index] == UInt8(ascii: "\\"), index + 1 < bytes.count else {
      shown.append(bytes[index])
      index += 1
      continue
    }
    // an escape is read whole, so the `u` after an escaped backslash starts none
    let escape = bytes[index + 1]
    var length = 2
    var isActing = [UInt8(ascii: "b"), UInt8(ascii: "f"), UInt8(ascii: "r")].contains(escape)
    if escape == UInt8(ascii: "u"), index + 5 < bytes.count,
      let unit = UInt32(String(decoding: bytes[index + 2...index + 5], as: UTF8.self), radix: 16)
    {
      length = 6
      // a surrogate's half is no scalar; the encoder writes a character past U+FFFF raw, which the last pass reads
      isActing = Unicode.Scalar(unit).map(isActingCharacter) ?? false
    }
    if isActing {
      shown.append(UInt8(ascii: "?"))
    } else {
      shown += bytes[index..<index + length]
    }
    index += length
  }
  return Data(withoutActingCharacters(String(decoding: shown, as: UTF8.self)).utf8)
}

func jsonResponse(_ status: HTTPResponse.Status, _ body: Data) -> Response {
  response(status, contentType: "application/json", body)
}

/// A response; one that says when to ask again says it in `Retry-After` too, for a client that reads no body.
func response(
  _ status: HTTPResponse.Status, contentType: String, _ body: Data, retryAfterSeconds: Int? = nil
) -> Response {
  var headers = HTTPFields()
  headers[.contentType] = contentType
  if let retryAfterSeconds {
    headers[.retryAfter] = String(retryAfterSeconds)
  }
  return Response(
    status: status, headers: headers, body: ResponseBody(byteBuffer: ByteBuffer(bytes: body)))
}

/// What `SendRecords`' and `GetSettings`' handler throws: a refusal answered as it is, or an error of the server's, which the route throws on
/// for `Routes.serve` to journal and answer once, as it does every route's.
enum BatchFailure: OneRPCFailure {
  case refused(APIError)
  case unexpected(any Error)

  var answer: APIError {
    switch self {
    case .refused(let error): error
    case .unexpected(let error): .unexpected(cause: String(describing: error))
    }
  }
  var status: Int { Int(answer.status.code) }
  var body: API.ErrorBody { answer.errorBody }

  static func body(of unanswered: OneRPCUnanswered) -> API.ErrorBody {
    APIError(unanswered).errorBody
  }
}

extension APIError {
  /// The answer to an error of the server's own, whose cause is journaled and not sent.
  static func unexpected(cause: String) -> APIError {
    APIError(
      status: .internalServerError, code: .unexpected,
      detail: "the request failed; the server's journal has the cause", cause: cause)
  }

  /// A request OneRPC's `oneRPCAnswer` answers itself.
  init(_ unanswered: OneRPCUnanswered) {
    switch unanswered {
    case .noSuchMethod(let path):
      self.init(
        status: .notFound, code: .notFound,
        detail: "\(path) is no method: the SDKs send \(sendRecordsPath) and \(getSettingsPath)")
    case .wrongVerb(let method, let allowed):
      self.init(
        status: .methodNotAllowed, code: .methodNotAllowed,
        detail: "/\(API.pathPrefix)\(method) takes \(allowed.rawValue)")
    case .unreadableInput(_, let why):
      self.init(
        status: .badRequest, code: .invalid, detail: "the body is not a batch: \(why)",
        parameter: why.place)
    case .unwritableOutput(_, let why):
      self.init(
        status: .internalServerError, code: .unexpected, detail: "the answer did not encode: \(why)"
      )
    }
  }
}
