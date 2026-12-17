public import Budget
public import Domain
public import Foundation
import Tombstone

/// An `ApplicationExitInfo` record as the server keeps it: ingest writes this JSON as the report's body, from the
/// batch's `AndroidExit` with its trace decoded and, for a tombstone, `kept`.
public struct AndroidExit: Equatable, Sendable, Codable {
  /// The release the SDK planted in the process state summary; nil when the record holds none.
  public var releaseVersion: String?
  public var releaseBuild: String?
  public var reason: Int32
  public var status: Int32
  public var importance: Int32
  public var pssKB: Int64
  public var rssKB: Int64
  public var atMilliseconds: Int64
  public var description: String?
  public var processName: String
  public var pid: Int32
  /// The trace stream as Android wrote it: an ANR's text dump or a native crash's tombstone protobuf.
  public var trace: Data?
  /// Why ingest did not keep a native crash's trace: one that is no tombstone is not stored, as it may hold what a
  /// kept tombstone leaves out (the process's logs, open files, command line or memory). Nil where the trace is kept,
  /// and in every record a batch sends, which `kept` alone sets.
  public var traceLeftOut: UnreadTrace?
  public var javaStackTrace: String?

  public init(
    releaseVersion: String?, releaseBuild: String?, reason: Int32, status: Int32, importance: Int32,
    pssKB: Int64, rssKB: Int64, atMilliseconds: Int64, description: String?, processName: String,
    pid: Int32, trace: Data?, javaStackTrace: String?
  ) {
    self.releaseVersion = releaseVersion
    self.releaseBuild = releaseBuild
    self.reason = reason
    self.status = status
    self.importance = importance
    self.pssKB = pssKB
    self.rssKB = rssKB
    self.atMilliseconds = atMilliseconds
    self.description = description
    self.processName = processName
    self.pid = pid
    self.trace = trace
    self.javaStackTrace = javaStackTrace
  }

  private enum CodingKeys: String, CodingKey {
    case releaseVersion = "release_version"
    case releaseBuild = "release_build"
    case reason, status, importance
    case pssKB = "pss_kb"
    case rssKB = "rss_kb"
    case atMilliseconds = "at_ms"
    case description
    case processName = "process_name"
    case pid
    case trace = "trace_base64"
    case traceLeftOut = "trace_left_out"
    case javaStackTrace = "java_stack_trace"
  }
}

/// android.app.ApplicationExitInfo's REASON_ constants that tell a death.
enum ExitReason {
  static let signaled: Int32 = 2
  static let lowMemory: Int32 = 3
  static let crash: Int32 = 4
  static let crashNative: Int32 = 5
  static let anr: Int32 = 6
  static let excessiveResourceUsage: Int32 = 9
  static let memoryLimiter: Int32 = 17
}

/// RunningAppProcessInfo.IMPORTANCE_VISIBLE: at it or below, the user could see the process.
let importanceVisible: Int32 = 200
let sigkill: Int32 = 9

/// `exit` as the server keeps it, which ingest writes as the body: a native crash's tombstone with only what
/// `keptTombstone` keeps (not the process's logcat tail, open files, command line or memory), and a native crash's
/// trace that is no tombstone (bytes whose fields are no protobuf, which `read` refuses too) not at all, but the reason,
/// in `traceLeftOut`. Any other trace (an ANR's text dump) is kept as it came.
public func kept(_ exit: AndroidExit, budget: inout WorkBudget) -> AndroidExit {
  guard exit.reason == ExitReason.crashNative, let trace = exit.trace else { return exit }
  var kept = exit
  if let tombstone = keptTombstone(Array(trace), budget: &budget) {
    kept.trace = Data(tombstone)
  } else {
    kept.trace = nil
    kept.traceLeftOut = .notATombstone
  }
  return kept
}

/// A kept Java stack is a crash and a thread dump a hang whatever the reason, since Android kills a crashed process
/// for something else while its dialog shows, and an ANR the user stopped is REASON_USER_REQUESTED.
func read(_ exit: AndroidExit, budget: inout WorkBudget) throws(Unresolved) -> SentReport {
  do throws(TooMuchWork) {
    if let stack = exit.javaStackTrace,
      case let chain = try readStackTrace(stack, budget: &budget), !chain.isEmpty
    {
      return SentReport(outcome: .crash, unreadTrace: nil, exceptions: chain)
    }
  } catch {
    throw .tooMuchWork
  }
  if exit.reason == ExitReason.crashNative {
    let lost = [SentException(type: "REASON_CRASH_NATIVE", message: nil, frames: [])]
    guard let trace = exit.trace else {
      return SentReport(
        outcome: .crash, unreadTrace: exit.traceLeftOut ?? .noTombstone, exceptions: lost)
    }
    do throws(TombstoneError) {
      let crash = try readTombstone(Array(trace), budget: &budget)
      return SentReport(outcome: .crash, unreadTrace: nil, exceptions: [exception(crash)])
    } catch {
      switch error {
      case .notATombstone:
        return SentReport(outcome: .crash, unreadTrace: .notATombstone, exceptions: lost)
      case .noCrashingThread:
        return SentReport(outcome: .crash, unreadTrace: .noCrashingThread, exceptions: lost)
      case .tooMuchWork:
        throw .tooMuchWork
      }
    }
  }
  do throws(TooMuchWork) {
    if let trace = exit.trace,
      let anr = try readANR(String(decoding: trace, as: UTF8.self), budget: &budget)
    {
      return SentReport(outcome: .hang, unreadTrace: nil, exceptions: [anr])
    }
  } catch {
    throw .tooMuchWork
  }
  let visible = exit.importance <= importanceVisible
  switch exit.reason {
  case ExitReason.crash:
    return SentReport(
      outcome: .crash, unreadTrace: nil,
      exceptions: [SentException(type: "REASON_CRASH", message: nil, frames: [])])
  case ExitReason.anr:
    return SentReport(
      outcome: .hang, unreadTrace: nil,
      exceptions: [SentException(type: "REASON_ANR", message: nil, frames: [])])
  case ExitReason.lowMemory, ExitReason.excessiveResourceUsage, ExitReason.memoryLimiter:
    return SentReport(outcome: visible ? .visibleKill : .other, unreadTrace: nil, exceptions: [])
  // a device that cannot report REASON_LOW_MEMORY reports such a kill as SIGKILL
  case ExitReason.signaled where exit.status == sigkill && visible:
    return SentReport(outcome: .visibleKill, unreadTrace: nil, exceptions: [])
  default:
    return SentReport(outcome: .other, unreadTrace: nil, exceptions: [])
  }
}

func exception(_ crash: NativeCrash) -> SentException {
  SentException(
    type: crash.signal,
    message: crash.abortMessage.map { "\(crash.code): \($0)" } ?? crash.code,
    frames: crash.frames.map { frame in
      .native(
        SentNativeFrame(
          binary: frame.file, debugID: frame.buildID.map { DebugID(kind: .elf, id: $0) },
          offset: frame.offset, isReturnAddress: false, function: frame.function))
    })
}
