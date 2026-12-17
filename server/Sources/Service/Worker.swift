import Blobs
import Budget
public import Domain
public import Foundation
import Grouping
import Keep
import Reports
import Store
import Symbolicate

/// What the worker did with one report.
public enum WorkerStep: Equatable, Sendable {
  case symbolicated(ReportID, Resolved)
  case unresolved(ReportID, Unresolved)
  /// A file it needs could not be read: `cause` is the error, for the journal.
  case failed(ReportID, FailedRead, cause: String)
  /// The report was deleted with its project while it was read: nothing is written.
  case deleted(ReportID)
}

/// A file of a report's that could not be read.
struct FileUnread: Error {
  var file: ReportFile
  var cause: String
}

extension Service {
  /// Reads the oldest report due, names its frames with the project's symbol files and stores what it read; nil when
  /// none is due. A body that is gone, or that takes more work than a body of its size needs, leaves the report raw;
  /// another file that cannot be read marks it failed, its body kept, to be read again later; a failure of the
  /// database throws, and the report stays due.
  public func symbolicateNext(now: Timestamp) async throws -> WorkerStep? {
    guard let waiting = try await store.read({ tx in try tx.nextDueReport(now: now) }) else {
      return nil
    }
    // read for each report: a declaration is made by another process while serve runs
    let symbolless = try await store.read { tx in
      try tx.symbollessBinaries(project: waiting.projectID).map(\.name)
    }
    let step: WorkerStep
    do {
      let body = try readFile(.body, waiting.blobKey)
      var budget = WorkBudget(reading: body.count)
      let sent = try Reports.read(waiting.kind, body: body, budget: &budget)
      // a platform's binary is never answered by an upload: a file of its id, uploaded by mistake, names no frame, so
      // a frame of the platform's is the same in every report; so is a declared symbol-less binary's
      let ids = debugIDs(of: sent) {
        isAppOwn(binary: $0, appBinaries: waiting.launch.appBinaries)
          && !symbolless.contains(binaryName($0))
      }
      let stored = try await store.read { tx in
        try tx.symbolFiles(project: waiting.projectID, ids: ids)
      }
      // the bytes the report's symbol files and their parsing share, which symbolicate holds
      let sharing = maxBytes
      // lookup: a symbol file's bytes, found by its id
      var files: [DebugID: [UInt8]] = [:]
      var held = 0
      // a file past `sharing` already leaves the report tooMuchWork: the files after it are not read
      for file in stored where held <= sharing {
        let bytes = [UInt8](try readFile(.symbolFile(file.debugID), file.blobKey))
        held += bytes.count
        files[file.debugID] = bytes
      }
      step = .symbolicated(
        waiting.id, try symbolicate(sent, files: files, budget: &budget, sharing: sharing))
    } catch let unresolved as Unresolved {
      step = .unresolved(waiting.id, unresolved)
    } catch let unread as FileUnread {
      if unread.file == .body, !blobs.exists(BlobKey(rawValue: waiting.blobKey)) {
        step = .unresolved(waiting.id, .bodyMissing)
      } else {
        step = .failed(
          waiting.id, FailedRead(file: unread.file, earlierAttempts: waiting.attempts, now: now),
          cause: unread.cause)
      }
    }
    let read = step
    let (written, bodyGone) = try await store.write { tx -> (WorkerStep, Bool) in
      guard try tx.read.hasReport(waiting.id) else { return (.deleted(waiting.id), false) }
      return (read, try record(read, of: waiting, symbolless: symbolless, tx: tx))
    }
    if bodyGone {
      // the body's day goes with the sweep, so a file left here costs nothing and stops no later report
      try? blobs.delete(BlobKey(rawValue: waiting.blobKey))
    }
    return written
  }

  /// Stores what was read of the report, answering whether its body goes.
  private func record(
    _ step: WorkerStep, of waiting: WaitingReport, symbolless: [String], tx: WriteTx
  ) throws -> Bool {
    switch step {
    case .symbolicated(let id, let resolved):
      try tx.setSymbolication(.done(resolved), of: id)
      return try settle(waiting, resolved, symbolless: symbolless, tx: tx)
    case .unresolved(let id, let reason):
      try tx.setSymbolication(.raw(reason), of: id)
      try tx.dropBody(of: id)
      return true
    case .failed(let id, let failed, _):
      try tx.setSymbolication(.failed(failed), of: id)
      return false
    case .deleted:
      return false
    }
  }

  private func readFile(_ file: ReportFile, _ key: String) throws(FileUnread) -> Data {
    do {
      return try blobs.read(BlobKey(rawValue: key))
    } catch {
      throw FileUnread(file: file, cause: String(describing: error))
    }
  }

  /// Answers whether the report's body goes.
  private func settle(
    _ report: WaitingReport, _ resolved: Resolved, symbolless: [String], tx: WriteTx
  ) throws -> Bool {
    guard report.launch.counts else {
      try tx.dropBody(of: report.id)
      return true
    }
    let ids = appDebugIDs(
      of: resolved, appBinaries: report.launch.appBinaries, symbolless: symbolless)
    if !ids.isEmpty {
      try tx.addDebugIDs(ids, to: report.releaseID)
    }
    if resolved.outcome.crashesItsSession {
      // the apps' wire sends no rate yet, so every install is sampled and the session the report ended weighs 1
      try tx.countCrashedSession(report, weight: Estimated(weight: 1))
    }
    let kept = try tx.read.keptInstalls(project: report.projectID, day: report.receivedAt.day)
    let keeps: Bool
    switch grouped(resolved, appBinaries: report.launch.appBinaries, symbolless: symbolless) {
    case .noError:
      keeps = false
    case .unsymbolicated(let missing):
      keeps = keepsBody(
        reportsInRelease: try tx.countUnsymbolicated(report, missing: missing),
        installKept: kept.contains(report.instance),
        keptThisHour: try tx.read.keptUnsymbolicatedBodies(
          of: report.releaseID, inHourOf: report.receivedAt) - 1)
    case .group(let key):
      let group = try tx.group(
        service: report.serviceID, fingerprint: key.fingerprint, title: key.title,
        outcome: key.outcome, release: report.releaseID)
      let counted = try tx.countError(report, in: group)
      keeps = keepsBody(
        reportsInRelease: counted.inRelease, installKept: kept.contains(report.instance),
        keptThisHour: try tx.read.keptBodies(of: group, inHourOf: report.receivedAt) - 1)
    }
    if !keeps {
      try tx.dropBody(of: report.id)
    }
    return !keeps
  }

  /// The report and its body, nil once the body is no longer kept.
  public func report(_ id: ReportID) async throws(QueryRefusal) -> (StoredReport, body: Data?)? {
    guard let report = try await query({ tx in try tx.report(id) }) else {
      return nil
    }
    guard let key = report.blobKey else { return (report, nil) }
    return (report, try body(key))
  }
}
