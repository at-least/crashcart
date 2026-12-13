/// A line the app logged through the SDK, as the server keeps it: a batch's lines are one stored body of these.
public struct Line: Equatable, Sendable, Codable {
  public var atMilliseconds: Int64
  public var severity: Severity
  public var message: String

  public init(atMilliseconds: Int64, severity: Severity, message: String) {
    self.atMilliseconds = atMilliseconds
    self.severity = severity
    self.message = message
  }

  private enum CodingKeys: String, CodingKey {
    case atMilliseconds = "at_ms"
    case severity, message
  }
}

/// The SDKs' four severities. A line of another word is no line the server keeps: ingest counts it unreadable.
public enum Severity: String, Equatable, Sendable, Codable {
  case info, warn, error, fatal
}
