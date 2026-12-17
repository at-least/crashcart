import Domain
import Foundation
import Hummingbird
import Ingest
import Journal
import NIOCore
import Service
import VigilWire
import VigilWireServer

/// One window per project: the rate limit `serve` owns.
actor IngestLimiter {
  // lookup: a project's window, found by its id
  private var windows: [ProjectID: RateWindow] = [:]

  func admit(_ project: ProjectID, at second: Int64) -> RateWindow.Admission {
    var window = windows[project] ?? RateWindow(second: second)
    let admission = window.admit(at: second, limit: callsPerProjectPerSecond)
    windows[project] = window
    return admission
  }
}

/// The batches sent to /v1/batches answered since the journal last said them: `serve` owns the one count.
actor OldFormatRefusals {
  private var tally = RefusalTally()

  func count(at second: Int64) -> Int? {
    tally.count(at: second)
  }
}

/// The routes of sdk/swift/Schema/v1's methods, which the SDKs send every batch and settings call to: the paths
/// OneRPC gives them.
let sendRecordsPath = "/" + API.SendRecords.path
let getSettingsPath = "/" + API.GetSettings.path

extension Routes {
  /// The route an installed build of an SDK before `SendRecords` still sends to. Such an SDK drops a batch on 400 alone
  /// and sends it again for good on any other answer, a 401 or a 404 among them, so the 400 comes before the key is
  /// read.
  func refuseOldFormat(_ request: Request) async -> Response {
    // the body is read to its end, unused: HttpURLConnection, still writing a queue of megabytes when the answer
    // closes the connection, throws, which that SDK takes as a failed send and tries again
    do {
      _ = try await request.body.collect(upTo: batchLimitBytes)
    } catch {
      // past the cap no SDK's queue passes, or cut off: the answer is the same
    }
    if let answered = await oldFormat.count(at: clock().rawValue / 1_000_000) {
      journal(OldFormatRefused(answered: answered))
    }
    return APIError(
      status: .badRequest, code: .invalid,
      detail:
        "/v1/batches is no route vigil takes: the batch is dropped. This build of the app holds a vigil "
        + "SDK before its current tag, which sends to \(sendRecordsPath)"
    ).response
  }

  /// A batch or a settings call: the key is read, and the project's rate limit taken, before the body, so a call of
  /// no project's costs no read.
  func ingest(_ request: Request) async throws -> Response {
    guard let key = bearer(request) else {
      throw APIError(
        status: .unauthorized, code: .notAuthorized,
        detail: "send the project's ingest key as Authorization: Bearer <key>")
    }
    guard let (project, kind) = try await service.project(ingestKey: key) else {
      throw APIError(
        status: .unauthorized, code: .notAuthorized,
        detail:
          "the ingest key is no project's: vigil key list <project> names a project's keys")
    }
    // only a project's servers' environments hold a server key, and every app binary holds an app key
    guard kind == .app else {
      var refusal = APIError(
        status: .forbidden, code: .forbidden,
        detail:
          "the ingest key is \(project.slug)'s server key, which an app's call is refused with: start the app's "
          + "SDK with the app key vigil key list \(project.slug) names")
      refusal.project = project.slug
      throw refusal
    }
    let time = clock()
    switch await limiter.admit(project.id, at: time.rawValue / 1_000_000) {
    case .admitted:
      break
    case .refusedFirst:
      journal(RateLimited(project: project.slug, limit: callsPerProjectPerSecond))
      throw busy()
    case .refused:
      throw busy()
    }
    return try await naming(project: project.slug) {
      let body = try await readBatch(request)
      let answer = await oneRPCAnswer(
        verb: request.method.rawValue, path: request.uri.path, body: body,
        signedOut: NoSignedOutMethod(), signedIn: IngestHandler(routes: self, time: time)
      ) { call throws(BatchFailure) in await call(project) }
      switch answer.outcome {
      case .output:
        return jsonResponse(.ok, answer.response.body)
      case .failed(_, .refused(let refusal)):
        throw refusal
      case .failed(_, .unexpected(let error)):
        throw error
      case .unanswered(let unanswered):
        throw APIError(unanswered)
      }
    }
  }

  func busy() -> APIError {
    APIError(
      status: .tooManyRequests, code: .busy,
      detail:
        "past \(callsPerProjectPerSecond) calls a second for this project; send again after "
        + "meta.retry_after_seconds", retryAfterSeconds: 1)
  }

