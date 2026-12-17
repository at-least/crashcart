public struct ServiceID: RawRepresentable, Hashable, Sendable, Codable {
  public var rawValue: Int64
  public init(rawValue: Int64) { self.rawValue = rawValue }
}

/// Whether a service is an app, whose instances are installs on devices, or a server, whose instances are processes.
public enum ServiceKind: String, Hashable, Sendable, Codable, CaseIterable {
  case app, server

  /// An app's service is named by its platform, and any other name is a server's: a server's SDK is never named
  /// `ios` or `android`.
  public init(named name: String) {
    self = AppPlatform(rawValue: name) == nil ? .server : .app
  }
}

/// Which ingest key a client sent: every app binary holds an `app` key, and only a project's servers' environments a
/// `server` key, so one forged record from an app's key can neither make a server's service nor deploy its release.
public typealias IngestKeyKind = ServiceKind

/// The name an app's service has: its platform's, as each platform is one program of the project.
public enum AppPlatform: String, Hashable, Sendable, Codable, CaseIterable {
  case ios, android
}

/// One of a project's programs: an app's, named by its platform, or a server's, by the name its SDK is configured with.
public struct StoredService: Equatable, Sendable {
  public var id: ServiceID
  public var project: ProjectID
  public var name: String
  public var kind: ServiceKind
  public var settings: ServiceSettings

  public init(
    id: ServiceID, project: ProjectID, name: String, kind: ServiceKind, settings: ServiceSettings
  ) {
    self.id = id
    self.project = project
    self.name = name
    self.kind = kind
    self.settings = settings
  }
}

/// A sampling rate: the share of a service's installs or traces that send what is no problem, in (0, 1].
public struct SamplingRate: RawRepresentable, Hashable, Comparable, Sendable, Codable {
  public var rawValue: Double

  /// Nil for a value outside (0, 1], NaN included.
  public init?(rawValue: Double) {
    guard rawValue > 0, rawValue <= 1 else { return nil }
    self.rawValue = rawValue
  }

  /// A value already checked.
  private init(checked rawValue: Double) {
    self.rawValue = rawValue
  }

  /// Every install and trace.
  public static let whole = SamplingRate(checked: 1)

  public static func < (a: SamplingRate, b: SamplingRate) -> Bool {
    a.rawValue < b.rawValue
  }

  public init(from decoder: any Decoder) throws {
    let value = try decoder.singleValueContainer().decode(Double.self)
    guard let rate = SamplingRate(rawValue: value) else {
      throw DecodingError.dataCorrupted(
        DecodingError.Context(
          codingPath: decoder.codingPath, debugDescription: "\(value) is no rate in (0, 1]"))
    }
    self = rate
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }
}

/// An operation's time budget: one that runs longer is a problem, sent whatever the sampling.
public struct OperationBudget: Hashable, Sendable, Codable {
  public var operation: String
  public var milliseconds: Int64

  public init(operation: String, milliseconds: Int64) {
    self.operation = operation
    self.milliseconds = milliseconds
  }
}

/// How long ingest still takes a rate after `service set` replaced it, in microseconds: an install asks for its
/// settings once a day, and a batch it sealed before may wait a day on its device.
public let rateHeldFor: Int64 = 2 * 24 * 3_600 * 1_000_000

/// What `service set` wrote: what an SDK is answered with, and what ingest samples by.
public struct ServiceSettings: Equatable, Sendable, Codable {
  public var rate: SamplingRate
  /// The rates `rate` replaced within `rateHeldFor` of the last change, oldest first: installs and processes take a
  /// new rate over a day, so a batch sent at any of them is still taken.
  public var replacedRates: [ReplacedRate]
  /// A line at or above it is a logged error, sent as a report of its own.
  public var threshold: Severity
  /// By operation name, each once.
  public var budgets: [OperationBudget]

  public init(
    rate: SamplingRate, replacedRates: [ReplacedRate], threshold: Severity,
    budgets: [OperationBudget]
  ) {
    self.rate = rate
    self.replacedRates = replacedRates
    self.threshold = threshold
    self.budgets = budgets
  }

  /// A new service's: every install and trace sampled, an error logged at `error` and above, no budget.
  public static let initial = ServiceSettings(
    rate: .whole, replacedRates: [], threshold: .error, budgets: [])

  /// The settings with `rate` set at `now`: the current one joins the replaced rates when it changes, and those
  /// replaced more than `rateHeldFor` before `now` go.
  public func settingRate(_ rate: SamplingRate, at now: Timestamp) -> ServiceSettings {
    guard rate != self.rate else { return self }
    var settings = self
    settings.replacedRates.removeAll { !$0.isHeld(at: now) }
    settings.replacedRates.append(ReplacedRate(rate: self.rate, replacedAt: now))
    settings.rate = rate
    return settings
  }

  /// Whether a record sent at `rate` is taken at `now`: the current rate, or one replaced within `rateHeldFor`. The
  /// replaced rates are read by their time here, as nothing prunes them while the rate is not set again.
  public func holds(_ rate: SamplingRate, at now: Timestamp) -> Bool {
    rate == self.rate || replacedRates.contains { $0.rate == rate && $0.isHeld(at: now) }
  }

  /// The settings with the operation's budget set, the budgets kept in name order.
  public func settingBudget(_ budget: OperationBudget) -> ServiceSettings {
    var settings = self
    settings.budgets.removeAll { $0.operation == budget.operation }
    settings.budgets.append(budget)
    settings.budgets.sort { $0.operation < $1.operation }
    return settings
  }

  /// The budget of the operation of the name, if one is set.
  public func budget(of operation: String) -> OperationBudget? {
    budgets.first { $0.operation == operation }
  }
}

/// A rate the service's rate replaced, and when.
public struct ReplacedRate: Equatable, Sendable, Codable {
  public var rate: SamplingRate
  public var replacedAt: Timestamp

  public init(rate: SamplingRate, replacedAt: Timestamp) {
    self.rate = rate
    self.replacedAt = replacedAt
  }

  /// Whether ingest still takes it at `now`.
  public func isHeld(at now: Timestamp) -> Bool {
    now <= replacedAt.adding(rateHeldFor)
  }
}
