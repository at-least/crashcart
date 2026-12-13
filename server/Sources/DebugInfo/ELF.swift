// Copyright 2009 The Go Authors. All rights reserved. BSD-3-Clause (THIRD_PARTY_NOTICES.md).
// Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; MIT (THIRD_PARTY_NOTICES.md).

import Budget

enum ELFMachine {
  static let i386: UInt16 = 3
  static let mips: UInt16 = 8
  static let mipsRS3LE: UInt16 = 10
  static let ppc: UInt16 = 20
  static let ppc64: UInt16 = 21
  static let arm: UInt16 = 40
  static let amd64: UInt16 = 62
  static let aarch64: UInt16 = 183
}

enum ELFFileType {
  static let relocatable: UInt16 = 1
  static let executable: UInt16 = 2
}

private enum SectionType {
  static let symbolTable: UInt32 = 2
  static let stringTable: UInt32 = 3
  static let relocationsWithAddends: UInt32 = 4
  static let noBits: UInt32 = 8
  static let note: UInt32 = 7
  static let relocations: UInt32 = 9
  static let dynamicSymbols: UInt32 = 11
}

private enum SectionFlag {
  static let executable: UInt64 = 0x4
  static let compressed: UInt64 = 0x800
}

private enum CompressionType {
  static let zlib: UInt32 = 1
  static let zstd: UInt32 = 2
}

private enum RelocationType {
  static let aarch64Abs64: UInt64 = 257
  static let aarch64Abs32: UInt64 = 258
  static let amd64Abs64: UInt64 = 1
  static let amd64Abs32: UInt64 = 10
  static let armAbs32: UInt64 = 2
  static let i386Abs32: UInt64 = 1
}

private let programTypeLoad: UInt32 = 1
/// The longest name of a section DWARFSections keeps, compressed.
private let maxDWARFSectionName =
  ".zdebug_".utf8.count + (DWARFSections.kept.map(\.utf8.count).max() ?? 0)
/// NT_GNU_BUILD_ID
private let gnuBuildIDNote: UInt32 = 3
private let symbolTypeFunction: UInt8 = 2
/// SHN_LORESERVE: a section index at or past it names no section.
private let reservedSectionIndexes: UInt16 = 0xff00

struct ELFFile {
  struct Section {
    /// Nil where the file has no section name table.
    var name: String?
    let type: UInt32
    let flags: UInt64
    let offset: UInt64
    let fileSize: UInt64
    let link: UInt32
    let info: UInt32
    var compression: Compression?
  }

  /// An unsupported compression is refused only when the section is read.
  enum Compression {
    case supported(SectionCompression, inflatedSize: UInt64, headerSize: Int)
    case unsupported(type: UInt32)
  }

  let bytes: [UInt8]
  let order: ByteOrder
  let is64: Bool
  let fileType: UInt16
  let machine: UInt16
  /// The virtual address of the first loadable segment; nil in a file with none, such as an object file.
  let loadAddress: UInt64?
  let sections: [Section]

