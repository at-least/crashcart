// Copyright 2009 The Go Authors. All rights reserved. BSD-3-Clause (THIRD_PARTY_NOTICES.md).
// Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; MIT (THIRD_PARTY_NOTICES.md).

import Budget

enum MachOCPU {
  static let arm: UInt32 = 12
  static let powerPC: UInt32 = 18
  static let arm64: UInt32 = 0x0100_000c
  static let arm64ILP32: UInt32 = 0x0200_000c
  static let powerPC64: UInt32 = 0x0100_0012
}

enum MachOFileType {
  static let object: UInt32 = 1
}

private enum LoadCommand {
  static let segment: UInt32 = 0x1
  static let symbolTable: UInt32 = 0x2
  static let loadDylib: UInt32 = 0xc
  static let dynamicSymbolTable: UInt32 = 0xb
  static let segment64: UInt32 = 0x19
  static let uuid: UInt32 = 0x1b
  static let rpath: UInt32 = 0x8000_001c
}

private enum SymbolType {
  /// N_STAB: a debugger's entry, no symbol.
  static let debuggerMask: UInt8 = 0xe0
  static let typeMask: UInt8 = 0x0e
  /// N_SECT: defined in the section n_sect names.
  static let definedInSection: UInt8 = 0x0e
  /// N_EXT
  static let external: UInt8 = 0x01
}

struct MachOFile {
  struct Section {
    let name: String
    let segment: String
    let address: UInt64
    let size: UInt64
    let offset: UInt32
  }

  struct Segment {
    let name: String
    let address: UInt64
  }

  struct SymbolEntry {
    /// As a function is named: the string table's, a leading "_" dropped but before a "__hidden#" name.
    let name: String
    /// Where the name lies in the string table.
    let nameOffset: Int
    let type: UInt8
    let section: UInt8
    let value: UInt64
  }

  let bytes: [UInt8]
  let cpu: UInt32
  let fileType: UInt32
  /// From LC_UUID, as a debug id is written; nil in a file without one.
  let uuid: String?
  let segments: [Segment]
  /// In load command order: a symbol's n_sect counts from 1 through them.
  let sections: [Section]
  let symbols: [SymbolEntry]?

  init(_ bytes: [UInt8], budget: inout WorkBudget) throws(ParseError) {
    self.bytes = bytes
    guard bytes.count >= 4 else {
      throw ParseError("unexpected EOF")
    }
    let magicBE =
      UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
    let magicLE =
      UInt32(bytes[3]) << 24 | UInt32(bytes[2]) << 16 | UInt32(bytes[1]) << 8 | UInt32(bytes[0])
    let order: ByteOrder
    let magic: UInt32
    // MH_MAGIC, and MH_MAGIC_64 one more
    switch 0xfeed_face as UInt32 {
    case magicBE & ~1:
      order = .big
      magic = magicBE
    case magicLE & ~1:
      order = .little
      magic = magicLE
    default:
      throw ParseError("invalid magic number in record at byte 0x0")
    }
    let is64 = magic == 0xfeed_facf
    var header = ByteCursor(bytes, order: order, name: "Mach-O header", from: 4)
    cpu = try header.readUInt32()
    // the CPU subtype
    try header.skip(4)
    fileType = try header.readUInt32()
    let commandCount = try header.readUInt32()
    let commandsSize = try header.readUInt32()
    let commandsStart = is64 ? 32 : 28
    guard commandsStart <= bytes.count, Int(commandsSize) <= bytes.count - commandsStart else {
      throw ParseError("unexpected EOF")
    }
    var rest = ByteCursor(
      bytes, order: order, name: "Mach-O load command", from: commandsStart,
      to: commandsStart + Int(commandsSize))
    var uuid: String?
    var segments: [Segment] = []
    var sections: [Section] = []
    var symbols: [SymbolEntry]?
    for _ in 0..<commandCount {
      try budget.draw()
      guard rest.remaining >= 8 else {
        throw ParseError("command block too small")
      }
      let start = rest.offset
      let command = try rest.readUInt32()
      let size = try rest.readUInt32()
      guard size >= 8, size - 8 <= rest.remaining else {
        throw ParseError("invalid command block size")
      }
      try rest.skip(Int(size) - 8)
      var r = ByteCursor(
        bytes, order: order, name: "Mach-O load command", from: start + 8, to: start + Int(size))
      switch command {
      case LoadCommand.rpath, LoadCommand.loadDylib:
        // the offset of the path or name in the command
        let nameOffset = try r.readUInt32()
        if command == LoadCommand.loadDylib {
          try r.skip(12)
        }
        guard nameOffset < size else {
          throw ParseError(
            command == LoadCommand.loadDylib
              ? "invalid name in dynamic library command" : "invalid path in rpath command")
        }
      case LoadCommand.symbolTable:
        symbols = try Self.symbolTable(
          bytes, order: order, is64: is64, command: &r, budget: &budget)
      case LoadCommand.dynamicSymbolTable:
        try Self.checkDynamicSymbolTable(&r, symbolCount: symbols?.count, fileSize: bytes.count)
      case LoadCommand.segment, LoadCommand.segment64:
        let (segment, segmentSections) = try Self.segment(
          &r, is64: command == LoadCommand.segment64, fileSize: bytes.count, budget: &budget)
        segments.append(segment)
        sections += segmentSections
      case LoadCommand.uuid where size >= 24 && uuid == nil:
        uuid = formatUUID(Array(try r.readBytes(16)))
      default:
        break
      }
    }
    self.uuid = uuid
    self.segments = segments
    self.sections = sections
    self.symbols = symbols
  }

