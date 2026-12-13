// Copyright 2009 and 2015 The Go Authors. All rights reserved. BSD-3-Clause (THIRD_PARTY_NOTICES.md).
// Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; MIT (THIRD_PARTY_NOTICES.md).

import Budget

struct AddressRange: Equatable {
  var begin: UInt64
  var end: UInt64
}

struct LineTable {
  struct Row {
    var address: UInt64
    var file: String?
    var line: UInt64
    /// Nil for a sequence's last row, which no next row ends.
    var size: UInt64?
  }

  struct Sequence {
    let start: UInt64
    let end: UInt64
    let rows: [Row]

    /// The row covering `range.begin`, then every row starting before `range.end`.
    func rows(in range: AddressRange) -> ArraySlice<Row> {
      var from = rows.partitioningIndex { $0.address >= range.begin }
      if from == rows.count || rows[from].address != range.begin, from > 0 {
        from -= 1
      }
      let rest = rows[from...]
      return rest[..<rest.partitioningIndex { $0.address >= range.end }]
    }
  }

  /// What a unit's line program is read with: units that share a program and these read the same table.
  struct Key: Hashable {
    let offset: UInt64
    let compDir: String
    let addressSize: Int
  }

  let sequences: [Sequence]
  /// The greatest end of the sequences up to each, by start: a range's sequence is found without a scan of those before.
  private let endsSoFar: [UInt64]
  /// Each file's path as a row names it: the line program's, with a "<compiler-generated>" name undone.
  private let files: [String?]

  /// Nil for a unit with no line program.
  static func key(root: Entry, unit: Unit) -> Key? {
    root.sectionOffset(.stmtList).map {
      Key(offset: $0, compDir: root.string(.compDir) ?? "", addressSize: unit.addressSize)
    }
  }

  init?(_ dwarf: DWARF, key: Key, isRelocatable: Bool, budget: inout WorkBudget)
    throws(ParseError)
  {
    guard let section = dwarf.sections.line else {
      return nil
    }
    guard key.offset <= section.count else {
      throw ParseError("AttrStmtList value out of range")
    }
    var r = dwarf.cursor(over: section, named: "line", from: Int(key.offset))
    let header = try LineTableHeader.read(
      &r, dwarf: dwarf, compDir: key.compDir, unitAddressSize: key.addressSize, budget: &budget)
    let program = dwarf.cursor(
      over: section, named: "line", from: header.programStart, to: header.programEnd)
    let (entries, files) = try lineEntries(of: program, header: header, budget: &budget)
    var paths: [String?] = []
    for file in files {
      try budget.draw(steps: 1 + (file?.utf8.count ?? 0))
      paths.append(file.map(lineFilePath).flatMap { $0.isEmpty ? nil : $0 })
    }
    sequences = try sequencesOfRows(
      entries, files: paths, isRelocatable: isRelocatable, budget: &budget)
    var endsSoFar: [UInt64] = []
    for sequence in sequences {
      try budget.draw()
      endsSoFar.append(max(endsSoFar.last ?? 0, sequence.end))
    }
    self.endsSoFar = endsSoFar
    self.files = paths
  }

  /// The rows of the first sequence by start that ends after `range.begin`, if it starts before `range.end`.
  func rows(in range: AddressRange) -> ArraySlice<Row> {
    let i = endsSoFar.partitioningIndex { $0 > range.begin }
    guard i < sequences.count, sequences[i].start < range.end else {
      return []
    }
    return sequences[i].rows(in: range)
  }

  func file(_ index: Int64) -> String? {
    guard index >= 0, index < files.count else {
      return nil
    }
    return files[Int(index)]
  }
}

private struct LineEntry {
  var address: UInt64 = 0
  var opIndex = 0
  /// An index into the table's files, nil where the row's file number named none when the row was written.
  var file: Int?
  var line = 1
  var endsSequence = false
}

