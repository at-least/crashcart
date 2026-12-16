public import Foundation
import Synchronization

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Telegram's settings of a harness server: the three variables serve reads, naming a fake, or `off`.
public struct TelegramSettings: Sendable {
  public var environment: [String]

  /// Neither the token nor the chats: serve runs without Telegram.
  public static let off = TelegramSettings(environment: [])
}

/// One call the fake Bot API took.
public struct TelegramCall: Sendable, Equatable {
  /// getMe or sendMessage.
  public var method: String
  public var chat: Int64?
  public var text: String?
}

/// How the fake Bot API answers a sendMessage to a chat.
public enum SendAnswer: Sendable, Equatable {
  /// 200.
  case delivered
  /// 403, as a chat that blocked or removed the bot is answered.
  case blocked
  /// 400, as a chat Telegram does not know, or a message it refuses, is answered.
  case badRequest
  /// 500, as a Telegram in trouble answers.
  case serverError
  /// 303 to another path of the fake, where a client that followed it would be seen calling.
  case redirected
  /// 429, as Telegram answers a bot that sends too fast.
  case tooManyRequests
  /// The connection closed with no answer.
  case none
  /// The connection held open with no answer until the fake stops, as a Telegram that takes a request and says
  /// nothing.
  case held
}

/// How the fake Bot API answers getMe.
public enum GetMeAnswer: Sendable, Equatable {
  /// 200 with the bot.
  case bot
  /// 401 to every call, as Telegram answers a token it does not know.
  case unauthorized
  /// 404 to every call, as Telegram answers a token of no bot.
  case notFound
  /// The connection closed with no answer.
  case none
}

/// Telegram's Bot API, faked in the test's process on a free port: getMe and each chat's sendMessage answer as the
/// test says, a chat it names nothing for 200.
public final class FakeTelegram: Sendable {
  public let url: URL
  let sends: [(chat: Int64, answer: SendAnswer)]
  let getMe: GetMeAnswer
  private let listener: Int32
  private let calls = Mutex<[TelegramCall]>([])
  private let held = Mutex<[Int32]>([])

