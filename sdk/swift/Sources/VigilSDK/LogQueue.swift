import Foundation
import VigilWire

/// The SDK's items on disk until vigil has them, so a crash or an OS kill loses none.
///
/// The running launch's lines are appended to `current.items`, one `API.LogLine` JSON line each, and `seal` takes them
/// out: a sampled launch's into a `.batch` file, an `API.SendRecords.Input` as JSON, which never changes again; its
/// `batchID` is fixed then, so every retry is the same batch to vigil. Every launch's lines also go, as they leave
/// `current.items`, to `ring.lines`, the last `contextLines` the device kept, this launch's and the ones' before: a
/// launch outside the sample sends them with each of its problems alone, as the problem's context, which counts
/// nothing.
///
/// A sampled launch's operations, once ended, are appended to `current.operations` and sealed with its lines. The
/// operations running are kept in `operations.running`, written again at each end: one a killed process left there is
/// recorded by the next launch as `failed("not ended")`.
///
/// The launch is kept in `current.launch`, so the lines a killed process left are sealed by the next launch under the
/// launch that wrote them.
///
/// Not Sendable: Recorder holds it in its Mutex.
final class LogQueue {
  static let maxLinesPerBatch = 500
  /// The lines a problem outside the sample is sent with: a guess, measured on no app.
  static let contextLines = 50
  /// The reason of an operation a killed launch never ended.
  static let notEnded = "not ended"

  /// A batch that breaks a rule of vigil's on a launch's sampling, which vigil would refuse with 400 and delete with
  /// whatever else it holds: never written.
  struct Unsendable: Error, CustomStringConvertible {
    let description: String
  }

  private let dir: URL
  private let cap: Int
  /// Lines are sealed before their batch passes half the cap, leaving the launch and the envelope room to spare.
  private var maxPendingBytes: Int { cap / 2 }
  private let current: URL
  private let currentLaunch: URL
  private let currentOperations: URL
  private let ring: URL
  private let running: URL
  /// The generated client's own encoder (keys sorted, `/` bare), so a batch is held to the cap as the bytes
  /// `sendRecords` sends, which encodes it again.
  private let encoder = OneRPCWire.encoder
  private var out: FileHandle?
  private var launch: API.Launch?
  /// The lines and operations `seal` would take.
  private(set) var pendingRecords = 0
  private var pendingBytes = 0
  private var sealedCount = 0

  /// `cap` is the most bytes the sealed batches take together, and the most one batch may take.
  init(dir: URL, cap: Int = batchLimitBytes) {
    self.dir = dir
    self.cap = cap
    current = dir.appendingPathComponent("current.items")
    currentLaunch = dir.appendingPathComponent("current.launch")
    currentOperations = dir.appendingPathComponent("current.operations")
    ring = dir.appendingPathComponent("ring.lines")
    running = dir.appendingPathComponent("operations.running")
  }

  /// Opens the queue for `launch`, which every batch of this launch names, and answers how many lines a previous
  /// launch left that could not be read (a partial last line, the process died writing it, or every line when the
  /// launch they were written under cannot be read) and how many it left past the cap, never written. A killed launch's held problems are released as they were
  /// written, its lines sealed under it, and the operations it never ended recorded.
  func open(launch: API.Launch) throws -> (unreadable: Int, tooLarge: Int) {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for held in try heldFiles() {
      try release(held, count: 1)
    }
    var unreadable = 0
    var tooLarge = 0
    var before: API.Launch?
    if FileManager.default.fileExists(atPath: currentLaunch.path) {
      let left = try readLines(current)
      let leftOperations = try readOperations()
      let written = try Data(contentsOf: currentLaunch)
      if let written = try? JSONDecoder().decode(API.Launch.self, from: written) {
        before = written
        unreadable = left.unreadable + leftOperations.unreadable
        tooLarge = try seal(
          lines: left.lines, operations: leftOperations.operations, under: written)
      } else {
        unreadable =
          left.lines.count + left.unreadable + leftOperations.operations.count
          + leftOperations.unreadable
      }
    }
    // emptied at once, as a seal does: a kill after this point finds no line or operation of the launch before to seal
    // again, and vigil keeps no line once
    try removeIfPresent(currentOperations)
    try openCurrent()
    self.launch = launch
    // before this launch is kept as current: a kill between the batch and the running file's deletion records them
    // again under the same launch before, and vigil keeps the first of one span it is sent
    try recordNotEnded(under: Self.underTheLaunchBefore(before, running: launch))
    try encoder.encode(launch).write(to: currentLaunch, options: .atomic)
    return (unreadable, tooLarge)
  }

