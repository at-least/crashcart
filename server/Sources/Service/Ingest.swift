import Blobs
public import Domain
import Foundation
public import Ingest
import Keep
import Store
import Verify
import VigilWire

public enum IngestOutcome: Equatable, Sendable {
  case stored(StoredBatch)
  /// The batch was stored before: answered as stored, and nothing changes.
  case alreadyStored
}

public struct StoredBatch: Equatable, Sendable {
  public var lines: Int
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

  /// Stores a batch in one write transaction, its bodies written before it commits.
  public func ingest(_ plan: IngestPlan, project: ProjectID, now: Timestamp) async throws
    -> IngestOutcome
  {
    let blobs = self.blobs
    return try await store.write { tx in
      guard try tx.insertBatch(project: project, batchID: plan.batchID, at: now) else {
        return .alreadyStored
      }
      let service = try tx.ensureService(project: project, name: plan.service.rawValue)
      // a debug build of the same version has binaries of its own no release step uploads
      let release = try tx.release(
        service: service, version: plan.release.version, build: plan.release.build,
        debugIDs: plan.counts ? plan.debugIDs : [])
      if plan.counts, !plan.launch.appBinaries.isEmpty {
        try tx.setAppBinaries(plan.launch.appBinaries, of: release)
      }
      var stored = StoredBatch(
        lines: plan.lines.count, reports: 0, duplicateReports: 0, session: plan.startsSession,
        deploy: nil)
      if plan.startsSession {
        // the apps' wire sends no rate yet, so every launch is sampled at 1 and weighs 1
        try tx.countSession(
          service: service, release: release, at: now, weight: Estimated(weight: 1))
      }
      if plan.counts,
        let installs = try tx.addInstall(installDigest(plan.instance, of: release), to: release),
        installs == liveInstalls
      {
        let deploy = try tx.insertDeploy(
          of: release, at: now, range: .unknown(reason: .notRegistered),
          verification: .watching(nextLookAt: firstLook(deployedAt: now)))
        try tx.setRange(range(try tx.read.rangeInputs(of: deploy)), of: deploy)
        stored.deploy = deploy
      }
      let today = now.day
      let kept = try tx.read.keptInstalls(project: project, day: today)
      if keepsInstall(alreadyKept: kept.contains(plan.instance), keptToday: kept.count) {
        try tx.keepInstall(plan.instance, project: project, day: today)
        if let times = plan.lineTimes {
          let key = BlobKey.dated(.lines, project: project, at: now, name: plan.batchID)
          try blobs.write(try OneRPCWire.encoder.encode(plan.lines), to: key)
          try tx.insertLines(
            service: service, release: release, instance: plan.instance,
            from: times.lowerBound, to: times.upperBound, receivedAt: now, blobKey: key.rawValue)
        }
      } else {
        stored.lines = 0
      }
      for report in plan.reports {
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
          try tx.insertReport(
            service: service, release: reportRelease, instance: plan.instance, at: now,
            kind: report.kind, dedupeKey: report.dedupeKey, loggedAt: report.loggedAt,
            blobKey: key.rawValue, launch: launch)
        else {
          stored.duplicateReports += 1
          continue
        }
        try blobs.write(report.body, to: key)
        stored.reports += 1
      }
      return .stored(stored)
    }
  }
}
