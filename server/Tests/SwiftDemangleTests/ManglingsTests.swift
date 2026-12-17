// Copyright (c) 2014 - 2025 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

import Foundation
import Testing

@testable import SwiftDemangle

private func string(_ bytes: some Sequence<UInt8>) -> String {
  String(decoding: Array(bytes), as: UTF8.self)
}

private func stripSuffix(_ name: String) -> String {
  let bytes = Array(name.utf8)
  if let last = bytes.last, isDigit(Unicode.Scalar(last)),
    let dot = bytes.firstIndex(of: UInt8(ascii: "."))
  {
    return string(bytes[..<dot])
  }
  return name
}

private func stripAsyncContinuation(_ name: String) -> String {
  guard name.hasSuffix("_") else {
    return name
  }
  var stripped = Array(name.utf8.dropLast())
  while let last = stripped.last, isDigit(Unicode.Scalar(last)) {
    stripped.removeLast()
  }
  if stripped.count >= 2
    && (stripped.suffix(2) == Array("TQ".utf8) || stripped.suffix(2) == Array("TY".utf8))
  {
    return string(stripped.dropLast(2))
  }
  return name
}

/// The tree, or nil for a malformed name, as swift-demangle classifies a name it cannot demangle.
private func wellFormedTree(_ name: String) throws(Failure) -> Node? {
  do throws(Failure) {
    return try demangleTree(name)
  } catch .malformed {
    return nil
  }
}

private func isThunkSymbol(_ name: String) throws -> Bool {
  if isMangledName(name) {
    let mangledName = stripAsyncContinuation(stripSuffix(name))
    for suffix in ["TA", "Ta", "To", "TO", "TR", "Tr", "TW", "fC"]
    where mangledName.hasSuffix(suffix) {
      guard let root = try wellFormedTree(mangledName), root.kind == .global, root.hasChildren
      else {
        return false
      }
      switch try root.firstChild().kind {
      case .objCAttribute, .nonObjCAttribute, .partialApplyObjCForwarder, .partialApplyForwarder,
        .reabstractionThunkHelper, .reabstractionThunk, .protocolWitness, .allocator:
        return true
      default:
        return false
      }
    }
    return false
  }
  // of the old mangling's thunks, the inputs hold the ObjC one alone ("_TTo")
  return name.hasPrefix("_TTo")
}

private func getThunkTarget(_ name: String) throws -> String {
  guard try isThunkSymbol(name) else {
    return ""
  }
  if isMangledName(name) {
    if stripSuffix(name) != name {
      return ""
    }
    let mangledName = stripAsyncContinuation(name)
    if ["TR", "Tr", "TW"].contains(where: { mangledName.hasSuffix($0) }) {
      return ""
    }
    if mangledName.hasSuffix("fC") {
      return string(mangledName.utf8.dropLast()) + "c"
    }
    return string(mangledName.utf8.dropLast(2))
  }
  return "_T" + name.dropFirst(4)
}

private func hasSwiftCallingConvention(_ global: Node?) throws -> Bool {
  guard let global, global.kind == .global, global.children.count != 0 else {
    return false
  }
  switch try global.firstChild().kind {
  case .typeMetadataAccessFunction, .valueWitness, .protocolWitnessTableAccessor,
    .genericProtocolWitnessTableInstantiationFunction, .lazyProtocolWitnessTableAccessor,
    .associatedTypeMetadataAccessor, .associatedTypeWitnessTableAccessor, .baseWitnessTableAccessor,
    .objCAttribute:
    return false
  default:
    return true
  }
}

func demangleForTest(_ name: String, _ options: DemangleOptions) -> (root: Node?, printed: String) {
  guard let root = try? demangleTree(name) else {
    return (nil, "")
  }
  return (root, (try? printed(root, options: options, depth: 0)) ?? "")
}

private func swiftDemangleName(_ name: String, _ options: DemangleOptions, classify: Bool) throws
  -> String
{
  let name = name.hasPrefix("__") ? String(name.dropFirst()) : name
  let (root, printed) = demangleForTest(name, options)
  var out = ""
  if classify {
    var classifications: [String] = []
    if !isSwiftSymbol(name) {
      classifications.append("N")
    }
    if try isThunkSymbol(name) {
      classifications.append("T:" + (try getThunkTarget(name)))
    }
    if root != nil, try !hasSwiftCallingConvention(root) {
      classifications.append("C")
    }
    if !classifications.isEmpty {
      out += "{" + classifications.joined(separator: ",") + "} "
    }
  }
  out += printed.isEmpty ? name : printed
  return out
}