  init(_ bytes: [UInt8], budget: inout WorkBudget) throws(ParseError) {
    self.bytes = bytes
    guard bytes.count >= 16 else {
      throw ParseError("cannot read ELF identifier")
    }
    guard bytes.starts(with: [0x7f, UInt8(ascii: "E"), UInt8(ascii: "L"), UInt8(ascii: "F")]) else {
      throw ParseError("bad magic number")
    }
    switch bytes[4] {
    case 1: is64 = false
    case 2: is64 = true
    default: throw ParseError("unknown ELF class")
    }
    switch bytes[5] {
    case 1: order = .little
    case 2: order = .big
    default: throw ParseError("unknown ELF data encoding")
    }
    guard bytes[6] == 1 else {
      throw ParseError("unknown ELF version")
    }
    var header = ByteCursor(bytes, order: order, name: "ELF header", from: 16)
    let word = is64 ? 8 : 4
    fileType = try header.readUInt16()
    machine = try header.readUInt16()
    guard try header.readUInt32() == 1 else {
      throw ParseError("mismatched ELF version")
    }
    // the entry point
    try header.skip(word)
    let programsOffset = try header.readUInt(size: word)
    let sectionsOffset = try header.readUInt(size: word)
    // the flags and the header's size
    try header.skip(6)
    let programEntrySize = Int(try header.readUInt16())
    var programCount = Int(try header.readUInt16())
    let sectionEntrySize = Int(try header.readUInt16())
    var sectionCount = Int(try header.readUInt16())
    var namesIndex = Int(try header.readUInt16())

    guard Int64(bitPattern: sectionsOffset) >= 0 else {
      throw ParseError("invalid shoff")
    }
    guard Int64(bitPattern: programsOffset) >= 0 else {
      throw ParseError("invalid phoff")
    }
    if sectionsOffset == 0 && sectionCount != 0 {
      throw ParseError("invalid ELF shnum for shoff=0")
    }
    if sectionCount > 0 && namesIndex >= sectionCount {
      throw ParseError("invalid ELF shstrndx")
    }
    if programCount > 0 && programEntrySize < (is64 ? 56 : 32) {
      throw ParseError("invalid ELF phentsize")
    }

    // extended numbering: section 0 holds the counts that do not fit the header
    if sectionsOffset > 0 && (sectionCount == 0 || programCount == 0xffff) {
      var first = ByteCursor(
        bytes, order: order, name: "ELF section header",
        from: Int(min(sectionsOffset, UInt64(bytes.count))))
      try first.skip(4)
      let type = try first.readUInt32()
      try first.skip(word * 3)
      let size = try first.readUInt(size: word)
      let link = try first.readUInt32()
      let info = try first.readUInt32()
      guard type == 0 else {
        throw ParseError("invalid type of the initial section")
      }
      if sectionCount == 0 {
        guard size >= 0xff00, size <= Int.max else {
          throw ParseError("invalid ELF shnum contained in sh_size")
        }
        sectionCount = Int(size)
      }
      if programCount == 0xffff {
        guard info >= 0xffff else {
          throw ParseError("invalid ELF phnum contained in sh_info")
        }
        programCount = Int(info)
      }
      if namesIndex == 0xffff {
        namesIndex = Int(link)
        guard namesIndex >= 0xff00, namesIndex < sectionCount else {
          throw ParseError("invalid ELF shstrndx contained in sh_link")
        }
      }
    }

    // the header's index is checked against the header's count above, and section 0 may have changed the count
    if sectionCount > 0 && namesIndex >= sectionCount {
      throw ParseError("invalid ELF shstrndx")
    }

    loadAddress = try Self.loadAddress(
      try Self.table(
        bytes, at: programsOffset, count: programCount, entrySize: programEntrySize,
        budget: &budget),
      count: programCount, entrySize: programEntrySize, order: order, is64: is64, budget: &budget)

    if sectionCount > 0 && sectionEntrySize < (is64 ? 64 : 40) {
      throw ParseError("invalid ELF shentsize")
    }
    let sectionTable = try Self.table(
      bytes, at: sectionsOffset, count: sectionCount, entrySize: sectionEntrySize,
      budget: &budget)
    var sections: [Section] = []
    var nameOffsets: [Int] = []
    for i in 0..<sectionCount {
      try budget.draw()
      var r = ByteCursor(
        sectionTable, order: order, name: "ELF section header", from: i * sectionEntrySize,
        to: (i + 1) * sectionEntrySize)
      nameOffsets.append(Int(try r.readUInt32()))
      let type = try r.readUInt32()
      let flags = try r.readUInt(size: word)
      // the address
      try r.skip(word)
      let offset = try r.readUInt(size: word)
      let size = try r.readUInt(size: word)
      var section = Section(
        type: type, flags: flags, offset: offset, fileSize: size, link: try r.readUInt32(),
        info: try r.readUInt32())
      guard Int64(bitPattern: offset) >= 0 else {
        throw ParseError("invalid section offset")
      }
      guard Int64(bitPattern: size) >= 0 else {
        throw ParseError("invalid section size")
      }
      if flags & SectionFlag.compressed != 0 {
        section.compression = try Self.compression(
          bytes, at: offset, size: size, order: order, is64: is64)
      }
      sections.append(section)
    }
    if sectionCount > 0 && namesIndex != 0 {
      let names = sections[namesIndex]
      guard names.type == SectionType.stringTable else {
        throw ParseError("invalid ELF section name string table type")
      }
      var table = StringTable(
        try Self.data(of: names, in: bytes, budget: &budget)[...], unterminated: .refused)
      for i in sections.indices {
        try budget.draw()
        guard let name = try table.string(at: nameOffsets[i], budget: &budget) else {
          throw ParseError("bad section name index")
        }
        sections[i].name = name
      }
    }
    // each section is held to the bound, and so are they together, as the DWARF sections are held at once
    // bounded: a turn a section, each drawn when the section headers were read
    let inflated = sections.reduce(UInt64(0)) { total, section in
      guard case .supported(_, let size, _) = section.compression else { return total }
      let (sum, overflow) = total.addingReportingOverflow(size)
      return overflow ? .max : sum
    }
    guard inflated <= UInt64(maxInflatedSectionBytes) else {
      throw ParseError(
        "compressed sections claim \(inflated) bytes together, past \(maxInflatedSectionBytes)")
    }
    self.sections = sections
  }

