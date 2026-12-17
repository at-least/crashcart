import Budget

/// One field of a protobuf message as the wire holds it (protobuf.dev/programming-guides/encoding): its number and its
/// value, read no further than its wire type says.
struct WireField {
  var number: UInt64
  var value: WireValue
  /// The field's bytes, its tag included: what a copy of it writes.
  var whole: Range<Int>
}

enum WireValue {
  /// Wire type 0: an int32, uint32, uint64, bool or enum.
  case varint(UInt64)
  /// Wire type 2: a string, bytes, a message or a map's entry; the range is of the bytes after the length.
  case lengthDelimited(Range<Int>)
  /// Wire types 1 and 5, which no field the reader reads has: their bytes are stepped over.
  case fixed
}

/// The fields of one message, in the order the wire holds them. tombstone.proto is proto3, which has no group: a field
/// of wire type 3 or 4 is refused, as no tombstone holds one, and so is wire type 6 or 7, which no protobuf has. A
/// reader descends only into the messages it reads, so its depth is the schema's, and no recursion reads a message.
struct WireReader {
  let bytes: [UInt8]
  private var at: Int
  private var end: Int
  private var rest: ArraySlice<Range<Int>>

  /// The fields of a message written more than once, which protobuf merges: those of each in turn.
  init(_ bytes: [UInt8], in ranges: [Range<Int>]) {
    self.bytes = bytes
    at = ranges.first?.lowerBound ?? 0
    end = ranges.first?.upperBound ?? 0
    rest = ranges.dropFirst()
  }

  init(_ bytes: [UInt8], in range: Range<Int>) { self.init(bytes, in: [range]) }

  init(_ bytes: [UInt8]) { self.init(bytes, in: bytes.indices) }

  /// The next field, or nil at the message's end.
  mutating func next() throws(TombstoneError) -> WireField? {
    // bounded: one turn a range, each drawn when the field that holds it was read
    while at >= end, let range = rest.popFirst() {
      at = range.lowerBound
      end = range.upperBound
    }
    guard at < end else { return nil }
    let start = at
    let tag = try varint()
    let number = tag >> 3
    guard number != 0 else { throw .notATombstone(reason: "a field numbered 0 at byte \(start)") }
    switch tag & 7 {
    case 0:
      return WireField(number: number, value: .varint(try varint()), whole: start..<at)
    case 2:
      let length = try varint()
      // the length is compared with what is left before it is added to anything
      guard length <= UInt64(end - at) else {
        throw .notATombstone(
          reason: "field \(number) at byte \(start) is \(length) bytes long, past its message's end"
        )
      }
      let value = at..<(at + Int(length))
      at = value.upperBound
      return WireField(number: number, value: .lengthDelimited(value), whole: start..<at)
    case 1, 5:
      let size = tag & 7 == 1 ? 8 : 4
      guard size <= end - at else {
        throw .notATombstone(reason: "field \(number) at byte \(start) is cut by its message's end")
      }
      at += size
      return WireField(number: number, value: .fixed, whole: start..<at)
    case let type:
      throw .notATombstone(
        reason:
          "field \(number) at byte \(start) is of wire type \(type), which no tombstone writes")
    }
  }

  /// A varint: at most 10 bytes, 7 bits each, low first.
  private mutating func varint() throws(TombstoneError) -> UInt64 {
    var value: UInt64 = 0
    var shift: UInt64 = 0
    // bounded: a varint is at most 10 bytes, and the loop refuses an 11th
    while true {
      guard at < end else {
        throw .notATombstone(reason: "a varint cut by its message's end at byte \(at)")
      }
      guard shift < 70 else {
        throw .notATombstone(reason: "a varint longer than 10 bytes at byte \(at)")
      }
      let byte = bytes[at]
      at += 1
      value |= UInt64(byte & 0x7f) << shift
      if byte < 0x80 { return value }
      shift += 7
    }
  }
}

extension WireField {
  /// A varint field's value; nil where the wire holds the field as another type, which protobuf's readers take for an
  /// unknown field and step over.
  var varint: UInt64? {
    guard case .varint(let value) = value else { return nil }
    return value
  }

  /// A length-delimited field's bytes; nil where the wire holds the field as another type.
  var delimited: Range<Int>? {
    guard case .lengthDelimited(let range) = value else { return nil }
    return range
  }

  /// A string field's text, refusing one that is no UTF-8, as proto3 requires of a string; nil where the wire holds
  /// the field as another type.
  func string(of message: String, in bytes: [UInt8]) throws(TombstoneError) -> String? {
    guard let range = delimited else { return nil }
    guard let text = String(validating: bytes[range], as: UTF8.self) else {
      throw .notATombstone(reason: "\(message)'s field \(number) is a string that is no UTF-8")
    }
    return text
  }
}

/// A varint's bytes, as the wire writes it.
func wireVarint(_ value: UInt64) -> [UInt8] {
  var value = value
  var bytes: [UInt8] = []
  // bounded: a UInt64 is at most 10 groups of 7 bits
  while value >= 0x80 {
    bytes.append(UInt8(value & 0x7f) | 0x80)
    value >>= 7
  }
  return bytes + [UInt8(value)]
}

/// A length-delimited field's bytes, its tag first.
func wireDelimited(_ number: UInt64, _ body: [UInt8]) -> [UInt8] {
  wireVarint(number << 3 | 2) + wireVarint(UInt64(body.count)) + body
}

extension WorkBudget {
  /// `step(_:)` for the tombstone's readers, which throw TombstoneError.
  mutating func draw(steps count: Int = 1) throws(TombstoneError) {
    do {
      try step(count)
    } catch {
      throw .tooMuchWork(error)
    }
  }
}