  /// Appends `line` to `current.items`, sealing the records before it first when they would pass a batch's share; the
  /// encoder escapes a newline, so a newline ends each line. Answers the records that sealing found too large to keep.
  func append(_ line: API.LogLine) throws -> Int {
    let bytes = try encoder.encode(line) + Data("\n".utf8)
    var tooLarge = try sealBeforePassing(bytes.count)
    // the seal opened the file anew
    guard let out else { preconditionFailure("LogQueue.append before open") }
    try out.write(contentsOf: bytes)
    tooLarge += try counted(bytes.count)
    return tooLarge
  }

  /// Appends a sampled launch's ended operation to `current.operations`, sealed with its lines, as `append` does a
  /// line.
  func append(_ operation: API.Operation) throws -> Int {
    let bytes = try encoder.encode(operation) + Data("\n".utf8)
    var tooLarge = try sealBeforePassing(bytes.count)
    try appendBytes(bytes, to: currentOperations)
    tooLarge += try counted(bytes.count)
    return tooLarge
  }

  private func sealBeforePassing(_ bytes: Int) throws -> Int {
    pendingRecords > 0 && pendingBytes + bytes > maxPendingBytes ? try seal() : 0
  }

  private func counted(_ bytes: Int) throws -> Int {
    pendingRecords += 1
    pendingBytes += bytes
    return pendingRecords >= Self.maxLinesPerBatch ? try seal() : 0
  }

  /// Seals the pending records, and answers how many it dropped as a batch past the cap.
  func seal() throws -> Int {
    guard let launch else { preconditionFailure("LogQueue.seal before open") }
    try out?.close()
    out = nil
    let tooLarge = try seal(
      lines: try readLines(current).lines, operations: try readOperations().operations,
      under: launch)
    try removeIfPresent(currentOperations)
    try openCurrent()
    return tooLarge
  }

  /// Takes `lines` and `operations` of `under`: every launch's lines into the ring, a sampled launch's into a batch
  /// with its operations. Answers the records of a batch past the cap, never written.
  private func seal(lines: [API.LogLine], operations: [API.Operation], under: API.Launch) throws
    -> Int
  {
    // the ring first: a failure or a kill past it repeats the lines in the ring alone, which count nothing, where one
    // after the batch would seal them again under another batchID
    try roll(lines)
    guard under.sampled, !lines.isEmpty || !operations.isEmpty else { return 0 }
    let written = try write(logs: lines, operations: operations, under: under)
    return written == nil ? lines.count + operations.count : 0
  }

  /// Keeps the last `contextLines` of the ring and `lines`, written whole.
  private func roll(_ lines: [API.LogLine]) throws {
    guard !lines.isEmpty else { return }
    let kept = (try readLines(ring).lines + lines).suffix(Self.contextLines)
    var body = Data()
    for line in kept {
      body += try encoder.encode(line) + Data("\n".utf8)
    }
    try body.write(to: ring, options: .atomic)
  }

  /// The lines a problem of this launch is sent with, outside the sample: the last `contextLines` the device kept, the
  /// ring's and then this launch's not yet in it. A sampled launch sends every line of itself, and a problem with none.
  private func context() throws -> [API.LogLine] {
    guard launch?.sampled == false else { return [] }
    return Array((try readLines(ring).lines + readLines(current).lines).suffix(Self.contextLines))
  }

  /// Seals the launch's first batch, `launchStart` true and nothing else, which vigil counts a session by: a sampled
  /// launch's alone.
  func sealStart() throws {
    guard let launch else { preconditionFailure("LogQueue.sealStart before open") }
    // a launch and no item is far from the cap
    _ = try write(start: true, under: launch)
  }

