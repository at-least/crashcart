// Copyright 2009 The Go Authors. All rights reserved. BSD-3-Clause (THIRD_PARTY_NOTICES.md).

import Budget

enum ParseError: Error {
  case malformed(String)
  case tooMuchWork(TooMuchWork)

  init(_ message: String) {
    self = .malformed(message)
  }

  /// `context` before a malformed file's reason; too much work is said as it is.
  func within(_ context: String) -> ParseError {
    switch self {
    case .malformed(let reason): .malformed("\(context): \(reason)")
    case .tooMuchWork: self
    }
  }

  var symbolFileError: SymbolFileError {
    switch self {
    case .malformed(let reason): .malformed(reason)
    case .tooMuchWork(let spent): .tooMuchWork(spent)
    }
  }
}

extension WorkBudget {
  /// `step(_:)` for the readers here, which throw ParseError.
  mutating func draw(steps count: Int = 1) throws(ParseError) {
    do {
      try step(count)
    } catch {
      throw .tooMuchWork(error)
    }
  }

  /// `allocate(_:)` for the readers here, which throw ParseError.
  mutating func draw(bytes count: Int) throws(ParseError) {
    do {
      try allocate(count)
    } catch {
      throw .tooMuchWork(error)
    }
  }
}

/// Past 64 bits a LEB128 holds only padding, which no producer writes this long.
let maxLEB128Bytes = 32

enum ByteOrder {
  case little
  case big
}

enum OffsetWidth {
  case bits32
  case bits64

  var byteCount: Int {
    switch self {
    case .bits32: 4
    case .bits64: 8
    }
  }
}

struct ByteCursor {
  let bytes: [UInt8]
  let order: ByteOrder
  let name: String
  private(set) var offset: Int
  let end: Int

  init(_ bytes: [UInt8], order: ByteOrder, name: String, from start: Int = 0, to end: Int? = nil) {
    self.bytes = bytes
    self.order = order
    self.name = name
    self.end = min(end ?? bytes.count, bytes.count)
    self.offset = min(max(start, 0), self.end)
  }

  var remaining: Int { end - offset }

  func error(_ message: String) -> ParseError {
    ParseError("\(name) at offset 0x\(String(offset, radix: 16)): \(message)")
  }

  mutating func skip(_ count: Int) throws(ParseError) {
    guard count >= 0, count <= remaining else {
      throw error("underflow")
    }
    offset += count
  }

  mutating func readBytes(_ count: Int) throws(ParseError) -> ArraySlice<UInt8> {
    let start = offset
    try skip(count)
    return bytes[start..<offset]
  }

  mutating func readUInt8() throws(ParseError) -> UInt8 {
    guard remaining >= 1 else {
      throw error("underflow")
    }
    offset += 1
    return bytes[offset - 1]
  }

  mutating func readUInt(size: Int) throws(ParseError) -> UInt64 {
    guard size >= 0, size <= 8 else {
      throw error("an integer of \(size) bytes")
    }
    guard remaining >= size else {
      throw error("underflow")
    }
    var value: UInt64 = 0
    // bounded: at most 8 bytes
    for i in 0..<size {
      let byte = UInt64(bytes[order == .little ? offset + size - 1 - i : offset + i])
      value = value << 8 | byte
    }
    offset += size
    return value
  }

  mutating func readUInt16() throws(ParseError) -> UInt16 { UInt16(try readUInt(size: 2)) }
  mutating func readUInt32() throws(ParseError) -> UInt32 { UInt32(try readUInt(size: 4)) }
  mutating func readUInt64() throws(ParseError) -> UInt64 { try readUInt(size: 8) }

  mutating func readAddress(size: Int) throws(ParseError) -> UInt64 {
    switch size {
    case 1, 2, 4, 8:
      return try readUInt(size: size)
    default:
      throw error("unknown address size")
    }
  }

  mutating func readOffset(_ width: OffsetWidth) throws(ParseError) -> UInt64 {
    try readUInt(size: width.byteCount)
  }

  /// A shift past 63 bits drops the bits rather than failing.
  private mutating func readLEB128() throws(ParseError) -> (bits: UInt64, bitCount: Int) {
    var value: UInt64 = 0
    var bitCount = 0
    var i = offset
    // bounded: at most maxLEB128Bytes
    while i < min(end, offset + maxLEB128Bytes) {
      let byte = bytes[i]
      if bitCount < 64 {
        value |= UInt64(byte & 0x7f) << bitCount
      }
      bitCount += 7
      i += 1
      if byte & 0x80 == 0 {
        offset = i
        return (value, bitCount)
      }
    }
    throw error(i == end ? "underflow" : "a LEB128 longer than \(maxLEB128Bytes) bytes")
  }

  mutating func readULEB128() throws(ParseError) -> UInt64 {
    try readLEB128().bits
  }

  mutating func readSLEB128() throws(ParseError) -> Int64 {
    let (bits, bitCount) = try readLEB128()
    var value = Int64(bitPattern: bits)
    if bitCount < 64, value & (1 << (bitCount - 1)) != 0 {
      value |= -1 << bitCount
    }
    return value
  }

  /// Draws the string's bytes, scanned and copied.
  mutating func readCString(budget: inout WorkBudget) throws(ParseError) -> String {
    guard let nul = bytes[offset..<end].firstIndex(of: 0) else {
      throw error("underflow")
    }
    try budget.draw(bytes: nul - offset)
    let text = String(decoding: bytes[offset..<nul], as: UTF8.self)
    offset = nul + 1
    return text
  }
}

/// The strings of a table (a string table, a section name table), each decoded once however many names share it:
/// the names of a crafted file may point thousands of times at one long string.
struct StringTable {
  /// What a string with no NUL after it is: ELF refuses it, Mach-O reads it to the table's end.
  enum Unterminated {
    case refused
    case runsToTheEnd
  }

  let bytes: ArraySlice<UInt8>
  let unterminated: Unterminated
  // lookup: a decoded string, found by its offset
  private var decoded: [Int: String] = [:]

  init(_ bytes: ArraySlice<UInt8>, unterminated: Unterminated) {
    self.bytes = bytes
    self.unterminated = unterminated
  }

  /// The string at `start`, counted from the table's start; nil past the table, or with no NUL where that is refused.
  /// Draws the bytes scanned and copied of each string decoded.
  mutating func string(at start: Int, budget: inout WorkBudget) throws(ParseError) -> String? {
    if let known = decoded[start] {
      return known
    }
    guard start >= 0, start < bytes.count else {
      return nil
    }
    let first = bytes.startIndex + start
    let nul = bytes[first...].firstIndex(of: 0)
    if nul == nil, unterminated == .refused {
      try budget.draw(steps: bytes.endIndex - first)
      return nil
    }
    let end = nul ?? bytes.endIndex
    try budget.draw(bytes: end - first)
    let text = String(decoding: bytes[first..<end], as: UTF8.self)
    decoded[start] = text
    return text
  }
}

func fixedString(_ bytes: ArraySlice<UInt8>) -> String {
  String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
}
