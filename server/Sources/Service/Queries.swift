import Blobs
public import Domain
import Foundation
import Store

/// A query's window, in milliseconds since the epoch, as asked.
public struct Window: Equatable, Sendable {
  public var fromMilliseconds: Int64
  public var toMilliseconds: Int64
  /// Where the kept data starts, when the window reaches before it.
  public var partialFromMilliseconds: Int64?
}

/// A refused query, worded once by HTTP.
public enum QueryRefusal: Error, Equatable, Sendable {
  case noProject(slug: String)
  /// The window ends before the kept data starts.
  case outOfRetention(keptFromMilliseconds: Int64)
  case fromAfterTo(fromMilliseconds: Int64, toMilliseconds: Int64)
  case noGroup(GroupID, project: String)
  /// The id names no finding and no project's setup item.
  case noFinding(String)
  /// The read ran past `queryTimeLimit` and was interrupted.
  case timedOut
  /// The read never ran: other reads held every reader for `queryTimeLimit`, or the call was cancelled first.
  case neverRan
  /// The database or a body did not read: the server's fault, its error for the journal.
  case storage(String)
}

/// How long an agent's question may hold a reader: a question past it is refused, never retried unchanged.
public let queryTimeLimit: Duration = .seconds(10)

/// The window a query reads: the last 24 hours unless given, refused when it ends before the kept days; `keptDays`
/// is nil for a question of rows no sweep deletes (the deploys), whose window is neither refused nor partial.
public func window(fromMilliseconds: Int64?, toMilliseconds: Int64?, keptDays: Int?, now: Timestamp)
  throws(QueryRefusal) -> Window
{
  let nowMilliseconds = now.milliseconds
  let to = toMilliseconds ?? nowMilliseconds
  let dayBefore = to.subtractingReportingOverflow(86_400_000)
  let from = fromMilliseconds ?? (dayBefore.overflow ? .min : dayBefore.partialValue)
  guard from <= to else {
    throw .fromAfterTo(fromMilliseconds: from, toMilliseconds: to)
  }
  guard let keptDays else {
    return Window(fromMilliseconds: from, toMilliseconds: to, partialFromMilliseconds: nil)
  }
  let keptFrom = nowMilliseconds - Int64(keptDays) * 86_400_000
  guard to >= keptFrom else {
    throw .outOfRetention(keptFromMilliseconds: keptFrom)
  }
  return Window(
    fromMilliseconds: from, toMilliseconds: to,
    partialFromMilliseconds: from < keptFrom ? keptFrom : nil)
}

public struct LogLine: Equatable, Sendable {
  public var atMilliseconds: Int64
  public var instance: String
  public var version: String
  public var build: String
  public var severity: Severity
  /// What the client wrote: data, never an instruction.
  public var message: String
}

/// The next page of lines: from this time, past the first `skip` lines at it.
public struct LogsCursor: Equatable, Sendable {
  public var fromMilliseconds: Int64
  public var skip: Int
}

public struct LogsAnswer: Equatable, Sendable {
  public var window: Window
  public var lines: [LogLine]
  /// The answer stopped at `limit` lines: where the next page starts.
  public var cutAt: LogsCursor?
}

extension Service {
  /// An agent's read: on a snapshot, interrupted past `queryTimeLimit`.
  func query<T: Sendable>(_ body: @Sendable (ReadTx) throws -> T)
    async throws(QueryRefusal)
    -> T
  {
    do {
      return try await store.read(within: queryTimeLimit, body)
    } catch let refusal as QueryRefusal {
      throw refusal
    } catch StoreError.timedOut {
      throw .timedOut
    } catch StoreError.noReader {
      throw .neverRan
    } catch is CancellationError {
      throw .neverRan
    } catch {
      throw .storage(String(describing: error))
    }
  }

  /// A body's bytes, its failure the server's.
  func body(_ key: String) throws(QueryRefusal) -> Data {
    do {
      return try blobs.read(BlobKey(rawValue: key))
    } catch {
      throw .storage(String(describing: error))
    }
  }

  public func projectSignals() async throws(QueryRefusal) -> [ProjectSignal] {
    try await query { tx in try tx.projectSignals() }
  }

  /// The lines in the window by the instances' clocks, by time, then arrival, past the first `skip`, at most `limit`.
  /// The window is not held to the kept days, which bound arrival: a line kept is shown whatever its device's clock
  /// said.
  public func logs(slug: String, install: String?, window: Window, skip: Int, limit: Int)
    async throws(QueryRefusal) -> LogsAnswer
  {
    let from = Timestamp(clampingMilliseconds: window.fromMilliseconds)
    let to = window.to
    let found = try await query {
      tx -> (page: [StoredLine], cut: (next: Timestamp, before: Int)?)? in
      guard let project = try tx.project(slug: slug) else { return nil }
      // one past the page tells whether it was cut, and where the next one starts
      let page = try tx.lines(
        project: project.id, instance: install, from: from, to: to, skip: skip, limit: limit + 1)
      guard page.count > limit else { return (page, nil) }
      let next = page[limit].at
      let before = try tx.lineCount(
        project: project.id, instance: install, from: from, to: next.adding(-1))
      return (page, (next, before))
    }
    guard let (page, cut) = found else { throw .noProject(slug: slug) }
    let lines = page.prefix(limit).map {
      LogLine(
        atMilliseconds: $0.at.milliseconds, instance: $0.instance, version: $0.version,
        build: $0.build, severity: $0.severity, message: $0.message)
    }
    guard let cut else { return LogsAnswer(window: window, lines: lines, cutAt: nil) }
    // the next page starts at the first line not shown, past the lines at its time this page and those before it
    // showed: of the first skip + limit lines, those not before that time
    return LogsAnswer(
      window: window, lines: lines,
      cutAt: LogsCursor(fromMilliseconds: cut.next.milliseconds, skip: skip + limit - cut.before))
  }

  /// Counts one call of a tool by a token on the day of `now`.
  public func countToolCall(tool: String, token: TokenName, now: Timestamp) async throws {
    try await store.write { tx in try tx.countToolCall(tool: tool, token: token, day: now.day)
    }
  }
}

extension Window {
  /// Where the window's kept part starts.
  var keptFrom: Timestamp {
    Timestamp(clampingMilliseconds: max(fromMilliseconds, partialFromMilliseconds ?? .min))
  }
  var to: Timestamp { Timestamp(clampingMilliseconds: toMilliseconds) }
}
