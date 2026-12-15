import Blobs
import CrashcartWire
public import Domain
import Foundation
public import Ingest
import Keep
import Store
import Verify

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
  /// The deploy whose next round this batch's install began.
  public var roundOf: DeployID?
}

extension Service {
  public func project(ingestKey: String) async throws -> Project? {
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
      // a debug build of the same version has binaries of its own no release step uploads
      let release = try tx.release(
        project: project, version: plan.release.version, build: plan.release.build,
        debugIDs: plan.counts ? plan.debugIDs : [])
      if plan.counts, !plan.launch.appBinaries.isEmpty {
        try tx.setAppBinaries(plan.launch.appBinaries, of: release)
      }
      var stored = StoredBatch(
        lines: plan.lines.count, reports: 0, duplicateReports: 0, session: plan.startsSession,
        deploy: nil, roundOf: nil)
      if plan.startsSession {
        try tx.countSession(project: project, release: release, at: now)
      }
      if plan.counts,
        let installs = try tx.addInstall(
          installDigest(plan.installID, of: release), to: release)
      {
        try countInstall(installs, of: release, project: project, now: now, into: &stored, tx: tx)
      }
      let today = now.day
      let kept = try tx.read.keptInstalls(project: project, day: today)
      if keepsInstall(alreadyKept: kept.contains(plan.installID), keptToday: kept.count) {
        try tx.keepInstall(plan.installID, project: project, day: today)
        if let times = plan.lineTimes {
          let key = BlobKey.dated(.lines, project: project, at: now, name: plan.batchID)
          try blobs.write(try OneRPCWire.encoder.encode(plan.lines), to: key)
          try tx.insertLines(
            project: project, release: release, install: plan.installID,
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
            project: project, version: report.release.version, build: report.release.build,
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
            project: project, release: reportRelease, install: plan.installID, at: now,
            kind: report.kind, dedupeKey: report.dedupeKey, blobKey: key.rawValue,
            launch: launch)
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

/// What a release's `installs`-th distinct install does: the `liveInstalls`-th makes the release a deploy, and one
/// that makes them many times those of its deploy's last verdict begins the deploy's next round.
private func countInstall(
  _ installs: Int, of release: ReleaseID, project: ProjectID, now: Timestamp,
  into stored: inout StoredBatch, tx: WriteTx
) throws {
  if installs == liveInstalls {
    let deploy = try tx.insertDeploy(
      of: release, project: project, at: now, range: .unknown(reason: .notRegistered),
      verification: .watching(nextLookAt: firstLook(roundFrom: now)))
    try tx.setRange(range(try tx.read.rangeInputs(of: deploy)), of: deploy)
    stored.deploy = deploy
    return
  }
  guard installs >= roundMinInstalls, let deploy = try tx.read.decidedDeploy(of: release),
    // nothing came before the project's first deploy, whichever installs run it
    !deploy.isBaseline, let wanted = installsOfNextRound(after: deploy.installs),
    installs >= wanted
  else { return }
  try tx.beginRound(of: deploy.id, at: now, nextLookAt: firstLook(roundFrom: now))
  stored.roundOf = deploy.id
}
