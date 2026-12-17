import Budget
import Domain
import Foundation

/// The fields of an MXDiagnosticPayload's jsonRepresentation this server reads, named as an iPhone wrote them
/// (server/testdata/ios/crash-diagnostic.json).
private struct Payload: Decodable {
  struct CrashDiagnostic: Decodable {
    struct MetaData: Decodable {
      var exceptionType: Int?
      var signal: Int?
      var terminationReason: String?
    }
    struct Tree: Decodable {
      struct Stack: Decodable {
        var threadAttributed: Bool?
        var callStackRootFrames: [Node]?
      }
      var callStacks: [Stack]?
    }
    var diagnosticMetaData: MetaData?
    var callStackTree: Tree?
  }
  /// Recursive, and bounded: JSONDecoder refuses JSON nested past 512 levels, two of them a frame (253 frames).
  struct Node: Decodable {
    var binaryUUID: String?
    var binaryName: String
    var offsetIntoBinaryTextSegment: UInt64
    var subFrames: [Node]?
  }
  var crashDiagnostics: [CrashDiagnostic]?
}

/// No budget is drawn: JSONDecoder bounds the payload's nesting, and the one loop walks a path of it.
func readDiagnostic(_ body: Data) throws(Unresolved) -> SentReport {
  let payload: Payload
  do {
    payload = try JSONDecoder().decode(Payload.self, from: body)
  } catch {
    throw .notAMetricKitPayload
  }
  guard let crash = payload.crashDiagnostics?.first else {
    return SentReport(outcome: .other, unreadTrace: nil, exceptions: [])
  }
  let meta = crash.diagnosticMetaData
  let signal = meta?.signal.map { signals[$0] ?? String($0) }
  let message = [signal, meta?.terminationReason].compactMap { $0 }.joined(separator: ": ")
  // a crash's stack is one path: the root is the innermost frame, its one subFrame its caller
  var frames: [SentFrame] = []
  var node = crash.callStackTree?.callStacks?.first { $0.threadAttributed == true }?
    .callStackRootFrames?.first
  // bounded: JSONDecoder refuses JSON nested past 512 levels, two of them a frame
  while let frame = node {
    frames.append(
      .native(
        SentNativeFrame(
          binary: frame.binaryName,
          debugID: frame.binaryUUID.map { DebugID(kind: .machO, id: $0.lowercased()) },
          offset: frame.offsetIntoBinaryTextSegment, isReturnAddress: !frames.isEmpty,
          function: nil)))
    node = frame.subFrames?.first
  }
  return SentReport(
    outcome: .crash, unreadTrace: nil,
    exceptions: [
      SentException(
        type: meta?.exceptionType.map { machExceptions[$0] ?? String($0) } ?? "crash",
        message: message.isEmpty ? nil : message, frames: frames)
    ])
}

// lookup: <mach/exception_types.h>'s names, read by number
private let machExceptions: [Int: String] = [
  1: "EXC_BAD_ACCESS", 2: "EXC_BAD_INSTRUCTION", 3: "EXC_ARITHMETIC", 4: "EXC_EMULATION",
  5: "EXC_SOFTWARE", 6: "EXC_BREAKPOINT", 7: "EXC_SYSCALL", 8: "EXC_MACH_SYSCALL",
  9: "EXC_RPC_ALERT",
  10: "EXC_CRASH", 11: "EXC_RESOURCE", 12: "EXC_GUARD", 13: "EXC_CORPSE_NOTIFY",
]

// lookup: Darwin's <sys/signal.h> names, read by number
private let signals: [Int: String] = [
  1: "SIGHUP", 2: "SIGINT", 3: "SIGQUIT", 4: "SIGILL", 5: "SIGTRAP", 6: "SIGABRT", 7: "SIGEMT",
  8: "SIGFPE", 9: "SIGKILL", 10: "SIGBUS", 11: "SIGSEGV", 12: "SIGSYS", 13: "SIGPIPE",
  14: "SIGALRM",
  15: "SIGTERM",
]
