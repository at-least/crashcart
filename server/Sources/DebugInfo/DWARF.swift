// Copyright 2009 The Go Authors. All rights reserved. BSD-3-Clause (THIRD_PARTY_NOTICES.md).

import Budget

/// The debug sections by their name after the "debug_" prefix; a section the file lacks is nil.
struct DWARFSections {
  var abbrev: [UInt8]?
  var info: [UInt8]?
  var str: [UInt8]?
  var line: [UInt8]?
  var ranges: [UInt8]?
  var addr: [UInt8]?
  var lineStr: [UInt8]?
  var strOffsets: [UInt8]?
  var rngLists: [UInt8]?

  /// The names `store` keeps, each after "debug_".
  static let kept = [
    "abbrev", "info", "str", "line", "ranges", "addr", "line_str", "str_offsets", "rnglists",
  ]

  mutating func store(_ data: [UInt8], as name: String) {
    switch name {
    case "abbrev": abbrev = data
    case "info": info = data
    case "str": str = data
    case "line": line = data
    case "ranges": ranges = data
    case "addr": addr = data
    case "line_str": lineStr = data
    case "str_offsets": strOffsets = data
    case "rnglists": rngLists = data
    default: break
    }
  }
}

struct Tag: Equatable {
  let code: UInt64

  static let compileUnit = Tag(code: 0x11)
  static let inlinedSubroutine = Tag(code: 0x1d)
  static let subprogram = Tag(code: 0x2e)
}

struct AttributeName: Equatable {
  let code: UInt64

  static let name = AttributeName(code: 0x03)
  static let stmtList = AttributeName(code: 0x10)
  static let lowPC = AttributeName(code: 0x11)
  static let highPC = AttributeName(code: 0x12)
  static let language = AttributeName(code: 0x13)
  static let compDir = AttributeName(code: 0x1b)
  static let abstractOrigin = AttributeName(code: 0x31)
  static let specification = AttributeName(code: 0x47)
  static let entryPC = AttributeName(code: 0x52)
  static let ranges = AttributeName(code: 0x55)
  static let callFile = AttributeName(code: 0x58)
  static let callLine = AttributeName(code: 0x59)
  static let linkageName = AttributeName(code: 0x6e)
  static let strOffsetsBase = AttributeName(code: 0x72)
  static let addrBase = AttributeName(code: 0x73)
  static let rnglistsBase = AttributeName(code: 0x74)
  static let mipsLinkageName = AttributeName(code: 0x2007)
}

enum Form: UInt64 {
  case addr = 0x01
  case block2 = 0x03
  case block4 = 0x04
  case data2 = 0x05
  case data4 = 0x06
  case data8 = 0x07
  case string = 0x08
  case block = 0x09
  case block1 = 0x0a
  case data1 = 0x0b
  case flag = 0x0c
  case sdata = 0x0d
  case strp = 0x0e
  case udata = 0x0f
  case refAddr = 0x10
  case ref1 = 0x11
  case ref2 = 0x12
  case ref4 = 0x13
  case ref8 = 0x14
  case refUdata = 0x15
  case indirect = 0x16
  case secOffset = 0x17
  case exprloc = 0x18
  case flagPresent = 0x19
  case strx = 0x1a
  case addrx = 0x1b
  case refSup4 = 0x1c
  case strpSup = 0x1d
  case data16 = 0x1e
  case lineStrp = 0x1f
  case refSig8 = 0x20
  case implicitConst = 0x21
  case loclistx = 0x22
  case rnglistx = 0x23
  case refSup8 = 0x24
  case strx1 = 0x25
  case strx2 = 0x26
  case strx3 = 0x27
  case strx4 = 0x28
  case addrx1 = 0x29
  case addrx2 = 0x2a
  case addrx3 = 0x2b
  case addrx4 = 0x2c
  case gnuRefAlt = 0x1f20
  case gnuStrpAlt = 0x1f21
}

