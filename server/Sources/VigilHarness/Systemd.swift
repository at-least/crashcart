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
  private let isStopping = Mutex(false)
  /// Signalled when `receive` returns: the socket is closed only after, so its number, which the system then gives
  /// another test's descriptor, is never read here again.
  private let receiverEnded = DispatchSemaphore(value: 0)

  init(path: String) throws {
    self.path = path
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
      throw HarnessError(
        description:
          "no notify socket at \(path): \(bytes.count) bytes, past sun_path's \(MemoryLayout.size(ofValue: address.sun_path))"
      )
    }
    #if canImport(Glibc)
      let datagram = Int32(SOCK_DGRAM.rawValue)
    #else
      let datagram = SOCK_DGRAM
    #endif
    let descriptor = socket(AF_UNIX, datagram, 0)
    guard descriptor >= 0 else {
      throw HarnessError(
        description: unsafe "no notify socket at \(path): \(String(cString: strerror(errno)))")
    }
    self.descriptor = descriptor
    withUnsafeMutableBytes(of: &address.sun_path) { unsafe $0.copyBytes(from: bytes) }
    let bound = withUnsafePointer(to: &address) { pointer in
      unsafe pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        unsafe bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
      }
    }
    guard bound else {
      let cause = unsafe String(cString: strerror(errno))
      close(descriptor)
      throw HarnessError(description: "the notify socket \(path) did not bind: \(cause)")
    }
  }

  /// The states it took so far, in order.
  public var taken: [String] {
    states.withLock { $0 }
  }

  /// Keeps each state sent until `stop`, polling 50 ms at a time: a stop is seen without a wake-up of a blocked
  /// `recv`, which shutdown gives on Linux and not on macOS.
  func receive() {
    defer { receiverEnded.signal() }
    var buffer = [UInt8](repeating: 0, count: 4_096)
    while !isStopping.withLock({ $0 }) {
      guard isReadable(descriptor, withinMilliseconds: 50) else { continue }
      let count = unsafe recv(descriptor, &buffer, buffer.count, 0)
      guard count >= 0 else { return }
      if count > 0 {
        let state = String(decoding: buffer[..<count], as: UTF8.self)
        states.withLock { $0.append(state) }
      }
    }
  }

  /// Ends `receive`, waits until it has returned, and only then closes the socket.
  func stop() {
    isStopping.withLock { $0 = true }
    receiverEnded.wait()
    close(descriptor)
  }
}

/// Whether `descriptor` has something to read (or a connection to accept) within `milliseconds`; an interrupted wait
/// answers false, for the caller's loop to look again.
func isReadable(_ descriptor: Int32, withinMilliseconds milliseconds: Int32) -> Bool {
  var entry = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
  return unsafe poll(&entry, 1, milliseconds) > 0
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
