public import Foundation
import Synchronization

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// An address on a free port that answers every request 302 with `location`, and keeps the path of each.
final class RedirectingAddress: Sendable {
  let url: URL
  let location: String
  private let listener: Int32
  private let paths = Mutex<[String]>([])
  private let accepted = Mutex(0)
  private let isStopping = Mutex(false)
  /// Signalled when `serve` returns: the listener is closed only after, so its number, which the system then gives
  /// another test's descriptor, is never accepted on here again.
  private let serverEnded = DispatchSemaphore(value: 0)

  init(location: String) throws {
    self.location = location
    #if canImport(Glibc)
      let stream = Int32(SOCK_STREAM.rawValue)
    #else
      let stream = SOCK_STREAM
    #endif
    let listener = socket(AF_INET, stream, 0)
    self.listener = listener
    guard listener >= 0 else {
      throw HarnessError(description: "the redirecting address has no socket")
    }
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
    // non-blocking: on a BSD-derived system (macOS) a connection reset between the poll and the accept is taken off the
    // queue, and a blocking accept would wait for another, which the stop could not end (Unix Network Programming,
    // 16.6)
    let nonBlocking = fcntl(listener, F_SETFL, fcntl(listener, F_GETFL) | O_NONBLOCK) == 0
    guard bound, nonBlocking,
      let url = URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))")
    else {
      close(listener)
      throw HarnessError(description: "the redirecting address did not listen")
    }
    self.url = url
  }

  var taken: [String] {
    paths.withLock { $0 }
  }

  /// The connections `serve` accepted so far, whether or not their request's head came whole.
  var acceptedCount: Int {
    accepted.withLock { $0 }
  }

  /// Answers each connection until `stop`, polling 50 ms at a time: a stop is seen without a wake-up of a blocked
  /// `accept`, which shutdown gives on Linux and not on macOS. A connection that ended before its accept is passed by.
  func serve() {
    defer { serverEnded.signal() }
    while !isStopping.withLock({ $0 }) {
      guard isReadable(listener, withinMilliseconds: 50) else { continue }
      let connection = accept(listener, nil, nil)
      guard connection >= 0 else {
        if [EAGAIN, EWOULDBLOCK, ECONNABORTED, EINTR].contains(errno) {
          continue
        }
        return
      }
      accepted.withLock { $0 += 1 }
      answer(connection)
      close(connection)
    }
  }

  /// Ends `serve`, waits until it has returned, and only then closes the listener. A stop after the first returns at
  /// once: the listener is the first's to close, and `serve` signals its end once.
  func stop() {
    let wasStopping = isStopping.withLock { stopping in
      defer { stopping = true }
      return stopping
    }
    guard !wasStopping else { return }
    serverEnded.wait()
    close(listener)
  }

  /// Reads the request's head, keeps its path, and answers the redirect; a body the request sends is left unread. It
  /// polls 50 ms at a time and gives the connection up at `stop`: a client that stalled before its head's end would
  /// otherwise hold `serve`, and the `stop` waiting for it, forever.
  private func answer(_ connection: Int32) {
    var received: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: 4_096)
    while !String(decoding: received, as: UTF8.self).contains("\r\n\r\n") {
      guard !isStopping.withLock({ $0 }) else { return }
      guard isReadable(connection, withinMilliseconds: 50) else { continue }
      let count = unsafe recv(connection, &buffer, buffer.count, 0)
      guard count > 0 else { return }
      received += buffer[..<count]
    }
    let requestLine = String(decoding: received, as: UTF8.self).split(separator: "\r\n").first ?? ""
    let path = requestLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
    paths.withLock { $0.append(path) }
    let response = Array(
      ("HTTP/1.1 302 Found\r\nLocation: \(location)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        .utf8)
    _ = response.withUnsafeBytes { unsafe send(connection, $0.baseAddress, $0.count, 0) }
  }
}

/// Runs `body` with a server whose address answers every request 302 with `location`, for a tool run against it to see
/// a redirect: its `run` runs vigil with that address as `VIGIL_URL`, and each process's output goes to
/// `folder`. `body` also gets the paths the address was asked for so far.
public func withRedirectingAddress<T>(
  in folder: URL, location: String,
  _ body: (Server, @Sendable () -> [String]) async throws -> T
) async throws -> T {
  let address = try RedirectingAddress(location: location)
  let thread = Thread { address.serve() }
  thread.start()
  defer { address.stop() }
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  return try await body(
    Server(url: address.url, folder: folder, standingClock: nil), { address.taken })
}
