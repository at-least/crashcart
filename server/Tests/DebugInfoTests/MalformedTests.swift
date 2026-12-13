import Budget
import Testing

@testable import DebugInfo

func openAndLookUp(_ bytes: [UInt8], _ fixture: Fixture) {
  var budget = WorkBudget(reading: bytes.count)
  guard let file = try? SymbolFile(bytes, debugID: fixture.debugID, budget: &budget),
    let table = try? file.makeTable(budget: &budget)
  else {
    return
  }
  var lookups = WorkBudget(reading: 0)
  _ = try? table.locations(at: 0x1000, budget: &lookups)
  _ = try? table.locations(ofCallReturningTo: 0x5370, budget: &lookups)
}

@Test(arguments: fixtures)
func aFileCutShortOpensOrIsRefused(_ fixture: Fixture) throws {
  let data = try read(fixture.file)
  for length in Array(0..<min(512, data.count)) + Array(stride(from: 512, to: data.count, by: 211))
  {
    openAndLookUp(Array(data.prefix(length)), fixture)
  }
}

@Test(arguments: fixtures)
func aCorruptFileOpensOrIsRefused(_ fixture: Fixture) throws {
  let data = try read(fixture.file)
  let offsets =
    Array(0..<min(128, data.count)) + Array(stride(from: 128, to: data.count, by: data.count / 150))
  for (i, offset) in offsets.enumerated() {
    var corrupt = data
    corrupt[offset] = i.isMultiple(of: 2) ? 0xff : 0x80
    openAndLookUp(corrupt, fixture)
  }
}

func littleEndian<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
  withUnsafeBytes(of: value.littleEndian) { unsafe Array($0) }
}

/// The functions of one DWARF 4 unit holding `entries`, read as an object file's.
func functions(abbrev: [UInt8], entries: [UInt8], addressSize: UInt8 = 8) throws
  -> [FunctionTree]
{
  var sections = DWARFSections()
  sections.abbrev = abbrev
  // 32-bit length, version 4, abbreviation offset 0, address size
  sections.info =
    littleEndian(UInt32(2 + 4 + 1 + entries.count)) + [4, 0, 0, 0, 0, 0, addressSize] + entries
  var budget = WorkBudget(reading: abbrev.count + entries.count)
  return try dwarfFunctions(
    DWARF(sections, budget: &budget), symbols: [], loadAddress: 0, isRelocatable: true,
    budget: &budget)
}

@Test func deeplyNestedEntriesAreReadWithoutRecursing() throws {
  // abbreviation 1: DW_TAG_compile_unit with children and no attribute
  let abbrev: [UInt8] = [1, 0x11, 1, 0, 0, 0]
  let entries = [UInt8](repeating: 1, count: 1_000_000)
  #expect(try functions(abbrev: abbrev, entries: entries).isEmpty)
}

/// A range list's base address selector is the address size's all-ones value, which no size past 8 has.
@Test func anAddressSizeNoMachineHasIsRefused() {
  #expect(throws: ParseError.self) {
    try functions(abbrev: [1, 0x11, 1, 0, 0, 0], entries: [1, 0], addressSize: 9)
  }
}

/// Extended numbering takes the section count from section 0's size, which the file may set to anything.
@Test func aSectionCountPastTheFileIsRefused() {
  // a 64-bit little-endian ELF header with no program headers, no section count and its section headers at 64
  var bytes: [UInt8] = [0x7f, 0x45, 0x4c, 0x46, 2, 1, 1] + [UInt8](repeating: 0, count: 9)
  bytes += littleEndian(UInt16(3)) + littleEndian(UInt16(183)) + littleEndian(UInt32(1))
  bytes += littleEndian(UInt64(0)) + littleEndian(UInt64(0)) + littleEndian(UInt64(64))
  bytes += littleEndian(UInt32(0)) + littleEndian(UInt16(64)) + littleEndian(UInt16(56))
  bytes += littleEndian(UInt16(0)) + littleEndian(UInt16(64)) + littleEndian(UInt16(0))
  bytes += littleEndian(UInt16(0))
  // section 0: name, type 0, flags, address, offset, then its size, the section count
  bytes += [UInt8](repeating: 0, count: 32) + littleEndian(UInt64(Int.max))
  bytes += [UInt8](repeating: 0, count: 24)
  #expect(throws: SymbolFileError.self) { try open(bytes, debugID: "") }
}

