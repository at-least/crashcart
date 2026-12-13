import CrashcartWire
import Foundation

/// The SDK's items on disk until crashcart has them, so a crash or an OS kill loses none.
///
/// The running launch's lines are appended to `current.items`, one `API.Log` JSON line each, and `seal` turns them
/// into a `.batch` file, an `API.SendBatch.Input` as JSON, which never changes again; its `batchID` is fixed then, so
/// every retry is the same batch to crashcart. The launch is kept in `current.launch`, so the lines a killed process left are
/// sealed by the next launch under the launch that wrote them.
///
/// Not thread-safe: Recorder calls it from its one queue.
final class LogQueue {
  /// Lines are sealed before their batch passes half the limit, leaving the launch and the envelope room to spare.
  static let maxPendingBytes = batchLimitBytes / 2
  static let maxLinesPerBatch = 500

  private let dir: URL
  private let cap: Int
  private let current: URL
  private let currentLaunch: URL
  /// The generated client's encoding (API.generated.swift's `body`: keys sorted, `/` bare), so a batch is held to the
  /// cap as the bytes `sendBatch` sends, which encodes it again.
  private let encoder = makeJSONEncoder()
  private var out: FileHandle?
  private var launch: API.Launch?
  private(set) var pendingLines = 0
  private var pendingBytes = 0
  private var sealedCount = 0

  /// `cap` is the most bytes the sealed batches take together, and the most one batch may take.
  init(dir: URL, cap: Int = batchLimitBytes) {
    self.dir = dir
    self.cap = cap
    current = dir.appendingPathComponent("current.items")
    currentLaunch = dir.appendingPathComponent("current.launch")
  }

  /// Opens the queue for `launch`, which every batch of this launch names, and answers how many lines a previous
  /// launch left that could not be read: a partial last line (the process died writing it), or every line when the
  /// launch they were written under cannot be read.
  func open(launch: API.Launch) throws -> Int {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var unreadable = 0
    if FileManager.default.fileExists(atPath: currentLaunch.path) {
      let left = try readCurrent()
      if let written = Self.launch(try Data(contentsOf: currentLaunch)) {
        self.launch = written
        unreadable = left.unreadable
        if !left.lines.isEmpty {
          _ = try write(logs: left.lines)
        }
      } else {
        unreadable = left.lines.count + left.unreadable
      }
    }
    self.launch = launch
    try encoder.encode(launch).write(to: currentLaunch, options: .atomic)
    try openCurrent()
    return unreadable
  }

  /// Appends `line` to `current.items`, sealing the lines before it first when they would pass a batch's share; the
  /// encoder escapes a newline, so a newline ends each line. Answers the lines that sealing found too large to keep.
  func append(_ line: API.Log) throws -> Int {
    let bytes = try encoder.encode(line) + Data("\n".utf8)
    var tooLarge = 0
    if pendingLines > 0, pendingBytes + bytes.count > Self.maxPendingBytes {
      tooLarge = try seal()
    }
    guard let out else { preconditionFailure("LogQueue.append before open") }
    try out.write(contentsOf: bytes)
    pendingLines += 1
    pendingBytes += bytes.count
    if pendingLines >= Self.maxLinesPerBatch {
      tooLarge += try seal()
    }
    return tooLarge
  }

  /// Seals the pending lines into a batch, and answers how many lines it dropped as a batch past the cap.
  func seal() throws -> Int {
    try out?.close()
    out = nil
    let lines = try readCurrent().lines
    var tooLarge = 0
    if !lines.isEmpty, !(try write(logs: lines)) {
      tooLarge = lines.count
    }
    try openCurrent()
    return tooLarge
  }

  /// Seals the launch's first batch, `launchStart` true and nothing else, which crashcart counts a session by.
  func sealStart() throws {
    // a launch and no item is far from the cap
    _ = try write(start: true)
  }

  /// Seals a MetricKit payload in a batch of its own, and answers whether it fit the cap.
  func seal(_ diagnostic: API.MetricKitDiagnostic) throws -> Bool {
    try write(diagnostics: [diagnostic])
  }

  /// The batches waiting to be sent, oldest first.
  func batches() throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "batch" }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  /// The batch `file` holds, or nil for a file that holds none this SDK reads.
  func read(_ file: URL) throws -> API.SendBatch.Input? {
    let body = try Data(contentsOf: file)
    return try? JSONDecoder().decode(API.SendBatch.Input.self, from: body)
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
  /// cannot reach crashcart for weeks keeps its latest lines, and only then the others oldest first, as a launch's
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

  /// Writes a `.batch` file under a new id, unless it would pass the cap. Its name holds the time it was sealed and
  /// its count in this launch (two sealed within one millisecond), so `batches()` is oldest first, then the lines,
  /// payloads and starts it holds, which `trim` orders and counts by, and its id.
  private func write(
    logs: [API.Log] = [], diagnostics: [API.MetricKitDiagnostic] = [], start: Bool = false
  ) throws -> Bool {
    guard let launch else { preconditionFailure("LogQueue.write before open") }
    let id = UUID()
    let body = try encoder.encode(
      API.SendBatch.Input(
        batchID: id.uuidString.lowercased(), launch: launch, launchStart: start, logs: logs,
        androidExits: [], metricKitDiagnostics: diagnostics))
    guard body.count <= cap else { return false }
    sealedCount += 1
    let held = Dropped(lines: logs.count, payloads: diagnostics.count, starts: start ? 1 : 0)
    let name = String(
      format: "%013lld-%04d-%d-%d-%d-%@.batch", Int64(Date().timeIntervalSince1970 * 1000),
      sealedCount,
      held.lines, held.payloads, held.starts, id.uuidString.lowercased())
    try body.write(to: dir.appendingPathComponent(name), options: .atomic)
    return true
  }

  /// What a batch's name says it holds; a name this queue did not write (an older SDK's) holds nothing it can count.
  private static func kinds(of batch: URL) -> Dropped {
    let parts = batch.deletingPathExtension().lastPathComponent.split(separator: "-")
    guard parts.count == 10, let lines = Int(parts[2]), let payloads = Int(parts[3]),
      let starts = Int(parts[4])
    else { return Dropped() }
    return Dropped(lines: lines, payloads: payloads, starts: starts)
  }

  /// The launch `current.launch` holds, or nil for one that names no install: the API reads a missing key as its zero
  /// value, so a file of another shape (an older SDK's, a corrupt disk) decodes too, and crashcart refuses every batch
  /// sealed under it.
  private static func launch(_ written: Data) -> API.Launch? {
    guard let launch = try? JSONDecoder().decode(API.Launch.self, from: written),
      UUID(uuidString: launch.installID) != nil
    else { return nil }
    return launch
  }

  /// The lines in `current.items` and how many could not be read. The file is absent when a launch ended between
  /// writing `current.launch` and creating it.
  private func readCurrent() throws -> (lines: [API.Log], unreadable: Int) {
    guard FileManager.default.fileExists(atPath: current.path) else { return ([], 0) }
    let written = try Data(contentsOf: current).split(
      separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
    var lines: [API.Log] = []
    // what follows the last newline is empty after a whole line
    var unreadable = written.last?.isEmpty == false ? 1 : 0
    for bytes in written.dropLast() {
      if let line = try? JSONDecoder().decode(API.Log.self, from: Data(bytes)) {
        lines.append(line)
      } else {
        unreadable += 1
      }
    }
    return (lines, unreadable)
  }

  private func openCurrent() throws {
    try Data().write(to: current)
    out = try FileHandle(forWritingTo: current)
    pendingLines = 0
    pendingBytes = 0
  }
}
