/// What the surfaces read back, as values: Store fills them from its rows, so HTTP and the CLI never import Store.
public struct Project: Equatable, Sendable {
  public var id: ProjectID
  public var slug: String

  public init(id: ProjectID, slug: String) {
    self.id = id
    self.slug = slug
  }
}

public struct IngestKey: Equatable, Sendable {
  public var key: String
  public var projectID: ProjectID
  public var kind: IngestKeyKind
  public var createdAt: Timestamp

  public init(key: String, projectID: ProjectID, kind: IngestKeyKind, createdAt: Timestamp) {
    self.key = key
    self.projectID = projectID
    self.kind = kind
    self.createdAt = createdAt
  }
}

public struct APIToken: Equatable, Sendable {
  public var name: TokenName
  public var scope: TokenScope
  public var createdAt: Timestamp

  public init(name: TokenName, scope: TokenScope, createdAt: Timestamp) {
    self.name = name
    self.scope = scope
    self.createdAt = createdAt
  }
}

public struct ProjectSignal: Equatable, Sendable {
  public var slug: String
  /// When its newest batch arrived, if one has.
  public var lastBatchAt: Timestamp?

  public init(slug: String, lastBatchAt: Timestamp?) {
    self.slug = slug
    self.lastBatchAt = lastBatchAt
  }
}

public struct ToolCallCount: Equatable, Sendable {
  public var tool: String
  public var token: String
  public var calls: Int

  public init(tool: String, token: String, calls: Int) {
    self.tool = tool
    self.token = token
    self.calls = calls
  }
}

public struct GroupHour: Equatable, Sendable {
  public var hour: Int64
  public var events: Int

  public init(hour: Int64, events: Int) {
    self.hour = hour
    self.events = events
  }
}

public struct SessionHour: Equatable, Sendable {
  public var hour: Int64
  public var sessions: Int
  public var crashed: Int

  public init(hour: Int64, sessions: Int, crashed: Int) {
    self.hour = hour
    self.sessions = sessions
    self.crashed = crashed
  }
}

public struct GroupInstalls: Equatable, Sendable, Codable {
  public var installs: Int
  /// An hour held `installsPerHour`, so there were at least `installs`.
  public var isAtLeast: Bool

  public init(installs: Int, isAtLeast: Bool) {
    self.installs = installs
    self.isAtLeast = isAtLeast
  }
}

public struct GroupEvent: Equatable, Sendable {
  public var id: ReportID
  public var receivedAt: Timestamp
  public var version: String
  public var build: String
  public var instance: String
  public var bodyKept: Bool
  /// Its group's outcome, or what the worker read of an error that joined no group: crash, hang or loggedError.
  public var outcome: Outcome

  public init(
    id: ReportID, receivedAt: Timestamp, version: String, build: String, instance: String,
    bodyKept: Bool, outcome: Outcome
  ) {
    self.id = id
    self.receivedAt = receivedAt
    self.version = version
    self.build = build
    self.instance = instance
    self.bodyKept = bodyKept
    self.outcome = outcome
  }
}

/// A report as the event tool reads it.
public struct StoredReport: Equatable, Sendable {
  public var id: ReportID
  public var project: String
  public var version: String
  public var build: String
  public var instance: String
  public var receivedAt: Timestamp
  public var kind: ReportKind
  /// Nil once the body is deleted.
  public var blobKey: String?
  public var symbolication: Symbolication

  public init(
    id: ReportID, project: String, version: String, build: String, instance: String,
    receivedAt: Timestamp, kind: ReportKind, blobKey: String?, symbolication: Symbolication
  ) {
    self.id = id
    self.project = project
    self.version = version
    self.build = build
    self.instance = instance
    self.receivedAt = receivedAt
    self.kind = kind
    self.blobKey = blobKey
    self.symbolication = symbolication
  }
}

/// A deploy as the deploys tool reads it.
public struct DeployRow: Equatable, Sendable {
  public var id: DeployID
  /// Its release's service's name.
  public var service: String
  public var version: String
  public var build: String
  public var at: Timestamp
  public var range: CommitRange
  public var verification: Verification
  /// The findings its verdict opened, by id.
  public var findings: [FindingID]

  public init(
    id: DeployID, service: String, version: String, build: String, at: Timestamp,
    range: CommitRange, verification: Verification, findings: [FindingID]
  ) {
    self.id = id
    self.service = service
    self.version = version
    self.build = build
    self.at = at
    self.range = range
    self.verification = verification
    self.findings = findings
  }
}
