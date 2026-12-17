import Foundation
import Synchronization
import VigilWire

/// What vigil said to a batch, or to a call for the settings.
enum Sent: Equatable {
  /// Stored, or answered: the service's settings, which every answer carries.
  case stored(API.Settings)
  /// 400: vigil never stores this batch, which is deleted; or never answers this settings call, asked again at the
  /// next launch.
  case refused(String)
  /// Every other answer (401, 429, 503, a 200 that is not vigil's) and the network: the same batch, later.
  case later(String)
}

protocol Sender: Sendable {
  /// Sends `batch`, a sealed batch as LogQueue read it back, and answers what vigil said to it. It blocks its
  /// thread until the answer, so an async caller, whose thread the answer's Task may need, cannot call it.
  @available(*, noasync)
  func send(_ batch: API.SendRecords.Input) -> Sent

  /// Asks for the install's settings, naming the release it runs, and blocks its thread as `send` does.
  @available(*, noasync)
  func ask(_ call: API.GetSettings.Input) -> Sent
}

/// Sends a batch with the API's `sendRecords`, and asks for the settings with its `getSettings`, over URLSession,
/// plain: Foundation deflates and has no gzip frame.
struct HTTPSender: Sender {
  let url: URL
  let key: String
  let session: URLSession

  /// The most of a reason a line carries: a proxy's page is said as it is, cut short.
  private static let maxReasonCharacters = 200

  @available(*, noasync)
  func send(_ batch: API.SendRecords.Input) -> Sent {
    answer { (transport) async throws(Call) in try await transport.sendRecords(batch).settings }
  }

  @available(*, noasync)
  func ask(_ call: API.GetSettings.Input) -> Sent {
    answer { (transport) async throws(Call) in try await transport.getSettings(call).settings }
  }

  /// What a call of the API throws.
  private typealias Call = OneRPCCallError<Transport.Failure>

  /// What vigil said to `call`, waited for on this thread.
  @available(*, noasync)
  private func answer(
    _ call: @escaping @Sendable (Transport) async throws(Call) -> API.Settings
  ) -> Sent {
    let transport = Transport(base: url, key: key, session: session)
    // Recorder's queue waits for the answer: one call at a time, in order
    let answer = Mutex(Sent.later("no answer"))
    let done = DispatchSemaphore(value: 0)
    Task {
      let sent = await Self.sent(over: transport, call)
      answer.withLock { $0 = sent }
      done.signal()
    }
    done.wait()
    return answer.withLock { $0 }
  }

  private static func sent(
    over transport: Transport,
    _ call: @Sendable (Transport) async throws(Call) -> API.Settings
  ) async -> Sent {
    do {
      return .stored(try await call(transport))
    } catch {
      switch error {
      case .sendFailed(_, let failure):
        return .later(failure.description)
      case .unwritableInput(_, let why):
        // a call JSON cannot hold is one it never will
        return .refused(why.description)
      case .refused(_, let status, let error):
        let detail = error.errors.first?.detail ?? ""
        return answered(status, reason: detail.isEmpty ? "no detail" : detail)
      case .unreadableAnswer(_, let response, _):
        // a proxy's page is no error body, and its 200 no stored batch
        return answered(response.status, reason: String(decoding: response.body, as: UTF8.self))
      }
    }
  }

  /// What an answer that stored nothing means for the call, its reason cut short.
  private static func answered(_ status: Int, reason: String) -> Sent {
    let reason = reason.isEmpty ? "an empty body" : String(reason.prefix(maxReasonCharacters))
    return switch status {
    case 200: .later("http 200: not vigil's answer: \(reason)")
    case 400: .refused(reason)
    default: .later("http \(status): \(reason)")
    }
  }
}

/// The API's requests, POSTed to the server at `base` with the ingest key as a bearer.
private struct Transport: OneRPCSignedInTransport {
  let base: URL
  let key: String
  let session: URLSession

  struct Failure: Error, CustomStringConvertible {
    let description: String
  }

  func send(_ request: OneRPCRequest) async throws(Failure) -> OneRPCResponse {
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
    return OneRPCResponse(status: response.statusCode, body: answer.0)
  }
}
