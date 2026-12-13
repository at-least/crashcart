public import Budget
import SwiftProtobuf

/// What debuggerd reported of a native crash: the signal, and the stack of the thread that took it.
public struct NativeCrash: Equatable, Sendable {
  /// "SIGSEGV"
  public var signal: String
  /// "SEGV_MAPERR"
  public var code: String
  /// abort()'s or an assertion's message.
  public var abortMessage: String?
  /// The crashing thread's, innermost first.
  public var frames: [NativeCrashFrame]
}

public struct NativeCrashFrame: Equatable, Sendable {
  /// The mapping's name: a path, with "!lib.so" for a library inside an APK.
  public var file: String
  /// The ELF file's GNU build id in lower-case hex, as its symbol file is stored under.
  public var buildID: String?
  /// From the ELF file's start: rel_pc less its mapping's load bias, which a symbol file's addresses count from.
  public var offset: UInt64
  /// The unwinder's name, from the library's own symbol table.
  public var function: String?
}

public enum TombstoneError: Error, Equatable, Sendable {
  /// Not protobuf, or nested past the depth a tombstone has.
  case notATombstone(reason: String)
  /// The tombstone names no signal or no thread with its tid.
  case noCrashingThread
  case tooMuchWork(TooMuchWork)
}

/// A tombstone's deepest message is 5 deep (a cause's memory error's heap object's frame); twice that is no tombstone.
let messageDepthLimit = 10

public func readTombstone(_ bytes: [UInt8], budget: inout WorkBudget) throws(TombstoneError)
  -> NativeCrash
{
  var options = BinaryDecodingOptions()
  options.messageDepthLimit = messageDepthLimit
  let tombstone: Tombstone
  do {
    tombstone = try Tombstone(serializedBytes: bytes, options: options)
  } catch {
    throw .notATombstone(reason: String(describing: error))
  }
  guard tombstone.hasSignalInfo, let thread = tombstone.threads[tombstone.tid] else {
    throw .noCrashingThread
  }
  do throws(TooMuchWork) {
    // the first mapping of a build id gives its bias
    // lookup: a load bias, found by its build id
    var biases: [String: UInt64] = [:]
    for mapping in tombstone.memoryMappings {
      try budget.step()
      if !mapping.buildID.isEmpty, biases[mapping.buildID] == nil {
        biases[mapping.buildID] = mapping.loadBias
      }
    }
    var frames: [NativeCrashFrame] = []
    for frame in thread.currentBacktrace {
      try budget.step()
      let bias = frame.buildID.isEmpty ? 0 : biases[frame.buildID] ?? 0
      frames.append(
        NativeCrashFrame(
          file: frame.fileName, buildID: frame.buildID.isEmpty ? nil : frame.buildID,
          offset: frame.relPc - min(frame.relPc, bias),
          function: frame.functionName.isEmpty ? nil : frame.functionName))
    }
    return NativeCrash(
      signal: tombstone.signalInfo.name, code: tombstone.signalInfo.codeName,
      abortMessage: tombstone.abortMessage.isEmpty ? nil : tombstone.abortMessage, frames: frames)
  } catch {
    throw .tooMuchWork(error)
  }
}

/// `bytes` without what crashcart does not keep of a tombstone (server/SPEC.md 5.1): the process's logcat tail
/// (`log_buffers`), its open files (`open_fds`), its command line, and the memory beside each thread's registers
/// (`memory_dump`). The signal, the causes, the threads' stacks and registers, the mappings and the abort message stay.
/// Nil when `bytes` is no tombstone.
public func keptTombstone(_ bytes: [UInt8]) -> [UInt8]? {
  var options = BinaryDecodingOptions()
  options.messageDepthLimit = messageDepthLimit
  // nil is the one failure: not a tombstone
  guard var tombstone = try? Tombstone(serializedBytes: bytes, options: options) else {
    return nil
  }
  tombstone.logBuffers = []
  tombstone.openFds = []
  tombstone.commandLine = []
  tombstone.threads = tombstone.threads.mapValues { thread in
    var kept = thread
    kept.memoryDump = []
    return kept
  }
  // a proto map is a Dictionary, whose order is seeded per process (hazard 1): the threads are written by tid
  var encoding = BinaryEncodingOptions()
  encoding.useDeterministicOrdering = true
  do {
    return try tombstone.serializedBytes(options: encoding)
  } catch {
    preconditionFailure(
      "a decoded tombstone always encodes, proto3 having no required field: \(error)")
  }
}
