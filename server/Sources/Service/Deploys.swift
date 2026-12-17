public import Domain
import Findings
import Foundation
import Store
public import Verify

/// What one look at a deploy's verification did.
public struct LookedAt: Equatable, Sendable {
  public var deploy: DeployID
  public var look: Look
  /// The findings its verdict opened.
  public var opened: [FindingID]
  /// The fixed findings it verified or reopened, with where each went.
  public var moved: [(FindingID, FindingState)]

  public static func == (a: LookedAt, b: LookedAt) -> Bool {
    a.deploy == b.deploy && a.look == b.look && a.opened == b.opened
      && a.moved.map(\.0) == b.moved.map(\.0) && a.moved.map(\.1) == b.moved.map(\.1)
  }
}

/// What one due deploy's look did.
public enum VerifyOutcome: Equatable, Sendable {
  case looked(LookedAt)
  /// The look threw: its transaction wrote nothing, and the deploy is looked at again by the next pass.
  case failed(DeployID, String)
}

/// A registration refused, worded once by HTTP.
public enum RegistrationRefusal: Error, Equatable, Sendable {
  case noProject(slug: String)
  /// A line of the body is no commit's whole SHA; `line` counts from 1.
  case notACommit(line: Int, text: String)
  case noCommits
  case storage(String)
}

extension Service {
  /// Looks at each deploy whose verification is due at `now`, each in a write transaction of its own: sets its next
  /// look and opens the findings of the new and returned errors it sees, or decides it, settles each regression of
  /// its verdict with the findings of its subject, and judges the fixes it brought. A deploy whose look fails is
  /// answered as failed and looked at again an hour later, and the next is looked at.
  public func verifyDue(now: Timestamp) async throws -> [VerifyOutcome] {
    let due = try await store.read { tx in try tx.dueDeploys(now: now) }
    var outcomes: [VerifyOutcome] = []
    for deploy in due {
      do {
        outcomes.append(
          .looked(try await store.write { tx in try lookAt(deploy, now: now, tx: tx) }))
      } catch {
        outcomes.append(.failed(deploy.id, String(describing: error)))
        // looked at again with the next hour's, not each second
        try await store.write { tx in
          try tx.setVerification(.watching(nextLookAt: now.adding(lookEvery)), of: deploy.id)
        }
      }
    }
    return outcomes
  }

  /// Registers a release's commits, newest first, and fills the ranges of its deploy and the one after it.
  public func register(
    slug: String, service name: String, version: String, build: String, commits text: String,
    now: Timestamp
  ) async throws(RegistrationRefusal) -> [CommitSHA] {
    let commits = try parseCommits(text)
    do {
      try await store.write { tx in
        guard let project = try tx.read.project(slug: slug) else {
          throw RegistrationRefusal.noProject(slug: slug)
        }
        let service = try tx.ensureService(project: project.id, name: name).id
        let release = try tx.register(
          service: service, version: version, build: build, commits: commits, at: now)
        for deploy in try tx.read.deploysRangedBy(release: release) {
          try tx.setRange(range(try tx.read.rangeInputs(of: deploy)), of: deploy)
        }
      }
    } catch let refusal as RegistrationRefusal {
      throw refusal
    } catch {
      throw .storage(String(describing: error))
    }
    return commits
  }

  /// The project's deploys made in the window and its newest one whenever it was made, newest first, at most
  /// `limit`: the live deploy is in every answer, as the findings name it at any age.
  public func deploys(slug: String, window: Window, limit: Int) async throws(QueryRefusal)
    -> [DeployRow]
  {
    try await query { tx in
      guard let project = try tx.project(slug: slug) else {
        throw QueryRefusal.noProject(slug: slug)
      }
      return try tx.deploys(project: project.id, from: window.keptFrom, to: window.to, limit: limit)
    }
  }
}

private func lookAt(_ deploy: DueDeploy, now: Timestamp, tx: WriteTx) throws -> LookedAt {
  let minutes = windowMinutes(deployedAt: deploy.at, now: now)
  let exposures = try tx.read.exposures(
    service: deploy.serviceID, release: deploy.releaseID, before: minutes.before,
    after: minutes.after)
  let groups = try tx.read.groupWindowCounts(
    deploy: deploy.id, release: deploy.releaseID, before: minutes.before,
    after: minutes.after)
  let look = look(
    isBaseline: deploy.isBaseline, deployedAt: deploy.at, now: now,
    windows: Windows(
      service: deploy.serviceID, before: exposures.before, after: exposures.after,
      groups: groups.map {
        GroupCount(
          group: $0.group, isNew: $0.isNew, wasVerified: $0.wasVerified,
          before: WholeCount(problems: $0.before), after: WholeCount(problems: $0.after))
      },
      unread: try tx.read.unreadReports(
        release: deploy.releaseID, since: Timestamp(rawValue: minutes.after.lowerBound * 60_000_000)
      ),
      unsymbolicated: try tx.read.unsymbolicated(release: deploy.releaseID, minutes: minutes.after)
    ))
  let evidence: Evidence
  switch look {
  case .wait(let next, let found):
    try tx.setVerification(.watching(nextLookAt: next), of: deploy.id)
    evidence = found
  case .decide(let verdict, let decided):
    try tx.setVerification(.decided(verdict: verdict, evidence: decided), of: deploy.id)
    evidence = decided
  }
  var opened: [FindingID] = []
  for regression in evidence.regressions {
    if let finding = try settle(regression, of: deploy, evidence: evidence, now: now, tx: tx) {
      opened.append(finding)
    }
  }
  guard case .decide = look else {
    return LookedAt(deploy: deploy.id, look: look, opened: opened, moved: [])
  }
  let moved = try judgeFixes(of: deploy, evidence: evidence, groups: groups, now: now, tx: tx)
  return LookedAt(deploy: deploy.id, look: look, opened: opened, moved: moved)
}