enum AttributeValue {
  case address(UInt64)
  case constant(Int64)
  /// An offset into .debug_info.
  case reference(UInt64)
  /// An offset into another section: a line table, a range list, a unit's bases.
  case sectionOffset(UInt64)
  case string(String)
  /// DW_FORM_rnglistx, resolved to an offset into .debug_rnglists.
  case rangeListOffset(UInt64)
  /// A block, an expression, a flag, a signature, or an index this reader does not resolve.
  case unread
}

struct Entry {
  let offset: UInt64
  let tag: Tag
  let hasChildren: Bool
  let attributes: [(name: AttributeName, value: AttributeValue)]

  func value(_ name: AttributeName) -> AttributeValue? {
    attributes.first { $0.name == name }?.value
  }

  func has(_ name: AttributeName) -> Bool {
    attributes.contains { $0.name == name }
  }

  func address(_ name: AttributeName) -> UInt64? {
    if case .address(let v) = value(name) { v } else { nil }
  }

  func constant(_ name: AttributeName) -> Int64? {
    if case .constant(let v) = value(name) { v } else { nil }
  }

  /// DWARF 2 and 3 write an offset into another section as a constant.
  func sectionOffset(_ name: AttributeName) -> UInt64? {
    switch value(name) {
    case .sectionOffset(let v): v
    case .constant(let v): UInt64(bitPattern: v)
    default: nil
    }
  }

  func string(_ name: AttributeName) -> String? {
    if case .string(let v) = value(name) { v } else { nil }
  }

  func reference(_ name: AttributeName) -> UInt64? {
    if case .reference(let v) = value(name) { v } else { nil }
  }
}

/// What reading at an entry's position gives: an entry, or the null entry that ends a list of children.
enum EntryRecord {
  case entry(Entry)
  case endOfChildren
}

private struct AttributeSpec {
  enum Encoding {
    case form(Form)
    case implicitConstant(Int64)
  }

  let name: AttributeName
  let encoding: Encoding
}

// lookup: read by abbreviation code
private typealias AbbreviationTable = [UInt64: Abbreviation]

private struct Abbreviation {
  let tag: Tag
  let hasChildren: Bool
  let attributes: [AttributeSpec]
}

private enum UnitType: UInt8 {
  case compile = 1
  case type = 2
  case partial = 3
  case skeleton = 4
  case splitCompile = 5
  case splitType = 6
}

/// A unit's indexes into .debug_addr, .debug_str_offsets and .debug_rnglists start here (DWARF 5).
struct UnitBases {
  var address: UInt64 = 0
  var stringOffsets: UInt64 = 0
  var rangeLists: UInt64 = 0
}

struct Unit {
  /// The offset of the unit's header, which a unit-relative reference counts from.
  let base: Int
  let entries: Range<Int>
  fileprivate let abbreviations: AbbreviationTable
  let version: Int
  let offsetWidth: OffsetWidth
  let addressSize: Int
  fileprivate(set) var bases: UnitBases
}

struct DWARF {
  let sections: DWARFSections
  let order: ByteOrder
  let info: [UInt8]
  let units: [Unit]

  init(_ sections: DWARFSections, budget: inout WorkBudget) throws(ParseError) {
    self.sections = sections
    let info = sections.info ?? []
    self.info = info
    order = try Self.byteOrder(info)
    units = try Self.units(info, sections: sections, order: order, budget: &budget)
  }

  /// DWARF says nothing of its byte order: the first unit's version, 2 to 5, shows it.
  private static func byteOrder(_ info: [UInt8]) throws(ParseError) -> ByteOrder {
    var versionAt = 4
    if info.count >= 4 && info[0...3].allSatisfy({ $0 == 0xff }) {
      versionAt = 12
    }
    guard info.count >= versionAt + 2 else {
      throw ParseError(
        "decoding dwarf section info at offset 0x\(String(info.count, radix: 16)): too short")
    }
    switch (info[versionAt], info[versionAt + 1]) {
    case (0, 0):
      throw ParseError("decoding dwarf section info at offset 0x4: unsupported version 0")
    case (0, _): return .big
    case (_, 0): return .little
    default:
      throw ParseError("decoding dwarf section info at offset 0x4: cannot determine byte order")
    }
  }

