// Copyright (c) 2014 - 2017 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

// A character is one byte of the mangled name as the Unicode.Scalar of that value, never a decoded Character; nil is
// the end of the name.

func isLowerLetter(_ character: Unicode.Scalar?) -> Bool {
  character.map { $0 >= "a" && $0 <= "z" } ?? false
}

func isUpperLetter(_ character: Unicode.Scalar?) -> Bool {
  character.map { $0 >= "A" && $0 <= "Z" } ?? false
}

func isDigit(_ character: Unicode.Scalar?) -> Bool {
  character.map { $0 >= "0" && $0 <= "9" } ?? false
}

func isLetter(_ character: Unicode.Scalar?) -> Bool {
  isLowerLetter(character) || isUpperLetter(character)
}

func isWordStart(_ character: Unicode.Scalar?) -> Bool {
  guard let character else {
    return false
  }
  return !isDigit(character) && character != "_" && character != "\0"
}

func isWordEnd(_ character: Unicode.Scalar?, after previous: Unicode.Scalar) -> Bool {
  guard let character, character != "_", character != "\0" else {
    return true
  }
  return !isUpperLetter(previous) && isUpperLetter(character)
}

let stdlibName = "Swift"
let manglingModuleObjC = "__C"
let manglingModuleClangImporter = "__C_Synthesized"

func check(_ condition: Bool, _ what: @autoclosure () -> String) throws(Failure) {
  if !condition {
    throw .malformed(what())
  }
}

let manglingPrefixes = ["_T0", "$S", "_$S", "$s", "_$s", "$e", "_$e", "@__swiftmacro_"]

/// Compared byte for byte, not by Character.
func manglingPrefixLength(_ mangledName: String) -> Int {
  manglingPrefixes.first { mangledName.utf8.starts(with: $0.utf8) }?.utf8.count ?? 0
}

func isMangledName(_ mangledName: String) -> Bool {
  manglingPrefixLength(mangledName) != 0
}

/// An old ("_T") name counts, though it does not demangle.
public func isSwiftSymbol(_ mangledName: String) -> Bool {
  mangledName.utf8.starts(with: "_T".utf8) || isMangledName(mangledName)
}
