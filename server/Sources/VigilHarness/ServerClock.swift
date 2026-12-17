import Foundation

/// The clock every vigil process of a test's folder reads (`CLOCK_FILE`): it stands still until the test moves it,
/// so what a test counts on in one second, one minute or one hour holds however slow the machine is.
///
/// The folder's first server fixes the test's start: the machine's next whole minute, which leaves a step of seconds in
/// the minute. A later server's clock is an offset from that start, never from the machine's time when it starts.
public struct ServerClock: Sendable {
  let folder: URL

  /// The instant the clock stands at, microseconds since the epoch, as vigil reads it.
  var file: URL { folder.appending(path: "clock") }
  private var startFile: URL { folder.appending(path: "clock-start") }

  /// Sets the clock `offsetSeconds` past the test's start. It refuses to go back, as no machine's clock would between
  /// two servers of one database.
  func set(offsetSeconds: Int64) throws {
    // read before any clock is set, so the run's start is at or before every server's clock
    _ = runStartMilliseconds
    if !FileManager.default.fileExists(atPath: startFile.path) {
      let minute = Int64(Date().timeIntervalSince1970) / 60 + 1
      try write(minute * 60_000_000, to: startFile)
    }
    let instant = try read(startFile) + offsetSeconds * 1_000_000
    if FileManager.default.fileExists(atPath: file.path) {
      let last = try read(file)
      guard instant >= last else {
        throw HarnessError(
          description:
            "a server at clockOffsetSeconds \(offsetSeconds) would start \((last - instant) / 1_000_000) s before "
            + "the time the folder's last server stood at: give it that many seconds more")
      }
    }
    try write(instant, to: file)
  }

  /// Moves the clock on while the server runs: `seconds` is above zero.
  public func advance(seconds: Int64) throws {
    guard seconds > 0 else {
      throw HarnessError(
        description: "advance(seconds: \(seconds)): the clock goes on only, by 1 second or more")
    }
    try write(try read(file) + seconds * 1_000_000, to: file)
  }

  /// The time the clock stands at, in milliseconds since the epoch, as the API carries one.
  public func milliseconds() throws -> Int64 {
    try read(file) / 1_000
  }

  private func read(_ file: URL) throws -> Int64 {
    let text = try String(contentsOf: file, encoding: .utf8)
    guard let instant = Int64(text) else {
      throw HarnessError(description: "\(file.path) holds \(text), not microseconds")
    }
    return instant
  }

  /// In one step, as a running server reads the file at any moment.
  private func write(_ instant: Int64, to file: URL) throws {
    try Data(String(instant).utf8).write(to: file, options: .atomic)
  }
}

/// The machine's time, in milliseconds since the epoch, when the run's first clock was set or a test first read it,
/// whichever came first: at or before every server's clock, so a record a test times by it is never after the server's
/// now, however slow the machine. A record of a later test may be minutes before its server's now.
public let runStartMilliseconds = Int64(Date().timeIntervalSince1970 * 1_000)
