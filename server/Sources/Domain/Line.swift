/// A line the app logged through the SDK, as ingest planned it.
public struct Line: Equatable, Sendable {
  /// By the instance's clock, a millisecond the wire said.
  public var at: Timestamp
  public var severity: Severity
  public var message: String

  public init(at: Timestamp, severity: Severity, message: String) {
    self.at = at
    self.severity = severity
    self.message = message
  }
}

/// The SDKs' four severities. A line of another word is no line the server keeps: ingest counts it unreadable.
public enum Severity: String, Equatable, Sendable, Codable {
  case info, warn, error, fatal
}
