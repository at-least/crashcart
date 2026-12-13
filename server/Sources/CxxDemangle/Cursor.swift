// Copyright (c) 2015 The Go Authors. All rights reserved. BSD-3-Clause (THIRD_PARTY_NOTICES.md).

/// A position in the bytes of a mangled name, up to `end`.
struct Cursor {
  private let bytes: [UInt8]
  private let end: Int
  private(set) var position: Int

  init(_ bytes: [UInt8], from start: Int, to end: Int) {
    precondition(0 <= start && start <= end && end <= bytes.count, "a cursor outside its bytes")
    self.bytes = bytes
    self.end = end
    position = start
  }

  var remaining: Int { end - position }

  var isAtEnd: Bool { position == end }

  func peek(ahead i: Int = 0) -> Unicode.Scalar? {
    position + i < end ? Unicode.Scalar(bytes[position + i]) : nil
  }

  func hasPrefix(_ s: String) -> Bool {
    remaining >= s.utf8.count
      && bytes[position..<(position + s.utf8.count)].elementsEqual(s.utf8)
  }

  func text(count: Int) -> String {
    text(from: position, to: position + count)
  }

  func text(from start: Int, to end: Int) -> String {
    String(decoding: bytes[start..<end], as: UTF8.self)
  }

  func bytes(count: Int) -> ArraySlice<UInt8> {
    bytes[position..<(position + count)]
  }

  mutating func advance(_ n: Int = 1) {
    precondition(remaining >= n, "advance past the end of the name")
    position += n
  }

  /// Advances past `c` when it is next.
  mutating func skip(_ c: Unicode.Scalar) -> Bool {
    guard peek() == c else {
      return false
    }
    position += 1
    return true
  }

  /// Advances past `c`, which the caller has seen is next.
  mutating func expect(_ c: Unicode.Scalar) {
    precondition(peek() == c, "expect(\(c)) on another byte")
    position += 1
  }

  /// Advances past `c`, or fails with `reason`.
  mutating func require(_ c: Unicode.Scalar, else reason: String) throws(DemangleError) {
    guard skip(c) else {
      throw failure(reason)
    }
  }

  func failure(_ reason: String, at offset: Int? = nil) -> DemangleError {
    .malformed(reason: reason, offset: offset ?? position)
  }

  /// A decimal number, negative after `n`.
  mutating func parseNumber() throws(DemangleError) -> Int {
    let negative = skip("n")
    if !isDigit(peek()) {
      throw failure("missing number")
    }
    var value = 0
    while let c = peek(), isDigit(c) {
      // Bounded below Int32.max: any very large number here is bogus.
      if value >= 0x8000_0000 / 10 - 10 {
        throw failure("numeric overflow")
      }
      value = value * 10 + Int(c.value - 48)
      advance()
    }
    return negative ? -value : value
  }

  /// A substitution's index: `_` is 0, and base-36 digits before `_` are one more than their value.
  mutating func parseSequenceID(endMayBeMissing: Bool) throws(DemangleError) -> Int {
    if skip("_") {
      return 0
    }
    var id = 0
    while true {
      guard let c = peek() else {
        if endMayBeMissing {
          return id + 1
        }
        throw failure("missing end to sequence ID")
      }
      // Bounded below Int32.max, as parseNumber is.
      if id >= 0x8000_0000 / 36 - 36 {
        throw failure("sequence ID overflow")
      }
      if c == "_" {
        advance()
        return id + 1
      }
      if isDigit(c) {
        id = id * 36 + Int(c.value - 48)
      } else if isUpper(c) {
        id = id * 36 + Int(c.value - 65) + 10
      } else {
        throw failure("invalid character in sequence ID")
      }
      advance()
    }
  }

  /// `_` is 0, and a number before `_` is one more than its value.
  mutating func parseCompactNumber() throws(DemangleError) -> Int {
    guard let c = peek() else {
      throw failure("missing index")
    }
    if c == "_" {
      advance()
      return 0
    } else if c == "n" {
      throw failure("unexpected negative number")
    }
    let n = try parseNumber()
    try require("_", else: "missing underscore after number")
    return n + 1
  }

  /// A discriminator, which is not printed.
  mutating func skipDiscriminator() throws(DemangleError) {
    if peek() != "_" {
      // clang can emit a discriminator at the end of the name with no underscore.
      for i in 0..<remaining where !isDigit(peek(ahead: i)) {
        return
      }
      advance(remaining)
      return
    }
    let start = position
    advance()
    let trailingUnderscore = skip("_")
    let d = try parseNumber()
    if d < 0 {
      throw failure("invalid negative discriminator", at: start)
    }
    if trailingUnderscore && d >= 10 {
      try require("_", else: "expected _ after discriminator >= 10")
    }
  }
}

func isDigit(_ c: Unicode.Scalar?) -> Bool {
  guard let c else {
    return false
  }
  return c >= "0" && c <= "9"
}

func isUpper(_ c: Unicode.Scalar?) -> Bool {
  guard let c else {
    return false
  }
  return c >= "A" && c <= "Z"
}

func isLower(_ c: Unicode.Scalar?) -> Bool {
  guard let c else {
    return false
  }
  return c >= "a" && c <= "z"
}
