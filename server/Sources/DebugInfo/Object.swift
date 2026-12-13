// Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; MIT (THIRD_PARTY_NOTICES.md).

public import Budget

struct Symbol {
  var name: String
  /// Where the name lies in the file: symbols of one key name one string.
  var nameKey: Int
  var address: UInt64
  /// Nil in Mach-O, whose symbol table holds no size.
  var size: UInt64?
  var isExternal: Bool
}

struct Object {
  enum Container {
    case machO(MachOFile)
    case elf(ELFFile)
  }

  let container: Container
  let arch: Arch
  let isRelocatable: Bool
  /// The address the image's code is counted from: __TEXT's, or the first loadable segment's; a file with neither
  /// counts from 0.
  let loadAddress: UInt64
  /// Reading the DWARF fails only when the table is made.
  let hasDebugInfo: Bool
  /// In `sortedSymbols`' order.
  let symbols: [Symbol]

  /// The format comes from the content, not the file's name.
  init(_ data: [UInt8], debugID: String, budget: inout WorkBudget) throws(SymbolFileError) {
    if data.count < 16 {
      throw .malformed("\(data.count) bytes")
    }
    switch Container.Format(of: data) {
    case .elf:
      let file: ELFFile
      do throws(ParseError) {
        file = try ELFFile(data, budget: &budget)
      } catch {
        throw error.within("parse ELF").symbolFileError
      }
      do throws(ParseError) {
        try self.init(elf: file, budget: &budget)
      } catch {
        throw error.symbolFileError
      }
    case .universal:
      try self.init(universal: data, debugID: debugID, budget: &budget)
    case .machO:
      do throws(ParseError) {
        try self.init(machO: try MachOFile(data, budget: &budget), budget: &budget)
      } catch {
        throw error.within("parse Mach-O").symbolFileError
      }
    case nil:
      throw .malformed("neither Mach-O nor ELF")
    }
  }

  /// Without a match, malformed if a slice does not parse, else noSlice; slices are read one by one, so that one
  /// broken slice does not hide the others.
  private init(universal data: [UInt8], debugID: String, budget: inout WorkBudget)
    throws(SymbolFileError)
  {
    var broken: SymbolFileError?
    // bounded: at most maxUniversalSlices
    for slice in try universalSlices(data, budget: &budget) {
      switch slice {
      case .success(let file) where file.uuid == debugID:
        do throws(ParseError) {
          try self.init(machO: file, budget: &budget)
        } catch {
          throw error.within("parse Mach-O").symbolFileError
        }
        return
      case .success:
        continue
      case .failure(let error):
        broken = error
      }
    }
    throw broken ?? .noSlice
  }

  private init(machO file: MachOFile, budget: inout WorkBudget) throws(ParseError) {
    container = .machO(file)
    arch = Arch(machOCPU: file.cpu)
    isRelocatable = file.fileType == MachOFileType.object
    loadAddress = file.segments.first { $0.name == "__TEXT" }?.address ?? 0
    hasDebugInfo = try file.hasSection("debug_info", budget: &budget)
    symbols = try sortedSymbols(
      try file.functionSymbols(above: loadAddress, budget: &budget), budget: &budget)
  }

  private init(elf file: ELFFile, budget: inout WorkBudget) throws(ParseError) {
    container = .elf(file)
    arch = Arch(elfMachine: file.machine)
    isRelocatable = file.fileType == ELFFileType.relocatable
    loadAddress = file.loadAddress ?? 0
    hasDebugInfo = try file.hasSection("debug_info", budget: &budget)
    symbols = try sortedSymbols(
      try file.functionSymbols(above: loadAddress, budget: &budget), budget: &budget)
  }

  func functions(budget: inout WorkBudget) throws(ParseError) -> [FunctionTree] {
    guard hasDebugInfo else {
      return []
    }
    let dwarf: DWARF
    do throws(ParseError) {
      let sections =
        switch container {
        case .machO(let file): try file.dwarfSections(budget: &budget)
        case .elf(let file): try file.dwarfSections(budget: &budget)
        }
      dwarf = try DWARF(sections, budget: &budget)
    } catch {
      throw error.within("read DWARF")
    }
    return try dwarfFunctions(
      dwarf, symbols: symbols, loadAddress: loadAddress, isRelocatable: isRelocatable,
      budget: &budget)
  }
}