  func cursor(over section: [UInt8]?, named name: String, from start: Int = 0, to end: Int? = nil)
    -> ByteCursor
  {
    ByteCursor(
      section ?? [], order: order, name: "decoding dwarf section \(name)", from: start, to: end)
  }

  /// A 64-bit length is cut to 32 bits, the width of an offset into .debug_info here.
  static func readUnitLength(_ r: inout ByteCursor) throws(ParseError) -> (
    length: Int, width: OffsetWidth
  ) {
    let length = try r.readUInt32()
    if length == 0xffff_ffff {
      return (Int(UInt32(truncatingIfNeeded: try r.readUInt64())), .bits64)
    }
    if length >= 0xffff_fff0 {
      throw r.error("unit length has reserved value")
    }
    return (Int(length), .bits32)
  }

  private static func units(
    _ info: [UInt8], sections: DWARFSections, order: ByteOrder, budget: inout WorkBudget
  ) throws(ParseError) -> [Unit] {
    var r = ByteCursor(info, order: order, name: "decoding dwarf section info")
    // lookup: read by the table's offset
    var abbreviationTables: [UInt64: AbbreviationTable] = [:]
    // units that point into one another's tables would each read to the section's end: a compiler writes a table
    // once, so the tables together read the section's bytes once
    var abbreviationBytesLeft = sections.abbrev?.count ?? 0
    var units: [Unit] = []
    while r.remaining > 0 {
      try budget.draw()
      let base = r.offset
      let (length, width) = try readUnitLength(&r)
      if length == 0 {
        continue
      }
      let dataStart = r.offset
      let version = Int(try r.readUInt16())
      guard (2...5).contains(version) else {
        throw r.error("unsupported DWARF version \(version)")
      }
      var unitType: UnitType?
      var addressSize = 0
      if version >= 5 {
        unitType = UnitType(rawValue: try r.readUInt8())
        addressSize = Int(try r.readUInt8())
      }
      let abbreviationOffset = try r.readOffset(width)
      let abbreviations: AbbreviationTable
      if let cached = abbreviationTables[abbreviationOffset] {
        abbreviations = cached
      } else {
        abbreviations = try abbreviationTable(
          sections.abbrev ?? [], at: abbreviationOffset, order: order,
          bytesLeft: &abbreviationBytesLeft, budget: &budget)
        abbreviationTables[abbreviationOffset] = abbreviations
      }
      if version < 5 {
        addressSize = Int(try r.readUInt8())
      }
      guard [1, 2, 4, 8].contains(addressSize) else {
        throw r.error("unknown address size \(addressSize)")
      }
      switch unitType {
      case .skeleton, .splitCompile:
        // the unit's id
        try r.skip(8)
      case .type, .splitType:
        // the type's signature and offset
        try r.skip(8 + width.byteCount)
      case .compile, .partial, nil:
        break
      }
      let start = r.offset
      try r.skip(Int(UInt32(truncatingIfNeeded: length &- (start - dataStart))))
      var unit = Unit(
        base: base, entries: start..<r.offset, abbreviations: abbreviations, version: version,
        offsetWidth: width, addressSize: addressSize, bases: UnitBases())
      if version >= 5 {
        unit.bases = try rootBases(
          of: unit, info: info, sections: sections, order: order, budget: &budget)
      }
      units.append(unit)
    }
    return units
  }

  /// The root's bases, read before any index is resolved with them.
  private static func rootBases(
    of unit: Unit, info: [UInt8], sections: DWARFSections, order: ByteOrder,
    budget: inout WorkBudget
  ) throws(ParseError) -> UnitBases {
    let reader = EntryDecoder(sections: sections, order: order, unit: unit, bases: nil)
    var r = ByteCursor(
      info, order: order, name: "decoding dwarf section info", from: unit.entries.lowerBound,
      to: unit.entries.upperBound)
    guard case .entry(let root) = try reader.read(&r, budget: &budget) else {
      return UnitBases()
    }
    return UnitBases(
      address: root.sectionOffset(.addrBase) ?? 0,
      stringOffsets: root.sectionOffset(.strOffsetsBase) ?? 0,
      rangeLists: root.sectionOffset(.rnglistsBase) ?? 0)
  }

