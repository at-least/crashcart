import CZlib

/// Inputs built to make a reader do more work than their size warrants, without a budget: allocations or loops that grow
/// with the square of their bytes. The readers' tests and ReaderFuzz read them.
public enum Crafted {
  /// A 64-bit arm64 dSYM whose `count` function symbols all name one string of `length` bytes.
  public static func machOSymbolNames(count: Int, length: Int) -> [UInt8] {
    let uuid: [UInt8] = [
      0x3a, 0xa4, 0x44, 0x74, 0xdc, 0x71, 0x3f, 0x3c, 0xad, 0xed, 0x94, 0xc8, 0xdb, 0x9f, 0xbb,
      0xbb,
    ]
    let uuidCommand = le32(0x1b) + le32(24) + uuid
    let text =
      name16("__text") + name16("__TEXT") + le64(0x1000) + le64(0x1000) + le32(0) + le32(0)
      + le32(0) + le32(0) + le32(0x8000_0400) + le32(0) + le32(0) + le32(0)
    let textSegment =
      le32(0x19) + le32(72 + 80) + name16("__TEXT") + le64(0) + le64(0x2000) + le64(0) + le64(0)
      + le32(5) + le32(5) + le32(1) + le32(0) + text
    let info =
      name16("__debug_info") + name16("__DWARF") + le64(0) + le64(16) + le32(32) + le32(0)
      + le32(0) + le32(0) + le32(0) + le32(0) + le32(0) + le32(0)
    let dwarfSegment =
      le32(0x19) + le32(72 + 80) + name16("__DWARF") + le64(0) + le64(0) + le64(0) + le64(0)
      + le32(0) + le32(0) + le32(1) + le32(0) + info
    let commandsSize = uuidCommand.count + textSegment.count + dwarfSegment.count + 24
    let symbolsOffset = 32 + commandsSize
    let stringsOffset = symbolsOffset + count * 16
    let symtab =
      le32(0x2) + le32(24) + le32(symbolsOffset) + le32(count) + le32(stringsOffset) + le32(length)
    let header =
      le32(0xfeed_facf) + le32(0x0100_000c) + le32(0) + le32(10) + le32(4) + le32(commandsSize)
      + le32(0) + le32(0)
    var bytes = header + uuidCommand + textSegment + dwarfSegment + symtab
    bytes.reserveCapacity(stringsOffset + length)
    for i in 0..<count {
      bytes += le32(0) + [0x0f, 1] + le16(0) + le64(0x1000 + i)
    }
    return bytes + [UInt8(ascii: "_")] + [UInt8](repeating: UInt8(ascii: "A"), count: length - 1)
  }

  /// A Mach-O dSYM whose `count` sections are all `__debug_line` over one region of `size` bytes.
  public static func machODuplicateDebugSections(count: Int, size: Int) -> [UInt8] {
    let uuid = [UInt8](repeating: 0x3a, count: 16)
    let uuidCommand = le32(0x1b) + le32(24) + uuid
    let commandsSize = 24 + 72 + 80 * (count + 1)
    let dataOffset = 32 + commandsSize
    func section(_ name: String, size: Int) -> [UInt8] {
      name16(name) + name16("__DWARF") + le64(0) + le64(size) + le32(dataOffset) + le32(0)
        + le32(0) + le32(0) + le32(0) + le32(0) + le32(0) + le32(0)
    }
    var segment =
      le32(0x19) + le32(72 + 80 * (count + 1)) + name16("__DWARF") + le64(0) + le64(0) + le64(0)
      + le64(0) + le32(0) + le32(0) + le32(count + 1) + le32(0) + section("__debug_info", size: 16)
    for _ in 0..<count {
      segment += section("__debug_line", size: size)
    }
    let header =
      le32(0xfeed_facf) + le32(0x0100_000c) + le32(0) + le32(10) + le32(2) + le32(commandsSize)
      + le32(0) + le32(0)
    return header + uuidCommand + segment + [UInt8](repeating: 0, count: size)
  }

