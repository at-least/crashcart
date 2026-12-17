public import Domain

/// A signal older than this is stale: no findings could mean all is well, or that nothing arrives.
public let signalStaleAfter: Int64 = 24 * 3_600_000_000
/// Reports waiting longer than this are a backlog: the worker reads one within the second it arrives.
public let backlogStaleAfter: Int64 = 10 * 60_000_000

/// The reports the worker has not read.
public struct Backlog: Equatable, Sendable {
  public var waiting: Int
  /// When the oldest waiting report arrived.
  public var oldestWaitingAt: Timestamp?
  /// Those whose read failed, each read again later.
  public var failed: Int

  public init(waiting: Int, oldestWaitingAt: Timestamp?, failed: Int) {
    self.waiting = waiting
    self.oldestWaitingAt = oldestWaitingAt
    self.failed = failed
  }
}

/// A fixed finding, as its stale fix is read from.
public struct FixFacts: Equatable, Sendable {
  public var finding: FindingID
  public var commit: CommitSHA
  public var declaredAt: Timestamp
  /// The deploys whose releases registered the commit, by id.
  public var deploys: [FixDeploy]

  public init(finding: FindingID, commit: CommitSHA, declaredAt: Timestamp, deploys: [FixDeploy]) {
    self.finding = finding
    self.commit = commit
    self.declaredAt = declaredAt
    self.deploys = deploys
  }
}

/// What a project's status lines are read from.
public struct ProjectFacts: Equatable, Sendable {
  public var slug: String
  /// When its newest batch arrived, if one has.
  public var lastBatchAt: Timestamp?
  public var hasDeploy: Bool
  /// Its unsymbolicated errors of the last `untrackedWeek`, with the symbol files they lacked.
  public var unsymbolicatedWeek: Unsymbolicated
  /// Its fixed findings, by id.
  public var fixes: [FixFacts]
  /// How many gaps its release steps left, which its setup item lists.
  public var setupGaps: Int

  public init(
    slug: String, lastBatchAt: Timestamp?, hasDeploy: Bool, unsymbolicatedWeek: Unsymbolicated,
    fixes: [FixFacts], setupGaps: Int
  ) {
    self.slug = slug
    self.lastBatchAt = lastBatchAt
    self.hasDeploy = hasDeploy
    self.unsymbolicatedWeek = unsymbolicatedWeek
    self.fixes = fixes
    self.setupGaps = setupGaps
  }
}

/// What only the server knows, which the status tool answers: what no finding holds as work, or what keeps a
/// finding from moving on.
public enum StatusLine: Equatable, Sendable {
  /// Reports have waited to be read since `oldestAt`, past `backlogStaleAfter`.
  case reportsWaiting(Int, oldestAt: Timestamp)
  /// Reports whose read failed, each read again later.
  case reportsFailed(Int)
  /// A project's errors of the last week that joined no group, any of them: each is a crash no finding can name.
  case unsymbolicated(project: String, Unsymbolicated)
  /// Nothing ever arrived for the project.
  case noSignal(project: String)
  /// Nothing arrived for the project since `lastAt`, past `signalStaleAfter`.
  case staleSignal(project: String, lastAt: Timestamp)
  /// The project sends, and no release of it became a deploy: nothing of it is verified.
  case noDeploy(project: String)
  /// A fix declared at `declaredAt`, past `fixStaleAfter`, that no deploy settled and none that could still watches:
  /// the decided deploys that held its commit, each with why it settled nothing.
  case unsettledFix(
    project: String, finding: FindingID, commit: CommitSHA, declaredAt: Timestamp, [UnsettledFix])
  /// The project's release steps left `gaps`, which its setup item lists with their steps.
  case setupGap(project: String, gaps: Int)
}

/// The status lines that stand now: the backlog of reports, then each project's, by slug, its fixes by finding id.
public func standingStatus(backlog: Backlog, projects: [ProjectFacts], now: Timestamp)
  -> [StatusLine]
{
  var lines: [StatusLine] = []
  if let oldest = backlog.oldestWaitingAt, now >= oldest.adding(backlogStaleAfter) {
    lines.append(.reportsWaiting(backlog.waiting, oldestAt: oldest))
  }
  if backlog.failed > 0 {
    lines.append(.reportsFailed(backlog.failed))
  }
  for project in projects {
    if project.unsymbolicatedWeek.errors > 0 {
      lines.append(.unsymbolicated(project: project.slug, project.unsymbolicatedWeek))
    }
    if let last = project.lastBatchAt {
      if now >= last.adding(signalStaleAfter) {
        lines.append(.staleSignal(project: project.slug, lastAt: last))
      }
      if !project.hasDeploy {
        lines.append(.noDeploy(project: project.slug))
      }
    } else {
      lines.append(.noSignal(project: project.slug))
    }
    for fix in project.fixes
    where !isFixWatched(fix.deploys) && now >= fix.declaredAt.adding(fixStaleAfter) {
      lines.append(
        .unsettledFix(
          project: project.slug, finding: fix.finding, commit: fix.commit,
          declaredAt: fix.declaredAt, unsettledFix(fix.deploys, declaredAt: fix.declaredAt)))
    }
    if project.setupGaps > 0 {
      lines.append(.setupGap(project: project.slug, gaps: project.setupGaps))
    }
  }
  return lines
}