  private static func abbreviationTable(
    _ abbrev: [UInt8], at offset: UInt64, order: ByteOrder, bytesLeft: inout Int,
    budget: inout WorkBudget
  ) throws(ParseError) -> AbbreviationTable {
    var r = ByteCursor(
      offset > abbrev.count ? [] : abbrev, order: order, name: "decoding dwarf section abbrev",
      from: Int(min(offset, UInt64(abbrev.count))))
    var table: AbbreviationTable = [:]
    let start = r.offset
    while true {
      try budget.draw()
      let id = try r.readULEB128()
      if id == 0 {
        bytesLeft -= r.offset - start
        guard bytesLeft >= 0 else {
          throw r.error("abbreviation tables overlap: units read .debug_abbrev more than once")
        }
        return table
      }
      let tag = Tag(code: try r.readULEB128())
      let hasChildren = try r.readUInt8() != 0
      var attributes: [AttributeSpec] = []
      while true {
        try budget.draw()
        let name = try r.readULEB128()
        let formCode = try r.readULEB128()
        if name == 0 && formCode == 0 {
          break
        }
        guard let form = Form(rawValue: formCode) else {
          throw r.error("unknown attribute form 0x\(String(formCode, radix: 16))")
        }
        let encoding: AttributeSpec.Encoding =
          form == .implicitConst ? .implicitConstant(try r.readSLEB128()) : .form(form)
        attributes.append(AttributeSpec(name: AttributeName(code: name), encoding: encoding))
      }
      table[id] = Abbreviation(tag: tag, hasChildren: hasChildren, attributes: attributes)
    }
  }

  func unitIndex(containing offset: UInt64) -> Int? {
    let i = units.partitioningIndex { UInt64($0.entries.lowerBound) > offset }
    guard i > 0, offset < UInt64(units[i - 1].entries.upperBound) else {
      return nil
    }
    return i - 1
  }

  func entries(of unit: Unit) -> EntryCursor {
    EntryCursor(
      decoder: EntryDecoder(sections: sections, order: order, unit: unit, bases: unit.bases),
      cursor: cursor(
        over: info, named: "info", from: unit.entries.lowerBound, to: unit.entries.upperBound))
  }

  /// The entry an attribute refers to; nil where the reference lands on a null entry.
  func entry(at offset: UInt64, budget: inout WorkBudget) throws(ParseError) -> Entry? {
    let hex = String(offset, radix: 16)
    guard let i = unitIndex(containing: offset) else {
      throw ParseError("read DWARF entry at 0x\(hex): offset out of range")
    }
    var entries = entries(of: units[i])
    do throws(ParseError) {
      try entries.seek(to: Int(offset))
      switch try entries.next(budget: &budget) {
      case .entry(let entry): return entry
      case .endOfChildren: return nil
      case nil: throw ParseError("no DWARF entry at 0x\(hex)")
      }
    } catch {
      throw error.within("read DWARF entry at 0x\(hex)")
    }
  }

  func address(at index: UInt64, base: UInt64, size: Int) throws(ParseError) -> UInt64 {
    try Self.address(in: sections.addr, order: order, at: index, base: base, size: size)
  }

  fileprivate static func address(
    in section: [UInt8]?, order: ByteOrder, at index: UInt64, base: UInt64, size: Int
  ) throws(ParseError) -> UInt64 {
    let offset = index &* UInt64(size) &+ base
    guard offset <= Int.max else {
      throw ParseError("offset out of range")
    }
    var r = ByteCursor(section ?? [], order: order, name: "decoding dwarf section addr")
    try r.skip(Int(offset))
    return try r.readAddress(size: size)
  }
}

struct EntryCursor {
  fileprivate let decoder: EntryDecoder
  fileprivate var cursor: ByteCursor

  var unit: Unit { decoder.unit }

  fileprivate mutating func seek(to offset: Int) throws(ParseError) {
    guard unit.entries.contains(offset) else {
      throw cursor.error("offset out of range")
    }
    cursor = ByteCursor(
      cursor.bytes, order: cursor.order, name: cursor.name, from: offset,
      to: unit.entries.upperBound)
  }

