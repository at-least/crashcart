import CrashcartWire
import Foundation
public import Logging

/// How much a line asks of whoever reads the journal: a failure of the server's or of what it depends on is `error`,
/// a refusal a client or a person caused `notice`, a decision or a stored thing `info`.
public enum JournalLevel: String, Sendable {
  case info, notice, warning, error
}

/// One of the server's own lines: its type says its level, so no failure is written as `info` by leaving a level out.
public protocol JournalEvent: Encodable {
  var level: JournalLevel { get }
}

/// Writes one JSON line to stdout, which systemd's journal keeps: each refusal and decision is one, so a run can be
/// explained from the journal. Every line has `time` and `level` beside the event's own keys, `msg` among them.
public func journal(_ line: some JournalEvent) {
  write(stamped(line, time: Date()))
}

func stamped<Event: JournalEvent>(_ line: Event, time: Date) -> Stamped<Event> {
  Stamped(event: line, time: time, level: line.level.rawValue)
}

/// The libraries' log records (Hummingbird's, NIO's), as journal lines: `LoggingSystem.bootstrap` takes it once, at
/// the entry.
public struct JournalLogHandler: LogHandler {
  public let label: String
  public var logLevel: Logger.Level
  public var metadata: Logger.Metadata = [:]

  public init(label: String, logLevel: Logger.Level) {
    self.label = label
    self.logLevel = logLevel
  }

  public subscript(metadataKey key: String) -> Logger.Metadata.Value? {
    get { metadata[key] }
    set { metadata[key] = newValue }
  }

  public func log(event: LogEvent) {
    let merged = metadata.merging(event.metadata ?? [:]) { _, record in record }
    write(
      Stamped(
        event: Record(
          msg: event.message.description, label: label, metadata: MetadataJSON(merged)),
        time: Date(), level: event.level.rawValue))
  }
}

/// A library's record: its message is the line's `msg`.
struct Record: Encodable {
  var msg: String
  var label: String
  var metadata: MetadataJSON
}

/// Logger.MetadataValue as JSON: a string, a value's description, an array or an object, keys sorted by the encoder.
enum MetadataJSON: Encodable, Equatable {
  case string(String)
  case array([MetadataJSON])
  case object([(key: String, value: MetadataJSON)])

  init(_ metadata: Logger.Metadata) {
    self = .object(metadata.map { (key: $0.key, value: MetadataJSON($0.value)) })
  }

  init(_ value: Logger.MetadataValue) {
    switch value {
    case .string(let text): self = .string(text)
    case .stringConvertible(let convertible): self = .string(convertible.description)
    case .array(let values): self = .array(values.map(MetadataJSON.init))
    case .dictionary(let metadata): self.init(metadata)
    }
  }

  static func == (a: MetadataJSON, b: MetadataJSON) -> Bool {
    switch (a, b) {
    case (.string(let x), .string(let y)): x == y
    case (.array(let x), .array(let y)): x == y
    case (.object(let x), .object(let y)):
      x.sorted { $0.key < $1.key }.map(\.key) == y.sorted { $0.key < $1.key }.map(\.key)
        && x.sorted { $0.key < $1.key }.map(\.value) == y.sorted { $0.key < $1.key }.map(\.value)
    default: false
    }
  }

  func encode(to encoder: any Encoder) throws {
    switch self {
    case .string(let text):
      var container = encoder.singleValueContainer()
      try container.encode(text)
    case .array(let values):
      var container = encoder.unkeyedContainer()
      for value in values {
        try container.encode(value)
      }
    case .object(let pairs):
      var container = encoder.container(keyedBy: Key.self)
      for pair in pairs {
        try container.encode(pair.value, forKey: Key(pair.key))
      }
    }
  }

  struct Key: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ key: String) { stringValue = key }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
  }
}

/// An event with the keys every line has, written into the event's own object.
struct Stamped<Event: Encodable>: Encodable {
  var event: Event
  var time: Date
  var level: String

  enum Keys: String, CodingKey {
    case time, level
  }

  func encode(to encoder: any Encoder) throws {
    try event.encode(to: encoder)
    var container = encoder.container(keyedBy: Keys.self)
    try container.encode(
      time.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)), forKey: .time)
    try container.encode(level, forKey: .level)
  }
}

/// The one writer of stdout's lines.
private func write(_ line: some Encodable) {
  let bytes: Data
  do {
    bytes = try OneRPCWire.encoder.encode(line) + [UInt8(ascii: "\n")]
  } catch {
    FileHandle.standardError.write(Data("journal: a line did not encode: \(error)\n".utf8))
    return
  }
  do {
    try FileHandle.standardOutput.write(contentsOf: bytes)
  } catch {
    // dropped: a journal that takes no line (a full disk, a reader gone) must not stop what the line was about,
    // and FileHandle's `write(_:)` traps on the same failure
  }
}

/// Runs `work`, and runs `say` once if `work` has not returned `limit` later: from a task of its own, so work that
/// never returns is still said.
public func saying<T>(
  after limit: Duration, _ say: @escaping @Sendable () async -> Void, while work: () async -> T
) async -> T {
  let watcher = Task {
    // cancelled when the work returns in time: the sleep throws and nothing is said
    guard (try? await Task.sleep(for: limit)) != nil else { return }
    await say()
  }
  defer { watcher.cancel() }
  return await work()
}
