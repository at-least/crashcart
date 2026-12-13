// Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; MIT (THIRD_PARTY_NOTICES.md).

public import Budget

public enum SymbolFileError: Error, Equatable, Sendable, CustomStringConvertible {
  case malformed(String)
  case noSlice
  case tooMuchWork(TooMuchWork)

  public var description: String {
    switch self {
    case .malformed(let reason): "malformed symbol file: \(reason)"
    case .noSlice: "no slice with the debug id"
    case .tooMuchWork(let spent): "symbol file refused: \(spent)"
    }
  }
}

public struct SymbolFile: Sendable {
  let object: Object

  /// `debugID` ("xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx", lower case) picks a universal file's slice; else it is unused.
  public init(_ data: [UInt8], debugID: String, budget: inout WorkBudget) throws(SymbolFileError) {
    object = try Object(data, debugID: debugID, budget: &budget)
  }

  public var hasDebugInfo: Bool { object.hasDebugInfo }

  /// Reads the whole debug info, the costly step of a file.
  public func makeTable(budget: inout WorkBudget) throws(SymbolFileError) -> SymbolTable {
    do throws(ParseError) {
      return SymbolTable(
        arch: object.arch,
        map: try LocationMap(
          functions: try object.functions(budget: &budget), symbols: object.symbols,
          budget: &budget))
    } catch {
      throw error.symbolFileError
    }
  }
}

/// One object of a symbol file: a universal Mach-O file holds one per slice.
public struct SymbolFileSlice: Equatable, Sendable {
  public enum Format: Sendable {
    case machO, elf
  }

  public var format: Format
  /// What a report names the object by: LC_UUID in lower case ("xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"), or the GNU
  /// build id in lower-case hex; nil where the file holds none.
  public var debugID: String?
  public var hasDebugInfo: Bool

  public init(format: Format, debugID: String?, hasDebugInfo: Bool) {
    self.format = format
    self.debugID = debugID
    self.hasDebugInfo = hasDebugInfo
  }
}

public struct SymbolTable: Sendable {
  let arch: Arch
  let map: LocationMap

  /// `offset` counts from the image's base; the innermost function comes first.
  public func locations(at offset: UInt64, budget: inout WorkBudget) throws(TooMuchWork)
    -> [Location]
  {
    try demangled(try map.locations(at: arch.aligned(offset), budget: &budget), budget: &budget)
  }

  public func locations(ofCallReturningTo returnOffset: UInt64, budget: inout WorkBudget)
    throws(TooMuchWork) -> [Location]
  {
    guard let call = arch.callAddress(returningTo: returnOffset) else {
      return []
    }
    return try demangled(try map.locations(at: call, budget: &budget), budget: &budget)
  }

  /// Draws a step for each byte of a name demangled and of a path cleaned.
  private func demangled(_ locations: [SourceLocation], budget: inout WorkBudget)
    throws(TooMuchWork) -> [Location]
  {
    var out: [Location] = []
    for location in locations {
      try budget.step(
        1 + (location.function.name?.utf8.count ?? 0) + (location.file?.utf8.count ?? 0))
      out.append(
        Location(
          function: location.function.name.map {
            demangleFunction($0, language: location.function.language) ?? $0
          },
          path: location.cleanedPath, line: location.line))
    }
    return out
  }
}

extension SymbolFile {
  package var loadAddress: UInt64 { object.loadAddress }
  package var isRelocatable: Bool { object.isRelocatable }

  package func symbolAddress(named name: String) -> UInt64? {
    object.symbols.first { $0.name == name }?.address
  }
}

extension SymbolTable {
  /// The functions' names as the file holds them, which llvm-symbolizer is asked to print.
  package func mangledLocations(at offset: UInt64, budget: inout WorkBudget) throws(TooMuchWork)
    -> [Location]
  {
    var out: [Location] = []
    for location in try map.locations(at: arch.aligned(offset), budget: &budget) {
      try budget.step(1 + (location.file?.utf8.count ?? 0))
      out.append(
        Location(function: location.function.name, path: location.cleanedPath, line: location.line))
    }
    return out
  }
}

public struct Location: Equatable, Sendable {
  /// Demangled; the name as the file holds it where it does not demangle; nil where the debug info names none.
  public var function: String?
  /// Nil where the file names none.
  public var path: String?
  /// Nil where no line row covers the address, only a function's or a symbol's start; 0 is the debug info's own value
  /// for code no source line is given for.
  public var line: UInt32?

  public init(function: String?, path: String?, line: UInt32?) {
    self.function = function
    self.path = path
    self.line = line
  }
}
