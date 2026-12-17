import Foundation

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

extension Server {
  /// Sends a POST's head that declares a body of `length` bytes and sends none of it, and answers the status the
  /// server gives before it reads any: what a limit on a declared length is asked with, without sending the bytes.
  public func statusOfPost(
    _ path: String, declaringBytes length: Int, headers: [(name: String, value: String)]
  ) throws -> Int {
    guard let port = url.port else {
      throw HarnessError(description: "\(url.absoluteString) names no port")
    }
    return try postedHeadStatus(toPort: port, path, declaringBytes: length, headers: headers)
  }
}

// a free function: inside Server, `send` is its own method and not the C library's
private func postedHeadStatus(
  toPort port: Int, _ path: String, declaringBytes length: Int,
  headers: [(name: String, value: String)]
) throws -> Int {
  #if canImport(Glibc)
    let stream = Int32(SOCK_STREAM.rawValue)
  #else
    let stream = SOCK_STREAM
  #endif
  let connection = socket(AF_INET, stream, 0)
  guard connection >= 0 else {
    throw HarnessError(description: "no socket to port \(port)")
  }
  defer { close(connection) }
  var address = sockaddr_in()
  address.sin_family = sa_family_t(AF_INET)
  address.sin_addr.s_addr = unsafe inet_addr("127.0.0.1")
  address.sin_port = UInt16(port).bigEndian
  let connected = withUnsafePointer(to: &address) { pointer in
    unsafe pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { target in
      unsafe connect(connection, target, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
    }
  }
  guard connected else {
    throw HarnessError(description: "port \(port) took no connection")
  }
  // an answer that never comes fails the test at this bound instead of holding it
  var bound = timeval(tv_sec: 20, tv_usec: 0)
  unsafe setsockopt(
    connection, SOL_SOCKET, SO_RCVTIMEO, &bound, socklen_t(MemoryLayout<timeval>.size))
  let head = Array(
    ("POST \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(length)\r\n"
      + headers.map { "\($0.name): \($0.value)\r\n" }.joined() + "\r\n").utf8)
  guard head.withUnsafeBytes({ unsafe send(connection, $0.baseAddress, $0.count, 0) }) == head.count
  else {
    throw HarnessError(description: "the request's head was not sent")
  }
  var received: [UInt8] = []
  var buffer = [UInt8](repeating: 0, count: 4_096)
  while !received.contains(UInt8(ascii: "\n")) {
    let count = unsafe recv(connection, &buffer, buffer.count, 0)
    guard count > 0 else {
      throw HarnessError(description: "no answer to a POST \(path) declaring \(length) bytes")
    }
    received += buffer[..<count]
  }
  // "HTTP/1.1 400 Bad Request"
  let words = String(decoding: received, as: UTF8.self).split(separator: " ")
  guard words.count > 1, let status = Int(words[1]) else {
    throw HarnessError(description: "no status in the answer to POST \(path)")
  }
  return status
}