/// What a verdict's regression does to the findings of its subject: an open or fixed one notes it, a verified one is
/// followed by a finding of its own, a dismissed one holds, reopens or is followed by one as `afterDismissal` says.
/// Answers the finding it opened, if it opened one.
private func settle(
  _ regression: Regression, of deploy: DueDeploy, evidence: Evidence, now: Timestamp, tx: WriteTx
) throws -> FindingID? {
  let found = FindingEvidence.regression(
    regression, deploy: deploy.id, sessions: evidence.after.sessions)
  func open() throws -> FindingID {
    try tx.openFinding(
      project: deploy.projectID, regression: regression, deploy: deploy.id,
      sessions: evidence.after.sessions, verdict: evidence, by: vigil, at: now)
  }
  guard
    let newest = try tx.read.latestFinding(project: deploy.projectID, subject: regression.subject)
  else { return try open() }
  // each look of a watching deploy sees its new and returned errors again, and its verdict sees them once more
  if try tx.read.hasSettled(newest.id, by: deploy.id) {
    return nil
  }
  switch settlement(
    of: regression, sessions: evidence.after.sessions, newest: (newest.state, newest.evidence))
  {
  case .openFinding:
    return try open()
  case .logRecurrence:
    try tx.log(.recurred(evidence, deploy: deploy.id), on: newest.id, by: vigil, at: now)
  case .reopen:
    try tx.log(.recurred(evidence, deploy: deploy.id), on: newest.id, by: vigil, at: now)
    // a later dismissal holds at the rate it reopened at
    try tx.standFor(found, finding: newest.id)
    try tx.move(newest.id, to: .open, by: vigil, at: now)
  }
  return nil
}

/// Judges each fixed finding whose commit this deploy's release holds, on this deploy's window after.
private func judgeFixes(
  of deploy: DueDeploy, evidence: Evidence, groups: [GroupWindowCount], now: Timestamp, tx: WriteTx
) throws -> [(FindingID, FindingState)] {
  // the build holds the fix only when its own registered commits do: a range says what changed since the previous
  // deploy, and an old build deployed after a newer one holds none of the newer one's commits
  let held = try tx.read.registeredCommits(of: deploy.releaseID) ?? []
  var moved: [(FindingID, FindingState)] = []
  for finding in try tx.read.fixedFindings(service: deploy.serviceID) {
    guard case .fixed(let commit, _, _) = finding.state, held.contains(commit) else { continue }
    var groupEvents = WholeCount(problems: 0)
    if case .group(let group, _) = finding.subject {
      groupEvents = WholeCount(problems: groups.first { $0.group == group }?.after ?? 0)
    }
    let event: FindingEvent
    switch judgeFix(
      finding.evidence, after: evidence.after, groupEvents: groupEvents,
      unsymbolicated: evidence.unsymbolicated.errors)
    {
    case .waiting: continue
    case .verified: event = .verify(byDeploy: deploy.id)
    case .recurred:
      event = .recur
      // a regression of its subject logged it already, at this look or an earlier one
      if try !tx.read.hasSettled(finding.id, by: deploy.id) {
        try tx.log(.recurred(evidence, deploy: deploy.id), on: finding.id, by: vigil, at: now)
      }
    }
    let state = try next(finding.state, event, now: now)
    try tx.move(finding.id, to: state, by: vigil, at: now)
    moved.append((finding.id, state))
  }
  return moved
}

/// The author of what vigil itself writes in a finding's log.
let vigil = "vigil"

/// A deploy's range from what its release and the previous deploy's registered.
func range(_ inputs: RangeInputs) -> CommitRange {
  commitRange(
    commits: inputs.commits,
    previous: inputs.hasPrevious ? .deployed(commits: inputs.previousCommits) : .none)
}

/// One SHA a line, newest first, as `git log --format=%H` prints them; blank lines are left out.
func parseCommits(_ text: String) throws(RegistrationRefusal) -> [CommitSHA] {
  var commits: [CommitSHA] = []
  // by bytes: "\r\n" is one Character, so a CRLF body would not split by Character
  let lines = text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
  for (index, line) in lines.enumerated() {
    let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { continue }
    guard let commit = CommitSHA(sha: text) else {
      throw .notACommit(line: index + 1, text: String(text.prefix(80)))
    }
    commits.append(commit)
  }
  guard !commits.isEmpty else { throw .noCommits }
  return commits
}
