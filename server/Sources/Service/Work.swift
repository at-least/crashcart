public import Domain
import Findings
import Foundation
public import Setup
import Store

/// A project's setup item: `setup-<slug>`, listed while it has a gap.
public struct SetupItem: Equatable, Sendable {
  public var slug: String
  public var gaps: [Gap]
}

public struct WorkList: Equatable, Sendable {
  /// The findings, by id, each with its project's slug.
  public var findings: [ListedFinding]
  /// The projects with a gap, by slug: on the page that ends the findings.
  public var setup: [SetupItem]
  /// The page stopped at its limit: the next starts after this finding.
  public var cutAfter: FindingID?
}

public struct ListedFinding: Equatable, Sendable {
  public var id: FindingID
  public var project: String
  public var subject: FindingSubject
  public var state: FindingState
  public var isEscalated: Bool
}

/// A verb refused, worded once by HTTP.
public enum VerbRefusal: Error, Equatable, Sendable {
  /// The id names no finding.
  case noFinding(String)
  /// The id is a project's setup item, which no verb moves: it leaves the list when its gaps are filled.
  case setupItem(slug: String)
  case refused(Refusal)
  case storage(String)
}

extension Service {
  /// What an agent can start now (open findings not escalated, and each project's setup item while it has a gap),
  /// or with `all` every finding beside the setup items: the findings after `after`, at most `limit`, and the setup
  /// items once no finding is left.
  public func workList(all: Bool, after: FindingID?, limit: Int) async throws(QueryRefusal)
    -> WorkList
  {
    try await query { tx in
      let page = try tx.findings(all: all, after: after, limit: limit + 1).map { finding, project in
        ListedFinding(
          id: finding.id, project: project, subject: finding.subject, state: finding.state,
          isEscalated: finding.isEscalated)
      }
      guard page.count <= limit else {
        let shown = Array(page.prefix(limit))
        return WorkList(findings: shown, setup: [], cutAfter: shown.last?.id)
      }
      let setup = try tx.projects().compactMap { project -> SetupItem? in
        let gaps = try setupGaps(of: project.id, tx)
        return gaps.isEmpty ? nil : SetupItem(slug: project.slug, gaps: gaps)
      }
      return WorkList(findings: page, setup: setup, cutAfter: nil)
    }
  }

  /// Declares the finding fixed by `commit`; refused for a commit a deploy already holds.
  public func fix(_ id: String, commit: CommitSHA, by token: TokenName, now: Timestamp)
    async throws(VerbRefusal) -> FindingState
  {
    try await verb(id, tool: "fix", by: token, now: now) { finding, tx in
      if let deploy = try tx.read.deployOf(commit: commit, project: finding.projectID) {
        throw VerbRefusal.refused(.commitAlreadyDeployed(commit, by: deploy))
      }
      return try move(finding, .fix(commit: commit, by: token), by: token, now: now, tx: tx)
    }
  }

  public func dismiss(_ id: String, reason: String, by token: TokenName, now: Timestamp)
    async throws(VerbRefusal) -> FindingState
  {
    try await verb(id, tool: "dismiss", by: token, now: now) { finding, tx in
      try move(finding, .dismiss(reason: reason, by: token), by: token, now: now, tx: tx)
    }
  }

  public func reopen(_ id: String, reason: String, by token: TokenName, now: Timestamp)
    async throws(VerbRefusal) -> FindingState
  {
    try await verb(id, tool: "reopen", by: token, now: now) { finding, tx in
      try tx.log(.note(reason), on: finding.id, by: token.rawValue, at: now)
      return try move(finding, .reopen(by: token), by: token, now: now, tx: tx)
    }
  }

  public func note(_ id: String, text: String, by token: TokenName, now: Timestamp)
    async throws(VerbRefusal) -> FindingState
  {
    try await verb(id, tool: "note", by: token, now: now) { finding, tx in
      try tx.log(.note(text), on: finding.id, by: token.rawValue, at: now)
      return finding.state
    }
  }

  /// Asks a person: the finding leaves the work list until a fix or a closing.
  public func escalate(_ id: String, reason: String, by token: TokenName, now: Timestamp)
    async throws(VerbRefusal) -> FindingState
  {
    try await verb(id, tool: "escalate", by: token, now: now) { finding, tx in
      if case .failure(let refusal) = Result(catching: { () throws(Refusal) in
        try checkEscalation(of: finding.state)
      }) {
        throw VerbRefusal.refused(refusal)
      }
      try tx.escalate(finding.id, reason: reason, by: token.rawValue, at: now)
      return finding.state
    }
  }

  /// Runs a verb on the finding `id` names in one write transaction, which also counts the call.
  private func verb(
    _ id: String, tool: String, by token: TokenName, now: Timestamp,
    _ body: @escaping @Sendable (StoredFinding, WriteTx) throws -> FindingState
  ) async throws(VerbRefusal) -> FindingState {
    do {
      return try await store.write { tx in
        if id.hasPrefix(setupPrefix) {
          let slug = String(id.dropFirst(setupPrefix.count))
          throw try tx.read.project(slug: slug) == nil
            ? VerbRefusal.noFinding(id) : VerbRefusal.setupItem(slug: slug)
        }
        guard let number = Int64(id), let finding = try tx.read.finding(FindingID(rawValue: number))
        else { throw VerbRefusal.noFinding(id) }
        let state = try body(finding, tx)
        try tx.countToolCall(tool: tool, token: token, day: now.day)
        return state
      }
    } catch let refusal as VerbRefusal {
      throw refusal
    } catch {
      throw .storage(String(describing: error))
    }
  }
}

/// A setup item's id is this and the project's slug.
public let setupPrefix = "setup-"

private func move(
  _ finding: StoredFinding, _ event: FindingEvent, by token: TokenName, now: Timestamp, tx: WriteTx
) throws -> FindingState {
  let state: FindingState
  do {
    state = try next(finding.state, event, now: now)
  } catch {
    throw VerbRefusal.refused(error)
  }
  try tx.move(finding.id, to: state, by: token.rawValue, at: now)
  return state
}

/// The project's setup gaps, from its production releases and its declared symbol-less binaries as they are now.
func setupGaps(of project: ProjectID, _ tx: ReadTx) throws -> [Gap] {
  gaps(
    try tx.productionReleases(project: project).map {
      ReleaseFacts(
        version: $0.version, build: $0.build, isDeployed: $0.isDeployed,
        isRegistered: $0.isRegistered, debugIDs: $0.debugIDs, uploaded: $0.uploaded)
    }, symbolless: try tx.symbollessBinaries(project: project).map(\.name))
}
