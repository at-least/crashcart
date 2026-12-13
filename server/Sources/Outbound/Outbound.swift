import AsyncHTTPClient
public import Foundation
import NIOCore
import NIOHTTP1

/// One HTTP request crashcart sends: the CLI's to its server, the harness's, Telegram's.
public struct OutboundRequest: Sendable {
  public enum Method: String, Sendable {
    case get = "GET"
    case head = "HEAD"
    case post = "POST"
    case put = "PUT"
    case delete = "DELETE"
  }

  public var method: Method
  public var url: URL
  public var headers: [(name: String, value: String)]
  public var body: Data?

  public init(
    method: Method, url: URL, headers: [(name: String, value: String)] = [], body: Data? = nil
  ) {
    self.method = method
    self.url = url
    self.headers = headers
    self.body = body
  }
}

public struct OutboundResponse: Sendable {
  public var status: Int
  public var headers: [(name: String, value: String)]
  public var body: Data

  /// The first value of a header, its name in any case.
  public func header(_ name: String) -> String? {
    headers.first { $0.name.lowercased() == name.lowercased() }?.value
  }
}

public enum OutboundError: Error, Sendable, CustomStringConvertible {
  /// No answer came: the address refused, the name did not resolve, the connection broke.
  case unreachable(URL, reason: String)
  case timedOut(URL, after: Duration)
  case answerTooLarge(URL, limit: Int)

  public var description: String {
    switch self {
    case .unreachable(let url, let reason): "\(url.absoluteString) did not answer: \(reason)"
    case .timedOut(let url, let after): "\(url.absoluteString) did not answer within \(after)"
    case .answerTooLarge(let url, let limit):
      "\(url.absoluteString) answered more than \(limit) bytes"
    }
  }
}

/// The one client, for the process's life. It follows no redirect: an answer is the status the address gave, which a
/// caller reads, and no POST of the CLI's or Telegram's is sent on as a GET elsewhere.
private let client: HTTPClient = {
  var configuration = HTTPClient.Configuration.singletonConfiguration
  configuration.redirectConfiguration = .disallow
  return HTTPClient(eventLoopGroup: HTTPClient.defaultEventLoopGroup, configuration: configuration)
}()

/// Sends `request` and reads its whole answer, at most `answerLimit` bytes; a redirect is an answer, never followed.
public func send(
  _ request: OutboundRequest, timeout: Duration = .seconds(30), answerLimit: Int = 64 << 20
) async throws(OutboundError) -> OutboundResponse {
  var outgoing = HTTPClientRequest(url: request.url.absoluteString)
  outgoing.method = .init(rawValue: request.method.rawValue)
  for header in request.headers {
    outgoing.headers.add(name: header.name, value: header.value)
  }
  if let body = request.body {
    outgoing.body = .bytes(body)
  }
  let response: HTTPClientResponse
  var body = Data()
  do {
    response = try await client.execute(
      outgoing, timeout: .milliseconds(timeout.milliseconds))
    for try await chunk in response.body {
      body.append(contentsOf: chunk.readableBytesView)
      if body.count > answerLimit {
        throw OutboundError.answerTooLarge(request.url, limit: answerLimit)
      }
    }
  } catch let error as OutboundError {
    throw error
  } catch let error as HTTPClientError where error == .deadlineExceeded || error == .readTimeout {
    throw .timedOut(request.url, after: timeout)
  } catch {
    throw .unreachable(request.url, reason: String(describing: error))
  }
  return OutboundResponse(
    status: Int(response.status.code),
    headers: response.headers.map { (name: $0.name, value: $0.value) }, body: body)
}

extension Duration {
  fileprivate var milliseconds: Int64 {
    components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000
  }
}
