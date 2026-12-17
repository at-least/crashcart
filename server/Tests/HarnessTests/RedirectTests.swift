import Foundation
import Synchronization
import Testing

@testable import VigilHarness

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// A stop while a client holds a connection open and has not sent its request's whole head returns: the address gives
/// up that connection rather than waiting for the rest, which a client that stalled or was stopped never sends.
@Test func aRedirectingAddressStopsWhileAClientHasSentNoWholeHead() async throws {
  let address = try RedirectingAddress(location: "http://127.0.0.1:1/")
  let thread = Thread { address.serve() }
  thread.start()
  // a test that ends before its stop below still stops the address, whose thread would poll for the rest of the run;
  // after that stop this one returns at once
  defer { address.stop() }
  let client = try connectedClient(to: address.url)
  defer { close(client) }
  let head = Array("GET /stalled HTTP/1.1\r\n".utf8)
  #expect(head.withUnsafeBytes { unsafe send(client, $0.baseAddress, $0.count, 0) } == head.count)
  let clock = ContinuousClock()
  let acceptDeadline = clock.now + .seconds(20)
  while address.acceptedCount == 0 {
    try #require(clock.now < acceptDeadline, "the address did not accept the client within 20 s")
    try await Task.sleep(for: .milliseconds(10))
  }
  let stopped = Mutex(false)
  let stopping = Thread {
    address.stop()
    stopped.withLock { $0 = true }
  }
  stopping.start()
  let stopDeadline = clock.now + .seconds(5)
  while !stopped.withLock({ $0 }) && clock.now < stopDeadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(
    stopped.withLock { $0 },
    "stop did not return within 5 s while a client held a connection with half a request's head")
  #expect(address.taken.isEmpty)
}

/// A TCP socket connected to `url`'s 127.0.0.1 port.
private func connectedClient(to url: URL) throws -> Int32 {
  #if canImport(Glibc)
    let stream = Int32(SOCK_STREAM.rawValue)
  #else
    let stream = SOCK_STREAM
  #endif
  let client = socket(AF_INET, stream, 0)
  guard client >= 0, let port = url.port else {
    throw HarnessError(description: "no client socket for \(url)")
  }
  var address = sockaddr_in()
  address.sin_family = sa_family_t(AF_INET)
  address.sin_addr.s_addr = unsafe inet_addr("127.0.0.1")
  address.sin_port = UInt16(port).bigEndian
  let connected = withUnsafePointer(to: &address) { pointer in
    unsafe pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      unsafe connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
    }
  }
  guard connected else {
    let cause = unsafe String(cString: strerror(errno))
    close(client)
    throw HarnessError(description: "the client did not connect to \(url): \(cause)")
  }
  return client
}
