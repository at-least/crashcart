import Budget
import CraftedInputs
import Testing

@testable import DebugInfo

/// The worker's read of a symbol file: the file, then its table, within the budget of its size.
func readTable(_ bytes: [UInt8], budget: inout WorkBudget) throws(SymbolFileError) {
  _ = try SymbolFile(bytes, debugID: "", budget: &budget).makeTable(budget: &budget)
}

/// The storage a string's bytes are in: names shared rather than copied are in one.
func storage(_ name: String) -> UnsafeRawPointer? {
  var name = name
  return name.withUTF8 { unsafe UnsafeRawPointer($0.baseAddress) }
}

/// 100,000 symbols name one 100,000-byte string: one copy each would be 10 GB.
@Test func aNameManySymbolsShareIsDecodedOnce() throws {
  for bytes in [
    Crafted.machOSymbolNames(count: 100_000, length: 100_000),
    Crafted.elfSymbolNames(count: 100_000, length: 100_000),
  ] {
    var budget = WorkBudget(reading: bytes.count)
    let symbols = try SymbolFile(bytes, debugID: "", budget: &budget).object.symbols
    #expect(symbols.count == 100_000)
    unsafe #expect(storage(symbols[0].name) == storage(symbols[99_999].name))
    #expect(budget.bytesSpent < 4 * bytes.count)
  }
}

/// 100,000 sections are named by one 100,000-byte name.
@Test func aNameManySectionsShareIsDecodedOnce() throws {
  let bytes = Crafted.elfSectionNames(count: 100_000, length: 100_000)
  var budget = WorkBudget(reading: bytes.count)
  #expect(try SymbolFile.slices(of: bytes, budget: &budget)?.count == 1)
  #expect(budget.bytesSpent < 4 * bytes.count)
}

/// 20,000 units share one line program of 50,000 rows.
@Test func aLineProgramUnitsShareIsReadOnce() throws {
  let bytes = Crafted.elfSharedLineProgram(units: 20_000, rows: 50_000)
  var budget = WorkBudget(reading: bytes.count)
  try readTable(bytes, budget: &budget)
  #expect(budget.stepsSpent < 2_000_000)
}

/// A 1 MB file whose compressed symbol table claims 960 MB.
@Test func aCompressedSectionPastTheBudgetIsRefused() {
  let bytes = Crafted.elfCompressedRelocations(count: 1, claim: 960_000_000)
  var budget = WorkBudget(reading: bytes.count)
  #expect {
    try readTable(bytes, budget: &budget)
  } throws: { error in
    if case .tooMuchWork(let spent) = error as? SymbolFileError {
      spent.resource == .bytes
    } else {
      false
    }
  }
  #expect(budget.bytesSpent < 1 << 20)
}

/// 2,000 relocation sections over one compressed symbol table of 12 MB.
@Test func theRelocationSymbolsAreReadOnce() {
  let bytes = Crafted.elfCompressedRelocations(count: 2_000, claim: 12_000_000)
  var budget = WorkBudget(reading: bytes.count)
  // .debug_info holds no unit, so the DWARF is malformed once the relocations are applied
  #expect {
    try readTable(bytes, budget: &budget)
  } throws: { error in
    if case .malformed = error as? SymbolFileError { true } else { false }
  }
  #expect(budget.bytesSpent < 3 * 12_000_000)
}

/// Relocation sections over the symbol table's bytes make work the square of the file's size.
@Test func relocationsSharingTheirBytesAreRefused() {
  let bytes = Crafted.elfRelocations(count: 6_000, symbols: 6_000)
  var budget = WorkBudget(reading: bytes.count)
  #expect {
    try readTable(bytes, budget: &budget)
  } throws: { error in
    if case .tooMuchWork = error as? SymbolFileError { true } else { false }
  }
}

/// 20,000 debug sections of one name over one 8 MB region.
@Test func debugSectionsOfOneNameAreReadOnce() {
  for bytes in [
    Crafted.elfDuplicateDebugSections(count: 20_000, size: 8_000_000),
    Crafted.machODuplicateDebugSections(count: 20_000, size: 8_000_000),
  ] {
    var budget = WorkBudget(reading: bytes.count)
    // the region holds no unit: the DWARF is malformed once its one copy is read
    #expect {
      try readTable(bytes, budget: &budget)
    } throws: { error in
      if case .malformed = error as? SymbolFileError { true } else { false }
    }
    #expect(budget.bytesSpent < 2 * 8_000_000)
  }
}

@Test func aLEB128PastItsBoundIsRefused() {
  let padded = [UInt8](repeating: 0x80, count: maxLEB128Bytes - 1) + [0x01]
  var accepted = ByteCursor(padded, order: .little, name: "test")
  #expect(throws: Never.self) { try accepted.readULEB128() }
  var refused = ByteCursor([0x80] + padded, order: .little, name: "test")
  #expect(throws: ParseError.self) { try refused.readULEB128() }
}

/// 20,000 symbols at one address name one 100,000-byte string and its suffix a byte on, in turn: a sort comparing
/// their bytes for each pair takes hours.
@Test(.timeLimit(.minutes(1)))
func symbolsSharingANameAreSortedWithoutComparingItForEach() throws {
  let bytes = Crafted.elfSymbolNames(count: 20_000, length: 100_000, atOneAddress: true)
  var budget = WorkBudget(reading: bytes.count)
  let symbols = try SymbolFile(bytes, debugID: "", budget: &budget).object.symbols
  #expect(symbols.count == 20_000)
  #expect(symbols.first?.name.utf8.count == 99_998)
  #expect(symbols.last?.name.utf8.count == 99_999)
}

@Test func anInputsBytesAreBoundWhateverItsSize() {
  #expect(WorkBudget(reading: 0).bytesLimit == baseBytes)
  #expect(WorkBudget(reading: 1 << 20).bytesLimit == baseBytes + bytesPerByteRead << 20)
  #expect(WorkBudget(reading: 500 << 20).bytesLimit == maxBytes)
  #expect(WorkBudget(reading: .max).stepsLimit == .max)
}

/// 100,000 sections share one 2 MB name that starts as a debug section's: a copy of it for each takes minutes.
@Test(.timeLimit(.minutes(1)))
func aLongSectionNameIsNotCopiedForEachSection() throws {
  let bytes = Crafted.elfSectionNames(count: 100_000, length: 2_000_000, debug: true)
  var budget = WorkBudget(reading: bytes.count)
  _ = try? readTable(bytes, budget: &budget)
  #expect(budget.bytesSpent < 4 * bytes.count)
}

@Test func eachKeptDWARFSectionIsStored() {
  for name in DWARFSections.kept {
    var sections = DWARFSections()
    sections.store([1], as: name)
    let stored = Mirror(reflecting: sections).children.filter {
      String(describing: $0.value) != "nil"
    }
    #expect(stored.count == 1, "\(name)")
  }
}