  init(sends: [(chat: Int64, answer: SendAnswer)], getMe: GetMeAnswer) throws {
    self.sends = sends
    self.getMe = getMe
    #if canImport(Glibc)
      let stream = Int32(SOCK_STREAM.rawValue)
    #else
      let stream = SOCK_STREAM
    #endif
    let listener = socket(AF_INET, stream, 0)
    self.listener = listener
    guard listener >= 0 else { throw HarnessError(description: "the fake Telegram has no socket") }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = unsafe inet_addr("127.0.0.1")
    address.sin_port = 0
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) { pointer in
      unsafe pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { target in
        unsafe bind(listener, target, length) == 0 && listen(listener, 16) == 0
          && getsockname(listener, target, &length) == 0
      }
    }
    guard bound, let url = URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))")
    else {
      close(listener)
      throw HarnessError(description: "the fake Telegram did not listen")
    }
    self.url = url
  }

  /// The calls it took so far, in order.
  public var taken: [TelegramCall] {
    calls.withLock { $0 }
  }

  /// The sendMessage calls it took so far.
  public var messages: [TelegramCall] {
    taken.filter { $0.method == "sendMessage" }
  }

  /// The settings with which serve tells `chats` through this fake.
  public func settings(chats: [Int64]) -> TelegramSettings {
    TelegramSettings(
      environment: [
        "TELEGRAM_BOT_TOKEN=123:fake", "TELEGRAM_API_URL=\(url.absoluteString)",
        "TELEGRAM_CHAT_IDS=\(chats.map(String.init).joined(separator: ","))",
      ])
  }

  func serve() {
    while true {
      let connection = accept(listener, nil, nil)
      guard connection >= 0 else { return }
      if answer(connection) {
        close(connection)
      } else {
        held.withLock { $0.append(connection) }
      }
    }
  }

  func stop() {
    for connection in held.withLock({ $0 }) {
      close(connection)
    }
    shutdown(listener, Int32(SHUT_RDWR))
    close(listener)
  }

  /// Answers one request, false when its connection is to stay open unanswered.
  private func answer(_ connection: Int32) -> Bool {
    var received: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 4_096)
    var head: [UInt8]?
    var bodyLength = 0
    while true {
      if let head, received.count >= head.count + 4 + bodyLength { break }
      let count = unsafe recv(connection, &buffer, buffer.count, 0)
      guard count > 0 else { return true }
      received += buffer[..<count]
      if head == nil, let end = headEnd(received) {
        head = Array(received[..<end])
        let text = String(decoding: received[..<end], as: UTF8.self).lowercased()
        bodyLength =
          text.split(separator: "\r\n").first { $0.hasPrefix("content-length:") }
          .flatMap {
            Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces))
          }
          ?? 0
      }
    }
    guard let head else { return true }
    let requestLine = String(decoding: head, as: UTF8.self).split(separator: "\r\n").first ?? ""
    let path = requestLine.split(separator: " ").dropFirst().first ?? ""
    let method = String(path.split(separator: "/").last ?? "")
    struct Message: Decodable {
      var chatID: Int64
      var text: String

      enum CodingKeys: String, CodingKey {
        case text
        case chatID = "chat_id"
      }
    }
    let body = Data(received[(head.count + 4)...].prefix(bodyLength))
    let message = try? JSONDecoder().decode(Message.self, from: body)
    calls.withLock {
      $0.append(TelegramCall(method: method, chat: message?.chatID, text: message?.text))
    }
    let chosen = message.flatMap { message in sends.first { $0.chat == message.chatID }?.answer }
    var location = ""
    let answered: (status: String, body: String)?
    switch (method, getMe, chosen ?? .delivered) {
    case (_, .unauthorized, _):
      answered = (
        "401 Unauthorized", #"{"ok":false,"error_code":401,"description":"Unauthorized"}"#
      )
    case (_, .notFound, _):
      answered = ("404 Not Found", #"{"ok":false,"error_code":404,"description":"Not Found"}"#)
    case ("sendMessage", _, .held):
      return false
    case ("getMe", .none, _), ("sendMessage", _, .none):
      answered = nil
    case ("getMe", .bot, _):
      answered = (
        "200 OK", #"{"ok":true,"result":{"id":123,"is_bot":true,"username":"crashcart_test_bot"}}"#
      )
    case ("sendMessage", _, .delivered):
      answered = ("200 OK", #"{"ok":true,"result":{"message_id":1}}"#)
    case ("sendMessage", _, .blocked):
      answered = (
        "403 Forbidden",
        #"{"ok":false,"error_code":403,"description":"Forbidden: bot was blocked by the user"}"#
      )
    case ("sendMessage", _, .badRequest):
      answered = (
        "400 Bad Request",
        #"{"ok":false,"error_code":400,"description":"Bad Request: chat not found"}"#
      )
    case ("sendMessage", _, .redirected):
      location = "Location: /bot123:fake/followed\r\n"
      answered = ("303 See Other", "{}")
    case ("sendMessage", _, .serverError):
      answered = (
        "500 Internal Server Error",
        #"{"ok":false,"error_code":500,"description":"Internal Server Error"}"#
      )
    case ("sendMessage", _, .tooManyRequests):
      answered = (
        "429 Too Many Requests",
        #"{"ok":false,"error_code":429,"description":"Too Many Requests: retry after 5","parameters":{"retry_after":5}}"#
      )
    default:
      answered = ("404 Not Found", #"{"ok":false,"error_code":404,"description":"Not Found"}"#)
    }
    guard let (status, answer) = answered else { return true }
    let response = Array(
      ("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(answer.utf8.count)\r\n"
        + "\(location)Connection: close\r\n\r\n\(answer)").utf8)
    _ = response.withUnsafeBytes { unsafe send(connection, $0.baseAddress, $0.count, 0) }
    return true
  }
}

/// Where a request's head ends: the index of its blank line's "\r\n\r\n".
private func headEnd(_ bytes: [UInt8]) -> Int? {
  guard bytes.count >= 4 else { return nil }
  return (0...(bytes.count - 4)).first {
    bytes[$0] == 13 && bytes[$0 + 1] == 10 && bytes[$0 + 2] == 13 && bytes[$0 + 3] == 10
  }
}

/// Runs `body` with Telegram's Bot API faked on a free port, stopped when it returns; a sendMessage to a chat of
/// `sends` is answered as it says, and getMe as `getMe` says.
public func withFakeTelegram<T>(
  sends: [(chat: Int64, answer: SendAnswer)] = [], getMe: GetMeAnswer = .bot,
  _ body: (FakeTelegram) async throws -> T
) async throws -> T {
  let telegram = try FakeTelegram(sends: sends, getMe: getMe)
  let thread = Thread { telegram.serve() }
  thread.start()
  defer { telegram.stop() }
  return try await body(telegram)
}