/// The symbols in naming order: of several symbols on one body, llvm-symbolizer and atos name an external one before a
/// local one, then the least name in bytes. Each name's string is ranked once, so a name many symbols share is not
/// compared again for each of them.
private func sortedSymbols(_ symbols: [Symbol], budget: inout WorkBudget) throws(ParseError)
  -> [Symbol]
{
  // lookup: a name's rank, found by where it lies
  var rankOf: [Int: Int] = [:]
  var distinct: [(key: Int, name: String)] = []
  for symbol in symbols {
    try budget.draw()
    if rankOf.updateValue(0, forKey: symbol.nameKey) == nil {
      distinct.append((symbol.nameKey, symbol.name))
    }
  }
  try budget.draw(steps: comparisons(sorting: distinct.count))
  distinct.sort { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }
  var rank = 0
  for (i, entry) in distinct.enumerated() {
    try budget.draw()
    if i > 0 && !distinct[i - 1].name.utf8.elementsEqual(entry.name.utf8) {
      rank += 1
    }
    rankOf[entry.key] = rank
  }
  var ranked: [(symbol: Symbol, rank: Int)] = []
  for symbol in symbols {
    try budget.draw()
    guard let rank = rankOf[symbol.nameKey] else {
      preconditionFailure("every symbol's name was ranked above")
    }
    ranked.append((symbol, rank))
  }
  try budget.draw(steps: comparisons(sorting: symbols.count))
  return ranked.sorted {
    ($0.symbol.address, $0.symbol.isExternal ? 0 : 1, $0.rank)
      < ($1.symbol.address, $1.symbol.isExternal ? 0 : 1, $1.rank)
  }.map(\.symbol)
}

private func comparisons(sorting count: Int) -> Int {
  count * max(1, Int.bitWidth - count.leadingZeroBitCount)
}

extension SymbolFile {
  /// The objects `data` holds, in the file's order: one per slice of a universal Mach-O file. Nil when it is neither
  /// Mach-O nor ELF.
  public static func slices(of data: [UInt8], budget: inout WorkBudget) throws(SymbolFileError)
    -> [SymbolFileSlice]?
  {
    switch Object.Container.Format(of: data) {
    case .elf:
      do throws(ParseError) {
        let file = try ELFFile(data, budget: &budget)
        return [
          SymbolFileSlice(
            format: .elf, debugID: try file.buildID(budget: &budget).map(lowerHex),
            hasDebugInfo: try file.hasSection("debug_info", budget: &budget))
        ]
      } catch {
        throw error.within("parse ELF").symbolFileError
      }
    case .machO:
      do throws(ParseError) {
        return [try SymbolFileSlice(try MachOFile(data, budget: &budget), budget: &budget)]
      } catch {
        throw error.within("parse Mach-O").symbolFileError
      }
    case .universal:
      var slices: [SymbolFileSlice] = []
      // bounded: at most maxUniversalSlices
      for slice in try universalSlices(data, budget: &budget) {
        let file = try slice.get()
        do throws(ParseError) {
          slices.append(try SymbolFileSlice(file, budget: &budget))
        } catch {
          throw error.within("parse Mach-O").symbolFileError
        }
      }
      return slices
    case nil:
      return nil
    }
  }
}

extension Object.Container {
  /// Told by the content, not the file's name.
  enum Format {
    case elf, machO, universal

    init?(of data: [UInt8]) {
      if data.starts(with: [0x7f, UInt8(ascii: "E"), UInt8(ascii: "L"), UInt8(ascii: "F")]) {
        self = .elf
      } else if data.count < 4 {
        return nil
      } else if bigEndianUInt32(data, at: 0) == universalMagic {
        self = .universal
      } else if machOMagics.contains(bigEndianUInt32(data, at: 0)) {
        self = .machO
      } else {
        return nil
      }
    }
  }
}

/// lipo writes one slice an architecture, a handful in practice.
let maxUniversalSlices = 64