  private static func loadAddress(
    _ table: [UInt8], count: Int, entrySize: Int, order: ByteOrder, is64: Bool,
    budget: inout WorkBudget
  ) throws(ParseError) -> UInt64? {
    var loadAddress: UInt64?
    for i in 0..<count {
      try budget.draw()
      var r = ByteCursor(
        table, order: order, name: "ELF program header", from: i * entrySize,
        to: (i + 1) * entrySize)
      let type = try r.readUInt32()
      let fileOffset: UInt64
      let virtualAddress: UInt64
      let fileSize: UInt64
      if is64 {
        // the flags
        try r.skip(4)
        fileOffset = try r.readUInt64()
        virtualAddress = try r.readUInt64()
        // the physical address
        try r.skip(8)
        fileSize = try r.readUInt64()
      } else {
        fileOffset = UInt64(try r.readUInt32())
        virtualAddress = UInt64(try r.readUInt32())
        try r.skip(4)
        fileSize = UInt64(try r.readUInt32())
      }
      guard Int64(bitPattern: fileOffset) >= 0 else {
        throw ParseError("invalid program header offset")
      }
      guard Int64(bitPattern: fileSize) >= 0 else {
        throw ParseError("invalid program header file size")
      }
      if type == programTypeLoad && loadAddress == nil {
        loadAddress = virtualAddress
      }
    }
    return loadAddress
  }

  private static func compression(
    _ bytes: [UInt8], at offset: UInt64, size: UInt64, order: ByteOrder, is64: Bool
  ) throws(ParseError) -> Compression {
    let headerSize = is64 ? 24 : 12
    guard size >= UInt64(headerSize), offset + size <= bytes.count else {
      throw ParseError("unexpected EOF")
    }
    var h = ByteCursor(
      bytes, order: order, name: "ELF compression header", from: Int(offset),
      to: Int(offset) + headerSize)
    let type = try h.readUInt32()
    if is64 {
      // reserved
      try h.skip(4)
    }
    let inflatedSize = try h.readUInt(size: is64 ? 8 : 4)
    switch type {
    case CompressionType.zlib:
      return .supported(.zlib, inflatedSize: inflatedSize, headerSize: headerSize)
    case CompressionType.zstd:
      return .supported(.zstd, inflatedSize: inflatedSize, headerSize: headerSize)
    default:
      return .unsupported(type: type)
    }
  }

  private static func table(
    _ bytes: [UInt8], at offset: UInt64, count: Int, entrySize: Int, budget: inout WorkBudget
  ) throws(ParseError) -> [UInt8] {
    let (size, overflow) = UInt64(count).multipliedReportingOverflow(by: UInt64(entrySize))
    guard !overflow, offset <= bytes.count, size <= UInt64(bytes.count) - offset else {
      throw ParseError("unexpected EOF")
    }
    try budget.draw(bytes: Int(size))
    return Array(bytes[Int(offset)..<Int(offset + size)])
  }

  /// A .zdebug section (GNU's older compression) is refused: no toolchain in use writes one.
  private static func data(of section: Section, in bytes: [UInt8], budget: inout WorkBudget)
    throws(ParseError) -> [UInt8]
  {
    let name = section.name ?? "without a name"
    if section.type == SectionType.noBits {
      guard section.fileSize == 0 else {
        throw ParseError("section \(name) has no data in the file")
      }
      return []
    }
    guard section.offset <= bytes.count, section.fileSize <= UInt64(bytes.count) - section.offset
    else {
      throw ParseError("unexpected EOF")
    }
    switch section.compression {
    case .supported(let compression, let inflatedSize, let headerSize):
      let compressed = bytes[
        (Int(section.offset) + headerSize)..<Int(section.offset + section.fileSize)]
      return try inflate(compressed, compression, size: inflatedSize, budget: &budget)
    case .unsupported(let type):
      throw ParseError("section \(name) has unsupported compression type \(type)")
    case nil:
      break
    }
    try budget.draw(bytes: Int(section.fileSize))
    let data = Array(bytes[Int(section.offset)..<Int(section.offset + section.fileSize)])
    if section.name?.utf8.starts(with: ".zdebug".utf8) == true && data.starts(with: "ZLIB".utf8) {
      throw ParseError("compressed section \(name) is not read")
    }
    return data
  }

