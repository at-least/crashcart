import CZlib
public import Foundation
import Outbound

/// The built `vigil` binary: swift build (or swift test) puts it beside the server's other products.
let binary = URL(filePath: #filePath).deletingLastPathComponent()
  .appending(path: "../../.build/debug/vigil").standardizedFileURL

public struct HarnessError: Error, CustomStringConvertible {
  public var description: String

  public init(description: String) {
    self.description = description
  }
}

/// Not `Method`: on macOS that is also the Objective-C runtime's type, which Foundation brings in.
public enum RequestMethod: String, Sendable {
  case get = "GET"
  case head = "HEAD"
  case post = "POST"
}

/// What the server answered.
public struct Response: Sendable {
  public var status: Int
  public var headers: [(name: String, value: String)]
  public var body: Data

  /// The first value of a header, its name in any case.
  public func header(_ name: String) -> String? {
    headers.first { $0.name.lowercased() == name.lowercased() }?.value
  }
}

/// A `vigil serve` the harness started, on a free port with a SQLite file and a `BLOB_DIR` of its own.
public struct Server: Sendable {
  public let url: URL
  /// The test's folder: the database, the blobs, and each process's output.
  public let folder: URL
  /// The clock every vigil process of this server reads, nil when that is the machine's.
  let standingClock: ServerClock?

  /// The clock every vigil process of this server reads, for the test to read and move: refused on a server that
  /// runs on the machine's.
  public var clock: ServerClock {
    get throws {
      guard let standingClock else {
        throw HarnessError(
          description:
            "this server is on the machine's clock, which no test moves: start it by withServer, not by "
            + "withServerOnTheMachinesClock")
      }
      return standingClock
    }
  }

  /// The environment of every vigil process the harness runs for this server.
  var environment: [String] {
    [
      "DATABASE_PATH=\(folder.appending(path: "vigil.db").path)",
      "BLOB_DIR=\(folder.appending(path: "blobs").path)",
      "PUBLIC_URL=\(url.absoluteString)", "VIGIL_URL=\(url.absoluteString)",
    ] + (standingClock.map { ["CLOCK_FILE=\($0.file.path)"] } ?? [])
  }

  /// Runs `vigil <arguments>` against this server: an admin command on its database, or a tool with
  /// `VIGIL_TOKEN` in `environment`.
  public func run(_ arguments: [String], environment extra: [String] = []) async throws -> Run {
    let name = "run-\(UUID().uuidString)"
    let process = try start(
      arguments, environment: environment + extra, output: folder.appending(path: name))
    // a command that should end but serves on would hold the test, and the gate, for ever
    let ended = await withTaskGroup(of: ChildEnd?.self) { group in
      group.addTask { await process.end }
      group.addTask {
        try? await Task.sleep(for: hangLimit)
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first
    }
    guard let end = ended else {
      await process.stop()
      throw HarnessError(
        description:
          "vigil \(arguments.joined(separator: " ")) ran past \(hangLimit) and was stopped")
    }
    return Run(
      end: end,
      stdout: try String(contentsOf: folder.appending(path: "\(name).out"), encoding: .utf8),
      stderr: try String(contentsOf: folder.appending(path: "\(name).err"), encoding: .utf8))
  }

  /// Sends a request to the server's `path` (with its query).
  public func send(
    _ method: RequestMethod, _ path: String, headers: [(name: String, value: String)] = [],
    body: Data? = nil
  ) async throws -> Response {
    guard let target = URL(string: url.absoluteString + path),
      let outbound = OutboundRequest.Method(rawValue: method.rawValue)
    else {
      throw HarnessError(description: "\(method.rawValue) \(path) does not make a request")
    }
    let answer = try await Outbound.send(
      OutboundRequest(method: outbound, url: target, headers: headers, body: body))
    return Response(status: answer.status, headers: answer.headers, body: answer.body)
  }

  /// The JSON lines `serve` has written so far.
  public func journal() throws -> [String] {
    try String(contentsOf: folder.appending(path: "serve.out"), encoding: .utf8)
      .split(separator: "\n").map(String.init).filter { $0.hasPrefix("{") }
  }
}

/// How long one command the harness runs may take, and serve may take to listen: there to end what hangs, which never
/// ends, so far past what any honest run takes. GitHub's Mac of 3 cores has stalled for over a minute in which no test
/// ended, and a 30 s limit stopped `vigil project create` there.
let hangLimit: Duration = .seconds(120)

public struct Run: Sendable {
  public var end: ChildEnd
  public var stdout: String
  public var stderr: String
}

/// Starts `vigil serve` on a free port with a folder of the test's own, runs `body`, and stops it.
public func withServer<T>(_ body: (Server) async throws -> T) async throws -> T {
  try await withFolder { folder in try await withServer(in: folder, body) }
}

/// Runs `body` with a new folder of the test's own, deleted when it returns or throws, once one of `testSlots` is free.
/// It refuses a `withFolder` inside another, which could wait for a slot that only its caller gives back.
public func withFolder<T>(_ body: (URL) async throws -> T) async throws -> T {
  guard !isHoldingASlot else {
    throw HarnessError(
      description:
        "withFolder, or withServer without a folder, was called inside another's body: give the inner one a folder made "
        + "in the outer's")
  }
  await testSlots.take()
  do {
    let result = try await $isHoldingASlot.withValue(true) { try await withFolderNow(body) }
    await testSlots.giveBack()
    return result
  } catch {
    await testSlots.giveBack()
    throw error
  }
}

private func withFolderNow<T>(_ body: (URL) async throws -> T) async throws -> T {
  let folder = FileManager.default.temporaryDirectory.appending(
    path: "vigil-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  do {
    let result = try await body(folder)
    try FileManager.default.removeItem(at: folder)
    return result
  } catch {
    try? FileManager.default.removeItem(at: folder)
    throw error
  }
}

/// Starts `vigil serve` on the database and blobs in `folder` (made by `vigil init` where there are none yet,
/// or left by an earlier server of the test), its clock standing `clockOffsetSeconds` past the test's start
/// (`ServerClock`), with `environment` beside the harness's.
public func withServer<T>(
  in folder: URL, clockOffsetSeconds: Int64 = 0, environment: [String] = [],
  _ body: (Server) async throws -> T
) async throws -> T {
  let clock = ServerClock(folder: folder)
  try clock.set(offsetSeconds: clockOffsetSeconds)
  return try await withServer(
    in: folder, standingClock: clock, environment: environment, body)
}

/// Runs `body` with a server of a folder of its own on the machine's clock: for a test whose client stamps its lines by
/// a real device's, which would be in a standing clock's future, and for what serve does with no lever set.
public func withServerOnTheMachinesClock<T>(_ body: (Server) async throws -> T) async throws -> T {
  try await withFolder { folder in
    try await withServer(in: folder, standingClock: nil, environment: [], body)
  }
}

private func withServer<T>(
  in folder: URL, standingClock: ServerClock?, environment: [String],
  _ body: (Server) async throws -> T
) async throws -> T {
  let unbound = Server(
    url: URL(filePath: "/"), folder: folder, standingClock: standingClock)
  try await unbound.installIfNew()
  let serving = try unbound.start(
    ["serve"], environment: unbound.environment + ["LISTEN_ADDR=127.0.0.1:0"] + environment,
    output: folder.appending(path: "serve"))
  do {
    let port = try await listeningPort(
      folder.appending(path: "serve.out"), errors: folder.appending(path: "serve.err"),
      serving: serving)
    guard let url = URL(string: "http://127.0.0.1:\(port)") else {
      throw HarnessError(description: "port \(port) makes no URL")
    }
    let result = try await body(
      Server(url: url, folder: folder, standingClock: standingClock))
    await serving.stop()
    return result
  } catch {
    await serving.stop()
    throw error
  }
}

/// Waits for serve's `serve: listening` line in `output`, at most `hangLimit` by the clock; a refusal holds what serve
/// wrote to `output` and `errors`, not the files' paths, as the test's folder is deleted before the refusal is read.
func listeningPort(_ output: URL, errors: URL, serving: Child) async throws -> Int {
  struct Listening: Decodable {
    var msg: String
    var port: Int?
  }
  let clock = ContinuousClock()
  let deadline = clock.now + hangLimit
  while clock.now < deadline {
    // whether it ended, taken before the output is read: an end seen after would come with a text read before serve's
    // last lines
    let hasEnded = !serving.isRunning
    // nil, a file serve has not made yet, is as yet no line
    let text = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
    for line in text.split(separator: "\n") where line.hasPrefix("{") {
      if let listening = try? JSONDecoder().decode(Listening.self, from: Data(line.utf8)),
        listening.msg == "serve: listening", let port = listening.port
      {
        return port
      }
    }
    if hasEnded {
      throw HarnessError(
        description:
          "vigil serve exited before it listened; \(whatWasWritten(to: [output, errors]))")
    }
    try await Task.sleep(for: .milliseconds(50))
  }
  throw HarnessError(
    description:
      "vigil serve did not listen within \(hangLimit); \(whatWasWritten(to: [output, errors]))")
}

/// What a child wrote to each of `files`, by the file's name, for a refusal to hold; a file that cannot be read says why.
func whatWasWritten(to files: [URL]) -> String {
  files.map { file in
    do {
      return "\(file.lastPathComponent) holds:\n\(try String(contentsOf: file, encoding: .utf8))"
    } catch {
      return "\(file.lastPathComponent) could not be read: \(error)"
    }
  }.joined(separator: "\n")
}

extension Server {
  /// Runs `vigil init` where the folder holds no database yet, as an install does once: no other command makes one.
  func installIfNew() async throws {
    guard !FileManager.default.fileExists(atPath: folder.appending(path: "vigil.db").path)
    else {
      return
    }
    let made = try await run(["init"])
    guard made.end == .exited(0) else {
      throw HarnessError(description: "vigil init failed: \(made.stderr)")
    }
  }

  /// Starts the binary with `arguments`, its stdout and stderr in `<output>.out` and `<output>.err` (a pipe nobody
  /// drains would fill and stop the server).
  func start(_ arguments: [String], environment: [String], output: URL) throws -> Child {
    guard FileManager.default.isExecutableFile(atPath: binary.path) else {
      throw HarnessError(
        description:
          "no vigil binary at \(binary.path): build it with swift build --package-path server")
    }
    // a name given twice keeps its last value, so a test's setting replaces the harness's
    var settings: [(name: Substring, variable: String)] = []
    for variable in environment {
      let name = variable.prefix { $0 != "=" }
      settings.removeAll { $0.name == name }
      settings.append((name, variable))
    }
    return try Child(
      binary.path, arguments, environment: settings.map(\.variable), output: output.path + ".out",
      errorOutput: output.path + ".err")
  }
}

/// The gzip stream of `bytes`, by the system's zlib, as Android's SDK sends a batch.
public func gzip(_ bytes: Data) throws -> Data {
  var stream = unsafe z_stream()
  // 16 + MAX_WBITS: a gzip header and trailer around the deflate stream
  guard
    unsafe deflateInit2_(
      &stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 16 + MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
      ZLIB_VERSION,
      Int32(MemoryLayout<z_stream>.size)) == Z_OK
  else { throw HarnessError(description: "zlib's deflate did not start") }
  defer { unsafe deflateEnd(&stream) }
  var input = [UInt8](bytes)
  var output = unsafe [UInt8](
    repeating: 0, count: Int(deflateBound(&stream, UInt(input.count))) + 64)
  let status = input.withUnsafeMutableBufferPointer { source in
    output.withUnsafeMutableBufferPointer { target in
      unsafe stream.next_in = source.baseAddress
      unsafe stream.avail_in = UInt32(source.count)
      unsafe stream.next_out = target.baseAddress
      unsafe stream.avail_out = UInt32(target.count)
      return unsafe deflate(&stream, Z_FINISH)
    }
  }
  guard status == Z_STREAM_END else {
    throw HarnessError(description: "zlib's deflate ended with \(status)")
  }
  return unsafe Data(output[..<Int(stream.total_out)])
}