private func sequencesOfRows(
  _ entries: [LineEntry], files: [String?], isRelocatable: Bool, budget: inout WorkBudget
) throws(ParseError) -> [LineTable.Sequence] {
  var rows: [LineTable.Row] = []
  var previousAddress: UInt64 = 0
  var sequences: [LineTable.Sequence] = []
  for entry in entries {
    try budget.draw()
    let address = entry.address
    // rustc once wrote a sequence over all of a WASM program from 0; an object file's code starts there
    if address == 0 && !isRelocatable {
      continue
    }
    if let last = rows.last, address >= last.address {
      rows[rows.count - 1].size = address - last.address
    }
    if entry.endsSequence {
      if let first = rows.first {
        let end = address < previousAddress ? previousAddress &+ 1 : address
        sequences.append(LineTable.Sequence(start: first.address, end: end, rows: rows))
        rows = []
      }
      previousAddress = 0
    } else if address >= previousAddress {
      // a row whose address goes back within a sequence is dropped
      let file = entry.file.flatMap { files[$0] }
      let line = UInt64(max(entry.line, 0))
      if let last = rows.last, last.address == address {
        rows[rows.count - 1].file = file
        rows[rows.count - 1].line = line
      } else {
        rows.append(LineTable.Row(address: address, file: file, line: line))
      }
      previousAddress = address
    }
  }
  if let first = rows.first {
    sequences.append(
      LineTable.Sequence(start: first.address, end: previousAddress &+ 1, rows: rows))
  }
  // stable: equal starts keep their order
  return sequences.enumerated().sorted {
    ($0.element.start, $0.offset) < ($1.element.start, $1.offset)
  }.map(\.element)
}

/// Undoes the join for a name like "<compiler-generated>" (Swift, directory "/"); the line program does not keep the
/// name apart, so a name holding "/" before such a last component is cut too.
private func lineFilePath(_ path: String) -> String {
  let bytes = Array(path.utf8)
  let last = bytes[(bytes.lastIndex(of: UInt8(ascii: "/")).map { $0 + 1 } ?? 0)...]
  if last.first == UInt8(ascii: "<") && last.last == UInt8(ascii: ">") {
    return String(decoding: last, as: UTF8.self)
  }
  return path
}

extension RandomAccessCollection {
  /// `predicate` is false and then true along the collection.
  func partitioningIndex(where predicate: (Element) -> Bool) -> Index {
    var low = startIndex
    var count = self.count
    // bounded: halves the count, at most 64 turns
    while count > 0 {
      let half = count / 2
      let mid = index(low, offsetBy: half)
      if predicate(self[mid]) {
        count = half
      } else {
        low = index(after: mid)
        count -= half + 1
      }
    }
    return low
  }
}

private struct LineTableHeader {
  let addressSize: Int
  let offsetWidth: OffsetWidth
  let minimumInstructionLength: Int
  let maximumOperationsPerInstruction: Int
  let lineBase: Int
  let lineRange: Int
  let opcodeBase: Int
  let opcodeLengths: [Int]
  /// DWARF 2 to 4: the include directories, the compilation directory first; DW_LNE_define_file names one.
  let directories: [String]
  /// File numbering starts at 1 before DWARF 5, at 0 from it.
  let files: [String?]
  let programStart: Int
  let programEnd: Int

