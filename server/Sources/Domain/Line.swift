/// A line the app logged through the SDK, as ingest planned it.
public struct Line: Equatable, Sendable {
  /// By the instance's clock, a millisecond the wire said.
  public var at: Timestamp
  public var severity: Severity
  public var message: String
  public var attributes: [Attribute]
  /// The operation the line was logged in, when one ran.
  public var span: SpanRef?

  public init(
    at: Timestamp, severity: Severity, message: String, attributes: [Attribute] = [],
    span: SpanRef? = nil
  ) {
    self.at = at
    self.severity = severity
    self.message = message
    self.attributes = attributes
    self.span = span
  }
}

/// The SDKs' four severities, in rising order. A line of another word is no line the server keeps: ingest counts it
/// unreadable.
public enum Severity: String, Equatable, Sendable, Codable, Comparable {
  case info, warn, error, fatal

  private var rank: Int {
    switch self {
    case .info: 0
    case .warn: 1
    case .error: 2
    case .fatal: 3
    }
  }

  public static func < (a: Severity, b: Severity) -> Bool {
    a.rank < b.rank
  }
}

/// A key the app names and its value, kept in the order sent.
public struct Attribute: Equatable, Sendable, Codable {
  public var key: String
  public var value: String

  public init(key: String, value: String) {
    self.key = key
    self.value = value
  }
}

/// An operation's place in its trace: the trace's id, 32 lowercase hex digits, and the span's, 16.
public struct SpanRef: Equatable, Sendable {
  public var traceID: String
  public var spanID: String

  public init(traceID: String, spanID: String) {
    self.traceID = traceID
    self.spanID = spanID
  }
}

/// How an operation ended.
public enum OperationOutcome: String, Equatable, Sendable, Codable {
  case ok, failed
}