  /// Seals a problem of the running launch (a MetricKit payload) in a batch of its own, with its context outside the
  /// sample, and answers whether it fit the cap.
  func seal(_ problem: API.BatchRecord) throws -> Bool {
    try writeProblem(problem, context: try context(), under: launch, held: false) != nil
  }

  /// Writes a problem of the running launch (a logged error or an operation) in a batch of its own, as `seal` does,
  /// but held: a `.batch.held` file no send reads, which `release` makes a batch with the times its site or name came
  /// meanwhile. Its context is the lines before it, read now. Answers the file, or nil for one past the cap, never
  /// written.
  func hold(_ problem: API.BatchRecord) throws -> URL? {
    try writeProblem(problem, context: try context(), under: launch, held: true)
  }

  /// Makes `held` a batch to send, its problem's `count` set to `count`: written beside, then the held file deleted.
  /// A kill between the two leaves both, and the batch written, with its count, is the one kept.
  func release(_ held: URL, count: Int) throws {
    let sealed = held.deletingPathExtension()
    if FileManager.default.fileExists(atPath: sealed.path) {
      try FileManager.default.removeItem(at: held)
      return
    }
    // one that cannot be read goes as it was written, and is refused at its send as any such file
    guard count != 1, var batch = try read(held) else {
      try FileManager.default.moveItem(at: held, to: sealed)
      return
    }
    batch.records = batch.records.map {
      switch $0 {
      case .loggedError(var logged):
        logged.count = count
        return .loggedError(logged)
      case .operation(var operation):
        operation.count = count
        return .operation(operation)
      default:
        return $0
      }
    }
    try encoder.encode(batch).write(to: sealed, options: .atomic)
    try FileManager.default.removeItem(at: held)
  }

  /// Keeps `begun` in `operations.running` until `ended` writes the file again without it.
  func begin(_ begun: Begun) throws {
    try appendBytes(try encoder.encode(begun) + Data("\n".utf8), to: running)
  }

  /// An operation ended: `operations.running` is written again with the ones `stillRunning` alone, so it holds no more
  /// than the operations running at once, however long the process lives.
  func ended(stillRunning: [Begun]) throws {
    guard !stillRunning.isEmpty else {
      try removeIfPresent(running)
      return
    }
    var body = Data()
    for begun in stillRunning {
      body += try encoder.encode(begun) + Data("\n".utf8)
    }
    try body.write(to: running, options: .atomic)
  }

  /// The launch a record of the launch before (an operation it never ended) is sent under: that launch's own, so it
  /// weighs as the launch it ended, which counted its session or not, and goes with that launch's lines; but a sampled
  /// one only at the rate the running launch samples by, which vigil still holds, as a rate it replaced two days
  /// before is refused with the record. Else, and with no launch before, under the running launch.
  static func underTheLaunchBefore(_ before: API.Launch?, running: API.Launch) -> API.Launch {
    guard let before else { return running }
    let held = !before.sampled || (running.sampled && before.rate == running.rate)
    return held ? before : running
  }

  /// Records each operation the launch before began and never ended as `failed("not ended")`, under `under`, its
  /// duration running to the last line the device kept if that came after its start, else 0: under a sampled launch
  /// as a batch of its operations, else as problems, one a name with how many, each with the lines before it.
  private func recordNotEnded(under: API.Launch) throws {
    guard FileManager.default.fileExists(atPath: running.path) else { return }
    let notEnded = try Data(contentsOf: running).split(separator: UInt8(ascii: "\n")).compactMap {
      try? JSONDecoder().decode(Begun.self, from: Data($0))
    }
    let context = try readLines(ring).lines
    let lastAt = context.last.map { milliseconds($0.at) }
    let records = notEnded.map { begun in
      let toLast = lastAt.map { $0 - begun.startMs } ?? 0
      return begun.record(.failed(reason: Self.notEnded), durationMs: max(0, toLast), count: 1)
    }
    if under.sampled {
      // a batch each, as a problem's is: together they could pass the cap, and a trim counts them with the reports
      for record in records {
        _ = try write(reports: [.operation(record)], under: under)
      }
    } else {
      // each name once, first as begun, with how many
      var names: [String] = []
      for record in records where !names.contains(record.name) {
        names.append(record.name)
      }
      for name in names {
        let same = records.filter { $0.name == name }
        var first = same[0]
        first.count = same.count
        let contextLines = context.suffix(Self.contextLines)
        _ = try writeProblem(
          .operation(first), context: Array(contextLines), under: under, held: false)
      }
    }
    // one left behind would send its operations as not ended at every launch after: one that cannot be deleted is a
    // disk failure, which stops the recorder
    try removeIfPresent(running)
  }

