import Domain
import Journal
import Service
import Store
import Symbolicate
import Verify

/// Symbolicates the reports due in id order until none is, or the database fails; then the report stays due for the
/// next pass: at a batch with a report, each minute, and at a start.
func drain(_ service: Service) async {
  while !Task.isCancelled {
    let step: WorkerStep?
    do {
      step = try await service.symbolicateNext(now: now())
    } catch is CancellationError {
      return
    } catch {
      journal(WorkerStopped(error: String(describing: error)))
      return
    }
    switch step {
    case nil:
      return
    case .symbolicated(let id, let resolved)?:
      let namings = Namings(resolved)
      journal(
        Symbolicated(
          report: id.rawValue, outcome: resolved.outcome.rawValue, named: namings.named,
          unnamed: namings.unnamed, unreadable: namings.unreadable,
          noSymbolFile: namings.noSymbolFile, unreadTrace: resolved.unreadTrace?.rawValue,
          unreadableFiles: namings.unreadableFiles.isEmpty
            ? nil : namings.unreadableFiles.map { "\($0.kind.rawValue) \($0.id)" }))
    case .unresolved(let id, let reason)?:
      journal(NotRead(report: id.rawValue, reason: reason.rawValue))
    case .deleted(let id)?:
      journal(Deleted(report: id.rawValue))
    case .failed(let id, let failed, let cause)?:
      let file =
        switch failed.file {
        case .body: "body"
        case .symbolFile(let debugID): "symbol file \(debugID.id)"
        }
      journal(
        ReadFailed(
          report: id.rawValue, file: file, attempts: failed.attempts,
          nextTryAtMs: failed.nextTryAt.milliseconds, error: cause))
    }
  }
}

struct Symbolicated: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "worker: symbolicated"
  var report: Int64
  var outcome: String
  var named: Int
  var unnamed: Int
  var unreadable: Int
  var noSymbolFile: Int
  var unreadTrace: String?
  /// The symbol files that were there and did not parse, each `<kind> <debug id>`: uploads to make again.
  var unreadableFiles: [String]?

  enum CodingKeys: String, CodingKey {
    case msg, report, outcome, named, unnamed, unreadable
    case noSymbolFile = "no_symbol_file"
    case unreadTrace = "unread_trace"
    case unreadableFiles = "unreadable_files"
  }
}

struct NotRead: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "worker: not read"
  var report: Int64
  var reason: String
}

struct Deleted: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "worker: deleted meanwhile"
  var report: Int64
}

struct ReadFailed: JournalEvent {
  var level: JournalLevel { .error }
  var msg = "worker: failed"
  var report: Int64
  /// "body", or "symbol file <debug id>".
  var file: String
  var attempts: Int
  var nextTryAtMs: Int64
  var error: String

  enum CodingKeys: String, CodingKey {
    case msg, report, file, attempts, error
    case nextTryAtMs = "next_try_at_ms"
  }
}

/// The database failed: the pass ends. A stop cancels a pass too, which is no failure and writes no line.
struct WorkerStopped: JournalEvent {
  var level: JournalLevel { .error }
  var msg = "worker: stopped"
  var error: String
}

/// Looks at each deploy whose verification is due, and journals each verdict, each finding it opened and each look
/// that failed.
func verify(_ service: Service) async {
  let outcomes: [VerifyOutcome]
  do {
    outcomes = try await service.verifyDue(now: now())
  } catch is CancellationError {
    return
  } catch {
    journal(VerifyStopped(error: String(describing: error)))
    return
  }
  for outcome in outcomes {
    switch outcome {
    case .failed(let deploy, let error):
      journal(VerifyFailed(deploy: deploy.rawValue, error: error))
    case .looked(let one):
      guard case .decide(let verdict, let evidence) = one.look else {
        if !one.opened.isEmpty {
          journal(FoundAtOnce(deploy: one.deploy.rawValue, findings: one.opened.map(\.rawValue)))
        }
        continue
      }
      journal(
        VerdictLine(
          deploy: one.deploy.rawValue, verdict: verdict,
          beforeSessionsSampled: evidence.before.sessions.sampled.records,
          afterSessionsSampled: evidence.after.sessions.sampled.records,
          regressions: evidence.regressions.count,
          unsymbolicated: evidence.unsymbolicated.errors, findings: one.opened.map(\.rawValue)))
    }
  }
  if !outcomes.isEmpty {
    journal(VerifyPass(looked: outcomes.count))
  }
}

/// Opens the untracked findings and sweeps, journaling each finding and what the sweep deleted; false when the
/// database or the blob directory stopped it, or serve stops.
func daily(_ service: Service) async -> Bool {
  let outcome: DailyOutcome
  do {
    outcome = try await service.dailyPass(now: now())
  } catch is CancellationError {
    return false
  } catch {
    journal(DailyStopped(error: String(describing: error)))
    return false
  }
  for opened in outcome.opened {
    journal(
      UntrackedLine(
        project: opened.project, finding: opened.finding.rawValue, group: opened.group.rawValue))
  }
  journal(
    SweepLine(
      reports: outcome.swept.reports, operations: outcome.swept.operations,
      lines: outcome.swept.lines, batches: outcome.swept.batches,
      minutes: outcome.swept.minutes, days: outcome.days))
  return true
}

struct UntrackedLine: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "untracked"
  var project: String
  var finding: Int64
  var group: Int64
}

/// What the sweep deleted: rows, count minutes, and days' directories of bodies.
struct SweepLine: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "sweep"
  var reports: Int
  var operations: Int
  var lines: Int
  var batches: Int
  var minutes: Int
  var days: Int
}

/// The database or the blob directory failed: the pass runs again within the hour.
struct DailyStopped: JournalEvent {
  var level: JournalLevel { .error }
  var msg = "daily: stopped"
  var error: String
}

/// A look before the verdict opened the findings of the new and returned errors it saw.
struct FoundAtOnce: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "verify: found"
  var deploy: Int64
  var findings: [Int64]
}

struct VerifyFailed: JournalEvent {
  var level: JournalLevel { .error }
  var msg = "verify: failed"
  var deploy: Int64
  var error: String
}

struct VerdictLine: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "verdict"
  var deploy: Int64
  var verdict: Verdict
  /// The sessions sampled, which decide (6.4).
  var beforeSessionsSampled: Int
  var afterSessionsSampled: Int
  var regressions: Int
  /// The release's errors in the window that made no group.
  var unsymbolicated: Int
  var findings: [Int64]

  enum CodingKeys: String, CodingKey {
    case msg, deploy, verdict, regressions, unsymbolicated, findings
    case beforeSessionsSampled = "before_sessions_sampled"
    case afterSessionsSampled = "after_sessions_sampled"
  }
}

/// The database failed: the pass ends, and the next looks again.
struct VerifyStopped: JournalEvent {
  var level: JournalLevel { .error }
  var msg = "verify: stopped"
  var error: String
}

/// A pass looked at the deploys due.
struct VerifyPass: JournalEvent {
  var level: JournalLevel { .info }
  var msg = "verify: pass"
  var looked: Int
}
