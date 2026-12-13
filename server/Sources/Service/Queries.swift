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
  let nowMilliseconds = now.rawValue / 1_000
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
  public var installID: String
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

  /// The lines in the window, oldest first, past the first `skip`, at most `limit`. A lines file is read only while
  /// it can hold one of them: the files are in the order of their first line.
  public func logs(slug: String, install: String?, window: Window, skip: Int, limit: Int)
    async throws(QueryRefusal) -> LogsAnswer
  {
    let found = try await query { tx -> (Project, [StoredLines])? in
      guard let project = try tx.project(slug: slug) else { return nil }
      return (
        project,
        try tx.lines(project: project.id, install: install, from: window.keptFrom, to: window.to)
      )
    }
    guard let (_, rows) = found else { throw .noProject(slug: slug) }
    let wanted = skip > Int.max - limit ? Int.max : skip + limit
    var lines: [LogLine] = []
    for row in rows {
      if lines.count > wanted,
        row.from > Timestamp(clampingMilliseconds: ordered(lines)[wanted].atMilliseconds)
      {
        break
      }
      let stored: [Line]
      do {
        stored = try JSONDecoder().decode([Line].self, from: try body(row.blobKey))
      } catch {
        throw .storage(String(describing: error))
      }
      for line in stored
      where (window.fromMilliseconds...window.toMilliseconds).contains(line.atMilliseconds) {
        lines.append(
          LogLine(
            atMilliseconds: line.atMilliseconds, installID: row.installID, version: row.version,
            build: row.build, severity: line.severity, message: line.message))
      }
    }
    let page = ordered(lines).dropFirst(skip)
    guard page.count > limit else {
      return LogsAnswer(window: window, lines: Array(page), cutAt: nil)
    }
    let shown = Array(page.prefix(limit))
    let next = page[page.startIndex + limit].atMilliseconds
    // the next page starts at `next`, past the lines at that time this one and those before it showed
    let shownAtNext = ordered(lines).prefix(wanted).filter { $0.atMilliseconds == next }.count
    return LogsAnswer(
      window: window, lines: shown, cutAt: LogsCursor(fromMilliseconds: next, skip: shownAtNext))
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

/// By time, then install, then the order they were read in.
private func ordered(_ lines: [LogLine]) -> [LogLine] {
  lines.enumerated().sorted {
    ($0.element.atMilliseconds, $0.element.installID, $0.offset)
      < ($1.element.atMilliseconds, $1.element.installID, $1.offset)
  }.map(\.element)
}
