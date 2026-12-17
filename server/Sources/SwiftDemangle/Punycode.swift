// Copyright (c) 2014 - 2017 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

private let punycodeBase = 36
private let punycodeTmin = 1
private let punycodeTmax = 26
private let punycodeSkew = 38
private let punycodeDamp = 700
private let punycodeInitialBias = 72
private let punycodeInitialN: UInt32 = 128
private let punycodeDelimiter = UInt8(ascii: "_")

private func punycodeDigit(_ value: UInt8) -> Int? {
  if value >= UInt8(ascii: "a") && value <= UInt8(ascii: "z") {
    return Int(value - UInt8(ascii: "a"))
  }
  if value >= UInt8(ascii: "A") && value <= UInt8(ascii: "J") {
    return Int(value - UInt8(ascii: "A")) + 26
  }
  return nil
}

/// A Unicode scalar, or one of 0xD800-0xD87F, which Swift's Punycode uses for non-symbol ASCII characters; every
/// other surrogate is refused, as swift-demangle 6.4.3 refuses it.
private func isValidUnicodeScalar(_ value: UInt32) -> Bool {
  value < 0xD880 || (value >= 0xE000 && value <= 0x10_FFFF)
}

private func adaptedBias(delta: Int, pointCount: Int, isFirst: Bool) -> Int {
  var delta = isFirst ? delta / punycodeDamp : delta / 2
  delta += delta / pointCount
  var k = 0
  while delta > ((punycodeBase - punycodeTmin) * punycodeTmax) / 2 {
    delta /= punycodeBase - punycodeTmin
    k += punycodeBase
  }
  return k + (((punycodeBase - punycodeTmin + 1) * delta) / (delta + punycodeSkew))
}

/// The overflow checks use Int32.max, so a name fails exactly where swift-demangle's 32-bit int overflows; n, i, w, k,
/// t and oldi are RFC 3492's names for the decoder's state.
func decodePunycode(_ input: some Collection<UInt8>) throws(Failure) -> [UInt32] {
  var input = Array(input)[...]
  var decoded: [UInt32] = []
  decoded.reserveCapacity(input.count)
  var n = punycodeInitialN
  var i = 0
  var bias = punycodeInitialBias
  if let last = input.lastIndex(of: punycodeDelimiter) {
    for byte in input[..<last] {
      if byte > 0x7F {
        throw .malformed("Punycode's basic code points hold byte \(byte)")
      }
      decoded.append(UInt32(byte))
    }
    input = input[(last + 1)...]
  }
  let maxInt32 = Int(Int32.max)
  while !input.isEmpty {
    let oldi = i
    var w = 1
    var k = punycodeBase
    while true {
      guard let codePoint = input.popFirst() else {
        throw .malformed("Punycode ends inside a number")
      }
      guard let digit = punycodeDigit(codePoint) else {
        throw .malformed("Punycode's digit \(codePoint)")
      }
      if digit > (maxInt32 - i) / w {
        throw .malformed("a Punycode number overflows")
      }
      i += digit * w
      let t =
        if k <= bias {
          punycodeTmin
        } else if k >= bias + punycodeTmax {
          punycodeTmax
        } else {
          k - bias
        }
      if digit < t {
        break
      }
      if w > maxInt32 / (punycodeBase - t) {
        throw .malformed("a Punycode weight overflows")
      }
      w *= punycodeBase - t
      k += punycodeBase
    }
    bias = adaptedBias(delta: i - oldi, pointCount: decoded.count + 1, isFirst: oldi == 0)
    // A 64-bit comparison with a wrapping 32-bit subtraction, so the overflow fails where Int32's would.
    if UInt64(i / (decoded.count + 1)) > UInt64(UInt32(Int32.max) &- n) {
      throw .malformed("a Punycode code point overflows")
    }
    n += UInt32(i / (decoded.count + 1))
    i %= decoded.count + 1
    decoded.insert(n, at: i)
    i += 1
  }
  return decoded
}

/// Maps 0xD800-0xD87F back to ASCII; any other value `isValidUnicodeScalar` refuses makes the name malformed.
private func encodeToUTF8(_ scalars: [UInt32]) throws(Failure) -> [UInt8] {
  var decoded: [UInt8] = []
  decoded.reserveCapacity(scalars.count)
  for scalar in scalars {
    if !isValidUnicodeScalar(scalar) {
      throw .malformed("Punycode decodes to no Unicode scalar: \(scalar)")
    }
    var value = scalar
    if value >= 0xD800 && value < 0xD880 {
      value -= 0xD800
    }
    switch value {
    case ..<0x80:
      decoded.append(UInt8(value))
    case ..<0x800:
      decoded += [UInt8(value >> 6) | 0xC0, UInt8(value & 0x3F) | 0x80]
    case ..<0x10000:
      decoded += [
        UInt8(value >> 12) | 0xE0, UInt8((value >> 6) & 0x3F) | 0x80, UInt8(value & 0x3F) | 0x80,
      ]
    default:
      decoded += [
        UInt8(value >> 18) | 0xF0, UInt8((value >> 12) & 0x3F) | 0x80,
        UInt8((value >> 6) & 0x3F) | 0x80,
        UInt8(value & 0x3F) | 0x80,
      ]
    }
  }
  return decoded
}

func decodePunycodeUTF8(_ input: some Collection<UInt8>) throws(Failure) -> [UInt8] {
  try encodeToUTF8(decodePunycode(input))
}