  mutating func next(budget: inout WorkBudget) throws(ParseError) -> EntryRecord? {
    guard cursor.remaining > 0 else {
      return nil
    }
    return try decoder.read(&cursor, budget: &budget)
  }
}

/// Decodes an entry of one unit; with no bases, a string, address or range list given by index is left unread.
private struct EntryDecoder {
  let sections: DWARFSections
  let order: ByteOrder
  let unit: Unit
  let bases: UnitBases?

  func read(_ r: inout ByteCursor, budget: inout WorkBudget) throws(ParseError) -> EntryRecord {
    let offset = UInt64(r.offset)
    let id = try r.readULEB128()
    if id == 0 {
      return .endOfChildren
    }
    guard let abbreviation = unit.abbreviations[id] else {
      throw r.error("unknown abbreviation table index")
    }
    var attributes: [(name: AttributeName, value: AttributeValue)] = []
    attributes.reserveCapacity(abbreviation.attributes.count)
    for spec in abbreviation.attributes {
      try budget.draw()
      let value: AttributeValue
      switch spec.encoding {
      case .implicitConstant(let constant):
        value = .constant(constant)
      case .form(.indirect):
        let code = try r.readULEB128()
        guard let form = Form(rawValue: code), form != .indirect, form != .implicitConst else {
          throw r.error("unknown entry attr format 0x\(String(code, radix: 16))")
        }
        value = try read(form, &r, budget: &budget)
      case .form(let form):
        value = try read(form, &r, budget: &budget)
      }
      attributes.append((spec.name, value))
    }
    return .entry(
      Entry(
        offset: offset, tag: abbreviation.tag, hasChildren: abbreviation.hasChildren,
        attributes: attributes))
  }

  private func read(_ form: Form, _ r: inout ByteCursor, budget: inout WorkBudget)
    throws(ParseError) -> AttributeValue
  {
    switch form {
    case .addr:
      return .address(try r.readAddress(size: unit.addressSize))
    case .addrx, .addrx1, .addrx2, .addrx3, .addrx4:
      let index = try readIndex(form, &r)
      guard sections.addr != nil else {
        throw r.error("DW_FORM_addrx with no .debug_addr section")
      }
      guard let bases else {
        return .unread
      }
      return .address(
        try DWARF.address(
          in: sections.addr, order: order, at: index, base: bases.address, size: unit.addressSize))
    case .block1:
      try r.skip(Int(try r.readUInt8()))
      return .unread
    case .block2:
      try r.skip(Int(try r.readUInt16()))
      return .unread
    case .block4:
      try r.skip(Int(try r.readUInt32()))
      return .unread
    case .block, .exprloc:
      try r.skip(Int(truncatingIfNeeded: try r.readULEB128()))
      return .unread
    case .data1:
      return .constant(Int64(try r.readUInt8()))
    case .data2:
      return .constant(Int64(try r.readUInt16()))
    case .data4:
      return .constant(Int64(try r.readUInt32()))
    case .data8:
      return .constant(Int64(bitPattern: try r.readUInt64()))
    case .data16:
      try r.skip(16)
      return .unread
    case .sdata:
      return .constant(try r.readSLEB128())
    case .udata:
      return .constant(Int64(bitPattern: try r.readULEB128()))
    case .flag:
      try r.skip(1)
      return .unread
    case .flagPresent:
      return .unread
    case .refAddr:
      if unit.version == 2 {
        return .reference(try r.readAddress(size: unit.addressSize))
      }
      return .reference(try r.readOffset(unit.offsetWidth))
    case .ref1, .ref2, .ref4, .ref8, .refUdata:
      let relative: UInt64
      switch form {
      case .ref1: relative = UInt64(try r.readUInt8())
      case .ref2: relative = UInt64(try r.readUInt16())
      case .ref4: relative = UInt64(try r.readUInt32())
      case .ref8: relative = try r.readUInt64()
      default: relative = try r.readULEB128()
      }
      return .reference(relative &+ UInt64(unit.base))
    case .string:
      return .string(try r.readCString(budget: &budget))
    case .strp:
      return .string(
        try string(
          in: sections.str, named: "str", at: try r.readOffset(unit.offsetWidth), budget: &budget))
    case .lineStrp:
      let offset = try r.readOffset(unit.offsetWidth)
      guard let lineStr = sections.lineStr, !lineStr.isEmpty else {
        throw r.error("DW_FORM_line_strp with no .debug_line_str section")
      }
      return .string(try string(in: lineStr, named: "line_str", at: offset, budget: &budget))
    case .strx, .strx1, .strx2, .strx3, .strx4:
      let index = try readIndex(form, &r)
      guard let strOffsets = sections.strOffsets, !strOffsets.isEmpty else {
        throw r.error("DW_FORM_strx with no .debug_str_offsets section")
      }
      guard let bases else {
        return .unread
      }
      let offset = try offset(
        in: strOffsets, named: "str_offsets", for: "DW_FORM_strx",
        at: bases.stringOffsets &+ index &* UInt64(unit.offsetWidth.byteCount), r)
      return .string(try string(in: sections.str, named: "str", at: offset, budget: &budget))
    case .secOffset, .gnuRefAlt, .gnuStrpAlt:
      return .sectionOffset(try r.readOffset(unit.offsetWidth))
    case .strpSup:
      _ = try r.readOffset(unit.offsetWidth)
      return .unread
    case .refSig8, .refSup8:
      try r.skip(8)
      return .unread
    case .refSup4:
      try r.skip(4)
      return .unread
    case .loclistx:
      _ = try r.readULEB128()
      return .unread
    case .rnglistx:
      let index = try r.readULEB128()
      guard let bases else {
        return .unread
      }
      let offset = try offset(
        in: sections.rngLists, named: "rnglists", for: "DW_FORM_rnglistx",
        at: bases.rangeLists &+ index &* UInt64(unit.offsetWidth.byteCount), r)
      return .rangeListOffset(bases.rangeLists &+ offset)
    case .indirect, .implicitConst:
      preconditionFailure("an indirect or implicit form is resolved where the abbreviation is read")
    }
  }

