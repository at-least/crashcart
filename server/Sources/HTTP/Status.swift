import Domain
import Findings
import Foundation
import Service
import Tools

extension Routes {
  func status(now: Timestamp) async throws -> Data {
    let lines: [StatusLine]
    do {
      lines = try await service.status(now: now)
    } catch {
      throw words(error)
    }
    return encoded(
      StatusJSON(about: About(noData: lines.isEmpty), lines: lines.map(StatusLineJSON.init)))
  }
}

/// The words the work list's answer begins with: how many status lines stand, which it never repeats.
func statusCount(_ lines: Int) -> String {
  switch lines {
  case 0: "No status line stands."
  case 1: "1 status line stands: crashcart status reads it."
  default: "\(lines) status lines stand: crashcart status reads them."
  }
}

struct StatusJSON: Encodable {
  var about: About
  var lines: [StatusLineJSON]
}

struct StatusLineJSON: Encodable {
  /// reportsWaiting, reportsFailed, unsymbolicated, noSignal, staleSignal, noDeploy, unsettledFix or setupGap.
  var line: String
  var project: String?
  var reports: Int?
  var oldestAtMs: Int64?
  var lastBatchAtMs: Int64?
  var unsymbolicated: DeployJSON.Unsymbolicated?
  /// Of an unsettled fix: its finding, its commit and when it was declared.
  var finding: String?
  var commit: String?
  var declaredAtMs: Int64?
  /// Of a setup gap: how many the setup item lists.
  var gaps: Int?
  /// What it means and what mends it.
  var detail: String

  enum CodingKeys: String, CodingKey {
    case line, project, reports, unsymbolicated, finding, commit, gaps, detail
    case oldestAtMs = "oldest_at_ms"
    case lastBatchAtMs = "last_batch_at_ms"
    case declaredAtMs = "declared_at_ms"
  }

  init(_ line: StatusLine) {
    switch line {
    case .reportsWaiting(let reports, let oldestAt):
      self.line = "reportsWaiting"
      self.reports = reports
      oldestAtMs = oldestAt.rawValue / 1_000
      detail =
        "Reports wait to be read past \(backlogStaleAfter / 60_000_000) minutes, so findings may be late. The "
        + "server's journal has the cause."
    case .reportsFailed(let reports):
      self.line = "reportsFailed"
      self.reports = reports
      detail =
        "Reports could not be read, and each is read again later; findings may be late. The server's journal "
        + "has the cause."
    case .unsymbolicated(let project, let unread):
      self.line = "unsymbolicated"
      self.project = project
      unsymbolicated = DeployJSON.Unsymbolicated(
        errors: unread.errors,
        missing: unread.missing.map { .init(kind: $0.kind.rawValue, debugID: $0.id) })
      detail =
        "The project's errors of the last week that could not be read for a missing symbol file: they made no "
        + "group, so no finding was opened and no agent has them. crashcart brief --id \(setupPrefix)\(project) "
        + "lists each file with its step."
    case .noSignal(let project):
      self.line = "noSignal"
      self.project = project
      detail = "Nothing has arrived for the project: is the app sending to crashcart?"
    case .staleSignal(let project, let lastAt):
      self.line = "staleSignal"
      self.project = project
      lastBatchAtMs = lastAt.rawValue / 1_000
      detail =
        "Nothing has arrived for the project for \(signalStaleAfter / 3_600_000_000) hours: is the app still "
        + "sending to crashcart?"
    case .noDeploy(let project):
      self.line = "noDeploy"
      self.project = project
      detail =
        "The project sends, and no release has reached \(liveInstalls) production installs, so nothing of it "
        + "is verified yet."
    case .unsettledFix(let project, let finding, let commit, let declaredAt, let unsettled):
      self.line = "unsettledFix"
      self.project = project
      self.finding = String(finding.rawValue)
      self.commit = commit.rawValue
      declaredAtMs = declaredAt.rawValue / 1_000
      detail =
        "Declared fixed \(fixStaleAfter / 86_400_000_000) days ago or more, and no deploy verified or reopened "
        + "it. " + unsettledFixWords(unsettled, project: project)
    case .setupGap(let project, let gaps):
      self.line = "setupGap"
      self.project = project
      self.gaps = gaps
      detail =
        "The project's release steps left \(gaps == 1 ? "a gap" : "\(gaps) gaps"), so some frames name nothing or "
        + "some deploys have no commits: crashcart brief --id \(setupPrefix)\(project) lists each with its step."
    }
  }
}
