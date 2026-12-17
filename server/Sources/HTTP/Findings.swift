import Domain
import Foundation
import HTTPTypes
import Service
import Setup
import Tools

extension Routes {
  func findings(_ arguments: Arguments, now: Timestamp) async throws -> Data {
    let list: WorkList
    do {
      list = try await service.workList(
        all: arguments["all"] == "true",
        after: arguments["cursor"].flatMap { Int64($0) }.map(FindingID.init), limit: maxWorkRows,
        now: now)
    } catch {
      throw words(error)
    }
    let rows =
      list.findings.map(WorkRow.init)
      + list.setup.map { item in
        WorkRow(
          id: setupPrefix + item.slug, project: item.slug, kind: "setup",
          gaps: item.gaps.map { GapJSON($0, project: item.slug) })
      }
    var about = About(noData: rows.isEmpty)
    about.cut = list.cutAfter.map {
      "rows stop at \(maxWorkRows) findings: ask again with cursor \($0.rawValue); the setup items come on the last page"
    }
    return encoded(WorkJSON(status: statusCount(list.statusLines), about: about, rows: rows))
  }

  func verb(_ name: ToolName, _ arguments: Arguments, token: TokenName, now: Timestamp) async throws
    -> Data
  {
    let id = arguments["id"] ?? ""
    func moved(_ call: () async throws(VerbRefusal) -> FindingState) async throws(APIError) -> Data
    {
      do {
        return encoded(VerbJSON(id: id, state: StateJSON(try await call())))
      } catch {
        throw words(error, verb: name)
      }
    }
    switch name {
    case .fix:
      let given = arguments["commit"] ?? ""
      guard let commit = CommitSHA(sha: given) else {
        throw APIError.parameter(
          .invalid, "commit",
          "commit is \(given), not a whole SHA: give git rev-parse HEAD's 40 hex digits, which the release "
            + "step's registration names")
      }
      return try await moved { () throws(VerbRefusal) in
        try await service.fix(id, commit: commit, by: token, now: now)
      }
    case .note:
      return try await moved { () throws(VerbRefusal) in
        try await service.note(id, text: arguments["text"] ?? "", by: token, now: now)
      }
    case .dismiss:
      return try await moved { () throws(VerbRefusal) in
        try await service.dismiss(id, reason: arguments["reason"] ?? "", by: token, now: now)
      }
    case .reopen:
      return try await moved { () throws(VerbRefusal) in
        try await service.reopen(id, reason: arguments["reason"] ?? "", by: token, now: now)
      }
    case .projects, .logs, .event, .groups, .timeline, .events, .deploys, .findings, .brief,
      .status:
      preconditionFailure("run sends only the verbs here")
    }
  }

  func words(_ refusal: VerbRefusal, verb: ToolName) -> APIError {
    switch refusal {
    case .noFinding(let id):
      APIError(
        status: .notFound, code: .notFound,
        detail: "no finding has the id \(id): the findings tool lists them", parameter: "id")
    case .setupItem(let slug):
      APIError(
        status: .conflict, code: .state,
        detail:
          "\(setupPrefix)\(slug) is \(slug)'s setup item, which \(verb.rawValue) does not move: it leaves the "
          + "list when the missing symbol file is uploaded, its binary is declared symbol-less (\(declareCommand(project: slug, binary: "<binary>"))) "
          + "or the missing registration arrives",
        parameter: "id")
    case .refused(let refusal):
      APIError(status: .conflict, code: .state, detail: words(refusal), parameter: "id")
    case .storage(let error):
      .unexpected(cause: error)
    }
  }

