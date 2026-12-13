/// What a reader may spend on input from outside: the bytes it allocates for what it reads (a section's copy, an
/// inflated section, a decoded name) and the steps of its loops. Each reader entry takes one, and every loop over input
/// draws from it, so a crafted input is refused once it costs more than an input of its size needs, rather than
/// aborting or stalling the process.
public struct WorkBudget: Sendable {
  public let bytesLimit: Int
  public let stepsLimit: Int
  public private(set) var bytesSpent = 0
  public private(set) var stepsSpent = 0

  public init(bytes: Int, steps: Int) {
    bytesLimit = bytes
    stepsLimit = steps
  }

  /// The budget of reading `count` bytes: what the largest inputs seen need for each of their bytes, with room, and
  /// never more bytes than `maxBytes`.
  public init(reading count: Int) {
    self.init(
      bytes: min(maxBytes, saturating(baseBytes, plus: count, times: bytesPerByteRead)),
      steps: saturating(baseSteps, plus: count, times: stepsPerByteRead))
  }

  /// Draws `count` bytes before they are allocated.
  public mutating func allocate(_ count: Int) throws(TooMuchWork) {
    guard count >= 0, count <= bytesLimit - bytesSpent else {
      throw TooMuchWork(resource: .bytes, limit: bytesLimit)
    }
    bytesSpent += count
  }

  /// Draws `count` steps, and one at least: a turn of a loop, or a scan of `count` bytes. A count that comes to 0
  /// still draws, so a loop that opens with a draw ends whatever its counts are.
  public mutating func step(_ count: Int = 1) throws(TooMuchWork) {
    let drawn = max(count, 1)
    guard count >= 0, drawn <= stepsLimit - stepsSpent else {
      throw TooMuchWork(resource: .steps, limit: stepsLimit)
    }
    stepsSpent += drawn
  }
}

/// The input took more work than its budget allows.
public struct TooMuchWork: Error, Equatable, Sendable, CustomStringConvertible {
  public enum Resource: String, Sendable {
    case bytes, steps
  }

  public var resource: Resource
  public var limit: Int

  public init(resource: Resource, limit: Int) {
    self.resource = resource
    self.limit = limit
  }

  public var description: String {
    "reading it takes more than \(limit) \(resource.rawValue), more than an input of its size needs"
  }
}

/// What any input may spend, whatever its size: the work a reader does once, and a small report's lookups.
public let baseBytes = 64 << 20
public let baseSteps = 16 << 20
/// What each byte read may spend beyond the base. The fixtures under server/testdata spend at most 1.8 bytes and 0.4
/// steps a byte, and a synthesized 75 MB R8 mapping 1.03 steps; a compressed debug section inflates to several times
/// its bytes.
public let bytesPerByteRead = 16
public let stepsPerByteRead = 8
/// The most any input may allocate, whatever its size: a 500 MiB upload at 1.8 bytes a byte needs 900 MiB, and the
/// server's worker and upload must fit beside each other in a few GiB.
public let maxBytes = 1_536 << 20

private func saturating(_ base: Int, plus count: Int, times factor: Int) -> Int {
  let (product, overflow) = max(count, 0).multipliedReportingOverflow(by: factor)
  let (sum, overflowSum) = base.addingReportingOverflow(product)
  return overflow || overflowSum ? .max : sum
}
