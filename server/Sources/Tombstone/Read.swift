public import Budget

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
  /// Not protobuf, or holding a group, which no tombstone has.
  case notATombstone(reason: String)
  /// The tombstone names no signal or no thread with its tid.
  case noCrashingThread
  case tooMuchWork(TooMuchWork)
}

// The field numbers are tombstone.proto's (platform/system/core, debuggerd/proto/tombstone.proto, at the tag
// android-14.0.0_r1), read where they are used. As protobuf's own readers do, the reader reads a message's fields in
// any order; of a scalar field written twice the last wins, and a message field written twice is the two merged, read
// one after the other; a field it does not read, or that the wire holds as another type than tombstone.proto gives it,
// is stepped over unread.

/// The crash a tombstone holds: its signal, abort message, and the crashing thread's frames, each with its offset from
/// its ELF file's start, which the mappings' load biases give.
public func readTombstone(_ bytes: [UInt8], budget: inout WorkBudget) throws(TombstoneError)
  -> NativeCrash
{
  var tid: UInt64 = 0
  var signal: (name: String, code: String)?
  var abortMessage = ""
  // lookup: a thread's fields, found by its tid
  var threads: [UInt64: [Range<Int>]] = [:]
  var mappings: [Range<Int>] = []
  var fields = WireReader(bytes)
  while let field = try fields.next() {
    try budget.draw()
    switch field.number {
    case 6: if let value = field.varint { tid = UInt64(UInt32(truncatingIfNeeded: value)) }
    case 10:
      guard let range = field.delimited else { continue }
      var read = signal ?? ("", "")
      var signalFields = WireReader(bytes, in: range)
      while let inner = try signalFields.next() {
        try budget.draw()
        switch inner.number {
        case 2: read.name = try inner.string(of: "Signal", in: bytes) ?? read.name
        case 4: read.code = try inner.string(of: "Signal", in: bytes) ?? read.code
        default: break
        }
      }
      signal = read
    case 14: abortMessage = try field.string(of: "Tombstone", in: bytes) ?? abortMessage
    case 16:
      guard let (tid, thread) = try threadEntry(bytes, field, budget: &budget) else { continue }
      threads[tid] = thread
    case 17: if let mapping = field.delimited { mappings.append(mapping) }
    default: break
    }
  }
  guard let signal, let thread = threads[tid] else { throw .noCrashingThread }
  // the first mapping of a build id gives its bias
  // lookup: a load bias, found by its build id
  var biases: [String: UInt64] = [:]
  for mapping in mappings {
    try budget.draw()
    var buildID = ""
    var loadBias: UInt64 = 0
    var mappingFields = WireReader(bytes, in: mapping)
    while let inner = try mappingFields.next() {
      try budget.draw()
      switch inner.number {
      case 8: buildID = try inner.string(of: "MemoryMapping", in: bytes) ?? buildID
      case 9: loadBias = inner.varint ?? loadBias
      default: break
      }
    }
    if !buildID.isEmpty, biases[buildID] == nil { biases[buildID] = loadBias }
  }
  var frames: [NativeCrashFrame] = []
  var threadFields = WireReader(bytes, in: thread)
  while let field = try threadFields.next() {
    try budget.draw()
    guard field.number == 4, let range = field.delimited else { continue }
    var relPC: UInt64 = 0
    var function = ""
    var file = ""
    var buildID = ""
    var frameFields = WireReader(bytes, in: range)
    while let inner = try frameFields.next() {
      try budget.draw()
      switch inner.number {
      case 1: relPC = inner.varint ?? relPC
      case 4: function = try inner.string(of: "BacktraceFrame", in: bytes) ?? function
      case 6: file = try inner.string(of: "BacktraceFrame", in: bytes) ?? file
      case 8: buildID = try inner.string(of: "BacktraceFrame", in: bytes) ?? buildID
      default: break
      }
    }
    let bias = buildID.isEmpty ? 0 : biases[buildID] ?? 0
    frames.append(
      NativeCrashFrame(
        file: file, buildID: buildID.isEmpty ? nil : buildID, offset: relPC - min(relPC, bias),
        function: function.isEmpty ? nil : function))
  }
  return NativeCrash(
    signal: signal.name, code: signal.code, abortMessage: abortMessage.isEmpty ? nil : abortMessage,
    frames: frames)
}