  /// Forgets the operations running: the recorder stopped, and they will end unrecorded, which the next launch would
  /// send as not ended.
  func forgetRunning() throws {
    try removeIfPresent(running)
  }

  /// Writes `problem` in a batch of its own, with `context` where the launch is outside the sample; a context that
  /// would carry the batch past the cap is left out, as the problem is worth more.
  private func writeProblem(
    _ problem: API.BatchRecord, context: [API.LogLine], under: API.Launch?, held: Bool
  ) throws -> URL? {
    guard let under else { preconditionFailure("LogQueue wrote a problem before open") }
    if !context.isEmpty {
      // the problem's place in the batch is after its context's lines
      let lines = context.map {
        var line = $0
        line.contextOf = context.count
        return line
      }
      if let written = try write(logs: lines, reports: [problem], under: under, held: held) {
        return written
      }
    }
    return try write(reports: [problem], under: under, held: held)
  }

  /// The batches waiting to be sent, oldest first.
  func batches() throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "batch" }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  /// The problems written but held, which no send reads.
  private func heldFiles() throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "held" }
  }

  /// The batch `file` holds, or nil for a file that holds none this SDK reads.
  func read(_ file: URL) throws -> API.SendRecords.Input? {
    let body = try Data(contentsOf: file)
    return try? JSONDecoder().decode(API.SendRecords.Input.self, from: body)
  }

  /// What a trim deleted, by kind.
  struct Dropped: Equatable {
    var lines = 0
    var payloads = 0
    var starts = 0

    var isEmpty: Bool { self == Dropped() }

    static func + (a: Dropped, b: Dropped) -> Dropped {
      Dropped(
        lines: a.lines + b.lines, payloads: a.payloads + b.payloads, starts: a.starts + b.starts)
    }
  }

  /// Deletes batches until the rest fit the cap, and answers what went: log batches oldest first, so a phone that
  /// cannot reach vigil for weeks keeps its latest lines, and only then the others oldest first, as a launch's
  /// start or a crash is worth more than a line.
  func trim() throws -> Dropped {
    let files = try batches()
    var sizes: [URL: Int] = [:]
    for file in files {
      sizes[file] = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    }
    var total = sizes.values.reduce(0, +)
    let kinds = files.map { ($0, Self.kinds(of: $0)) }
    let order =
      kinds.filter { $0.1.payloads == 0 && $0.1.starts == 0 }
      + kinds.filter { $0.1.payloads > 0 || $0.1.starts > 0 }
    var dropped = Dropped()
    for (file, held) in order where total > cap {
      total -= sizes[file] ?? 0
      dropped = dropped + held
      try FileManager.default.removeItem(at: file)
    }
    return dropped
  }

  /// Writes a `.batch` file under a new id, unless it would pass the cap: its records are `logs` as lines, then a
  /// sampled launch's `operations`, then `reports`, its records of a report's kind (a problem operation among them).
  /// Its name holds the time it was sealed and its count in this launch (two sealed within one millisecond), so
  /// `batches()` is oldest first, then the lines (an operation counted with them), payloads and starts it holds, which
  /// `trim` orders and counts by, and its id. A `held` batch is named so no send reads it until `release`. Answers the
  /// file written, or nil.
  ///
  /// What vigil refuses of a launch's sampling is refused here first, as a 400 deletes the batch and a problem with
  /// it: a sampled launch sends no line as context, and one outside the sample sends no start and no line but a
  /// problem's context.
  private func write(
    logs: [API.LogLine] = [], operations: [API.Operation] = [], reports: [API.BatchRecord] = [],
    start: Bool = false, under launch: API.Launch, held: Bool = false
  ) throws -> URL? {
    guard launch.sampled || !start else {
      throw Unsendable(description: "a launch outside the sample sealed its start")
    }
    guard logs.allSatisfy({ ($0.contextOf != nil) != launch.sampled }) else {
      throw Unsendable(
        description: launch.sampled
          ? "a sampled launch sealed a line as context"
          : "a launch outside the sample sealed a line of itself")
    }
    let id = UUID()
    let body = try encoder.encode(
      API.SendRecords.Input(
        batchID: id.uuidString.lowercased(), launch: launch, launchStart: start,
        records: logs.map { .line($0) } + operations.map { .operation($0) } + reports))
    // a held report's count, written 1, may grow to an Int's widest at its release, which rewrites the batch: room is
    // left for it here, so the release never carries it past the cap
    let countRoom = held ? String(Int.max).count - 1 : 0
    guard body.count + countRoom <= cap else { return nil }
    sealedCount += 1
    let kinds = Dropped(
      lines: logs.count + operations.count, payloads: reports.count, starts: start ? 1 : 0)
    let name =
      "\(zeroPadded(Int64(Date().timeIntervalSince1970 * 1000), to: 13))-\(zeroPadded(sealedCount, to: 4))-"
      + "\(kinds.lines)-\(kinds.payloads)-\(kinds.starts)-\(id.uuidString.lowercased()).batch"
      + (held ? ".held" : "")
    let file = dir.appendingPathComponent(name)
    try body.write(to: file, options: .atomic)
    return file
  }

  /// What a batch's name says it holds; a name this queue did not write (an older SDK's) holds nothing it can count.
  private static func kinds(of batch: URL) -> Dropped {
    let parts = batch.deletingPathExtension().lastPathComponent.split(separator: "-")
    guard parts.count == 10, let lines = Int(parts[2]), let payloads = Int(parts[3]),
      let starts = Int(parts[4])
    else { return Dropped() }
    return Dropped(lines: lines, payloads: payloads, starts: starts)
  }

  /// The lines in `file`, one JSON line each, and how many could not be read. A file that is absent holds none:
  /// `current.items` is when a launch ended between writing `current.launch` and creating it.
  private func readLines(_ file: URL) throws -> (lines: [API.LogLine], unreadable: Int) {
    let read = try readJSONLines(file, as: API.LogLine.self)
    return (read.values, read.unreadable)
  }

  /// The operations in `current.operations`, and how many could not be read.
  private func readOperations() throws -> (operations: [API.Operation], unreadable: Int) {
    let read = try readJSONLines(currentOperations, as: API.Operation.self)
    return (read.values, read.unreadable)
  }

  private func readJSONLines<T: Decodable>(_ file: URL, as type: T.Type) throws -> (
    values: [T], unreadable: Int
  ) {
    guard FileManager.default.fileExists(atPath: file.path) else { return ([], 0) }
    let written = try Data(contentsOf: file).split(
      separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
    var values: [T] = []
    // what follows the last newline is empty after a whole line
    var unreadable = written.last?.isEmpty == false ? 1 : 0
    for bytes in written.dropLast() {
      if let value = try? JSONDecoder().decode(T.self, from: Data(bytes)) {
        values.append(value)
      } else {
        unreadable += 1
      }
    }
    return (values, unreadable)
  }

  private func appendBytes(_ bytes: Data, to file: URL) throws {
    guard FileManager.default.fileExists(atPath: file.path) else {
      try bytes.write(to: file)
      return
    }
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: bytes)
  }

  private func removeIfPresent(_ file: URL) throws {
    if FileManager.default.fileExists(atPath: file.path) {
      try FileManager.default.removeItem(at: file)
    }
  }

  private func openCurrent() throws {
    try out?.close()
    try Data().write(to: current)
    out = try FileHandle(forWritingTo: current)
    pendingRecords = 0
    pendingBytes = 0
  }
}

/// `value` in decimal, led by zeros to `width` digits, so names sort as their numbers do.
/// `value` in `radix`, led by zeros to `width` digits.
func zeroPadded(_ value: some BinaryInteger, to width: Int, radix: Int = 10) -> String {
  let digits = String(value, radix: radix)
  return String(repeating: "0", count: max(0, width - digits.count)) + digits
}