  private func readIndex(_ form: Form, _ r: inout ByteCursor) throws(ParseError) -> UInt64 {
    switch form {
    case .strx1, .addrx1: UInt64(try r.readUInt8())
    case .strx2, .addrx2: UInt64(try r.readUInt16())
    case .strx3, .addrx3: try r.readUInt(size: 3)
    case .strx4, .addrx4: UInt64(try r.readUInt32())
    default: try r.readULEB128()
    }
  }

  /// The offset an index table (.debug_str_offsets, .debug_rnglists) holds at `position`.
  private func offset(
    in section: [UInt8]?, named name: String, for form: String, at position: UInt64,
    _ r: ByteCursor
  ) throws(ParseError) -> UInt64 {
    guard position <= Int.max else {
      throw r.error("\(form) offset out of range")
    }
    var table = ByteCursor(section ?? [], order: order, name: "decoding dwarf section \(name)")
    try table.skip(Int(position))
    return try table.readOffset(unit.offsetWidth)
  }

  private func string(
    in section: [UInt8]?, named name: String, at offset: UInt64, budget: inout WorkBudget
  ) throws(ParseError) -> String {
    var r = ByteCursor(section ?? [], order: order, name: "decoding dwarf section \(name)")
    guard offset <= Int.max else {
      throw r.error("DW_FORM_strp/line_strp offset out of range")
    }
    try r.skip(Int(offset))
    return try r.readCString(budget: &budget)
  }
}

private enum RangeListEntry: UInt8 {
  case endOfList = 0
  case baseAddressx = 1
  case startxEndx = 2
  case startxLength = 3
  case offsetPair = 4
  case baseAddress = 5
  case startEnd = 6
  case startLength = 7
}