  private static func checkDynamicSymbolTable(
    _ r: inout ByteCursor, symbolCount: Int?, fileSize: Int
  ) throws(ParseError) {
    try r.skip(16)
    let firstUndefined = try r.readUInt32()
    let undefinedCount = try r.readUInt32()
    try r.skip(24)
    let indirectOffset = try r.readUInt32()
    let indirectCount = try r.readUInt32()
    try r.skip(16)
    guard let symbolCount else {
      throw ParseError("dynamic symbol table seen before any ordinary symbol table")
    }
    guard UInt64(firstUndefined) + UInt64(undefinedCount) <= symbolCount else {
      throw ParseError(
        "undefined symbols in dynamic symbol table command reach past the symbol table")
    }
    guard UInt64(indirectOffset) + UInt64(indirectCount) * 4 <= fileSize else {
      throw ParseError("unexpected EOF")
    }
  }

  private static func segment(
    _ r: inout ByteCursor, is64: Bool, fileSize: Int, budget: inout WorkBudget
  ) throws(ParseError) -> (Segment, [Section]) {
    func readWord() throws(ParseError) -> UInt64 {
      is64 ? try r.readUInt64() : UInt64(try r.readUInt32())
    }
    let segment = Segment(name: fixedString(try r.readBytes(16)), address: try readWord())
    // the size in memory
    _ = try readWord()
    let fileOffset = try readWord()
    let fileSize = try readWord()
    // the protections
    try r.skip(8)
    let sectionCount = try r.readUInt32()
    // the flags
    try r.skip(4)
    var sections: [Section] = []
    for _ in 0..<sectionCount {
      try budget.draw()
      let section = Section(
        name: fixedString(try r.readBytes(16)), segment: fixedString(try r.readBytes(16)),
        address: try readWord(), size: try readWord(), offset: try r.readUInt32())
      // the alignment
      try r.skip(4)
      let relocationsOffset = try r.readUInt32()
      let relocationCount = try r.readUInt32()
      try r.skip(is64 ? 16 : 12)
      sections.append(section)
      guard
        relocationCount == 0
          || UInt64(relocationsOffset) + UInt64(relocationCount) * 8 <= fileSize
      else {
        throw ParseError("unexpected EOF")
      }
    }
    guard Int64(bitPattern: fileOffset) >= 0 else {
      throw ParseError("invalid section offset")
    }
    guard Int64(bitPattern: fileSize) >= 0 else {
      throw ParseError("invalid section file size")
    }
    return (segment, sections)
  }

  private static func symbolTable(
    _ bytes: [UInt8], order: ByteOrder, is64: Bool, command r: inout ByteCursor,
    budget: inout WorkBudget
  ) throws(ParseError) -> [SymbolEntry] {
    let symbolsOffset = Int(try r.readUInt32())
    let count = Int(try r.readUInt32())
    let stringsOffset = Int(try r.readUInt32())
    let stringsSize = Int(try r.readUInt32())
    let entrySize = is64 ? 16 : 12
    guard stringsOffset + stringsSize <= bytes.count,
      symbolsOffset + count * entrySize <= bytes.count
    else {
      throw ParseError("unexpected EOF")
    }
    var strings = StringTable(
      bytes[stringsOffset..<(stringsOffset + stringsSize)], unterminated: .runsToTheEnd)
    var entries = ByteCursor(
      bytes, order: order, name: "Mach-O symbol table", from: symbolsOffset,
      to: symbolsOffset + count * entrySize)
    var symbols: [SymbolEntry] = []
    try budget.draw(bytes: count * MemoryLayout<SymbolEntry>.stride)
    symbols.reserveCapacity(count)
    for _ in 0..<count {
      try budget.draw()
      let nameIndex = Int(try entries.readUInt32())
      let type = try entries.readUInt8()
      let section = try entries.readUInt8()
      // n_desc
      try entries.skip(2)
      let value = try is64 ? entries.readUInt64() : UInt64(entries.readUInt32())
      guard nameIndex < stringsSize,
        var name = try strings.string(at: nameIndex, budget: &budget)
      else {
        throw ParseError("invalid name in symbol table")
      }
      // the name without its "_" is the table's string one byte on, which the table decodes once too
      var nameOffset = nameIndex
      if name.utf8.first == UInt8(ascii: "_") && !name.utf8.starts(with: "__hidden#".utf8) {
        nameOffset += 1
        name = try strings.string(at: nameOffset, budget: &budget) ?? ""
      }
      symbols.append(
        SymbolEntry(
          name: name, nameOffset: nameOffset, type: type, section: section, value: value))
    }
    return symbols
  }