private func swiftDemangleLine(_ line: String, _ options: DemangleOptions, classify: Bool) throws
  -> String
{
  var rest = Array(line.utf8)[...]
  var out = ""
  while let found = findMaybeMangled(Array(rest)) {
    let start = rest.startIndex + found.lowerBound
    let end = rest.startIndex + found.upperBound
    out += string(rest[..<start])
    out += try swiftDemangleName(string(rest[start..<end]), options, classify: classify)
    rest = rest[end...]
  }
  return out + string(rest)
}

private func mismatches(_ file: String, _ options: DemangleOptions, classify: Bool) async throws
  -> [String]
{
  let ms = try readManglings(file)
  let outcome = await onCooperativePool(within: .seconds(120)) {
    Result {
      try ms.compactMap { m -> String? in
        let got = try swiftDemangleLine(m.input, options, classify: classify)
        return got == m.expected
          ? nil : "\(file):\(m.lineNo) \(m.input)\n got: \(got)\nwant: \(m.expected)"
      }
    }
  }
  return try #require(outcome, "\(file) did not demangle within two minutes").get()
}

func swiftDemangleOptions() -> DemangleOptions {
  var o = DemangleOptions()
  o.synthesizeSugarOnTypes = true
  return o
}

@Test func manglings() async throws {
  #expect(try await mismatches("manglings.txt", swiftDemangleOptions(), classify: true) == [])
}

@Test func simplifiedManglings() async throws {
  #expect(try await mismatches("simplified-manglings.txt", .simplifiedUI, classify: false) == [])
}

@Test func manglingsWithClangTypes() async throws {
  #expect(
    try await mismatches("manglings-with-clang-types.txt", swiftDemangleOptions(), classify: true)
      == [])
}

@Test func recursionLimit() async throws {
  let input = try String(contentsOf: testdata.appending(path: "bigtype.txt"), encoding: .utf8)
  let want = try String(
    contentsOf: testdata.appending(path: "bigtype-demangle.txt"), encoding: .utf8)
  let outcome = await onCooperativePool(within: .seconds(60)) {
    Result {
      try input.split(separator: "\n").map {
        try swiftDemangleLine(String($0), swiftDemangleOptions(), classify: false) + "\n"
      }
      .joined()
    }
  }
  let got = try #require(outcome, "bigtype.txt did not demangle within a minute").get()
  #expect(got == want)
}

/// Swift's test/Demangle/demangle-special-options.test: where it wants a line to end in " <name>" (the answer after
/// swift-demangle's arrow), the answer is the name; where it wants the line to hold words, the answer holds them.
@Test func specialOptions() throws {
  enum Want {
    case answer(String)
    case holding(String)
  }
  struct Case {
    let name: String
    let change: (inout DemangleOptions) -> Void
    let input: String
    let want: Want
  }
  let cases = [
    Case(
      name: "display-stdlib-module=true", change: { _ in }, input: "$sSi",
      want: .answer("Swift.Int")),
    Case(
      name: "display-stdlib-module=false", change: { $0.displayStdlibModule = false },
      input: "$sSi", want: .answer("Int")),
    Case(
      name: "display-objc-module=true", change: { _ in }, input: "$sSo6CGRectVD",
      want: .answer("__C.CGRect")),
    Case(
      name: "display-objc-module=false", change: { $0.displayObjCModule = false },
      input: "$sSo6CGRectVD", want: .answer("CGRect")),
    Case(
      name: "display-local-name-contexts=true", change: { _ in },
      input: "$s1a4mainyyFySRys5UInt8VGXEfU4_10ByteBufferL_aD",
      want: .holding("ByteBuffer #1 in closure #6")),
    Case(
      name: "display-local-name-contexts=false", change: { $0.displayLocalNameContexts = false },
      input: "$s1a4mainyyFySRys5UInt8VGXEfU4_10ByteBufferL_aD", want: .answer("ByteBuffer")),
    Case(
      name: "show-closure-signature=false", change: { $0.showClosureSignature = false },
      input: "$s4mainySiXEfU_ySiXEfU_", want: .holding("closure #1 in closure #1 in main")),
    Case(
      name: "embedded", change: { _ in }, input: "$e4main8MyStructV3fooyyFAA1XV_Tg5",
      want: .answer("generic specialization <main.X> of main.MyStruct.foo() -> ()")),
  ]
  for c in cases {
    var o = swiftDemangleOptions()
    c.change(&o)
    let got = try demangle(c.input, options: o)
    switch c.want {
    case .answer(let want):
      #expect(got == want, "\(c.name): \(c.input) = \(got), want \(want)")
    case .holding(let want):
      #expect(got.contains(want), "\(c.name): \(c.input) = \(got), want it to hold \(want)")
    }
  }
}
