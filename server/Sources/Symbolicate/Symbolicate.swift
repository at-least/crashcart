public import Budget
import DebugInfo
public import Domain
public import Reports
import Retrace

/// The symbol files of the app's own a report's frames name: each R8 mapping a Java frame's file name carries, and
/// each native frame's binary that `isAppOwn` says the app ships; sorted.
public func debugIDs(of report: SentReport, isAppOwn: (_ binary: String) -> Bool) -> [DebugID] {
  Set(
    report.exceptions.flatMap(\.frames).compactMap { frame -> DebugID? in
      switch frame {
      case .java(let java): java.file.flatMap(MapID.init(sourceFile:)).map(r8)
      case .native(let native): isAppOwn(native.binary) ? native.debugID : nil
      case .source: nil
      }
    }
  ).sorted()
}

/// Names a report's frames with the bytes of the symbol files of `debugIDs(of:isAppOwn:)` that were uploaded; each file is
/// parsed here once for the report, within a budget of its own size that the report's files share, so the files' bytes
/// and their parsing together stay within `sharing` (the server's is `maxBytes`): files past it together leave the
/// report `tooMuchWork`, and one parsed once the others spent the rest names no frame. Looking the frames up draws from
/// the report's `budget`.
// lookup: a symbol file's bytes, found by its id
public func symbolicate(
  _ report: SentReport, files: [DebugID: [UInt8]], budget: inout WorkBudget, sharing: Int
) throws(Unresolved) -> Resolved {
  // bounded: a turn a symbol file, which the worker read whole
  let held = files.values.reduce(0) { $0 + $1.count }
  guard held <= sharing else {
    throw .tooMuchWork
  }
  var parsed = ParsedFiles(files: files, shared: sharing - held)
  let isJava = report.exceptions.flatMap(\.frames).contains {
    if case .java = $0 { true } else { false }
  }
  var exceptions: [Thrown] = []
  do throws(TooMuchWork) {
    for exception in report.exceptions {
      try budget.step()
      if isJava {
        exceptions.append(try retraced(exception, files: &parsed, budget: &budget))
        continue
      }
      var frames: [Frame] = []
      for frame in exception.frames {
        try budget.step()
        guard frames.count < maxFramesPerException else {
          break
        }
        switch frame {
        case .java:
          continue
        case .source(let source):
          frames.append(.source(source))
        case .native(let native):
          frames += try named(native, files: &parsed, budget: &budget).prefix(
            maxFramesPerException - frames.count)
        }
      }
      exceptions.append(Thrown(type: exception.type, message: exception.message, frames: frames))
    }
  } catch {
    throw .tooMuchWork
  }
  return Resolved(outcome: report.outcome, unreadTrace: report.unreadTrace, exceptions: exceptions)
}

/// Each symbol file, parsed when a frame first asks for it.
private struct ParsedFiles {
  enum File<Parsed> {
    case notUploaded
    case unreadable
    case read(Parsed)
  }

  // lookup: a symbol file's bytes, found by its id
  let files: [DebugID: [UInt8]]
  /// The bytes the files' parsing may still allocate together: what `maxBytes` leaves beside the files.
  var shared: Int
  // lookup: a parsed native file, found by its id
  var tables: [DebugID: File<SymbolTable>] = [:]
  // lookup: a parsed mapping, found by its id
  var mappings: [DebugID: File<Mapping>] = [:]

  /// A file of `count` bytes's budget, its bytes no more than the files still share.
  func parseBudget(_ count: Int) -> WorkBudget {
    let own = WorkBudget(reading: count)
    return WorkBudget(bytes: min(own.bytesLimit, shared), steps: own.stepsLimit)
  }

  mutating func table(_ id: DebugID) -> File<SymbolTable> {
    if let file = tables[id] {
      return file
    }
    let file: File<SymbolTable>
    if let bytes = files[id] {
      var budget = parseBudget(bytes.count)
      do throws(SymbolFileError) {
        file = .read(
          try SymbolFile(bytes, debugID: id.id, budget: &budget).makeTable(budget: &budget))
      } catch {
        file = .unreadable
      }
      shared -= budget.bytesSpent
    } else {
      file = .notUploaded
    }
    tables[id] = file
    return file
  }

  mutating func mapping(_ id: DebugID) -> File<Mapping> {
    if let file = mappings[id] {
      return file
    }
    let file: File<Mapping>
    if let bytes = files[id] {
      var budget = parseBudget(bytes.count)
      do throws(TooMuchWork) {
        file = .read(try Mapping(parsing: bytes, budget: &budget))
      } catch {
        file = .unreadable
      }
      shared -= budget.bytesSpent
    } else {
      file = .notUploaded
    }
    mappings[id] = file
    return file
  }
}