/// A `threads` entry (`map<uint32, Thread>`, which the wire holds as a message of a key, 1, and a value, 2): its tid and
/// its thread's bytes, each value the entry holds, which protobuf merges; nil where the wire holds the entry as no
/// message.
private func threadEntry(_ bytes: [UInt8], _ field: WireField, budget: inout WorkBudget)
  throws(TombstoneError)
  -> (UInt64, [Range<Int>])?
{
  guard let range = field.delimited else { return nil }
  var tid: UInt64 = 0
  var thread: [Range<Int>] = []
  var entry = WireReader(bytes, in: range)
  while let inner = try entry.next() {
    try budget.draw()
    switch inner.number {
    case 1: if let value = inner.varint { tid = UInt64(UInt32(truncatingIfNeeded: value)) }
    case 2: if let value = inner.delimited { thread.append(value) }
    default: break
    }
  }
  return (tid, thread)
}

/// The fields of tombstone.proto (at android-14.0.0_r1) that a kept tombstone holds, of each message `keptTombstone`
/// walks: everything but the process's command line (`command_line`, 9), its logcat tail (`log_buffers`, 18), its open
/// files (`open_fds`, 19), and the memory beside a thread's registers (`memory_dump`, a thread's 5) or beside the fault
/// (`fault_adjacent_metadata`, the signal's 10). A field a later Android adds is left out until it is read and named
/// here, since it may be another of these.
enum KeptFields {
  // lookup: whether a field is kept
  static let tombstone: Set<UInt64> = [1, 2, 3, 4, 5, 6, 7, 8, 10, 14, 15, 16, 17, 20]
  // lookup: whether a field is kept
  static let signal: Set<UInt64> = [1, 2, 3, 4, 5, 6, 7, 8, 9]
  // lookup: whether a field is kept
  static let thread: Set<UInt64> = [1, 2, 3, 4, 6, 7, 8, 9]
}

/// `bytes` with only the fields `KeptFields` names, what vigil keeps of a tombstone (server/SPEC.md 5.1): the signal,
/// the causes, the threads' stacks and registers, the mappings and the abort message, each field copied as it came. The
/// threads are written by tid where the first came, a tid written twice once, its last, its values merged into one:
/// the same tombstone is the same bytes however its writer ordered its map. A signal, threads entry or thread that is no
/// message is left out whole. Nil when `bytes` is no tombstone, which `readTombstone` refuses too; a tombstone it reads
/// is kept. A budget of the trace's size is spent by no tombstone, each field being a step and a field at least 2 bytes.
public func keptTombstone(_ bytes: [UInt8], budget: inout WorkBudget) -> [UInt8]? {
  do throws(TombstoneError) {
    var kept: [UInt8] = []
    // lookup: a thread's kept entry, found by its tid
    var threads: [UInt64: [UInt8]] = [:]
    var threadsAt: Int?
    var fields = WireReader(bytes)
    while let field = try fields.next() {
      try budget.draw()
      guard KeptFields.tombstone.contains(field.number) else { continue }
      switch field.number {
      case 10:
        guard let signal = field.delimited,
          let signalKept = try keptFields(bytes, of: [signal], KeptFields.signal, budget: &budget)
        else { continue }
        kept += wireDelimited(10, signalKept)
      case 16:
        threadsAt = threadsAt ?? kept.count
        guard
          let (tid, thread) = try readable(
            { (budget) throws(TombstoneError) in try threadEntry(bytes, field, budget: &budget) },
            budget: &budget) ?? nil,
          let threadKept = try keptFields(bytes, of: thread, KeptFields.thread, budget: &budget)
        else { continue }
        threads[tid] = wireDelimited(
          16, wireVarint(1 << 3) + wireVarint(tid) + wireDelimited(2, threadKept))
      default: kept += bytes[field.whole]
      }
    }
    // bounded: one turn a thread, each drawn when its entry was read
    let ordered = threads.keys.sorted().flatMap { threads[$0] ?? [] }
    if let threadsAt { kept.insert(contentsOf: ordered, at: threadsAt) }
    return kept
  } catch {
    // nil is the one failure: not a tombstone
    return nil
  }
}

/// The fields of a message (written once or more, merged) that `keeping` names, copied as they came; nil where the
/// message's bytes are no message.
// lookup: `keeping` is asked whether it holds a field, never walked
private func keptFields(
  _ bytes: [UInt8], of message: [Range<Int>], _ keeping: Set<UInt64>, budget: inout WorkBudget
) throws(TombstoneError) -> [UInt8]? {
  try readable(
    { (budget) throws(TombstoneError) in
      var kept: [UInt8] = []
      var fields = WireReader(bytes, in: message)
      while let field = try fields.next() {
        try budget.draw()
        if keeping.contains(field.number) { kept += bytes[field.whole] }
      }
      return kept
    }, budget: &budget)
}

/// What `read` gives, or nil where it finds no protobuf; running out of budget is thrown on.
private func readable<T>(
  _ read: (inout WorkBudget) throws(TombstoneError) -> T, budget: inout WorkBudget
) throws(TombstoneError) -> T? {
  do throws(TombstoneError) {
    return try read(&budget)
  } catch .notATombstone {
    return nil
  }
}