  func data(of section: Section, budget: inout WorkBudget) throws(ParseError) -> [UInt8] {
    try Self.data(of: section, in: bytes, budget: &budget)
  }

  /// The first section named `.<name>` or `.z<name>` with data in the file decides.
  func hasSection(_ name: String, budget: inout WorkBudget) throws(ParseError) -> Bool {
    for section in sections {
      try budget.draw()
      guard section.type != SectionType.noBits && section.offset != 0 else {
        continue
      }
      guard let sectionName = section.name?.utf8 else {
        continue
      }
      let rest: Substring.UTF8View
      if sectionName.starts(with: ".z".utf8) {
        rest = sectionName.dropFirst(2)
      } else if sectionName.starts(with: ".".utf8) {
        rest = sectionName.dropFirst(1)
      } else {
        continue
      }
      if rest.elementsEqual(name.utf8) {
        let (end, overflow) = section.offset.addingReportingOverflow(section.fileSize)
        return !overflow && end <= bytes.count
      }
    }
    return false
  }

  /// The GNU build id of the first note section that holds one; nil in a file linked without --build-id.
  func buildID(budget: inout WorkBudget) throws(ParseError) -> [UInt8]? {
    for section in sections {
      try budget.draw()
      guard section.type == SectionType.note else {
        continue
      }
      var notes = ByteCursor(try data(of: section, budget: &budget), order: order, name: "ELF note")
      while notes.remaining > 0 {
        try budget.draw()
        let nameSize = Int(try notes.readUInt32())
        let descriptionSize = Int(try notes.readUInt32())
        let type = try notes.readUInt32()
        let name = try notes.readBytes(nameSize)
        try notes.skip(min(notes.remaining, (4 - nameSize % 4) % 4))
        let description = try notes.readBytes(descriptionSize)
        try notes.skip(min(notes.remaining, (4 - descriptionSize % 4) % 4))
        if type == gnuBuildIDNote && name.elementsEqual("GNU\0".utf8) {
          return Array(description)
        }
      }
    }
    return nil
  }

  func functionSymbols(above loadAddress: UInt64, budget: inout WorkBudget) throws(ParseError)
    -> [Symbol]
  {
    var out: [Symbol] = []
    // bounded: the two kinds of symbol table
    for type in [SectionType.symbolTable, SectionType.dynamicSymbols] {
      guard let table = sections.first(where: { $0.type == type }) else {
        continue
      }
      let data: [UInt8]
      do throws(ParseError) {
        data = try self.data(of: table, budget: &budget)
      } catch {
        throw error.within("read ELF symbols: cannot load symbol section")
      }
      if data.isEmpty {
        continue
      }
      let entrySize = is64 ? 24 : 16
      guard data.count % entrySize == 0 else {
        throw ParseError(
          "read ELF symbols: length of symbol section is not a multiple of \(is64 ? "Sym64Size" : "Sym32Size")"
        )
      }
      guard table.link > 0, table.link < sections.count else {
        throw ParseError(
          "read ELF symbols: cannot load string table section: section has invalid string table link"
        )
      }
      var strings: StringTable
      do throws(ParseError) {
        strings = StringTable(
          try self.data(of: sections[Int(table.link)], budget: &budget)[...],
          unterminated: .refused)
      } catch {
        throw error.within("read ELF symbols: cannot load string table section")
      }
      // the first entry is all zeros
      var r = ByteCursor(data, order: order, name: "ELF symbol table", from: entrySize)
      while r.remaining > 0 {
        try budget.draw()
        let nameOffset = Int(try r.readUInt32())
        let value: UInt64
        let size: UInt64
        let info: UInt8
        let sectionIndex: UInt16
        if is64 {
          info = try r.readUInt8()
          try r.skip(1)
          sectionIndex = try r.readUInt16()
          value = try r.readUInt64()
          size = try r.readUInt64()
        } else {
          value = UInt64(try r.readUInt32())
          size = UInt64(try r.readUInt32())
          info = try r.readUInt8()
          try r.skip(1)
          sectionIndex = try r.readUInt16()
        }
        guard info & 0xf == symbolTypeFunction, value >= loadAddress else {
          continue
        }
        guard sectionIndex != 0, Int(sectionIndex) < sections.count,
          sections[Int(sectionIndex)].flags & SectionFlag.executable != 0
        else {
          continue
        }
        guard let name = try strings.string(at: nameOffset, budget: &budget) else {
          throw ParseError("read ELF symbols: a symbol's name lies outside the string table")
        }
        out.append(
          Symbol(
            name: name, nameKey: Int(table.link) << 32 | nameOffset, address: value - loadAddress,
            size: size, isExternal: info >> 4 != 0))
      }
    }
    return out
  }