private func r8(_ id: MapID) -> DebugID {
  DebugID(kind: .r8Mapping, id: id.rawValue)
}

private func named(_ frame: SentNativeFrame, files: inout ParsedFiles, budget: inout WorkBudget)
  throws(TooMuchWork) -> [Frame]
{
  func asSent(_ naming: Naming) -> [Frame] {
    [
      .native(
        NativeFrame(
          binary: frame.binary, offset: frame.offset, function: frame.function, file: nil,
          line: nil, naming: naming))
    ]
  }
  guard let id = frame.debugID else {
    return asSent(.asSent)
  }
  let table: SymbolTable
  switch files.table(id) {
  case .notUploaded: return asSent(.noSymbolFile(id))
  case .unreadable: return asSent(.unreadable(id))
  case .read(let read): table = read
  }
  let locations =
    frame.isReturnAddress
    ? try table.locations(ofCallReturningTo: frame.offset, budget: &budget)
    : try table.locations(at: frame.offset, budget: &budget)
  let named = locations.filter { $0.function != nil }
  guard !named.isEmpty else {
    return asSent(.unnamed(id))
  }
  return named.map {
    .native(
      NativeFrame(
        binary: frame.binary, offset: frame.offset, function: $0.function, file: $0.path,
        line: $0.line, naming: .named(by: id)))
  }
}

/// Each exception is remapped with the mappings its own frames name, in their ids' order.
private func retraced(
  _ exception: SentException, files: inout ParsedFiles, budget: inout WorkBudget
)
  throws(TooMuchWork) -> Thrown
{
  var sent: [SentJavaFrame] = []
  for frame in exception.frames {
    try budget.step()
    if case .java(let java) = frame {
      sent.append(java)
    }
  }
  let ids = Set(sent.compactMap { $0.file.flatMap(MapID.init(sourceFile:)) }).sorted {
    $0.rawValue < $1.rawValue
  }
  var mappings: [Mapping] = []
  for id in ids {
    try budget.step()
    if case .read(let mapping) = files.mapping(r8(id)) {
      mappings.append(mapping)
    }
  }
  var remapper = try Remapper(thrown: exception.type, using: mappings, budget: &budget)
  var frames: [Frame] = []
  for frame in sent {
    try budget.step()
    guard frames.count < maxFramesPerException else {
      break
    }
    let answer = try remapper.remap(
      ObfuscatedFrame(className: frame.className, method: frame.method, line: frame.line),
      budget: &budget)
    guard let id = frame.file.flatMap(MapID.init(sourceFile:)).map(r8) else {
      frames.append(.java(JavaFrame(frame, naming: .asSent)))
      continue
    }
    switch (files.mapping(id), answer) {
    case (.notUploaded, _):
      frames.append(.java(JavaFrame(frame, naming: .noSymbolFile(id))))
    case (.unreadable, _):
      frames.append(.java(JavaFrame(frame, naming: .unreadable(id))))
    case (.read, .unknown):
      frames.append(.java(JavaFrame(frame, naming: .unnamed(id))))
    case (.read, .known(let originals)):
      frames += originals.prefix(maxFramesPerException - frames.count).map {
        .java(
          JavaFrame(
            className: $0.className, method: $0.method, file: $0.file, line: $0.line,
            naming: .named(by: id)))
      }
    }
  }
  return Thrown(
    type: try originalClass(of: exception.type, in: mappings, budget: &budget) ?? exception.type,
    message: exception.message, frames: frames)
}

extension JavaFrame {
  fileprivate init(_ frame: SentJavaFrame, naming: Naming) {
    self.init(
      className: frame.className, method: frame.method, file: frame.file, line: frame.line,
      naming: naming)
  }
}

/// How many of a report's frames each naming has: `unnamed` counts the frames whose symbol file was there and named
/// nothing, which the worker's journal line says, so a reader's gap shows in production.
public struct Namings: Equatable, Sendable {
  public var asSent = 0
  public var named = 0
  public var unnamed = 0
  public var unreadable = 0
  public var noSymbolFile = 0
  /// The symbol files that were there and did not parse, each once, in the frames' order.
  public var unreadableFiles: [DebugID] = []

  public init(_ resolved: Resolved) {
    // bounded: the exceptions symbolicate drew, each keeping at most maxFramesPerException frames
    for frame in resolved.exceptions.flatMap(\.frames) {
      switch frame.naming {
      case .asSent: asSent += 1
      case .named: named += 1
      case .unnamed: unnamed += 1
      case .unreadable(let file):
        unreadable += 1
        if !unreadableFiles.contains(file) {
          unreadableFiles.append(file)
        }
      case .noSymbolFile: noSymbolFile += 1
      }
    }
  }
}