/// The header's string table index is checked against the header's count, which extended numbering replaces.
@Test func aStringTableIndexPastTheExtendedCountIsRefused() {
  var bytes: [UInt8] = [0x7f, 0x45, 0x4c, 0x46, 2, 1, 1] + [UInt8](repeating: 0, count: 9)
  bytes += littleEndian(UInt16(3)) + littleEndian(UInt16(183)) + littleEndian(UInt32(1))
  bytes += littleEndian(UInt64(0)) + littleEndian(UInt64(0)) + littleEndian(UInt64(64))
  bytes += littleEndian(UInt32(0)) + littleEndian(UInt16(64)) + littleEndian(UInt16(56))
  bytes += littleEndian(UInt16(0)) + littleEndian(UInt16(64)) + littleEndian(UInt16(0))
  bytes += littleEndian(UInt16(0xff10))
  // section 0 gives 0xff00 sections, all of them there and empty
  bytes += [UInt8](repeating: 0, count: 32) + littleEndian(UInt64(0xff00))
  bytes += [UInt8](repeating: 0, count: 24 + 64 * (0xff00 - 1))
  #expect(throws: SymbolFileError.self) { try open(bytes, debugID: "") }
}

@Test func deeplyInlinedCallsAreBuiltAndLookedUpWithoutRecursing() throws {
  let depth = 100_000
  var builder = FunctionBuilder(
    name: "f", language: .c, address: 0x1000, size: UInt64(2 * depth + 2))
  // each call starts a byte after its caller and ends a byte before it
  for d in 0..<depth {
    builder.addInlinee(
      Inlinee(
        depth: d, name: "g\(d)", language: .c, address: 0x1001 + UInt64(d),
        size: UInt64(2 * (depth - d)), callFile: "a.c", callLine: UInt64(d)))
  }
  builder.addLine(LineInfo(address: 0x1000 + UInt64(depth), size: 1, file: "a.c", line: 1))
  var budget = WorkBudget(reading: depth)
  let map = try LocationMap(
    functions: [try builder.build(budget: &budget)], symbols: [], budget: &budget)
  let names = try map.locations(at: 0x1000 + UInt64(depth), budget: &budget).map(\.function.name)
  #expect(names.count == depth + 1)
  #expect(names.first == "g\(depth - 1)")
  #expect(names.last == "f")
}

/// Which reference the chain is made of, and so which bound it meets.
enum ReferenceChain: CaseIterable, Sendable {
  /// DW_AT_specification, which only the name follows: the name is at the chain's end.
  case specification
  /// DW_AT_abstract_origin, which the language follows past the name: the name is at the first link.
  case abstractOrigin
}

/// A function whose chain is `links` references long, `maxResolveFunctionDepth` accepted and one more refused.
@Test(
  arguments: ReferenceChain.allCases, [maxResolveFunctionDepth, maxResolveFunctionDepth + 1])
func aChainOfReferencesPastItsBoundIsRefused(_ chain: ReferenceChain, _ links: Int) throws {
  let reference: UInt8 = chain == .specification ? 0x47 : 0x31
  let abbrev: [UInt8] = [
    // 1: DW_TAG_compile_unit with children
    1, 0x11, 1, 0, 0,
    // 2: DW_TAG_subprogram: DW_AT_low_pc (addr), DW_AT_high_pc (data4), the reference (ref4)
    2, 0x2e, 0, 0x11, 0x01, 0x12, 0x06, reference, 0x13, 0, 0,
    // 3: DW_TAG_subprogram: the reference (ref4)
    3, 0x2e, 0, reference, 0x13, 0, 0,
    // 4: DW_TAG_subprogram: DW_AT_name (string)
    4, 0x2e, 0, 0x03, 0x08, 0, 0,
    // 5: DW_TAG_subprogram: DW_AT_name (string), the reference (ref4)
    5, 0x2e, 0, 0x03, 0x08, reference, 0x13, 0, 0,
    0,
  ]
  let name = Array("f".utf8) + [0]
  // the function refers to the first link, each link to the next, the last link to an entry with the name
  let linkAbbreviations: [UInt8] = (1..<links).map { $0 == 1 && chain == .abstractOrigin ? 5 : 3 }
  // the unit's header takes 11 bytes, its root 1, the function 17
  var offsets: [UInt32] = []
  var offset = UInt32(11 + 1 + 17)
  for abbreviation in linkAbbreviations {
    offsets.append(offset)
    offset += abbreviation == 5 ? UInt32(1 + name.count + 4) : 5
  }
  offsets.append(offset)
  var entries: [UInt8] = [1, 2] + littleEndian(UInt64(0x1000)) + littleEndian(UInt32(0x10))
  entries += littleEndian(offsets[0])
  for (abbreviation, next) in zip(linkAbbreviations, offsets.dropFirst()) {
    entries += [abbreviation] + (abbreviation == 5 ? name : []) + littleEndian(next)
  }
  entries += [4] + name + [0]
  if links > maxResolveFunctionDepth {
    #expect(throws: ParseError.self) { try functions(abbrev: abbrev, entries: entries) }
  } else {
    let named = try functions(abbrev: abbrev, entries: entries)
    #expect(named.map { $0.nodes[FunctionTree.root].name } == ["f"])
  }
}