  /// Of sections of one DWARF name, the last is read, and each section's relocations apply to it once.
  func dwarfSections(budget: inout WorkBudget) throws(ParseError) -> DWARFSections {
    // lookup: the index of the last section of each DWARF name
    var lastOfName: [String: Int] = [:]
    // lookup: the relocation sections of a section, found by its index
    var relocationsOf: [Int: [Int]] = [:]
    for (i, section) in sections.enumerated() {
      try budget.draw()
      if let name = dwarfName(of: section) {
        lastOfName[name] = i
      }
      if section.type == SectionType.relocationsWithAddends
        || section.type == SectionType.relocations
      {
        relocationsOf[Int(section.info), default: []].append(i)
      }
    }
    var dwarf = DWARFSections()
    var symbols: [RelocationSymbol]?
    for (i, section) in sections.enumerated() {
      try budget.draw()
      guard let name = dwarfName(of: section), lastOfName[name] == i else {
        continue
      }
      var data = try self.data(of: section, budget: &budget)
      if fileType != ELFFileType.executable {
        for relocations in relocationsOf[i] ?? [] {
          try budget.draw()
          let table: [RelocationSymbol]
          if let symbols {
            table = symbols
          } else {
            table = try relocationSymbols(budget: &budget)
            symbols = table
          }
          try applyRelocations(
            &data, try self.data(of: sections[relocations], budget: &budget), symbols: table,
            budget: &budget)
        }
      }
      dwarf.store(data, as: name)
    }
    return dwarf
  }

  /// The name after `.debug_` or `.zdebug_`; nil for any other section, and for a name longer than any DWARF
  /// section's, which many sections of a crafted file may share.
  private func dwarfName(of section: Section) -> String? {
    guard let name = section.name, name.utf8.count <= maxDWARFSectionName else {
      return nil
    }
    let prefixLength: Int
    if name.utf8.starts(with: ".debug_".utf8) {
      prefixLength = 7
    } else if name.utf8.starts(with: ".zdebug_".utf8) {
      prefixLength = 8
    } else {
      return nil
    }
    return String(decoding: name.utf8.dropFirst(prefixLength), as: UTF8.self)
  }

  private struct RelocationSymbol {
    let value: UInt64
    let sectionIndex: UInt16
  }

  /// Every symbol but the first, which is all zeros.
  private func relocationSymbols(budget: inout WorkBudget) throws(ParseError)
    -> [RelocationSymbol]
  {
    guard let table = sections.first(where: { $0.type == SectionType.symbolTable }) else {
      throw ParseError("no symbol section")
    }
    let data = try self.data(of: table, budget: &budget)
    let entrySize = is64 ? 24 : 16
    guard data.count % entrySize == 0 else {
      throw ParseError(
        "length of symbol section is not a multiple of \(is64 ? "Sym64Size" : "Sym32Size")")
    }
    var out: [RelocationSymbol] = []
    try budget.draw(bytes: data.count / entrySize * MemoryLayout<RelocationSymbol>.stride)
    out.reserveCapacity(data.count / entrySize)
    var r = ByteCursor(
      data, order: order, name: "ELF symbol table", from: min(entrySize, data.count))
    while r.remaining > 0 {
      try budget.draw()
      // the name
      try r.skip(4)
      if is64 {
        // the type and the visibility
        try r.skip(2)
        let sectionIndex = try r.readUInt16()
        let value = try r.readUInt64()
        try r.skip(8)
        out.append(RelocationSymbol(value: value, sectionIndex: sectionIndex))
      } else {
        let value = UInt64(try r.readUInt32())
        try r.skip(6)
        let sectionIndex = try r.readUInt16()
        out.append(RelocationSymbol(value: value, sectionIndex: sectionIndex))
      }
    }
    return out
  }