  static func read(
    _ r: inout ByteCursor, dwarf: DWARF, compDir: String, unitAddressSize: Int,
    budget: inout WorkBudget
  ) throws(ParseError) -> LineTableHeader {
    let headerOffset = r.offset
    let (length, width) = try DWARF.readUnitLength(&r)
    let end = r.offset + length
    let at = "decoding dwarf section line at offset 0x\(String(headerOffset, radix: 16))"
    guard end <= r.end else {
      throw ParseError("\(at): line table end \(end) exceeds section size \(r.end)")
    }
    let version = try r.readUInt16()
    guard (2...5).contains(version) else {
      throw ParseError("\(at): unknown line table version \(version)")
    }
    var addressSize = unitAddressSize
    if version >= 5 {
      addressSize = Int(try r.readUInt8())
      // the segment selector's size
      try r.skip(1)
    }
    let headerLength = Int(UInt32(truncatingIfNeeded: try r.readOffset(width)))
    let programStart = Int(UInt32(truncatingIfNeeded: r.offset + headerLength))
    guard programStart <= end else {
      throw ParseError(
        "\(at): malformed line table: program offset \(programStart) exceeds end offset \(end)")
    }
    let minimumInstructionLength = Int(try r.readUInt8())
    let maximumOperationsPerInstruction = version >= 4 ? Int(try r.readUInt8()) : 1
    // default_is_stmt
    try r.skip(1)
    let lineBase = Int(Int8(bitPattern: try r.readUInt8()))
    let lineRange = Int(try r.readUInt8())
    guard maximumOperationsPerInstruction != 0 else {
      throw r.error("invalid maximum operations per instruction: 0")
    }
    guard lineRange != 0 else {
      throw r.error("invalid line range: 0")
    }
    let opcodeBase = Int(try r.readUInt8())
    var opcodeLengths = Array(repeating: 0, count: opcodeBase)
    // bounded: at most 255 opcodes
    for i in opcodeLengths.indices.dropFirst() {
      opcodeLengths[i] = Int(try r.readUInt8())
    }
    // bounded: at most 255 opcodes
    for (i, length) in opcodeLengths.enumerated() {
      if let want = StandardOpcode(rawValue: i)?.operandCount, want != length {
        throw r.error("opcode \(i) expected to have length \(want), but has length \(length)")
      }
    }
    let directories: [String]
    let files: [String?]
    if version < 5 {
      directories = try readIncludeDirectories(&r, compDir: compDir, budget: &budget)
      var names: [String?] = [nil]
      while let file = try readFileEntry(&r, directories: directories, budget: &budget) {
        try budget.draw()
        names.append(file)
      }
      files = names
    } else {
      let directoryFormat = try readEntryFormat(&r)
      var list = try readEntries(
        &r, format: directoryFormat, width: width, dwarf: dwarf, directories: [], budget: &budget)
      // DWARF 5: directory 0 is the compilation directory as written, relative or not, and the others are relative
      // to it
      for i in list.indices.dropFirst() {
        try budget.draw()
        if !isAbsolute(list[i]) {
          list[i] = try joinDWARFPath(list[0], list[i], budget: &budget)
        }
      }
      directories = list
      let fileFormat = try readEntryFormat(&r)
      files = try readEntries(
        &r, format: fileFormat, width: width, dwarf: dwarf, directories: directories,
        budget: &budget)
    }
    return LineTableHeader(
      addressSize: addressSize, offsetWidth: width,
      minimumInstructionLength: minimumInstructionLength,
      maximumOperationsPerInstruction: maximumOperationsPerInstruction, lineBase: lineBase,
      lineRange: lineRange, opcodeBase: opcodeBase, opcodeLengths: opcodeLengths,
      directories: directories, files: files, programStart: programStart, programEnd: end)
  }

  private static func readIncludeDirectories(
    _ r: inout ByteCursor, compDir: String, budget: inout WorkBudget
  ) throws(ParseError) -> [String] {
    var directories = [compDir]
    while true {
      try budget.draw()
      let directory = try r.readCString(budget: &budget)
      if directory.isEmpty {
        return directories
      }
      directories.append(
        isAbsolute(directory) ? directory : try joinDWARFPath(compDir, directory, budget: &budget))
    }
  }

  /// Nil at the list's end, an empty name.
  static func readFileEntry(
    _ r: inout ByteCursor, directories: [String], budget: inout WorkBudget
  ) throws(ParseError) -> String? {
    var name = try r.readCString(budget: &budget)
    if name.isEmpty {
      return nil
    }
    let directoryIndex = try r.readULEB128()
    if !isAbsolute(name) {
      guard directoryIndex < directories.count else {
        throw r.error("directory index too large")
      }
      name = try joinDWARFPath(directories[Int(directoryIndex)], name, budget: &budget)
    }
    // the modification time and the length
    _ = try r.readULEB128()
    _ = try r.readULEB128()
    return name
  }