/// Slices that share their bytes would each be copied out: a few MB could ask for GBs.
@Test func universalSlicesAreFewAndApart() throws {
  func universal(_ slices: [(start: UInt32, size: UInt32)], bytes: Int) -> [UInt8] {
    var data =
      littleEndian(UInt32(0xcafe_babe).byteSwapped)
      + littleEndian(UInt32(slices.count).byteSwapped)
    for slice in slices {
      data +=
        [UInt8](repeating: 0, count: 8) + littleEndian(slice.start.byteSwapped)
        + littleEndian(slice.size.byteSwapped) + [0, 0, 0, 0]
    }
    return data + [UInt8](repeating: 0, count: bytes)
  }
  var budget = WorkBudget(reading: 0)
  #expect(throws: SymbolFileError.self) {
    try universalSlices(
      universal(Array(repeating: (4_096, 16), count: 65), bytes: 8_192), budget: &budget)
  }
  let shared = universal([(4_096, 64), (4_096, 64), (4_160, 64)], bytes: 8_192)
  let reasons = try universalSlices(shared, budget: &budget).map { slice -> String in
    guard case .failure(let error) = slice else { return "parsed" }
    return error.description
  }
  #expect(reasons.count == 3)
  #expect(!reasons[0].contains("overlaps"))
  #expect(reasons[1].contains("overlaps"))
  #expect(!reasons[2].contains("overlaps"))
}

/// Each compressed section is held to the bound before it is inflated, and so are a file's together.
@Test func compressedSectionsAreBoundTogether() throws {
  func elf(claiming sizes: [UInt64]) -> [UInt8] {
    let count = sizes.count + 1
    var bytes: [UInt8] = [0x7f, 0x45, 0x4c, 0x46, 2, 1, 1] + [UInt8](repeating: 0, count: 9)
    bytes += littleEndian(UInt16(1)) + littleEndian(UInt16(183)) + littleEndian(UInt32(1))
    bytes += littleEndian(UInt64(0)) + littleEndian(UInt64(0)) + littleEndian(UInt64(64))
    bytes += littleEndian(UInt32(0)) + littleEndian(UInt16(64)) + littleEndian(UInt16(56))
    bytes += littleEndian(UInt16(0)) + littleEndian(UInt16(64)) + littleEndian(UInt16(count))
    bytes += littleEndian(UInt16(0))
    bytes += [UInt8](repeating: 0, count: 64)
    let headers = 64 + 64 * count
    for index in sizes.indices {
      // name, PROGBITS, SHF_COMPRESSED, address, offset, size, link, info, alignment, entry size
      bytes += littleEndian(UInt32(0)) + littleEndian(UInt32(1)) + littleEndian(UInt64(0x800))
      bytes += littleEndian(UInt64(0)) + littleEndian(UInt64(headers + 24 * index))
      bytes += littleEndian(UInt64(24)) + [UInt8](repeating: 0, count: 24)
    }
    for size in sizes {
      // ELFCOMPRESS_ZSTD, reserved, the inflated size, alignment
      bytes +=
        littleEndian(UInt32(2)) + littleEndian(UInt32(0)) + littleEndian(size)
        + littleEndian(UInt64(1))
    }
    return bytes
  }
  var budget = WorkBudget(bytes: .max, steps: .max)
  #expect(throws: Never.self) { try ELFFile(elf(claiming: [600 << 20]), budget: &budget) }
  #expect(throws: ParseError.self) {
    try ELFFile(elf(claiming: [600 << 20, 600 << 20]), budget: &budget)
  }
}

/// Units pointing into one another's abbreviation tables would each read to the section's end.
@Test func abbreviationTablesAreReadOnce() throws {
  func unit(abbreviationOffset: UInt32) -> [UInt8] {
    littleEndian(UInt32(2 + 4 + 1 + 1)) + [4, 0] + littleEndian(abbreviationOffset) + [8, 0]
  }
  var sections = DWARFSections()
  // abbreviations 1 and 2, then the end; the second table starts at abbreviation 2
  sections.abbrev = [1, 0x11, 0, 0, 0, 2, 0x11, 0, 0, 0, 0]
  sections.info = unit(abbreviationOffset: 0) + unit(abbreviationOffset: 0)
  var budget = WorkBudget(reading: 0)
  #expect(throws: Never.self) { try DWARF(sections, budget: &budget) }
  sections.info = unit(abbreviationOffset: 0) + unit(abbreviationOffset: 5)
  #expect(throws: ParseError.self) { try DWARF(sections, budget: &budget) }
}