extension DWARF {
  /// The ranges DW_AT_ranges lists.
  func rangeList(of e: Entry, budget: inout WorkBudget) throws(ParseError) -> [AddressRange] {
    guard let unit = unitIndex(containing: e.offset).map({ units[$0] }) else {
      return []
    }
    if unit.version >= 5, let lists = sections.rngLists {
      let offset: UInt64
      switch e.value(.ranges) {
      case .sectionOffset(let v): offset = v
      case .rangeListOffset(let v): offset = v
      default: return []
      }
      let root = try rootAddresses(of: e, in: unit, budget: &budget)
      return try rangeList(
        lists, at: offset, base: root.base, addressBase: root.addressBase,
        addressSize: unit.addressSize, budget: &budget)
    }
    guard let offset = e.sectionOffset(.ranges), let ranges = sections.ranges else {
      return []
    }
    let base = try rootAddresses(of: e, in: unit, budget: &budget).base
    guard offset <= ranges.count else {
      throw ParseError(
        "invalid range offset \(Int64(bitPattern: offset)) (max \(ranges.count))")
    }
    return try rangeList(
      legacy: ranges, at: Int(offset), base: base, addressSize: unit.addressSize, budget: &budget)
  }

  /// The base address of `e`'s unit, which a range list's offsets count from, and the start of its .debug_addr
  /// entries; both 0 where the unit begins with a null entry.
  private func rootAddresses(of e: Entry, in unit: Unit, budget: inout WorkBudget)
    throws(ParseError) -> (base: UInt64, addressBase: UInt64)
  {
    var root = e
    if e.tag != .compileUnit {
      var entries = entries(of: unit)
      guard case .entry(let first) = try entries.next(budget: &budget) else {
        return (0, 0)
      }
      root = first
    }
    return (
      root.address(.entryPC) ?? root.address(.lowPC) ?? 0, root.sectionOffset(.addrBase) ?? 0
    )
  }

  private func rangeList(
    legacy section: [UInt8], at offset: Int, base: UInt64, addressSize: Int,
    budget: inout WorkBudget
  ) throws(ParseError) -> [AddressRange] {
    var out: [AddressRange] = []
    var base = base
    var r = cursor(over: section, named: "ranges", from: offset)
    let baseSelection = UInt64.max >> ((8 - UInt64(truncatingIfNeeded: addressSize)) &* 8)
    while r.remaining > 0 {
      try budget.draw()
      let low = try r.readAddress(size: addressSize)
      let high = try r.readAddress(size: addressSize)
      if low == 0 && high == 0 {
        break
      }
      if low == baseSelection {
        base = high
      } else {
        out.append(AddressRange(begin: base &+ low, end: base &+ high))
      }
    }
    return out
  }

  private func rangeList(
    _ section: [UInt8], at offset: UInt64, base: UInt64, addressBase: UInt64, addressSize: Int,
    budget: inout WorkBudget
  ) throws(ParseError) -> [AddressRange] {
    guard offset <= section.count else {
      throw ParseError(
        "invalid range offset \(Int64(bitPattern: offset)) (max \(section.count))")
    }
    var out: [AddressRange] = []
    var base = base
    var r = cursor(over: section, named: "rnglists", from: Int(offset))
    func indexed() throws(ParseError) -> UInt64 {
      try address(at: try r.readULEB128(), base: addressBase, size: addressSize)
    }
    while true {
      try budget.draw()
      switch RangeListEntry(rawValue: try r.readUInt8()) {
      case .endOfList:
        return out
      case .baseAddressx:
        base = try indexed()
      case .startxEndx:
        let start = try indexed()
        out.append(AddressRange(begin: start, end: try indexed()))
      case .startxLength:
        let start = try indexed()
        out.append(AddressRange(begin: start, end: start &+ (try r.readULEB128())))
      case .offsetPair:
        let first = try r.readULEB128()
        out.append(AddressRange(begin: base &+ first, end: base &+ (try r.readULEB128())))
      case .baseAddress:
        base = try r.readAddress(size: addressSize)
      case .startEnd:
        let start = try r.readAddress(size: addressSize)
        out.append(AddressRange(begin: start, end: try r.readAddress(size: addressSize)))
      case .startLength:
        let start = try r.readAddress(size: addressSize)
        out.append(AddressRange(begin: start, end: start &+ (try r.readULEB128())))
      case nil:
        // an unknown kind is passed over, not refused
        break
      }
    }
  }
}
