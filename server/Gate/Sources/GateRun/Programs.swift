import Foundation

// How the gate runs a program: posix_spawn, as every program the server's package runs is (server/SPEC.md, hazard 15).

/// A check that refuses what it read, or a program that did not end with 0: the gate says `description`.
public struct Refused: Error, CustomStringConvertible {
  public let description: String

  public init(_ description: String) {
    self.description = description
  }
}

/// How a program ended: a signal's number is never read as an exit status.
public enum End: Equatable, Sendable, CustomStringConvertible {
  case exited(Int32)
  case signaled(Int32)

  public var description: String {
    switch self {
    case .exited(let status): "exit status \(status)"
    case .signaled(let signal): "signal \(signal)"
    }
  }
}

/// A program started and not yet waited for.
public struct Running: ~Copyable {
  private let pid: pid_t

  /// Starts `words`, found on PATH, with this process's environment and `environment` over it. Its output and its
  /// errors are this process's, or go to the files named.
  public init(
    _ words: [String], environment: [String: String] = [:], input: String = "/dev/null",
    output: String? = nil, errors: String? = nil
  ) throws {
    #if canImport(Darwin)
      var actions: posix_spawn_file_actions_t?
    #else
      var actions = unsafe posix_spawn_file_actions_t()
    #endif
    var steps = unsafe [posix_spawn_file_actions_init(&actions)]
    defer { unsafe posix_spawn_file_actions_destroy(&actions) }
    unsafe steps.append(posix_spawn_file_actions_addopen(&actions, 0, input, O_RDONLY, 0))
    // appended, so a program's output and its errors can share a file
    let write = O_WRONLY | O_CREAT | O_APPEND
    for (descriptor, file) in [(Int32(1), output), (2, errors)] {
      if let file {
        unsafe steps.append(
          posix_spawn_file_actions_addopen(&actions, descriptor, file, write, 0o644))
      }
    }
    if let failed = steps.first(where: { $0 != 0 }) {
      throw Refused(unsafe "cannot prepare \(named(words)): \(String(cString: strerror(failed)))")
    }
    let all = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    let argv = unsafe words.map { unsafe strdup($0) } + [nil]
    let envp = unsafe all.map { unsafe strdup("\($0)=\($1)") } + [nil]
    defer {
      for unsafe pointer in unsafe argv + envp {
        unsafe free(pointer)
      }
    }
    // what this process printed stays before what the program prints
    fflush(nil)
    var started = pid_t()
    let status = unsafe posix_spawnp(&started, words[0], &actions, nil, argv, envp)
    guard status == 0 else {
      throw Refused(unsafe "cannot start \(named(words)): \(String(cString: strerror(status)))")
    }
    pid = started
  }

  public consuming func wait() throws -> End {
    while true {
      if let end = try Self.ended(pid, options: 0) { return end }
    }
  }

  /// How it ended, or nil when it still runs after `seconds`.
  public consuming func wait(upTo seconds: Double) throws -> End? {
    let limit = ContinuousClock.now + .seconds(seconds)
    while true {
      if let end = try Self.ended(pid, options: WNOHANG) { return end }
      if ContinuousClock.now > limit { return nil }
      usleep(50_000)
    }
  }

  /// How the child `pid` ended, or nil while it has not. A wait the system refuses (no child of that pid) is no end.
  static func ended(_ pid: pid_t, options: Int32) throws -> End? {
    var raw: Int32 = 0
    let waited = unsafe waitpid(pid, &raw, options)
    if waited == -1 {
      guard errno == EINTR else {
        throw Refused(
          unsafe "cannot wait for the program \(pid): \(String(cString: strerror(errno)))")
      }
      try refuseIfInterrupted()
      return nil
    }
    guard waited == pid else { return nil }
    let signal = raw & 0x7f
    return signal == 0 ? .exited((raw >> 8) & 0xff) : .signaled(signal)
  }
}

/// The signal that asked this process to end, or 0. Written by a signal handler and read between programs: one whole
/// word, set once for good.
private nonisolated(unsafe) var interruption: Int32 = 0

/// From here SIGINT, SIGTERM and SIGHUP end the program being waited for with a refusal, so that what is under way
/// (a folder, a container, a server) is cleaned up on the way out, and `exitIfInterrupted` ends this process there.
public func cleanUpWhenInterrupted() {
  var action = sigaction()
  #if canImport(Darwin)
    unsafe action.__sigaction_u.__sa_handler = { unsafe interruption = $0 }
  #else
    unsafe action.__sigaction_handler.sa_handler = { unsafe interruption = $0 }
  #endif
  for signal in [SIGINT, SIGTERM, SIGHUP] {
    // without SA_RESTART: a wait under way ends with EINTR
    unsafe sigaction(signal, &action, nil)
  }
}

public func refuseIfInterrupted() throws {
  if unsafe interruption != 0 { throw Refused(unsafe "ended by signal \(interruption)") }
}

/// Ends this process, as a shell says a signal's end, when a signal asked it to: called where nothing is under way.
public func exitIfInterrupted() {
  if unsafe interruption != 0 { unsafe exit(128 + interruption) }
}

/// `words` as a message names them: a list of files is cut short.
private func named(_ words: [String]) -> String {
  let shown = 12
  let more = words.count > shown ? " and \(words.count - shown) more words" : ""
  return words.prefix(shown).joined(separator: " ") + more
}

/// Runs `words` to their end, their output this process's, and refuses any end but 0.
public func run(_ words: [String], environment: [String: String] = [:]) throws {
  let end = try Running(words, environment: environment).wait()
  guard end == .exited(0) else { throw Refused("\(named(words)) ended with \(end)") }
}

/// What `words` print, without the newlines at its end; their errors are this process's. Refuses any end but 0.
public func answer(_ words: [String], environment: [String: String] = [:]) throws -> String {
  try inFolder { folder in
    let output = "\(folder)/output"
    let end = try Running(words, environment: environment, output: output).wait()
    guard end == .exited(0) else {
      throw Refused("\(named(words)) ended with \(end)")
    }
    return try trimmed(output)
  }
}

/// How `words` end, whatever the end, and what they print, their errors with it.
public func attempt(
  _ words: [String], environment: [String: String] = [:]
) throws -> (end: End, text: String) {
  try inFolder { folder in
    let output = "\(folder)/output"
    let end = try Running(words, environment: environment, output: output, errors: output).wait()
    return (end, try trimmed(output))
  }
}

/// Runs `work` with the path of an empty folder of its own, gone after it.
public func inFolder<Result>(_ work: (String) throws -> Result) throws -> Result {
  let folder = FileManager.default.temporaryDirectory.appending(
    path: "crashcart-gate-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  return try work(folder.path)
}

/// The text of a file a program wrote, without the newlines at its end; a program's output need be no UTF-8.
private func trimmed(_ path: String) throws -> String {
  var text = Substring(
    decoding: try Data(contentsOf: URL(fileURLWithPath: path)), as: UTF8.self)
  while text.last?.isNewline == true {
    text.removeLast()
  }
  return String(text)
}
