import Foundation
import Synchronization
import Testing
import VigilWire

@testable import VigilSDK

/// What the stub answers and what it was sent, behind one lock: URLSession calls the stub on its own queue.
private struct Stubbed {
  var answer: (status: Int, body: String) = (200, storedAnswer)
  var failure: URLError?
  var request: URLRequest?
  var body = Data()
}

/// vigil's answer to a stored batch: its id and the service's settings.
private let storedAnswer =
  #"{"batchID":"0b6f3a5e-6c1d-4e5f-9a7b-2c3d4e5f6a7b","#
  + #""settings":{"rate":1,"threshold":"error","budgets":[]}}"#

private let stubbed = Mutex(Stubbed())

private final class StubProtocol: URLProtocol {
  static var answer: (status: Int, body: String) {
    get { stubbed.withLock { $0.answer } }
    set { stubbed.withLock { $0.answer = newValue } }
  }
  static var failure: URLError? {
    get { stubbed.withLock { $0.failure } }
    set { stubbed.withLock { $0.failure = newValue } }
  }
  static var request: URLRequest? {
    get { stubbed.withLock { $0.request } }
    set { stubbed.withLock { $0.request = newValue } }
  }
  static var body: Data {
    get { stubbed.withLock { $0.body } }
    set { stubbed.withLock { $0.body = newValue } }
  }

