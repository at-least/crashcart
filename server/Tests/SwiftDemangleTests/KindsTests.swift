import Foundation
import Testing

@testable import SwiftDemangle

private func recordedNames() throws -> [String] {
  var names: [String] = []
  for file in ["names.txt", "toolchain/names.txt"] {
    let text = try String(contentsOf: testdata.appending(path: file), encoding: .utf8)
    names += text.split(separator: "\n").filter { !$0.hasPrefix("#") }.map(String.init)
  }
  for file in ["manglings.txt", "simplified-manglings.txt", "manglings-with-clang-types.txt"] {
    names += try readManglings(file).map(\.input)
  }
  return names
}

/// A substitution shares a subtree wherever the name refers to it, so the walk stops at a bound rather than visit an
/// exponential tree.
private let maxVisits = 100_000

private func kinds(of name: String) -> Set<Kind> {
  guard let root = try? demangleTree(name) else {
    return []
  }
  var pending = [root]
  var visited = 0
  var kinds: Set<Kind> = []
  while let node = pending.popLast(), visited < maxVisits {
    visited += 1
    kinds.insert(node.kind)
    pending += node.children
  }
  return kinds
}

/// What no name builds: a symbolic reference ends the demangling, since no resolver is given, and the last four kinds
/// swift-demangle's demangler builds nowhere either.
private let unbuilt: Set<Kind> = [
  .protocolSymbolicReference, .typeSymbolicReference, .objectiveCProtocolSymbolicReference,
  .opaqueTypeDescriptorSymbolicReference, .uniqueExtendedExistentialTypeShapeSymbolicReference,
  .nonUniqueExtendedExistentialTypeShapeSymbolicReference, .symbolicExtendedExistentialType,
  .associatedType, .declContext, .vTableAttribute, .accessorFunctionReference,
]

@Test func theRecordedNamesBuildEveryKind() async throws {
  let names = try recordedNames()
  let built = try #require(
    await onCooperativePool(within: .seconds(60)) {
      names.reduce(into: Set<Kind>()) { $0.formUnion(kinds(of: $1)) }
    })
  let missing = Set(Kind.allCases).subtracting(built)
  #expect(
    missing.map { "\($0)" }.sorted() == unbuilt.map { "\($0)" }.sorted(),
    "kinds no recorded name builds")
}
