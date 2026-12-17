public import Foundation
import Synchronization

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// systemd's notify socket, faked: a datagram socket at a path that keeps each state serve sends.
public final class FakeNotifySocket: Sendable {
  public let path: String
  private let descriptor: Int32
  private let states = Mutex<[String]>([])

  init(path: String) throws {
    self.path = path
    #if canImport(Glibc)
      let datagram = Int32(SOCK_DGRAM.rawValue)
    #else
      let datagram = SOCK_DGRAM
    #endif
    let descriptor = socket(AF_UNIX, datagram, 0)
    self.descriptor = descriptor
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard descriptor >= 0, bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
      throw HarnessError(description: "no notify socket at \(path)")
    }
    withUnsafeMutableBytes(of: &address.sun_path) { unsafe $0.copyBytes(from: bytes) }
    let bound = withUnsafePointer(to: &address) { pointer in
      unsafe pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        unsafe bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
      }
    }
    guard bound else { throw HarnessError(description: "the notify socket \(path) did not bind") }
  }

  /// The states it took so far, in order.
  public var taken: [String] {
    states.withLock { $0 }
  }

  func receive() {
    var buffer = [UInt8](repeating: 0, count: 4_096)
    while true {
      let count = unsafe recv(descriptor, &buffer, buffer.count, 0)
      guard count > 0 else { return }
      let state = String(decoding: buffer[..<count], as: UTF8.self)
      states.withLock { $0.append(state) }
    }
  }

  func stop() {
    shutdown(descriptor, Int32(SHUT_RDWR))
    close(descriptor)
  }
}

/// Runs `body` with a notify socket in `folder`, closed when it returns.
public func withFakeNotifySocket<T>(in folder: URL, _ body: (FakeNotifySocket) async throws -> T)
  async throws -> T
{
  // macOS's sun_path holds 104 bytes, and its temporary folder's path is long
  let socket = try FakeNotifySocket(path: folder.appending(path: "n").path)
  let thread = Thread { socket.receive() }
  thread.start()
  defer { socket.stop() }
  return try await body(socket)
}