  /// An ELF file of `count` sections, every one named by the one `length`-byte name of its name table; where `debug`
  /// says so, the name starts with ".debug_" and a `.debug_info` section has the DWARF read.
  public static func elfSectionNames(count: Int, length: Int, debug: Bool = false) -> [UInt8] {
    let prefix = debug ? Array(".debug_".utf8) : []
    let info = Array(".debug_info".utf8) + [0]
    let names =
      [0] + prefix + [UInt8](repeating: UInt8(ascii: "A"), count: length - prefix.count) + [0]
      + (debug ? info : [])
    let sectionsOffset = (64 + names.count + 7) & ~7
    let total = count + (debug ? 3 : 2)
    let extended = total >= 0xff00
    var headers = sectionHeader(
      name: 0, type: 0, offset: 0, size: extended ? total : 0, link: extended ? 1 : 0)
    headers += sectionHeader(name: 1, type: 3, offset: 64, size: names.count)
    if debug {
      headers += sectionHeader(name: names.count - info.count, type: 1, offset: 64, size: 0)
    }
    for _ in 0..<count {
      headers += sectionHeader(name: 1, type: 1, offset: 64, size: 0)
    }
    return elfHeader(
      sectionsOffset: sectionsOffset, sectionCount: extended ? 0 : total, namesIndex: 1)
      + names + [UInt8](repeating: 0, count: sectionsOffset - 64 - names.count) + headers
  }

  /// An ELF library whose `count` function symbols all name one string of `length` bytes; `atOneAddress` puts them
  /// all at one address, naming the string and its suffix a byte on in turn.
  public static func elfSymbolNames(count: Int, length: Int, atOneAddress: Bool = false) -> [UInt8]
  {
    let strings = [UInt8](repeating: UInt8(ascii: "A"), count: length - 1) + [0]
    var symbols = [UInt8](repeating: 0, count: 24)
    symbols.reserveCapacity(24 * (count + 1))
    for i in 0..<count {
      let name = atOneAddress ? i % 2 : 0
      let address = atOneAddress ? 0x10 : 0x10 + i
      symbols += le32(name) + [0x12, 0] + le16(1) + le64(address) + le64(4)
    }
    return elf(
      [
        ElfSection(name: ".text", type: 1, flags: 0x6, offset: 0, size: 16),
        ElfSection(name: ".debug_info", type: 1, offset: 0, size: 16),
        ElfSection(name: ".symtab", type: 2, offset: 16, size: symbols.count, link: 4, info: 1),
        ElfSection(name: ".strtab", type: 3, offset: 16 + symbols.count, size: strings.count),
      ], data: [UInt8](repeating: 0, count: 16) + symbols + strings)
  }

  /// An ELF object of `symbols` symbols whose `.debug_info` has `count` relocation sections, all over the bytes of the
  /// symbol table.
  public static func elfRelocations(count: Int, symbols: Int) -> [UInt8] {
    var table = [UInt8](repeating: 0, count: 24)
    for i in 0..<symbols {
      table += le32(0) + [0x12, 0] + le16(1) + le64(i) + le64(4)
    }
    var sections = [
      ElfSection(name: ".debug_info", type: 1, offset: 0, size: 64),
      ElfSection(name: ".symtab", type: 2, offset: 64, size: table.count, link: 3, info: 1),
      ElfSection(name: ".strtab", type: 3, offset: 0, size: 1),
    ]
    for _ in 0..<count {
      sections.append(
        ElfSection(
          name: ".rela.debug_info", type: 4, offset: 64, size: table.count, link: 2, info: 1))
    }
    return elf(sections, data: [UInt8](repeating: 0, count: 64) + table, type: 1)
  }