  private static func readEntryFormat(_ r: inout ByteCursor) throws(ParseError) -> [(
    contentType: UInt64, form: UInt64
  )] {
    var format: [(contentType: UInt64, form: UInt64)] = []
    // bounded: at most 255 fields
    for _ in 0..<(try r.readUInt8()) {
      format.append((try r.readULEB128(), try r.readULEB128()))
    }
    return format
  }

  /// A count no entry could fill is refused before anything is allocated for it.
  private static func readEntries(
    _ r: inout ByteCursor, format: [(contentType: UInt64, form: UInt64)], width: OffsetWidth,
    dwarf: DWARF, directories: [String], budget: inout WorkBudget
  ) throws(ParseError) -> [String] {
    let count = try r.readULEB128()
    guard count <= r.remaining || format.isEmpty && count <= 1 << 16 else {
      throw r.error("underflow")
    }
    var entries: [String] = []
    try budget.draw(bytes: Int(count) * MemoryLayout<String>.stride)
    entries.reserveCapacity(Int(count))
    for _ in 0..<count {
      try budget.draw(steps: 1 + format.count)
      entries.append(
        try readEntry(
          &r, format: format, width: width, dwarf: dwarf, directories: directories,
          budget: &budget))
    }
    return entries
  }

  /// An unknown form reads no bytes.
  private static func readEntry(
    _ r: inout ByteCursor, format: [(contentType: UInt64, form: UInt64)], width: OffsetWidth,
    dwarf: DWARF, directories: [String], budget: inout WorkBudget
  ) throws(ParseError) -> String {
    var path = ""
    var directory = ""
    // bounded: at most 255 fields, drawn by the caller
    for (contentType, formCode) in format {
      var text = ""
      var value: UInt64 = 0
      switch Form(rawValue: formCode) {
      case .string:
        text = try r.readCString(budget: &budget)
      case .strp, .lineStrp:
        let offset = try r.readOffset(width)
        let isStrp = formCode == Form.strp.rawValue
        var strings = dwarf.cursor(
          over: isStrp ? dwarf.sections.str : dwarf.sections.lineStr,
          named: isStrp ? "str" : "line_str")
        guard offset <= Int.max else {
          throw r.error("strp/line_strp offset out of range")
        }
        do throws(ParseError) {
          try strings.skip(Int(offset))
          text = try strings.readCString(budget: &budget)
        } catch {
          switch error {
          case .malformed(let reason): throw r.error(reason)
          case .tooMuchWork: throw error
          }
        }
      case .strpSup:
        _ = try r.readOffset(width)
      case .strx: _ = try r.readULEB128()
      case .strx1: try r.skip(1)
      case .strx2: try r.skip(2)
      case .strx3: try r.skip(3)
      case .strx4: try r.skip(4)
      case .data1: value = UInt64(try r.readUInt8())
      case .data2: value = UInt64(try r.readUInt16())
      case .data4: value = UInt64(try r.readUInt32())
      case .data8: value = try r.readUInt64()
      case .data16: try r.skip(16)
      case .block: try r.skip(Int(truncatingIfNeeded: try r.readULEB128()))
      case .udata: value = try r.readULEB128()
      default: break
      }
      switch LineContentType(rawValue: contentType) {
      case .path:
        path = text
      case .directoryIndex:
        guard value < directories.count else {
          throw r.error("directory index out of range")
        }
        directory = directories[Int(value)]
      case nil:
        break
      }
    }
    if !directory.isEmpty && !path.isEmpty {
      path = try joinDWARFPath(directory, path, budget: &budget)
    }
    return path
  }
}

private enum StandardOpcode: Int {
  case copy = 1
  case advancePC = 2
  case advanceLine = 3
  case setFile = 4
  case setColumn = 5
  case negateStmt = 6
  case setBasicBlock = 7
  case constAddPC = 8
  case fixedAdvancePC = 9
  case setPrologueEnd = 10
  case setEpilogueBegin = 11
  case setISA = 12

