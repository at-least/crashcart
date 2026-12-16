public import Domain
public import Setup

/// A finding as an agent reads it: built from values, rendered to Markdown by `render`, the same bytes for the same
/// values, at most `maxBriefBytes`.
public struct Brief: Equatable, Sendable {
  public var id: FindingID
  public var project: String
  public var subject: FindingSubject
  public var state: FindingState
  public var escalation: Escalation?
  public var openedAt: Timestamp
  public var opening: Opening
  public var group: GroupFacts?
  /// Other groups first seen in the group's first release, most events first.
  public var related: [GroupLine]
  /// The subject's findings before this one, newest first.
  public var earlier: [EarlierFinding]
  /// The deployed release's groups, most events first.
  public var crashesByGroup: [GroupLine]
  /// The group's events by OS version and by device model, most first.
  public var ranOn: [Share]
  /// The group's first kept report and its newest, oldest first.
  public var samples: [Sample]
  /// The release step's gaps of the releases the brief names.
  public var gaps: [Gap]
  /// The finding's log, oldest first.
  public var log: [LoggedEntry]
  /// Of a fixed finding: the decided deploys that held its commit and settled nothing.
  public var unsettledFix: [UnsettledFix]

  public init(
    id: FindingID, project: String, subject: FindingSubject, state: FindingState,
    escalation: Escalation?, openedAt: Timestamp, opening: Opening, group: GroupFacts?,
    related: [GroupLine], earlier: [EarlierFinding], crashesByGroup: [GroupLine], ranOn: [Share],
    samples: [Sample], gaps: [Gap], log: [LoggedEntry], unsettledFix: [UnsettledFix]
  ) {
    self.id = id
    self.project = project
    self.subject = subject
    self.state = state
    self.escalation = escalation
    self.openedAt = openedAt
    self.opening = opening
    self.group = group
    self.related = related
    self.earlier = earlier
    self.crashesByGroup = crashesByGroup
    self.ranOn = ranOn
    self.samples = samples
    self.gaps = gaps
    self.log = log
    self.unsettledFix = unsettledFix
  }
}

/// What opened the finding.
public enum Opening: Equatable, Sendable {
  /// A deploy's look: the deploy, and what that look compared.
  case look(DeployFacts, Evidence, Regression)
  case untracked(Untracked)
}

public struct DeployFacts: Equatable, Sendable {
  public var id: DeployID
  public var release: ReleaseName
  public var at: Timestamp
  public var range: CommitRange

  public init(id: DeployID, release: ReleaseName, at: Timestamp, range: CommitRange) {
    self.id = id
    self.release = release
    self.at = at
    self.range = range
  }
}

/// A release's version and build, as the client sent them.
public struct ReleaseName: Equatable, Sendable {
  public var version: String
  public var build: String

  public init(version: String, build: String) {
    self.version = version
    self.build = build
  }
}

/// A release's unsymbolicated errors that lacked `lacked`.
public struct UnreadBefore: Equatable, Sendable {
  public var release: ReleaseName
  public var errors: Int
  public var lacked: [DebugID]

  public init(release: ReleaseName, errors: Int, lacked: [DebugID]) {
    self.release = release
    self.errors = errors
    self.lacked = lacked
  }
}

public struct GroupFacts: Equatable, Sendable {
  public var id: GroupID
  /// The client's exception and message.
  public var title: String
  public var firstRelease: ReleaseName
  /// Its events in each release, by release.
  public var byRelease: [(release: ReleaseName, events: Int)]
  /// The errors of releases before its first that were read without a symbol file of its frames (one that names
  /// them now, or one of a binary declared symbol-less since): they made no group and may be this one, which is then older than its first release.
  public var unreadBefore: [UnreadBefore]

  public init(
    id: GroupID, title: String, firstRelease: ReleaseName,
    byRelease: [(release: ReleaseName, events: Int)], unreadBefore: [UnreadBefore]
  ) {
    self.id = id
    self.title = title
    self.firstRelease = firstRelease
    self.byRelease = byRelease
    self.unreadBefore = unreadBefore
  }