  /// An ELF object whose symbol table is zlib's stream of `claim` zeros, and `count` relocation sections of
  /// `.debug_info`.
  public static func elfCompressedRelocations(count: Int, claim: Int) -> [UInt8] {
    let symbols = le32(1) + le32(0) + le64(claim) + le64(1) + compressedZeros(claim)
    var sections = [
      ElfSection(name: ".debug_info", type: 1, offset: 0, size: 64),
      ElfSection(
        name: ".symtab", type: 2, flags: 0x800, offset: 64 + 24, size: symbols.count, link: 3,
        info: 1),
      ElfSection(name: ".strtab", type: 3, offset: 0, size: 1),
    ]
    for _ in 0..<count {
      sections.append(
        ElfSection(name: ".rela.debug_info", type: 4, offset: 64, size: 24, link: 2, info: 1))
    }
    return elf(
      sections, data: [UInt8](repeating: 0, count: 64 + 24) + symbols, type: 1)
  }

  /// An ELF library whose `count` sections are all `.debug_line` over one region of `size` bytes.
  public static func elfDuplicateDebugSections(count: Int, size: Int) -> [UInt8] {
    elf(
      [ElfSection(name: ".debug_info", type: 1, offset: 0, size: 64)]
        + [ElfSection](
          repeating: ElfSection(name: ".debug_line", type: 1, offset: 0, size: size), count: count),
      data: [UInt8](repeating: 0, count: size))
  }

  /// An ELF library of `units` compile units that all point their DW_AT_stmt_list at one line program of `rows` rows.
  public static func elfSharedLineProgram(units: Int, rows: Int) -> [UInt8] {
    // DW_TAG_compile_unit, no children: DW_AT_low_pc (addr), DW_AT_stmt_list (sec_offset)
    let abbrev: [UInt8] = [1, 0x11, 0, 0x11, 0x01, 0x10, 0x17, 0, 0, 0]
    let unit = le32(20) + le16(4) + le32(0) + [8, 1] + le64(0x10) + le32(0)
    var info: [UInt8] = []
    info.reserveCapacity(unit.count * units)
    for _ in 0..<units {
      info += unit
    }
    // version 4: minimum instruction length 1, maximum operations 1, default_is_stmt, line base -5, line range 14,
    // opcode base 13 and its 12 lengths, no include directory, one file
    let headerRest: [UInt8] =
      [1, 1, 1, 0xfb, 14, 13] + [0, 1, 1, 1, 1, 0, 0, 0, 1, 0, 0, 1] + [0]
      + Array("a.c".utf8) + [0, 0, 0, 0] + [0]
    // DW_LNE_set_address 0x10, then a special opcode per row, then DW_LNE_end_sequence
    let program =
      [0, 9, 2] + le64(0x10) + [UInt8](repeating: 0x20, count: rows) + [0, 1, 1]
    let body = le16(4) + le32(headerRest.count) + headerRest + program
    let line = le32(body.count) + body
    return elf(
      [
        ElfSection(name: ".text", type: 1, flags: 0x6, offset: 0, size: 16),
        ElfSection(name: ".debug_info", type: 1, offset: 0, size: info.count),
        ElfSection(name: ".debug_abbrev", type: 1, offset: info.count, size: abbrev.count),
        ElfSection(
          name: ".debug_line", type: 1, offset: info.count + abbrev.count, size: line.count),
      ], data: info + abbrev + line)
  }

  /// An R8 mapping (`# pg_map_id: mapID`) whose class `a` has `count` methods all obfuscated to `a`, with no line.
  public static func mappingOfOneName(count: Int, mapID: String) -> [UInt8] {
    var text = "# pg_map_id: \(mapID)\ncom.example.Main -> a:\n"
    for i in 0..<count {
      text += "    void m\(i)() -> a\n"
    }
    return Array(text.utf8)
  }

  /// An R8 mapping (`# pg_map_id: mapID`) of `classes` classes with `members` members each.
  public static func largeMapping(classes: Int, members: Int, mapID: String) -> [UInt8] {
    var text = "# pg_map_id: \(mapID)\n"
    for c in 0..<classes {
      text += "com.example.VeryLongOuterClassNameForTheTest\(c)$Inner -> c\(c):\n"
      for m in 0..<members {
        text +=
          "    \(m + 1):\(m + 1):void method\(m)(int,java.lang.String):\(m + 5):\(m + 5) -> a\n"
      }
    }
    return Array(text.utf8)
  }