  /// The LEB128 operands the header must declare; nil for DW_LNS_fixed_advance_pc, whose operand is no LEB128.
  var operandCount: Int? {
    switch self {
    case .advancePC, .advanceLine, .setFile, .setColumn, .setISA: 1
    case .copy, .negateStmt, .setBasicBlock, .constAddPC, .setPrologueEnd, .setEpilogueBegin: 0
    case .fixedAdvancePC: nil
    }
  }
}

private enum ExtendedOpcode: UInt8 {
  case endSequence = 1
  case setAddress = 2
  case defineFile = 3
  case setDiscriminator = 4
}

private enum LineContentType: UInt64 {
  case path = 1
  case directoryIndex = 2
}

/// The rows, and the files with those DW_LNE_define_file adds.
private func lineEntries(of program: ByteCursor, header: LineTableHeader, budget: inout WorkBudget)
  throws(ParseError) -> ([LineEntry], [String?])
{
  var r = program
  var files = header.files
  var fileIndex = 1
  var state = LineEntry(file: files.count > 1 ? 1 : nil)
  var rows: [LineEntry] = []
  func advance(_ operations: Int) {
    let opIndex = state.opIndex &+ operations
    state.address &+= UInt64(
      bitPattern: Int64(
        header.minimumInstructionLength &* (opIndex / header.maximumOperationsPerInstruction)))
    state.opIndex = opIndex % header.maximumOperationsPerInstruction
  }
  func selectFile(_ index: Int) {
    fileIndex = index
    state.file = index >= 0 && index < files.count ? index : nil
  }
  while r.remaining > 0 {
    try budget.draw()
    let opcode = Int(try r.readUInt8())
    if opcode >= header.opcodeBase {
      let adjusted = opcode - header.opcodeBase
      advance(adjusted / header.lineRange)
      state.line &+= header.lineBase + adjusted % header.lineRange
      rows.append(state)
      continue
    }
    if opcode == 0 {
      let length = UInt32(truncatingIfNeeded: try r.readULEB128())
      let start = UInt32(truncatingIfNeeded: r.offset)
      switch ExtendedOpcode(rawValue: try r.readUInt8()) {
      case .endSequence:
        state.endsSequence = true
        rows.append(state)
        state = LineEntry()
        selectFile(1)
      case .setAddress:
        state.address = try r.readAddress(size: header.addressSize)
      case .defineFile:
        guard
          let file = try LineTableHeader.readFileEntry(
            &r, directories: header.directories, budget: &budget)
        else {
          throw ParseError(
            "decoding dwarf section line at offset 0x\(String(start, radix: 16)): malformed DW_LNE_define_file operation"
          )
        }
        files.append(file)
        selectFile(fileIndex)
      case .setDiscriminator:
        _ = try r.readULEB128()
      case nil:
        break
      }
      try r.skip(Int(start &+ length &- UInt32(truncatingIfNeeded: r.offset)))
      continue
    }
    switch StandardOpcode(rawValue: opcode) {
    case .copy:
      rows.append(state)
    case .advancePC:
      advance(Int(truncatingIfNeeded: try r.readULEB128()))
    case .advanceLine:
      state.line &+= Int(truncatingIfNeeded: try r.readSLEB128())
    case .setFile:
      selectFile(Int(truncatingIfNeeded: try r.readULEB128()))
    case .setColumn, .setISA:
      _ = try r.readULEB128()
    case .negateStmt, .setBasicBlock, .setPrologueEnd, .setEpilogueBegin:
      break
    case .constAddPC:
      advance((255 - header.opcodeBase) / header.lineRange)
    case .fixedAdvancePC:
      state.address &+= UInt64(try r.readUInt16())
    case nil:
      // bounded: at most 255 operands
      for _ in 0..<header.opcodeLengths[opcode] {
        _ = try r.readULEB128()
      }
    }
  }
  return (rows, files)
}

