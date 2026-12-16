/// What a recurrence must match.
public enum FindingSubject: Hashable, Sendable, Codable {
  case group(id: GroupID, rule: GroupRule)
  /// The project's sessions.
  case crashRate

  /// Whether its rule compares a rate, at a verdict; any other holds at a group's events alone.
  public var isRate: Bool {
    switch self {
    case .crashRate, .group(_, .errorRate): true
    case .group(_, .newError), .group(_, .errorReturned), .group(_, .ongoing): false
    }
  }
}

public enum GroupRule: String, Hashable, Sendable, Codable, CaseIterable {
  case newError, errorReturned, errorRate, ongoing
}

public enum FindingState: Equatable, Sendable, Codable {
  case open
  case fixed(commit: CommitSHA, declaredAt: Timestamp, by: TokenName)
  case verified(byDeploy: DeployID, at: Timestamp)
  case dismissed(reason: String, by: TokenName, at: Timestamp)
}

/// What opened a finding.
public enum FindingEvidence: Equatable, Sendable, Codable {
  /// A deploy's look found it, in `round`: the regression, and the deployed release's sessions in that window, which
  /// scale its counts to another.
  case regression(Regression, deploy: DeployID, sessions: Int, round: Round)
  /// The daily pass found a group that kept hitting users for a week and that no finding named.
  case ongoing(Ongoing)

  public var subject: FindingSubject {
    switch self {
    case .regression(let regression, _, _, _): regression.subject
    case .ongoing(let ongoing): .group(id: ongoing.group, rule: .ongoing)
    }
  }
}

/// A group's week as the daily pass saw it.
public struct Ongoing: Equatable, Sendable, Codable {
  public var group: GroupID
  /// Its reports in [from, to].
  public var events: Int
  /// Its distinct installs in the hours of [from, to], exact up to `installsPerHour` an hour.
  public var installs: GroupInstalls
  public var from: Timestamp
  public var to: Timestamp

  public init(group: GroupID, events: Int, installs: GroupInstalls, from: Timestamp, to: Timestamp)
  {
    self.group = group
    self.events = events
    self.installs = installs
    self.from = from
    self.to = to
  }
}

/// A person was asked about a finding: why, and when.
public struct Escalation: Equatable, Sendable, Codable {
  public var reason: String
  public var at: Timestamp

  public init(reason: String, at: Timestamp) {
    self.reason = reason
    self.at = at
  }
}

/// One entry of a finding's log: who moved it with which words is one read.
public enum FindingLogEntry: Equatable, Sendable, Codable {
  /// A deploy's look opened it, with what the look compared.
  case opened(Evidence)
  /// The daily pass opened it.
  case openedOngoing(Ongoing)
  case note(String)
  case moved(FindingState)
  case escalated(String)
  /// Its subject came back in the window of `deploy`, which logs it once.
  case recurred(Evidence, deploy: DeployID)
  /// A person was told, once for each occasion of the reason; of a stale fix, with the deploys that held its commit
  /// and settled nothing, as they stood then.
  case told(PersonReason, unsettled: [UnsettledFix])
  /// No person was told of an occasion of the reason, as Telegram was off when it came due, or no chat took the
  /// message before Telegram went off or the chats it still waited for were taken out of the settings; the same of a
  /// stale fix. If the reason still stands once Telegram is on, one message counts every finding left so, and a `told`
  /// entry follows.
  case untold(PersonReason, unsettled: [UnsettledFix])
}

/// A deploy whose release registered a fix's commit, as the fix's person reason reads it.
public struct FixDeploy: Equatable, Sendable {
  public var deploy: DeployID
  /// When its release was last registered.
  public var registeredAt: Timestamp?
  public var verification: Verification

  public init(deploy: DeployID, registeredAt: Timestamp?, verification: Verification) {
    self.deploy = deploy
    self.registeredAt = registeredAt
    self.verification = verification
  }
}

/// A decided deploy whose release holds a fix's commit, and why its verdict left the fix as it was.
public struct UnsettledFix: Equatable, Sendable, Codable {
  public var deploy: DeployID
  /// The number of the round whose verdict it was, the deploy's last.
  public var round: Int
  public var why: Why

  public enum Why: Equatable, Sendable, Codable {
    /// Its window held errors that made no group, any of which may be the error the fix was for.
    case unsymbolicated(errors: Int)
    /// Its window held fewer than `minSessions` sessions.
    case tooFewSessions(Int)
    /// Its verdict came before the fix was declared or its release registered the commit, so it judged no fix.
    case decidedBefore
  }

  public init(deploy: DeployID, round: Int, why: Why) {
    self.deploy = deploy
    self.round = round
    self.why = why
  }
}

/// Why a person is told: the one list the attention tool and Telegram both read.
public enum PersonReason: String, Sendable, Codable, CaseIterable {
  case escalated, waiting, staleFix
}

public enum Verdict: Equatable, Sendable, Codable {
  case pass
  case regressed
  case inconclusive(reason: InconclusiveReason)
}

public enum InconclusiveReason: String, Sendable, Codable, CaseIterable {
  /// A project's first deploy: on an empty database every error would read as new.
  case baseline
  /// The window held no session.
  case noData
  /// `AdoptionDeadline` passed before the release had the sessions to decide.
  case deadline
  /// The release had the sessions, but the window before had fewer than `minSessions`: its crash rate was compared
  /// with nothing, so no pass can be claimed.
  case tooFewBefore
  /// Every other rule would pass it, but its window holds unsymbolicated errors: what they are is unknown.
  case unsymbolicated
}

/// A move of a finding that is refused, worded once at the API.
public enum Refusal: Error, Equatable, Sendable {
  case commitAlreadyDeployed(CommitSHA, by: DeployID)
  case reopenOfAFindingNotDismissed
  case fixOfAVerifiedFinding
  case dismissalOfADismissedFinding
  case escalationOfAClosedFinding
}
