import Blobs
public import Domain
import Foundation
public import Ingest
import Store
import Verify
import VigilWire

public enum IngestOutcome: Equatable, Sendable {
  case stored(StoredBatch)
  /// The batch was stored before: answered as stored, and nothing changes.
  case alreadyStored
}

public struct StoredBatch: Equatable, Sendable {
  /// The lines stored: a line sent as the context of a problem stored before is not.
  public var lines: Int
  public var operations: Int
  public var reports: Int
  /// Reports stored before under the same dedupe key, from another batch.
  public var duplicateReports: Int
  public var session: Bool
  /// The deploy this batch's install made of its release.
  public var deploy: DeployID?
}

extension Service {
  /// The project the key is of, and the key's kind.
  public func project(ingestKey: String) async throws -> (Project, kind: IngestKeyKind)? {
    try await store.read { tx in try tx.project(ingestKey: ingestKey) }
  }

  /// The token a secret is, if any.
  public func token(secret: String) async throws -> APIToken? {
    let hash = tokenHash(secret)
    return try await store.read { tx in try tx.apiToken(hash: hash) }
  }

  /// Stores a batch in one write transaction, its bodies written before it commits, answering with its service's
  /// settings, which every answer carries. A sampled batch at a rate its service has not held in `rateHeldFor` is
  /// refused, and nothing of it stored.
  public func ingest(_ plan: IngestPlan, project: ProjectID, now: Timestamp)
    async throws(IngestFailure) -> (IngestOutcome, settings: ServiceSettings)
  {
    let blobs = self.blobs
    do {
      return try await store.write { tx in
        let held = try tx.ensureService(project: project, name: plan.service.rawValue)
        let service = held.id
        let settings = held.settings
        guard try tx.insertBatch(project: project, batchID: plan.batchID, at: now) else {
          return (.alreadyStored, settings)
        }
        // an install outside the sample sends no record its rate weighs, so its rate is not checked
        if plan.sampled, !settings.holds(plan.rate, at: now) {
          throw IngestRefusal.rateNotHeld(parameter: "launch.rate", value: plan.rate.rawValue)
        }
        // a debug build of the same version has binaries of its own no release step uploads
        let release = try tx.release(
          service: service, version: plan.release.version, build: plan.release.build,
          debugIDs: plan.counts ? plan.debugIDs : [])
        if plan.counts, !plan.launch.appBinaries.isEmpty {
          try tx.setAppBinaries(plan.launch.appBinaries, of: release)
        }
        var stored = StoredBatch(
          lines: 0, operations: 0, reports: 0, duplicateReports: 0, session: plan.startsSession,
          deploy: nil)
        if plan.startsSession {
          try tx.countSession(
            service: service, release: release, at: now, weight: Estimated(sampledAt: plan.rate))
        }
        if plan.counts {
          stored.deploy = try tx.countInstall(plan.instance, of: release, at: now)
        }
        var reportIDs: [ReportID?] = []
        for report in plan.reports {
          reportIDs.append(
            try storeReport(
              report, of: plan, service: service, release: release, project: project, now: now,
              tx: tx, blobs: blobs))
        }
        stored.reports = reportIDs.count { $0 != nil }
        stored.duplicateReports = reportIDs.count - stored.reports
        var operationIDs: [OperationID?] = []
        for operation in plan.operations {
          let id = try tx.insertOperation(
            StoredOperationInput(
              name: operation.name, span: operation.span, parentSpanID: operation.parentSpanID,
              startedAt: operation.startedAt,
              durationMicroseconds: operation.durationMicroseconds, outcome: operation.outcome,
              reason: operation.reason, attributes: operation.attributes, count: operation.count,
              weight: weight(
                of: operation, sampled: plan.sampled, rate: plan.rate,
                budget: settings.budget(of: operation.name)),
              sampled: plan.sampled, origin: service, isRoot: true),
            service: service, release: release, instance: plan.instance, receivedAt: now)
          operationIDs.append(id)
        }
        stored.operations = operationIDs.count { $0 != nil }
        for planned in plan.lines {
          let context: StoredContext?
          switch planned.contextOf {
          case nil:
            context = nil
          case .report(let place):
            // a report stored before keeps the context it came with
            guard let id = reportIDs[place] else { continue }
            context = .report(id)
          case .operation(let place):
            // so does an operation
            guard let id = operationIDs[place] else { continue }
            context = .operation(id)
          }
          try tx.insertLine(
            planned.line, weight: planned.weight, contextOf: context, service: service,
            release: release, instance: plan.instance,
            receivedAt: now)
          stored.lines += 1
        }
        return (.stored(stored), settings)
      }
    } catch let refusal as IngestRefusal {
      throw .refused(refusal)
    } catch {
      throw .unexpected(error)
    }
  }

  /// Answers an install's settings, counting it among its release's installs when production: every install, sampled
  /// or not, names each release it runs here once, which the deploy rule reads.
  public func settings(for plan: SettingsPlan, project: ProjectID, now: Timestamp) async throws
    -> (ServiceSettings, deploy: DeployID?)
  {
    try await store.write { tx in
      let held = try tx.ensureService(project: project, name: plan.service.rawValue)
      let release = try tx.release(
        service: held.id, version: plan.release.version, build: plan.release.build,
        debugIDs: [])
      let deploy = plan.counts ? try tx.countInstall(plan.instance, of: release, at: now) : nil
      return (held.settings, deploy)
    }
  }
}

/// Why `ingest` stored nothing: the batch refused, or the store failed.
public enum IngestFailure: Error {
  case refused(IngestRefusal)
  case unexpected(any Error)
}

extension WriteTx {
  /// Counts a production install among its release's, and makes the release a deploy at the `liveInstalls`th:
  /// answers the deploy made.
  func countInstall(_ instance: String, of release: ReleaseID, at now: Timestamp) throws
    -> DeployID?
  {
    guard let installs = try addInstall(installDigest(instance, of: release), to: release),
      installs == liveInstalls
    else { return nil }
    let deploy = try insertDeploy(
      of: release, at: now, range: .unknown(reason: .notRegistered),
      verification: .watching(nextLookAt: firstLook(deployedAt: now)))
    try setRange(range(try read.rangeInputs(of: deploy)), of: deploy)
    return deploy
  }
}

/// Stores a report and writes its body, answering its id, or nil when its dedupe key was stored before.
private func storeReport(
  _ report: PlannedReport, of plan: IngestPlan, service: ServiceID, release: ReleaseID,
  project: ProjectID, now: Timestamp, tx: WriteTx, blobs: Blobs
) throws -> ReportID? {
  let reportRelease =
    report.release == plan.release
    ? release
    : try tx.release(
      service: service, version: report.release.version, build: report.release.build,
      debugIDs: [])
  // a diagnostic of an earlier build, sent by this one's launch: its frames are in that build's binaries
  var launch = plan.launch
  if reportRelease != release, let own = try tx.read.appBinaries(of: reportRelease) {
    launch.appBinaries = own
  }
  let key = BlobKey.dated(
    .reports, project: project, at: now, name: UUID().uuidString.lowercased())
  guard
    let id = try tx.insertReport(
      service: service, release: reportRelease, instance: plan.instance, at: now,
      kind: report.kind, dedupeKey: report.dedupeKey, loggedAt: report.loggedAt,
      blobKey: key.rawValue, launch: launch)
  else { return nil }
  try blobs.write(report.body, to: key)
  return id
}