  /// The body, inflated when gzipped, at most `batchLimitBytes` either way.
  func readBatch(_ request: Request) async throws -> Data {
    let tooLarge = APIError(
      status: .badRequest, code: .invalid,
      detail:
        "the batch is past the \(batchLimitBytes)-byte limit, which the SDKs' cap keeps every batch "
        + "under; drop it")
    let bytes: [UInt8]
    do {
      bytes = Array(try await request.body.collect(upTo: batchLimitBytes).readableBytesView)
    } catch is NIOTooManyBytesError {
      throw tooLarge
    }
    switch request.headers[.contentEncoding]?.lowercased() {
    case nil, "identity":
      return Data(bytes)
    case "gzip":
      do {
        return Data(try gunzip(bytes, limit: batchLimitBytes))
      } catch .pastLimit {
        throw tooLarge
      } catch .notGzip(let detail) {
        throw APIError(
          status: .badRequest, code: .invalid, detail: "the body is not gzip: \(detail)")
      }
    case let other?:
      throw APIError(
        status: .unsupportedMediaType, code: .unsupportedMediaType,
        detail: "Content-Encoding \(other) is not taken: send gzip or a plain body")
    }
  }
}

/// The API has no signed-out method: every batch is sent with its project's key.
struct NoSignedOutMethod: OneRPCSignedOutHandler {
  typealias Failure = BatchFailure
}

/// The handler of `SendRecords` and `GetSettings`: a batch planned, stored in one transaction and said in the
/// journal; a settings call answered with its service's settings.
struct IngestHandler: OneRPCSignedInHandler {
  let routes: Routes
  let time: Timestamp

  func sendRecords(_ input: API.SendRecords.Input, as project: Project) async throws(BatchFailure)
    -> API.SendRecords.Output
  {
    let plan: IngestPlan
    do {
      plan = try Ingest.plan(input)
    } catch {
      throw .refused(APIError(error))
    }
    let outcome: IngestOutcome
    let settings: ServiceSettings
    do throws(IngestFailure) {
      (outcome, settings) = try await routes.service.ingest(plan, project: project.id, now: time)
    } catch {
      switch error {
      case .refused(let refusal): throw .refused(APIError(refusal))
      case .unexpected(let error): throw .unexpected(error)
      }
    }
    switch outcome {
    case .stored(let stored):
      if stored.reports > 0 {
        routes.reportsStored()
      }
      journal(
        IngestStored(
          project: project.slug, batch: plan.batchID, lines: stored.lines,
          operations: stored.operations, reports: stored.reports,
          duplicateReports: stored.duplicateReports, unreadable: plan.unreadable,
          session: stored.session, deploy: stored.deploy?.rawValue))
    case .alreadyStored:
      journal(IngestAlreadyStored(project: project.slug, batch: plan.batchID))
    }
    return API.SendRecords.Output(batchID: plan.batchID, settings: wire(settings))
  }

  func getSettings(_ input: API.GetSettings.Input, as project: Project) async throws(BatchFailure)
    -> API.GetSettings.Output
  {
    let plan: SettingsPlan
    do {
      plan = try Ingest.plan(input)
    } catch {
      throw .refused(APIError(error))
    }
    do {
      let (settings, deploy) = try await routes.service.settings(
        for: plan, project: project.id, now: time)
      journal(
        SettingsAnswered(
          project: project.slug, service: plan.service.rawValue, version: plan.release.version,
          build: plan.release.build, counts: plan.counts, deploy: deploy?.rawValue))
      return API.GetSettings.Output(settings: wire(settings))
    } catch {
      throw .unexpected(error)
    }
  }
}

/// The settings as the wire says them.
func wire(_ settings: ServiceSettings) -> API.Settings {
  API.Settings(
    rate: settings.rate.rawValue, threshold: wire(settings.threshold),
    budgets: settings.budgets.map {
      API.OperationBudget(operation: $0.operation, milliseconds: $0.milliseconds)
    })
}

func wire(_ severity: Severity) -> API.LogSeverity {
  switch severity {
  case .info: .info
  case .warn: .warn
  case .error: .error
  case .fatal: .fatal
  }
}