private func isAbsolute(_ path: String) -> Bool {
  let rest = splitDrive(Array(path.utf8)).rest
  return rest.first == UInt8(ascii: "/") || rest.first == UInt8(ascii: "\\")
}

/// `dirname` may be a DOS path; a Unix one is joined and cleaned. Draws the joined path's bytes.
private func joinDWARFPath(_ dirname: String, _ filename: String, budget: inout WorkBudget)
  throws(ParseError) -> String
{
  if dirname.isEmpty {
    return filename
  }
  try budget.draw(bytes: dirname.utf8.count + 1 + filename.utf8.count)
  let (drive, directory) = splitDrive(Array(dirname.utf8))
  if drive.isEmpty {
    return string(
      cleanUnixPath(directory + (filename.isEmpty ? [] : [UInt8(ascii: "/")] + filename.utf8)))
  }
  let (fileDrive, file) = splitDrive(Array(filename.utf8))
  if !fileDrive.isEmpty && string(drive).lowercased() != string(fileDrive).lowercased() {
    // different drives: the directory is no use
    return string(fileDrive + file)
  }
  var dir = directory
  if !dir.isEmpty && dir.last != UInt8(ascii: "/") && dir.last != UInt8(ascii: "\\") {
    dir.append(dir.first == UInt8(ascii: "/") ? UInt8(ascii: "/") : UInt8(ascii: "\\"))
  }
  return string(drive + dir + file)
}

private func splitDrive(_ path: [UInt8]) -> (drive: [UInt8], rest: [UInt8]) {
  if path.count >= 2, path[1] == UInt8(ascii: ":") {
    let c = path[0] | 0x20
    if c >= UInt8(ascii: "a") && c <= UInt8(ascii: "z") {
      return (Array(path[..<2]), Array(path[2...]))
    }
  }
  let isSlash = { (c: UInt8) in c == UInt8(ascii: "/") || c == UInt8(ascii: "\\") }
  if path.count > 3, isSlash(path[0]), isSlash(path[1]) {
    if let slash1 = path[2...].firstIndex(where: isSlash), slash1 > 2,
      let slash2 = path[(slash1 + 1)...].firstIndex(where: isSlash)
    {
      return (Array(path[..<slash2]), Array(path[slash2...]))
    }
  }
  return ([], path)
}

/// Unlike cleanPath, a ".." at the root is dropped.
private func cleanUnixPath(_ path: [UInt8]) -> [UInt8] {
  let slash = UInt8(ascii: "/")
  let dot = UInt8(ascii: ".")
  if path.isEmpty {
    return [dot]
  }
  let rooted = path[0] == slash
  let n = path.count
  var out: [UInt8] = []
  var r = 0
  var dotdot = 0
  if rooted {
    out.append(slash)
    r = 1
    dotdot = 1
  }
  // bounded: one pass over a path whose bytes its caller drew
  while r < n {
    if path[r] == slash {
      r += 1
    } else if path[r] == dot && (r + 1 == n || path[r + 1] == slash) {
      r += 1
    } else if path[r] == dot && path[r + 1] == dot && (r + 2 == n || path[r + 2] == slash) {
      r += 2
      if out.count > dotdot {
        var w = out.count - 1
        // bounded: back over what this pass wrote
        while w > dotdot && out[w] != slash {
          w -= 1
        }
        out.removeSubrange(w...)
      } else if !rooted {
        if !out.isEmpty {
          out.append(slash)
        }
        out += [dot, dot]
        dotdot = out.count
      }
    } else {
      if rooted && out.count != 1 || !rooted && !out.isEmpty {
        out.append(slash)
      }
      // bounded: the same pass
      while r < n && path[r] != slash {
        out.append(path[r])
        r += 1
      }
    }
  }
  return out.isEmpty ? [dot] : out
}

private func string(_ bytes: [UInt8]) -> String {
  String(decoding: bytes, as: UTF8.self)
}
