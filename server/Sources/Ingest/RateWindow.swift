/// One project's requests in the current second.
public struct RateWindow: Equatable, Sendable {
  public var second: Int64
  public var admitted: Int
  public var refused: Int

  public init(second: Int64) {
    self.second = second
    admitted = 0
    refused = 0
  }

  public enum Admission: Equatable, Sendable {
    case admitted
    /// The first refusal of its second, which the journal names; the rest of the second's are counted alone.
    case refusedFirst
    case refused
  }

  /// Admits a request made in `second` while fewer than `limit` were admitted in it.
  public mutating func admit(at second: Int64, limit: Int) -> Admission {
    if second != self.second {
      self = RateWindow(second: second)
    }
    if admitted < limit {
      admitted += 1
      return .admitted
    }
    refused += 1
    return refused == 1 ? .refusedFirst : .refused
  }
}

/// The refusals of one kind the journal has not yet said: it says a line a second at most, holding how many were
/// answered since the line before.
public struct RefusalTally: Equatable, Sendable {
  var lastLineSecond: Int64?
  var unsaid = 0

  public init() {}

  /// Counts a refusal answered in `second`, and answers the count to journal unless a line of that second said one.
  public mutating func count(at second: Int64) -> Int? {
    unsaid += 1
    guard second != lastLineSecond else { return nil }
    defer { unsaid = 0 }
    lastLineSecond = second
    return unsaid
  }
}