  override class func canInit(with _: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    Self.request = request
    // URLSession hands a protocol the body as a stream
    if let stream = request.httpBodyStream {
      stream.open()
      var data = Data()
      var buffer = [UInt8](repeating: 0, count: 4096)
      // unsafe: read writes at most maxLength bytes, the buffer's own count
      while case let n = unsafe stream.read(&buffer, maxLength: buffer.count), n > 0 {
        data.append(contentsOf: buffer.prefix(n))
      }
      Self.body = data
    }
    if let failure = Self.failure {
      client?.urlProtocol(self, didFailWithError: failure)
      return
    }
    guard let url = request.url,
      let response = HTTPURLResponse(
        url: url, statusCode: Self.answer.status, httpVersion: nil, headerFields: nil)
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(Self.answer.body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
}

/// The stub's answer is shared: these run one at a time.
@Suite(.serialized) struct HTTPSenderTests {
  init() {
    StubProtocol.answer = (200, storedAnswer)
    StubProtocol.failure = nil
  }

  private func sender() throws -> HTTPSender {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    return HTTPSender(
      url: try #require(URL(string: "https://vigil.example.com")), key: "key-1",
      session: URLSession(configuration: configuration))
  }

  private let batch = API.SendRecords.Input(
    batchID: "0b6f3a5e-6c1d-4e5f-9a7b-2c3d4e5f6a7b", launch: launch("2.2"), launchStart: true,
    records: [.line(line("nav login"))])

  /// vigil's error body, every field the API says it always has.
  private func refusal(_ status: Int, _ detail: String) -> String {
    #"{"errors":[{"code":"CODE","detail":"\#(detail)","status":"\#(status)","title":"Title"}]}"#
  }

  /// The API's batch method as ingest reads it: plain JSON, the ingest key as a bearer.
  @Test func aStoredBatchIsPostedWholeAsPlainJSONWithTheBearerKey() throws {
    #expect(try sender().send(batch) == storedAtOne)
    let request = try #require(StubProtocol.request)
    #expect(request.url?.absoluteString == "https://vigil.example.com/v1/SendRecords")
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    #expect(request.value(forHTTPHeaderField: "Content-Encoding") == nil)
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer key-1")
    #expect(try JSONDecoder().decode(API.SendRecords.Input.self, from: StubProtocol.body) == batch)
  }

  /// A settings call names the install's release and is answered with the service's settings, which the next launch
  /// samples by.
  @Test func aSettingsCallIsAnsweredWithTheServicesSettings() throws {
    StubProtocol.answer = (
      200,
      #"{"settings":{"rate":0.25,"threshold":"warn","budgets":[{"operation":"checkout","milliseconds":800}]}}"#
    )
    let named = launch("2.2")
    let call = API.GetSettings.Input(
      installID: named.installID, version: named.version, build: named.build,
      environment: named.environment, platform: named.platform)
    #expect(
      try sender().ask(call)
        == .stored(
          settings(
            rate: 0.25, threshold: .warn,
            budgets: [API.OperationBudget(operation: "checkout", milliseconds: 800)])))
    let request = try #require(StubProtocol.request)
    #expect(request.url?.absoluteString == "https://vigil.example.com/v1/GetSettings")
    #expect(try JSONDecoder().decode(API.GetSettings.Input.self, from: StubProtocol.body) == call)
    StubProtocol.answer = (400, refusal(400, "no such release"))
    #expect(try sender().ask(call) == .refused("no such release"))
  }

  @Test func a400IsRefusedWithVigilsDetail() throws {
    StubProtocol.answer = (400, refusal(400, "the body is no batch"))
    #expect(try sender().send(batch) == .refused("the body is no batch"))
  }

  /// Only a 400 says the batch itself is wrong; a wrong key or a busy vigil must not cost the device its lines.
  @Test func everyOtherStatusIsLater() throws {
    StubProtocol.answer = (503, refusal(503, "ingest is behind"))
    #expect(try sender().send(batch) == .later("http 503: ingest is behind"))
    StubProtocol.answer = (429, refusal(429, "rate limited"))
    #expect(try sender().send(batch) == .later("http 429: rate limited"))
    StubProtocol.answer = (401, refusal(401, "unknown ingest key"))
    #expect(try sender().send(batch) == .later("http 401: unknown ingest key"))
  }

  /// `sendRecords` encodes a sealed batch again: its bytes must be the file's, or a batch the cap let through could
  /// pass it as sent, and the queue measures the cap by the client's encoding (keys sorted, a `/` written bare, which a
  /// line with a path shows).
  @Test func aSealedBatchIsSentAsTheBytesItWasSealedAs() throws {
    let queue = LogQueue(dir: try temporaryDirectory())
    _ = try queue.open(launch: launch("2.2"))
    _ = try queue.append(line("player.select path=/music/a"))
    _ = try queue.seal()
    let file = try #require(try queue.batches().first)
    #expect(try sender().send(#require(try queue.read(file))) == storedAtOne)
    #expect(StubProtocol.body == (try Data(contentsOf: file)))
  }

  /// A 200 of something in front of vigil (Caddy's empty one where no route matches) stored nothing: the batch
  /// stays on the device.
  @Test func a200ThatIsNotVigilsAnswerIsLater() throws {
    let long = String(repeating: "x", count: 300)
    // a batchID alone is no answer of a vigil this SDK speaks to, which answers settings too
    let noSettings = #"{"batchID":"0b6f3a5e-6c1d-4e5f-9a7b-2c3d4e5f6a7b"}"#
    for (body, said) in [
      ("", "an empty body"), ("{}", "{}"), (long, String(long.prefix(200))),
      (noSettings, noSettings),
    ] {
      StubProtocol.answer = (200, body)
      #expect(try sender().send(batch) == .later("http 200: not vigil's answer: \(said)"))
    }
  }

  /// A 400 that is no error body is refused with its text, cut short, and one that names no error with no detail.
  @Test func a400ThatNamesNoErrorIsRefused() throws {
    StubProtocol.answer = (400, "<html>" + String(repeating: "x", count: 300))
    #expect(try sender().send(batch) == .refused("<html>" + String(repeating: "x", count: 194)))
    StubProtocol.answer = (400, #"{"errors":[]}"#)
    #expect(try sender().send(batch) == .refused("no detail"))
  }

  /// No later try could write it either, so the recorder drops it, with a line that names the field.
  @Test func aBatchJSONCannotHoldIsRefusedWithItsFieldAndWhy() throws {
    var unwritable = batch
    unwritable.records = [.line(line("nav login", at: Date(timeIntervalSince1970: .infinity)))]
    #expect(
      try sender().send(unwritable)
        == .refused("records[0].line.at: a time outside the years -9999 to 9999"))
  }

  @Test func aProxysErrorPageIsLaterAndSaidAsItIs() throws {
    StubProtocol.answer = (502, "<html>Bad Gateway</html>")
    #expect(try sender().send(batch) == .later("http 502: <html>Bad Gateway</html>"))
  }

  @Test func aRequestTheNetworkFailsIsLater() throws {
    StubProtocol.failure = URLError(.notConnectedToInternet)
    guard case .later(let reason) = try sender().send(batch) else {
      Issue.record("a batch that never reached vigil is kept for later")
      return
    }
    #expect(!reason.isEmpty)
  }
}