  /// printStackTrace's text of an exception and `causes` causes, each one frame of class `a` in the mapping `mapID`.
  public static func stackOfCauses(_ causes: Int, mapID: String) -> String {
    let frame = "\tat a.a(r8-map-id-\(mapID):1)\n"
    var text = "java.lang.Error: x\n" + frame
    for i in 0..<causes {
      text += "Caused by: java.lang.Error: c\(i)\n" + frame
    }
    return text
  }

  /// A tombstone whose crashing thread has `frames` frames and whose process has `mappings` mappings with a build id,
  /// none of them the frames'.
  public static func tombstone(frames: Int, mappings: Int) -> [UInt8] {
    var thread = Protobuf.varint(1, 7)
    for i in 0..<frames {
      thread += Protobuf.message(
        4,
        Protobuf.varint(1, UInt64(i)) + Protobuf.message(6, Array("libx.so".utf8))
          + Protobuf.message(8, Array("aa".utf8)))
    }
    var mapped: [UInt8] = []
    for i in 0..<mappings {
      mapped += Protobuf.message(
        17, Protobuf.message(8, Array("b\(i)".utf8)) + Protobuf.varint(9, 0x1000))
    }
    return Protobuf.varint(6, 7) + Protobuf.message(10, Protobuf.message(2, Array("SIGSEGV".utf8)))
      + Protobuf.message(16, Protobuf.varint(1, 7) + Protobuf.message(2, thread)) + mapped
  }
}

/// A section of an ELF file `elf(_:data:)` writes; `offset` counts from the start of its data.
public struct ElfSection: Sendable {
  var name: String
  var type: UInt32
  var flags: UInt64 = 0
  var offset: Int
  var size: Int
  var link: UInt32 = 0
  var info: UInt32 = 0
}

/// A 64-bit little-endian arm64 ELF file (a library, or an object for `type` 1): its header, `data`, a GNU build-id
/// note, the section name table, then the section headers.
private func elf(_ sections: [ElfSection], data: [UInt8], type: UInt16 = 3) -> [UInt8] {
  let note =
    le32(4) + le32(20) + le32(3) + Array("GNU".utf8) + [0]
    + [UInt8](repeating: 0xeb, count: 20)
  let all =
    sections + [
      ElfSection(
        name: ".note.gnu.build-id", type: 7, flags: 2, offset: data.count, size: note.count),
      ElfSection(name: ".shstrtab", type: 3, offset: 0, size: 0),
    ]
  var names: [UInt8] = [0]
  var nameOffsets: [Int] = []
  for section in all {
    nameOffsets.append(names.count)
    names += Array(section.name.utf8) + [0]
  }
  let namesOffset = 64 + data.count + note.count
  let sectionsOffset = (namesOffset + names.count + 7) & ~7
  let total = all.count + 1
  let extended = total >= 0xff00
  let namesIndex = all.count
  var headers = sectionHeader(
    name: 0, type: 0, offset: 0, size: extended ? total : 0,
    link: extended ? UInt32(namesIndex) : 0)
  headers.reserveCapacity(64 * total)
  for (i, section) in all.enumerated() {
    let isNames = i == all.count - 1
    headers += sectionHeader(
      name: nameOffsets[i], type: section.type, flags: section.flags,
      offset: isNames ? namesOffset : 64 + section.offset,
      size: isNames ? names.count : section.size,
      link: section.link, info: section.info)
  }
  return elfHeader(
    type: type, sectionsOffset: sectionsOffset, sectionCount: extended ? 0 : total,
    namesIndex: extended ? 0xffff : namesIndex)
    + data + note + names + [UInt8](repeating: 0, count: sectionsOffset - namesOffset - names.count)
    + headers
}