  /// The first section named __<name> decides, and dsymutil's phantom sections (offset 0) do not count.
  func hasSection(_ name: String, budget: inout WorkBudget) throws(ParseError) -> Bool {
    for section in sections {
      try budget.draw()
      guard section.name.utf8.starts(with: "__".utf8) else {
        continue
      }
      var sectionName = String(decoding: section.name.utf8.dropFirst(2), as: UTF8.self)
      if sectionName == "debug_str_offs" {
        sectionName = "debug_str_offsets"
      }
      if sectionName == name {
        return section.offset != 0
      }
    }
    return false
  }

  func functionSymbols(above vmaddr: UInt64, budget: inout WorkBudget) throws(ParseError)
    -> [Symbol]
  {
    var out: [Symbol] = []
    for entry in symbols ?? [] {
      try budget.draw()
      guard entry.value >= vmaddr, entry.type & SymbolType.debuggerMask == 0,
        entry.type & SymbolType.typeMask == SymbolType.definedInSection, entry.section != 0,
        Int(entry.section) <= sections.count
      else {
        continue
      }
      let section = sections[Int(entry.section) - 1]
      guard section.segment == "__TEXT", section.name == "__text" || section.name == "__stubs"
      else {
        continue
      }
      out.append(
        Symbol(
          name: entry.name, nameKey: entry.nameOffset, address: entry.value - vmaddr, size: nil,
          isExternal: entry.type & SymbolType.external != 0))
    }
    return out
  }

  /// Longer than the 16 bytes of a Mach-O section name.
  private static let truncatedDWARFNames = [
    "__debug_str_offsets", "__zdebug_line_str", "__zdebug_loclists", "__zdebug_pubnames",
    "__zdebug_pubtypes",
    "__zdebug_rnglists", "__zdebug_str_offsets",
  ]

  /// A section compressed with zlib ("ZLIB" and its size) is refused: no toolchain in use writes one. Of sections of
  /// one DWARF name, the last is read.
  func dwarfSections(budget: inout WorkBudget) throws(ParseError) -> DWARFSections {
    // lookup: the index of the last section of each DWARF name
    var lastOfName: [String: Int] = [:]
    for (i, section) in self.sections.enumerated() {
      try budget.draw()
      if let (name, _) = Self.dwarfName(of: section) {
        lastOfName[name] = i
      }
    }
    var sections = DWARFSections()
    for (i, section) in self.sections.enumerated() {
      try budget.draw()
      guard let (name, fullName) = Self.dwarfName(of: section), lastOfName[name] == i else {
        continue
      }
      let start = Int(section.offset)
      guard start <= bytes.count, section.size <= bytes.count - start else {
        throw ParseError("section \(fullName) reaches past the end of the file")
      }
      try budget.draw(bytes: Int(section.size))
      let data = Array(bytes[start..<(start + Int(section.size))])
      if data.starts(with: "ZLIB".utf8) {
        throw ParseError("compressed debug section \(fullName) is not read")
      }
      sections.store(data, as: name)
    }
    return sections
  }

  /// The name after `__debug_` or `__zdebug_`, and the section's whole name, untruncated; nil for another section.
  private static func dwarfName(of section: Section) -> (name: String, fullName: String)? {
    let prefixLength: Int
    if section.name.utf8.starts(with: "__debug_".utf8) {
      prefixLength = 8
    } else if section.name.utf8.starts(with: "__zdebug_".utf8) {
      prefixLength = 9
    } else {
      return nil
    }
    let fullName =
      truncatedDWARFNames.first { section.name.utf8.elementsEqual($0.utf8.prefix(16)) }
      ?? section.name
    return (String(decoding: fullName.utf8.dropFirst(prefixLength), as: UTF8.self), fullName)
  }
}

private func formatUUID(_ b: [UInt8]) -> String {
  "\(lowerHex(b[0..<4]))-\(lowerHex(b[4..<6]))-\(lowerHex(b[6..<8]))-\(lowerHex(b[8..<10]))-\(lowerHex(b[10..<16]))"
}

func lowerHex(_ bytes: some Sequence<UInt8>) -> String {
  bytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
}