extension APIError {
  /// A batch the plan refuses, in its fields' words.
  init(_ refusal: IngestRefusal) {
    switch refusal {
    case .notAUUID(let parameter, let value):
      self = .parameter(.invalid, parameter, "\(parameter) is \(value), not a UUID")
    case .timeOutOfRange(let parameter, let date):
      self = .parameter(
        .invalid, parameter,
        "\(parameter) is \(date), past what vigil counts in: a time is the milliseconds since the epoch"
      )
    case .empty(let parameter):
      self = .parameter(
        .invalid, parameter, "\(parameter) is empty: no batch is counted without it")
    case .notBase64(let parameter):
      self = .parameter(
        .invalid, parameter, "\(parameter) is not base64: the exit record's trace stream")
    case .notInt32(let parameter, let value):
      self = .parameter(.invalid, parameter, "\(parameter) is \(value), past Android's 32 bits")
    case .underTheThreshold(let parameter, let severity, let threshold):
      self = .parameter(
        .invalid, parameter,
        "\(parameter) is \(severity), under the launch's threshold \(threshold): a logged error is at or above it"
      )
    case .notARate(let parameter, let value):
      self = .parameter(
        .invalid, parameter, "\(parameter) is \(value): a sampling rate is a fraction in (0, 1]")
    case .rateNotHeld(let parameter, let value):
      self = .parameter(
        .invalid, parameter,
        "\(parameter) is \(value), a rate the service has not held in the last two days: send at the rate "
          + "GetSettings answers")
    case .notAnID(let parameter, let value, let hexDigits):
      self = .parameter(
        .invalid, parameter, "\(parameter) is \(value), not \(hexDigits) lowercase hex digits")
    case .halfASpan(let parameter):
      self = .parameter(
        .invalid, parameter,
        "\(parameter) is missing: a line's traceID and spanID are sent together or not at all")
    case .under(let parameter, let value, let least):
      self = .parameter(.invalid, parameter, "\(parameter) is \(value), under its least, \(least)")
    case .contextOfNoProblem(let parameter, let place):
      self = .parameter(
        .invalid, parameter,
        "\(parameter) is \(place), which is not the place in records of another record's report or operation"
      )
    case .contextFromTheSample(let parameter):
      self = .parameter(
        .invalid, parameter,
        "\(parameter) is set by a sampled launch, which sends every record of itself: leave it out")
    case .sessionOutsideTheSample(let parameter):
      self = .parameter(
        .invalid, parameter,
        "\(parameter) is true from a launch not sampled, which counts no session: send it false")
    case .outsideTheSample(let parameter):
      self = .parameter(
        .invalid, parameter,
        "\(parameter) is sent by a launch not sampled, which sends its problems alone and a line only as one's "
          + "context (contextOf)")
    case .unknownWord(let parameter, let value, let known):
      self = .parameter(
        .invalid, parameter,
        "\(parameter) is \(value), which this server does not know: it takes \(known.joined(separator: ", "))"
      )
    }
  }
}

struct RateLimited: JournalEvent {
  var level: JournalLevel { .notice }
  var msg = "ingest: refused"
  var project: String
  var limit: Int
  var detail = "past the requests a second; this second's further refusals are not logged"
}

struct IngestStored: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "ingest: stored"
  var project: String
  var batch: String
  var lines: Int
  var operations: Int
  var reports: Int
  var duplicateReports: Int
  var unreadable: Int
  var session: Bool
  var deploy: Int64?

  enum CodingKeys: String, CodingKey {
    case msg, project, batch, lines, operations, reports, unreadable, session, deploy
    case duplicateReports = "duplicate_reports"
  }
}

/// A settings call answered: the release it named, whether its environment counts (a production call counts its
/// install among the release's), and the deploy that install made.
struct SettingsAnswered: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "settings: answered"
  var project: String
  var service: String
  var version: String
  var build: String
  var counts: Bool
  var deploy: Int64?
}

struct IngestAlreadyStored: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "ingest: already stored"
  var project: String
  var batch: String
}

/// Batches sent to /v1/batches, each answered 400: one line a second at most.
struct OldFormatRefused: JournalEvent {
  var level: JournalLevel { .notice }
  var msg = "ingest: old format refused"
  var path = "/v1/batches"
  var status = 400
  /// How many were answered since the line before this one.
  var answered: Int
}