  private enum RelocationWrite {
    /// RELA: the value plus the entry's addend replaces what the bytes hold.
    case value(width: Int)
    /// REL: the value is added to what the bytes hold.
    case addition(width: Int)
  }

  /// Only the machines Android's NDK builds for; another machine's relocations are refused.
  private func applyRelocations(
    _ section: inout [UInt8], _ relocations: [UInt8], symbols: [RelocationSymbol],
    budget: inout WorkBudget
  ) throws(ParseError) {
    let entrySize: Int
    switch (is64, machine) {
    case (true, ELFMachine.aarch64), (true, ELFMachine.amd64):
      entrySize = 24
    case (false, ELFMachine.arm), (false, ELFMachine.i386):
      entrySize = 8
    default:
      throw ParseError("applyRelocations: not implemented for machine \(machine)")
    }
    guard relocations.count % entrySize == 0 else {
      throw ParseError("length of relocation section is not a multiple of \(entrySize)")
    }
    var r = ByteCursor(relocations, order: order, name: "ELF relocations")
    while r.remaining > 0 {
      try budget.draw()
      let offset: UInt64
      let symbolNumber: UInt64
      let type: UInt64
      var addend: UInt64 = 0
      if is64 {
        offset = try r.readUInt64()
        let info = try r.readUInt64()
        addend = try r.readUInt64()
        (symbolNumber, type) = (info >> 32, info & 0xffff)
      } else {
        offset = UInt64(try r.readUInt32())
        let info = UInt64(try r.readUInt32())
        (symbolNumber, type) = (info >> 8, info & 0xff)
      }
      guard symbolNumber != 0, symbolNumber <= UInt64(symbols.count) else {
        continue
      }
      let symbol = symbols[Int(symbolNumber - 1)]
      // SHN_UNDEF, or a reserved index naming no section
      guard symbol.sectionIndex != 0, symbol.sectionIndex < reservedSectionIndexes else {
        continue
      }
      guard let write = Self.relocationWrite(machine: machine, type: type) else {
        continue
      }
      switch write {
      case .value(let width):
        put(symbol.value &+ addend, width: width, into: &section, at: offset)
      case .addition(let width):
        add(symbol.value, width: width, into: &section, at: offset)
      }
    }
  }

  /// Nil for a relocation type that debug sections do not use.
  private static func relocationWrite(machine: UInt16, type: UInt64) -> RelocationWrite? {
    switch (machine, type) {
    case (ELFMachine.aarch64, RelocationType.aarch64Abs64),
      (ELFMachine.amd64, RelocationType.amd64Abs64):
      .value(width: 8)
    case (ELFMachine.aarch64, RelocationType.aarch64Abs32),
      (ELFMachine.amd64, RelocationType.amd64Abs32):
      .value(width: 4)
    case (ELFMachine.arm, RelocationType.armAbs32), (ELFMachine.i386, RelocationType.i386Abs32):
      .addition(width: 4)
    default: nil
    }
  }

  /// A write reaching past the section is left out.
  private func put(_ value: UInt64, width: Int, into data: inout [UInt8], at start: UInt64) {
    guard start <= UInt64(data.count), UInt64(width) <= UInt64(data.count) - start else {
      return
    }
    let at = Int(start)
    // bounded: at most 8 bytes
    for i in 0..<width {
      let shift = order == .little ? 8 * i : 8 * (width - 1 - i)
      data[at + i] = UInt8(truncatingIfNeeded: value >> shift)
    }
  }

  private func add(_ value: UInt64, width: Int, into data: inout [UInt8], at start: UInt64) {
    guard start <= UInt64(data.count), UInt64(width) <= UInt64(data.count) - start else {
      return
    }
    var current: UInt64 = 0
    // bounded: at most 8 bytes
    for i in 0..<width {
      let shift = order == .little ? 8 * i : 8 * (width - 1 - i)
      current |= UInt64(data[Int(start) + i]) << shift
    }
    put(value &+ current, width: width, into: &data, at: start)
  }
}
