import Domain
import Foundation
import Hummingbird
import Journal
import NIOCore
import Service
import Tools

/// A registration's body: one SHA a line, as `git log --format=%H` prints a release's commits.
let registrationLimitBytes = 4 << 20

extension Routes {
  func register(_ request: Request) async throws -> Response {
    func required(_ name: String) throws(APIError) -> String {
      guard let value = request.uri.queryParameters[Substring(name)].map(String.init),
        !value.isEmpty
      else {
        throw .parameter(
          .required, name,
          "\(name) is required: POST "
            + "/api/v1/releases?project=<slug>&service=<service>&version=<version>&build=<build> "
            + "with the release's commits, newest first, one a line")
      }
      return value
    }
    let slug = try required("project")
    let serviceName = try required("service")
    // a server's release is registered with its SDK, which is not built yet: any other name is a mistake
    guard AppPlatform(rawValue: serviceName) != nil else {
      throw APIError.parameter(
        .invalid, "service",
        "service is \(serviceName), and an app's release is registered as "
          + AppPlatform.allCases.map(\.rawValue).joined(separator: " or ")
          + ", the platform its SDK sends as")
    }
    let version = try required("version")
    let build = try required("build")
    let body: String
    do {
      body = String(
        decoding: try await request.body.collect(upTo: registrationLimitBytes).readableBytesView,
        as: UTF8.self)
    } catch is NIOTooManyBytesError {
      throw APIError(
        status: .badRequest, code: .invalid,
        detail: "a registration is at most \(registrationLimitBytes) bytes of commits")
    }
    let commits: [CommitSHA]
    do {
      commits = try await service.register(
        slug: slug, service: serviceName, version: version, build: build, commits: body,
        now: clock())
    } catch {
      throw words(error)
    }
    journal(
      Registered(
        project: slug, service: serviceName, version: version, build: build, commits: commits.count)
    )
    return jsonResponse(.ok, encoded(RegistrationAnswer(commits: commits.count)))
  }

  func words(_ refusal: RegistrationRefusal) -> APIError {
    switch refusal {
    case .noProject(let slug):
      APIError(
        status: .notFound, code: .notFound,
        detail: "no project is named \(slug): vigil project create \(slug) creates it",
        parameter: "project")
    case .notACommit(let line, let text):
      APIError(
        status: .badRequest, code: .invalid,
        detail:
          "line \(line) of the body, \(text), is no commit's SHA: send git log --format=%H, one SHA a line"
      )
    case .noCommits:
      APIError(
        status: .badRequest, code: .invalid,
        detail: "the body holds no commit: send git log --format=%H -n 1000")
    case .storage(let error):
      unexpected(error)
    }
  }

  func deploys(_ arguments: Arguments, now: Timestamp) async throws -> Data {
    // a deploy's row holds its verdict and evidence and is never swept
    let asked = try askedWindow(arguments, kept: nil, now: now)
    let rows: [DeployRow]
    do {
      rows = try await service.deploys(
        slug: arguments["project"] ?? "", window: asked, limit: maxDeployRows)
    } catch {
      throw words(error)
    }
    return encoded(
      DeploysJSON(
        about: About(window: asked, noData: rows.isEmpty), rows: rows.map(DeployJSON.init)))
  }
}

struct Registered: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "releases: registered"
  var project: String
  var service: String
  var version: String
  var build: String
  var commits: Int
}

struct RegistrationAnswer: Encodable {
  var commits: Int
}

struct DeploysJSON: Encodable {
  var about: About
  var rows: [DeployJSON]
}

struct DeployJSON: Encodable {
  struct Range: Encodable {
    var commits: [String]?
    /// Why the commits are unknown: baseline, notRegistered or previousCommitMissing.
    var unknown: String?
  }
  struct Side: Encodable {
    var sessions: Int
    var crashed: Int
  }
  struct Rose: Encodable {
    /// newError, errorReturned, errorRate or crashRate.
    var rule: String
    var group: Int64?
    var before: Int
    var after: Int
    var expected: Double
  }
  struct Unsymbolicated: Encodable {
    struct Missing: Encodable {
      /// r8Mapping, machO or elf.
      var kind: String
      var debugID: String

      enum CodingKeys: String, CodingKey {
        case kind
        case debugID = "debug_id"
      }
    }
    var errors: Int
    var missing: [Missing]
  }
  struct Verification: Encodable {
    /// watching or decided.
    var state: String
    var nextLookAtMs: Int64?
    /// pass, regressed or inconclusive.
    var verdict: String?
    /// Why it is inconclusive: baseline, noData, deadline, tooFewBefore or unsymbolicated.
    var reason: String?
    var lookedAtMs: Int64?
    var before: Side?
    var after: Side?
    var sessionsToDecide: Int?
    var regressions: [Rose]?
    /// The release's errors in the window that made no group, when it had any, and the symbol files they lacked.
    var unsymbolicated: Unsymbolicated?

    enum CodingKeys: String, CodingKey {
      case state, verdict, reason, before, after, regressions, unsymbolicated
      case nextLookAtMs = "next_look_at_ms"
      case lookedAtMs = "looked_at_ms"
      case sessionsToDecide = "sessions_to_decide"
    }
  }

  var id: Int64
  /// A server's service is named by its SDK's configuration, client text as a version is.
  var service: String
  var version: String
  var build: String
  var atMs: Int64
  var range: Range
  var verification: Verification
  var findings: [Int64]

  enum CodingKeys: String, CodingKey {
    case id, range, verification, findings
    case service = "untrusted_service"
    case version = "untrusted_version"
    case build = "untrusted_build"
    case atMs = "at_ms"
  }

  init(_ row: DeployRow) {
    id = row.id.rawValue
    service = row.service
    version = row.version
    build = row.build
    atMs = row.at.rawValue / 1_000
    findings = row.findings.map(\.rawValue)
    switch row.range {
    case .known(let commits): range = Range(commits: commits.map(\.rawValue))
    case .unknown(let reason): range = Range(unknown: reason.rawValue)
    }
    switch row.verification {
    case .watching(let next):
      verification = Verification(state: "watching", nextLookAtMs: next.rawValue / 1_000)
    case .decided(let verdict, let evidence):
      var decided = Verification(state: "decided")
      switch verdict {
      case .pass: decided.verdict = "pass"
      case .regressed: decided.verdict = "regressed"
      case .inconclusive(let reason):
        decided.verdict = "inconclusive"
        decided.reason = reason.rawValue
      }
      decided.lookedAtMs = evidence.lookedAt.rawValue / 1_000
      decided.before = Side(sessions: evidence.before.sessions, crashed: evidence.before.crashed)
      decided.after = Side(sessions: evidence.after.sessions, crashed: evidence.after.crashed)
      decided.sessionsToDecide = evidence.sessionsToDecide
      decided.regressions = evidence.regressions.map { regression in
        switch regression.subject {
        case .group(let group, let rule):
          Rose(
            rule: rule.rawValue, group: group.rawValue, before: regression.before,
            after: regression.after, expected: regression.expected)
        case .crashRate:
          Rose(
            rule: "crashRate", before: regression.before, after: regression.after,
            expected: regression.expected)
        }
      }
      if evidence.unsymbolicated.errors > 0 {
        decided.unsymbolicated = Unsymbolicated(
          errors: evidence.unsymbolicated.errors,
          missing: evidence.unsymbolicated.missing.map {
            Unsymbolicated.Missing(kind: $0.kind.rawValue, debugID: $0.id)
          })
      }
      verification = decided
    }
  }
}