private func elfHeader(type: UInt16 = 3, sectionsOffset: Int, sectionCount: Int, namesIndex: Int)
  -> [UInt8]
{
  [0x7f, 0x45, 0x4c, 0x46, 2, 1, 1] + [UInt8](repeating: 0, count: 9) + le16(Int(type))
    + le16(183) + le32(1) + le64(0) + le64(0) + le64(sectionsOffset) + le32(0) + le16(64) + le16(0)
    + le16(0) + le16(64) + le16(sectionCount) + le16(namesIndex)
}

private func sectionHeader(
  name: Int, type: UInt32, flags: UInt64 = 0, offset: Int, size: Int, link: UInt32 = 0,
  info: UInt32 = 0
) -> [UInt8] {
  le32(name) + le32(Int(type)) + le64(Int(flags)) + le64(0) + le64(offset) + le64(size)
    + le32(Int(link)) + le32(Int(info)) + le64(1) + le64(type == 2 || type == 4 ? 24 : 0)
}

private func name16(_ name: String) -> [UInt8] {
  Array(name.utf8) + [UInt8](repeating: 0, count: 16 - name.utf8.count)
}

private func le16(_ value: Int) -> [UInt8] { littleEndian(UInt16(truncatingIfNeeded: value)) }
private func le32(_ value: Int) -> [UInt8] { littleEndian(UInt32(truncatingIfNeeded: value)) }
private func le64(_ value: Int) -> [UInt8] { littleEndian(UInt64(truncatingIfNeeded: value)) }

private func littleEndian<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
  withUnsafeBytes(of: value.littleEndian) { unsafe Array($0) }
}

/// zlib's stream of `count` zeros, deflated a chunk at a time so the zeros are never held at once.
private func compressedZeros(_ count: Int) -> [UInt8] {
  var stream = unsafe z_stream()
  guard
    unsafe deflateInit_(
      &stream, Z_BEST_COMPRESSION, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
      == Z_OK
  else { preconditionFailure("zlib's deflate did not start") }
  defer { unsafe deflateEnd(&stream) }
  var zeros = [UInt8](repeating: 0, count: 1 << 20)
  var chunk = [UInt8](repeating: 0, count: 1 << 16)
  var out: [UInt8] = []
  var left = count
  var status = Z_OK
  while status != Z_STREAM_END {
    let take = min(left, zeros.count)
    left -= take
    zeros.withUnsafeMutableBufferPointer { source in
      unsafe stream.next_in = source.baseAddress
      unsafe stream.avail_in = UInt32(take)
      repeat {
        chunk.withUnsafeMutableBufferPointer { target in
          unsafe stream.next_out = target.baseAddress
          unsafe stream.avail_out = UInt32(target.count)
          status = unsafe deflate(&stream, left == 0 ? Z_FINISH : Z_NO_FLUSH)
        }
        unsafe out += chunk[..<(chunk.count - Int(stream.avail_out))]
      } while unsafe stream.avail_out == 0
    }
    guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR else {
      preconditionFailure("zlib's deflate ended with \(status)")
    }
  }
  return out
}

/// Protobuf's wire format (protobuf.dev/programming-guides/encoding), as a crafted tombstone is written: written
/// here apart from the Tombstone target's own writer, so a test's bytes do not come from the code it tests.
public enum Protobuf {
  /// A protobuf varint field: its tag, then its value.
  public static func varint(_ field: UInt64, _ value: UInt64) -> [UInt8] {
    encodeVarint(field << 3) + encodeVarint(value)
  }

  /// A protobuf length-delimited field (a string, bytes or a message): its tag, its length, then its body.
  public static func message(_ field: UInt64, _ body: [UInt8]) -> [UInt8] {
    encodeVarint(field << 3 | 2) + encodeVarint(UInt64(body.count)) + body
  }

  /// A protobuf varint's bytes, 7 bits each, low first.
  public static func encodeVarint(_ value: UInt64) -> [UInt8] {
    var value = value
    var bytes: [UInt8] = []
    while value >= 0x80 {
      bytes.append(UInt8(value & 0x7f) | 0x80)
      value >>= 7
    }
    return bytes + [UInt8(value)]
  }
}
