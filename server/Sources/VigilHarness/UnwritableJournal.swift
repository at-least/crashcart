public import Foundation
import Outbound

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// A standard output no line can be written to.
public enum UnwritableJournal: Sendable {
  /// A pipe whose reader has gone: a write is EPIPE, and SIGPIPE to a process that takes it.
  case closedPipe
  #if os(Linux)
    /// /dev/full: every write is ENOSPC.
    case fullDisk
  #endif
}

/// Starts `vigil serve` in `folder` with its standard output `journal`, runs `body`, and answers how serve ended:
/// stopped by the harness after `body`, or by itself during it; a serve that ends before it answers /health, or never
/// answers it, throws what it said. The port is one the harness found free, as no
/// `serve: listening` line can be read.
public func withServer(
  in folder: URL, unwritable journal: UnwritableJournal, _ body: (Server) async throws -> Void
) async throws -> ChildEnd? {
  let port = try freePort()
  guard let url = URL(string: "http://127.0.0.1:\(port)") else {
    throw HarnessError(description: "port \(port) makes no URL")
  }
  let clock = ServerClock(folder: folder)
  try clock.set(offsetSeconds: 0)
  let server = Server(url: url, folder: folder, standingClock: clock)
  try await server.installIfNew()
  let output: String
  var reader: Int32?
  switch journal {
  case .closedPipe:
    output = folder.appending(path: "serve.pipe").path
    guard unsafe mkfifo(output, 0o600) == 0 else {
      throw HarnessError(
        description: unsafe "mkfifo \(output): \(String(cString: strerror(errno)))")
    }
    // a reader until serve has opened its end, which would wait for one: without it the spawn would never return
    let opened = unsafe open(output, O_RDONLY | O_NONBLOCK)
    guard opened >= 0 else {
      throw HarnessError(
        description: unsafe "open \(output) to read: \(String(cString: strerror(errno)))")
    }
    reader = opened
  #if os(Linux)
    case .fullDisk:
      output = "/dev/full"
  #endif
  }
  // closed once serve has its end, or failed to start: from then on a write is EPIPE
  let serving: Child
  do {
    defer {
      if let reader {
        close(reader)
      }
    }
    serving = try Child(
      binary.path, ["serve"],
      environment: server.environment + ["LISTEN_ADDR=127.0.0.1:\(port)"], output: output,
      errorOutput: folder.appending(path: "serve.err").path)
  }
  do {
    try await waitForHealth(server, serving: serving, errors: folder.appending(path: "serve.err"))
    try await body(server)
    await serving.stop()
    return await serving.end
  } catch {
    await serving.stop()
    throw error
  }
}

/// Waits until `server` answers /health 200 while `serving` runs, asking `polls` times 50 ms apart; throws, with what
/// serve wrote to `errors`, that it ended first or that it did not answer when the polls run out. The refusal holds the
/// text, not the file's path: the test's folder, `errors` with it, is deleted before the refusal is read.
func waitForHealth(_ server: Server, serving: Child, errors: URL, polls: Int = 400) async throws {
  for _ in 0..<polls where serving.isRunning {
    if (try? await server.send(.get, "/health"))?.status == 200 {
      return
    }
    try await Task.sleep(for: .milliseconds(50))
  }
  // whether it ended, taken before serve.err is read: an end seen after would come with a text read before serve's
  // last lines
  let hasEnded = !serving.isRunning
  let said = whatWasWritten(to: [errors])
  guard !hasEnded else {
    throw HarnessError(description: "serve ended before it answered /health; \(said)")
  }
  throw HarnessError(
    description:
      "serve did not answer /health 200 at \(server.url) within \(polls) polls 50 ms apart; \(said)"
  )
}

/// A port of 127.0.0.1 nothing listened on a moment ago, below the ports the system hands a server that asks for any
/// (32768 and up on Linux, 49152 and up on macOS): the tests beside this one start such servers all the time, and one
/// of them took a port found free here before serve bound it.
private let belowAssignedPorts: ClosedRange<UInt16> = 20000...29999

private func freePort() throws -> UInt16 {
  #if canImport(Glibc)
    let stream = Int32(SOCK_STREAM.rawValue)
  #else
    let stream = SOCK_STREAM
  #endif
  let probe = socket(AF_INET, stream, 0)
  guard probe >= 0 else { throw HarnessError(description: "no socket to find a free port with") }
  defer { close(probe) }
  var address = sockaddr_in()
  address.sin_family = sa_family_t(AF_INET)
  address.sin_addr.s_addr = unsafe inet_addr("127.0.0.1")
  let length = socklen_t(MemoryLayout<sockaddr_in>.size)
  let first = UInt16.random(in: belowAssignedPorts)
  for port in [first...belowAssignedPorts.upperBound, belowAssignedPorts.lowerBound...first]
    .joined()
  {
    address.sin_port = port.bigEndian
    let bound = withUnsafeMutablePointer(to: &address) { pointer in
      unsafe pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { target in
        unsafe bind(probe, target, length) == 0
      }
    }
    if bound { return port }
  }
  throw HarnessError(description: "no free port on 127.0.0.1 in \(belowAssignedPorts)")
}
