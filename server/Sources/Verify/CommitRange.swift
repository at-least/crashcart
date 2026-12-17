public import Domain

/// The deploy before a release's, as a range reads it.
public enum PreviousDeploy: Equatable, Sendable {
  /// The service's first deploy.
  case none
  /// Its release's registered commits, newest first; nil when it was never registered.
  case deployed(commits: [CommitSHA]?)
}

/// A deploy's commits: the release's registered ones newer than the previous deploy's newest.
public func commitRange(commits: [CommitSHA]?, previous: PreviousDeploy) -> CommitRange {
  guard case .deployed(let previousCommits) = previous else {
    return .unknown(reason: .baseline)
  }
  guard let commits, let previousHead = previousCommits?.first else {
    return .unknown(reason: .notRegistered)
  }
  guard let start = commits.firstIndex(of: previousHead) else {
    return .unknown(reason: .previousCommitMissing)
  }
  return .known(commits: Array(commits[..<start]))
}
