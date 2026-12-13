// Copyright (c) 2017 Sentry (https://sentry.io) and individual contributors; MIT (THIRD_PARTY_NOTICES.md).

import CxxDemangle
import SwiftDemangle

/// Nil where the name does not demangle; `.unknown` takes the language from the name's form.
func demangleFunction(_ name: String, language: Language) -> String? {
  if isMaybeMD5(name) {
    return name
  }
  switch language == .unknown ? detectLanguage(name) : language {
  case .objC:
    return name
  case .objCpp:
    if isMaybeObjC(name) {
      return name
    }
    if isMaybeCpp(name) {
      return demangleCpp(name)
    }
    return nil
  case .cpp, .rust:
    // Rust's names are not demangled: one in its older mangling is a C++ name by its form and prints as one
    return demangleCpp(name)
  case .swift:
    return try? SwiftDemangle.demangle(name, options: .simplifiedUI)
  case .unknown, .c, .d, .go:
    return nil
  }
}

private func detectLanguage(_ name: String) -> Language {
  if isMaybeObjC(name) {
    return .objC
  }
  if isMaybeCpp(name) || isMaybeMSVC(name) {
    return .cpp
  }
  if isSwiftSymbol(name) {
    return .swift
  }
  return .unknown
}

private func isMaybeObjC(_ s: String) -> Bool {
  (s.utf8.starts(with: "-[".utf8) || s.utf8.starts(with: "+[".utf8))
    && s.utf8.last == UInt8(ascii: "]")
}

private func isMaybeCpp(_ s: String) -> Bool {
  ["_Z", "__Z", "___Z", "____Z"].contains { s.utf8.starts(with: $0.utf8) }
}

private func isMaybeMSVC(_ s: String) -> Bool {
  s.utf8.starts(with: "?".utf8) || s.utf8.starts(with: "@?".utf8)
}

private func isMaybeMD5(_ s: String) -> Bool {
  let b = Array(s.utf8)
  return b.count == 36 && b.starts(with: "??@".utf8) && b.last == UInt8(ascii: "@")
    && b[3..<35].allSatisfy(isHexDigit)
}

private func isHexDigit(_ c: UInt8) -> Bool {
  switch c {
  case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "a")...UInt8(ascii: "f"),
    UInt8(ascii: "A")...UInt8(ascii: "F"):
    true
  default:
    false
  }
}

/// A longer demangling fails and the raw name is kept, as the tools' bounded demangler buffer does.
private let maxCppDemangled = 4096

private func demangleCpp(_ name: String) -> String? {
  guard !isMaybeMSVC(name), isMaybeCpp(name),
    let demangled = try? CxxDemangle.demangle(
      strippingHashSuffix(name), includingReturnType: false),
    demangled.utf8.count <= maxCppDemangled
  else {
    return nil
  }
  return demangled
}

private func strippingHashSuffix(_ s: String) -> String {
  let b = Array(s.utf8)
  guard b.count >= 33, b[b.count - 33] == UInt8(ascii: "$"), b.suffix(32).allSatisfy(isHexDigit)
  else {
    return s
  }
  return String(decoding: b.dropLast(33), as: UTF8.self)
}
