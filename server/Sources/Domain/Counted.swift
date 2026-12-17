/// Records sampled: what a test's power reads (6.3). A count is `Sampled`, `Estimated` or `WholeCount`, none of which
/// becomes another or an Int but by a named property, and a rule compares a count only with an expectation of its own
/// population (`rose`), so it cannot divide what was sampled by an estimated exposure (hazard 16).
public struct Sampled: Equatable, Comparable, Sendable, Codable {
  public var records: Int

  public init(records: Int) {
    self.records = records
  }

  public static let zero = Sampled(records: 0)

  public static func < (a: Sampled, b: Sampled) -> Bool {
    a.records < b.records
  }

  // stored as a bare number inside a deploy's verification and a finding's evidence
  public init(from decoder: any Decoder) throws {
    records = try decoder.singleValueContainer().decode(Int.self)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(records)
  }
}

/// The sum of the weights of the records sampled: what they stand for, which a rate's exposure reads (6.3).
public struct Estimated: Equatable, Sendable, Codable {
  public var weight: Double

  public init(weight: Double) {
    self.weight = weight
  }

  /// The weight of one record sampled at `rate`, which stands for 1/rate records.
  public init(sampledAt rate: SamplingRate) {
    self.weight = 1 / rate.rawValue
  }

  // stored as a bare number inside a deploy's verification and a finding's evidence
  public init(from decoder: any Decoder) throws {
    weight = try decoder.singleValueContainer().decode(Double.self)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(weight)
  }
}

/// A count of problems, every one of which is sent whatever the rate, each weighing 1 (6.1): a group's events. Its rate
/// is over the estimated sessions, the whole's (6.3).
public struct WholeCount: Equatable, Sendable {
  public var problems: Int

  public init(problems: Int) {
    self.problems = problems
  }
}

/// A count both ways: what was sampled, and what it stands for.
public struct Counted: Equatable, Sendable, Codable {
  public var sampled: Sampled
  public var estimated: Estimated

  public init(sampled: Sampled, estimated: Estimated) {
    self.sampled = sampled
    self.estimated = estimated
  }

  /// `records` that each weigh 1, as at a rate of 1.
  public static func whole(_ records: Int) -> Counted {
    Counted(sampled: Sampled(records: records), estimated: Estimated(weight: Double(records)))
  }
}

/// An exposure a count's rate is over: the sessions sampled, or their estimate.
public protocol Exposed: Sendable {
  /// The exposure as a number, read by the rate's arithmetic alone.
  var amount: Double { get }
}

extension Sampled: Exposed {
  public var amount: Double { Double(records) }
}

extension Estimated: Exposed {
  public var amount: Double { weight }
}

/// What a window predicts of a count over an exposure of `Population`: `Expected<Sampled>` of crashes sampled,
/// `Expected<Estimated>` of a whole count of problems.
public struct Expected<Population: Exposed>: Equatable, Sendable {
  public var count: Double

  /// `count` as a finding's evidence stored it, at its own window's exposure.
  public init(count: Double) {
    self.count = count
  }

  /// The same rate over `to` where it was over `from`; an empty `from` reads as one, as a rate +1 smoothed over
  /// nothing. Multiplied before divided, so a whole ratio stays whole at `rose`'s edge.
  public func rescaled(from: Population, to: Population) -> Expected<Population> {
    Expected(count: count * to.amount / max(from.amount, 1))
  }
}

/// The crash rate of what was sampled before, +1 smoothed so a window with no crash still shows a doubling.
public func smoothedRate(crashed: Sampled, of sessions: Sampled) -> Double {
  Double(crashed.records + 1) / max(sessions.amount, 1)
}

/// What `crashed` crashes sampled over `before` predict over `after`, +1 smoothed.
public func smoothedExpectation(crashed: Sampled, before: Sampled, after: Sampled)
  -> Expected<Sampled>
{
  Expected(count: Double(crashed.records + 1)).rescaled(from: before, to: after)
}

/// What a group's `events` over `before`'s estimated sessions predict over `after`'s, +1 smoothed so a group absent
/// before is not infinitely surprising.
public func smoothedExpectation(events: WholeCount, before: Estimated, after: Estimated)
  -> Expected<Estimated>
{
  Expected(count: Double(events.problems + 1)).rescaled(from: before, to: after)
}
