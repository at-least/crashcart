// Copyright (c) 2014 - 2017 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

struct Cursor {
  private let bytes: [UInt8]
  private(set) var position = 0

  init(_ bytes: [UInt8]) {
    self.bytes = bytes
  }

  var isAtEnd: Bool { position >= bytes.count }

  func peek() -> Unicode.Scalar? {
    isAtEnd ? nil : Unicode.Scalar(bytes[position])
  }

  /// At the end it returns nil and stays, so a stepBack after it moves before the last byte, as swift-demangle does.
  @discardableResult
  mutating func next() -> Unicode.Scalar? {
    guard let character = peek() else {
      return nil
    }
    position += 1
    return character
  }

  mutating func skip(_ character: Unicode.Scalar) -> Bool {
    guard peek() == character else {
      return false
    }
    position += 1
    return true
  }

  mutating func skip(_ prefix: String) -> Bool {
    guard bytes[position...].starts(with: prefix.utf8) else {
      return false
    }
    position += prefix.utf8.count
    return true
  }

  mutating func stepBack() throws(Failure) {
    guard position > 0 else {
      throw .malformed("a step back before the name's start")
    }
    position -= 1
  }

  func previous() throws(Failure) -> Unicode.Scalar {
    guard position >= 1 else {
      throw .malformed("no character before the name's start")
    }
    return Unicode.Scalar(bytes[position - 1])
  }

  mutating func take(_ count: Int) -> ArraySlice<UInt8>? {
    guard count >= 0, bytes.count - position >= count else {
      return nil
    }
    defer { position += count }
    return bytes[position..<(position + count)]
  }

  mutating func takeRest() -> ArraySlice<UInt8> {
    defer { position = bytes.count }
    return bytes[position...]
  }

  /// A decimal number, or nil when none starts here or it passes Int32.max, as swift-demangle's int does.
  mutating func readNatural() -> Int? {
    guard let first = peek(), isDigit(first) else {
      return nil
    }
    var number: Int32 = 0
    while let character = peek(), isDigit(character) {
      let next = 10 &* number &+ Int32(character.value - UInt32(UInt8(ascii: "0")))
      if next < number {
        return nil
      }
      number = next
      position += 1
    }
    return Int(number)
  }

  mutating func readIndex() -> Int? {
    if skip("_") {
      return 0
    }
    guard let number = readNatural(), skip("_") else {
      return nil
    }
    return number + 1
  }
}