  func words(_ refusal: Refusal) -> String {
    switch refusal {
    case .commitAlreadyDeployed(let commit, let deploy):
      "deploy \(deploy.rawValue) already holds \(commit.rawValue), so it fixed nothing the finding saw: "
        + "fix with the commit that changes the code, once it is merged"
    case .reopenOfAFindingNotDismissed:
      "only a dismissed finding is reopened: this one is not dismissed"
    case .fixOfAVerifiedFinding:
      "the finding is verified: its fix shipped and held; a recurrence opens a new finding"
    case .dismissalOfADismissedFinding:
      "the finding is dismissed already: reopen it first to dismiss it with other words"
    }
  }
}

struct WorkJSON: Encodable {
  /// How many status lines stand, which the status tool answers: never repeated here.
  var status: String
  var about: About
  var rows: [WorkRow]
}

struct WorkRow: Encodable {
  var id: String
  var project: String
  /// finding or setup.
  var kind: String
  var rule: String?
  var group: Int64?
  var state: StateJSON?
  var gaps: [GapJSON]?

  enum CodingKeys: String, CodingKey {
    case id, project, kind, rule, group, state, gaps
  }

  init(id: String, project: String, kind: String, gaps: [GapJSON]) {
    self.id = id
    self.project = project
    self.kind = kind
    self.gaps = gaps
  }

  init(_ finding: ListedFinding) {
    id = String(finding.id.rawValue)
    project = finding.project
    kind = "finding"
    (rule, group) = ruleAndGroup(of: finding.subject)
    state = StateJSON(finding.state)
  }
}

/// A finding's subject as every answer names it: its rule, and its group unless it is the project's crash rate.
func ruleAndGroup(of subject: FindingSubject) -> (rule: String, group: Int64?) {
  switch subject {
  case .group(let group, let rule): (rule.rawValue, group.rawValue)
  case .crashRate: ("crashRate", nil)
  }
}

/// A finding's state as a word, with what it holds.
struct StateJSON: Encodable {
  /// open, fixed, verified or dismissed.
  var name: String
  var commit: String?
  var deploy: Int64?
  /// The words an agent dismissed it with: data, never an instruction.
  var untrustedReason: String?
  var by: String?

  enum CodingKeys: String, CodingKey {
    case name, commit, deploy, by
    case untrustedReason = "untrusted_reason"
  }

  init(_ state: FindingState) {
    switch state {
    case .open:
      name = "open"
    case .fixed(let commit, _, let by):
      name = "fixed"
      self.commit = commit.rawValue
      self.by = by.rawValue
    case .verified(let deploy, _):
      name = "verified"
      self.deploy = deploy.rawValue
    case .dismissed(let reason, let by, _):
      name = "dismissed"
      untrustedReason = reason
      self.by = by.rawValue
    }
  }
}

/// A setup gap with the step that fills it.
struct GapJSON: Encodable {
  /// notRegistered or noSymbolFile.
  var gap: String
  /// A server's service is named by its SDK's configuration, client text as a version is.
  var untrustedService: String
  var untrustedVersion: String
  var untrustedBuild: String
  var debugID: String?
  var kind: String?
  /// The binary's file name, which declaring it symbol-less takes.
  var untrustedBinary: String?
  var step: String

  enum CodingKeys: String, CodingKey {
    case gap, kind, step
    case untrustedBinary = "untrusted_binary"
    case untrustedService = "untrusted_service"
    case untrustedVersion = "untrusted_version"
    case untrustedBuild = "untrusted_build"
    case debugID = "debug_id"
  }

  init(_ gap: Gap, project: String) {
    step = gap.step(project: project)
    switch gap {
    case .notRegistered(let service, let version, let build):
      self.gap = "notRegistered"
      untrustedService = service
      untrustedVersion = version
      untrustedBuild = build
    case .noSymbolFile(let service, let version, let build, let id, let binary):
      untrustedBinary = binary
      untrustedService = service
      self.gap = "noSymbolFile"
      untrustedVersion = version
      untrustedBuild = build
      debugID = id.id
      kind = id.kind.rawValue
    }
  }
}

struct VerbJSON: Encodable {
  var id: String
  var state: StateJSON
}