  public static func == (a: GroupFacts, b: GroupFacts) -> Bool {
    a.id == b.id && a.title == b.title && a.firstRelease == b.firstRelease
      && a.unreadBefore == b.unreadBefore
      && a.byRelease.map(\.release) == b.byRelease.map(\.release)
      && a.byRelease.map(\.events) == b.byRelease.map(\.events)
  }
}

public struct GroupLine: Equatable, Sendable {
  public var id: GroupID
  public var title: String
  public var events: Int

  public init(id: GroupID, title: String, events: Int) {
    self.id = id
    self.title = title
    self.events = events
  }
}

public struct EarlierFinding: Equatable, Sendable {
  public var id: FindingID
  public var subject: FindingSubject
  public var state: FindingState

  public init(id: FindingID, subject: FindingSubject, state: FindingState) {
    self.id = id
    self.subject = subject
    self.state = state
  }
}

public struct Share: Equatable, Sendable {
  /// os_version or device_model.
  public var dimension: String
  public var value: String
  public var count: Int

  public init(dimension: String, value: String, count: Int) {
    self.dimension = dimension
    self.value = value
    self.count = count
  }
}

/// One report of the group, with its install's last lines before it arrived.
public struct Sample: Equatable, Sendable {
  public var report: ReportID
  public var receivedAt: Timestamp
  /// A logged error's own time, by its install's clock, which its lines end at; nil for a platform's report, whose
  /// lines end at its arrival.
  public var loggedAt: Timestamp?
  public var release: ReleaseName
  public var installID: String
  public var resolved: Resolved
  /// Oldest first.
  public var lines: [SampleLine]

  public init(
    report: ReportID, receivedAt: Timestamp, loggedAt: Timestamp?, release: ReleaseName,
    installID: String, resolved: Resolved, lines: [SampleLine]
  ) {
    self.report = report
    self.receivedAt = receivedAt
    self.loggedAt = loggedAt
    self.release = release
    self.installID = installID
    self.resolved = resolved
    self.lines = lines
  }
}

public struct SampleLine: Equatable, Sendable {
  public var atMilliseconds: Int64
  /// info, warn, error or fatal.
  public var severity: String
  public var message: String

  public init(atMilliseconds: Int64, severity: String, message: String) {
    self.atMilliseconds = atMilliseconds
    self.severity = severity
    self.message = message
  }
}

public struct LoggedEntry: Equatable, Sendable {
  public var at: Timestamp
  public var author: String
  public var entry: FindingLogEntry

  public init(at: Timestamp, author: String, entry: FindingLogEntry) {
    self.at = at
    self.author = author
    self.entry = entry
  }
}

/// A project's setup item as an agent reads it.
public struct SetupBrief: Equatable, Sendable {
  public var project: String
  public var gaps: [Gap]
  /// For a missing symbol file, the newest reports whose bodies are kept that lacked it.
  public var lacking: [Lacking]

  public init(project: String, gaps: [Gap], lacking: [Lacking]) {
    self.project = project
    self.gaps = gaps
    self.lacking = lacking
  }
}

/// The newest kept reports one of whose frames lacked a symbol file, newest first: what whoever fills the gap reads.
public struct Lacking: Equatable, Sendable {
  public var file: DebugID
  public var reports: [ReportID]

  public init(file: DebugID, reports: [ReportID]) {
    self.file = file
    self.reports = reports
  }
}

/// The reports a setup brief names for one missing symbol file.
public let maxLackingReports = 3

/// A sample's lines: its install's last this many in the window before it arrived.
public let sampleLines = 15
/// The window before a report its sample's lines are read from.
public let sampleLinesWindow: Int64 = 10 * 60_000_000
/// The samples a brief holds at most: the group's first kept report and its newest.
public let maxSamples = 3
