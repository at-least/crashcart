import CrashcartWire
import Foundation

/// What crashcart said to a batch.
enum Sent: Equatable {
  case stored
  /// 400: crashcart never stores this batch; it is deleted.
  case refused(String)
  /// Every other answer (401, 429, 503, a 200 that is not crashcart's) and the network: the same batch, later.
  case later(String)
}

protocol Sender: Sendable {
  /// Sends `batch`, a sealed batch as LogQueue read it back, and answers what crashcart said to it. It blocks its
  /// thread until the answer, so an async caller, whose thread the answer's Task may need, cannot call it.
  @available(*, noasync)
  func send(_ batch: API.SendBatch.Input) -> Sent
}

/// Sends a batch with the API's `sendBatch` over URLSession, plain: Foundation deflates and has no gzip frame.
struct HTTPSender: Sender {
  let url: URL
  let key: String
  let session: URLSession

  /// The most of a reason a line carries: a proxy's page is said as it is, cut short.
  private static let maxReasonCharacters = 200

  @available(*, noasync)
  func send(_ batch: API.SendBatch.Input) -> Sent {
    let transport = Transport(base: url, key: key, session: session)
    // Recorder's queue waits for the answer: one batch at a time, in order
    let answer = Answer()
    let done = DispatchSemaphore(value: 0)
    Task {
      answer.sent = await Self.sent(batch, over: transport)
      done.signal()
    }
    done.wait()
    return answer.sent
  }

  private final class Answer: @unchecked Sendable {
    var sent = Sent.later("no answer")
  }

  private static func sent(_ batch: API.SendBatch.Input, over transport: Transport) async -> Sent {
    do {
      _ = try await transport.sendBatch(batch)
      return .stored
    } catch {
      switch error {
      case .sendFailed(_, let failure):
        return .later(failure.description)
      case .unwritableInput(_, let why):
        // a batch JSON cannot hold is one it never will
        return .refused(why)
      case .refused(_, let status, let error):
        let detail = error.errors.first?.detail ?? ""
        return answered(status, reason: detail.isEmpty ? transport.lastBody : detail)
      case .unreadableAnswer(_, let response, _):
        // a proxy's page is no error body, and its 200 no stored batch
        return answered(response.status, reason: String(decoding: response.body, as: UTF8.self))
      }
    }
  }

  /// A refusal's detail, or the body itself when it names none, cut short.
  private static func answered(_ status: Int, reason: String) -> Sent {
    let reason = reason.isEmpty ? "an empty body" : String(reason.prefix(maxReasonCharacters))
    return switch status {
    case 200: .later("http 200: not crashcart's answer: \(reason)")
    case 400: .refused(reason)
    default: .later("http \(status): \(reason)")
    }
  }
}

/// The API's requests, POSTed to the server at `base` with the ingest key as a bearer.
private final class Transport: APITransport, @unchecked Sendable {
  let base: URL
  let key: String
  let session: URLSession
  /// The last answer's body, as text: a refusal that names no error is said by it. One request at a time sets it, and
  /// it is read after that request's answer.
  private(set) var lastBody = ""

  init(base: URL, key: String, session: URLSession) {
    self.base = base
    self.key = key
    self.session = session
  }

  struct Failure: Error, CustomStringConvertible {
    let description: String
  }

  func send(_ request: APIRequest) async throws(Failure) -> APIResponse {
    var http = URLRequest(url: base.appendingPathComponent(request.path))
    http.httpMethod = request.verb.rawValue
    http.setValue("application/json", forHTTPHeaderField: "Content-Type")
    http.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    http.httpBody = request.body
    let answer: (Data, URLResponse)
    do {
      answer = try await session.data(for: http)
    } catch {
      throw Failure(description: error.localizedDescription)
    }
    guard let response = answer.1 as? HTTPURLResponse else {
      throw Failure(description: "no HTTP response")
    }
    lastBody = String(decoding: answer.0, as: UTF8.self)
    return APIResponse(status: response.statusCode, body: answer.0)
  }
}