/// Each slice of a universal Mach-O file, parsed or why not; a header that names more slices than the file holds is
/// malformed as a whole.
func universalSlices(_ data: [UInt8], budget: inout WorkBudget) throws(SymbolFileError)
  -> [Result<MachOFile, SymbolFileError>]
{
  guard data.count >= 8 else {
    throw .malformed("fat Mach-O header is cut short")
  }
  let count = Int(bigEndianUInt32(data, at: 4))
  guard count <= maxUniversalSlices else {
    throw .malformed("fat Mach-O header has \(count) slices, more than \(maxUniversalSlices)")
  }
  var slices: [Result<MachOFile, SymbolFileError>] = []
  // each slice is copied out, so slices that share bytes would take the file's size many times over
  var taken: [Range<Int>] = []
  // bounded: at most maxUniversalSlices
  for i in 0..<count {
    let entry = 8 + 20 * i
    guard entry + 20 <= data.count else {
      throw .malformed("fat Mach-O header has \(count) slices, the file ends at \(i)")
    }
    let start = Int(bigEndianUInt32(data, at: entry + 8))
    let size = Int(bigEndianUInt32(data, at: entry + 12))
    guard start + size <= data.count else {
      slices.append(.failure(.malformed("fat Mach-O slice \(i) reaches past the end of the file")))
      continue
    }
    guard !taken.contains(where: { $0.overlaps(start..<(start + size)) }) else {
      slices.append(.failure(.malformed("fat Mach-O slice \(i) overlaps an earlier slice")))
      continue
    }
    taken.append(start..<(start + size))
    do throws(ParseError) {
      try budget.draw(bytes: size)
      slices.append(.success(try MachOFile(Array(data[start..<(start + size)]), budget: &budget)))
    } catch {
      switch error.within("parse fat Mach-O slice \(i)") {
      case .malformed(let reason): slices.append(.failure(.malformed(reason)))
      case .tooMuchWork(let spent): throw .tooMuchWork(spent)
      }
    }
  }
  return slices
}

extension SymbolFileSlice {
  fileprivate init(_ file: MachOFile, budget: inout WorkBudget) throws(ParseError) {
    self.init(
      format: .machO, debugID: file.uuid,
      hasDebugInfo: try file.hasSection("debug_info", budget: &budget))
  }
}

/// FAT_MAGIC
private let universalMagic: UInt32 = 0xcafe_babe
/// MH_MAGIC and MH_MAGIC_64, in either byte order
private let machOMagics: [UInt32] = [0xfeed_face, 0xcefa_edfe, 0xfeed_facf, 0xcffa_edfe]

/// The big-endian integer at `offset`, which the caller has checked lies in `data`.
private func bigEndianUInt32(_ data: [UInt8], at offset: Int) -> UInt32 {
  // bounded: four bytes
  data[offset..<(offset + 4)].reduce(0) { $0 << 8 | UInt32($1) }
}

/// The first name at each symbol's address, for the functions the DWARF does not name or does not hold.
struct SymbolMap {
  private let starts: [(address: UInt64, name: String)]

  /// `symbols` in `sortedSymbols`' order.
  init(namingOrder symbols: [Symbol], budget: inout WorkBudget) throws(ParseError) {
    var starts: [(address: UInt64, name: String)] = []
    for symbol in symbols {
      try budget.draw()
      if starts.last?.address != symbol.address {
        starts.append((symbol.address, symbol.name))
      }
    }
    self.starts = starts
  }

  func symbols(in range: AddressRange) -> [(range: AddressRange, name: String)] {
    let first = starts.partitioningIndex { $0.address >= range.begin }
    let inRange = starts[first...].prefix { $0.address < range.end }
    return inRange.indices.map { i in
      let end = i + 1 < starts.count ? min(starts[i + 1].address, range.end) : range.end
      return (AddressRange(begin: starts[i].address, end: end), starts[i].name)
    }
  }

  func name(at address: UInt64) -> String? {
    let i = starts.partitioningIndex { $0.address >= address }
    return i < starts.count && starts[i].address == address ? starts[i].name : nil
  }
}
