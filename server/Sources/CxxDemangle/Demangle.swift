// Copyright (c) 2015 The Go Authors. All rights reserved. BSD-3-Clause (THIRD_PARTY_NOTICES.md).

public enum DemangleError: Error, Equatable, CustomStringConvertible {
  case notMangledName
  /// `offset` is the byte of the name where parsing failed.
  case malformed(reason: String, offset: Int?)
  case tooLong
  /// Substitutions print the name past `maxOutputBytes`.
  case printsTooLong
  case tooDeep
  /// The name parses into more than `maxNodes` nodes: substitutions and pack expansions copy the tree, and a cast's
  /// template arguments are read twice.
  case tooLarge

  public var description: String {
    switch self {
    case .notMangledName:
      return "not a C++ mangled name"
    case .malformed(let reason, let offset):
      guard let offset else {
        return reason
      }
      return "\(reason) at \(offset)"
    case .tooLong:
      return "longer than \(maxNameBytes) bytes"
    case .printsTooLong:
      return "prints past \(maxOutputBytes) bytes"
    case .tooDeep:
      return "nested deeper than \(maxDepth) levels"
    case .tooLarge:
      return "parses into more than \(maxNodes) nodes"
    }
  }
}

/// A bound on the work a name from outside can ask for; the longest test name is 653 bytes.
let maxNameBytes = 8192

public func demangle(_ mangled: String, includingReturnType: Bool = true) throws(DemangleError)
  -> String
{
  if mangled.utf8.count > maxNameBytes {
    throw .tooLong
  }
  var (tree, root) = try parse(mangled)
  if !includingReturnType, let function = tree.encodedFunction(of: root),
    case .function(_, let parameters, let isLocalNameScope) = tree[function]
  {
    tree[function] = .function(
      returnType: nil, parameters: parameters, isLocalNameScope: isLocalNameScope)
  }
  return try tree.description(of: root)
}

extension Tree {
  /// The function type of the encoding `root` names, under what a clone suffix, `enable_if`, a requires clause and a
  /// method's qualifiers wrap around it; nil for a name that is no function's.
  func encodedFunction(of root: NodeID) -> NodeID? {
    switch self[root] {
    case .clone(let base, _): return encodedFunction(of: base)
    case .enableIf(let type, _): return encodedFunction(of: type)
    case .constraint(let name, _): return encodedFunction(of: name)
    case .typed(_, let type):
      var function = type
      if case .methodWithQualifiers(let method, _, _) = self[type] {
        function = method
      }
      guard case .function = self[function] else { return nil }
      return function
    default: return nil
    }
  }
}

private func parse(_ mangled: String) throws(DemangleError) -> (Tree, NodeID) {
  let name = Array(mangled.utf8)
  if name.starts(with: "_Z".utf8) {
    return try parseMangledName(name, from: 2, to: name.count)
  }

  if name.starts(with: "___Z".utf8) {
    guard let block = lastIndex(of: Array("_block_invoke".utf8), in: name) else {
      throw .notMangledName
    }
    var (tree, a) = try parseMangledName(name, from: 4, to: block)
    var i = block + "_block_invoke".utf8.count
    if i < name.count, name[i] == UInt8(ascii: "_") {
      i += 1
    }
    while i < name.count, isDigit(Unicode.Scalar(name[i])) {
      i += 1
    }
    if i < name.count, name[i] != UInt8(ascii: ".") {
      throw .malformed(reason: "unparsed characters at end of mangled name", offset: nil)
    }
    let root = try tree.add(.special(prefix: "invocation function for block in ", a))
    return (tree, root)
  }

  let ctorDtorPrefix = "_GLOBAL_".utf8
  if name.starts(with: ctorDtorPrefix) {
    return try parseGlobalConstructors(name, from: ctorDtorPrefix.count)
  }

  let allocTokenPrefix = "__alloc_token_".utf8
  if name.starts(with: allocTokenPrefix) {
    return try parseAllocToken(name, from: allocTokenPrefix.count)
  }

  throw .notMangledName
}

private func parseGlobalConstructors(_ name: [UInt8], from start: Int)
  throws(DemangleError) -> (Tree, NodeID)
{
  guard name.count - start >= 4 else {
    throw .notMangledName
  }
  switch Unicode.Scalar(name[start]) {
  case ".", "_", "$":
    break
  default:
    throw .notMangledName
  }
  let ctor: Bool
  switch Unicode.Scalar(name[start + 1]) {
  case "I":
    ctor = true
  case "D":
    ctor = false
  default:
    throw .notMangledName
  }
  guard name[start + 2] == UInt8(ascii: "_") else {
    throw .notMangledName
  }
  guard name[(start + 3)...].starts(with: "_Z".utf8) else {
    var tree = Tree()
    let key = try tree.add(.name(String(decoding: name[(start + 3)...], as: UTF8.self)))
    let root = try tree.add(.globalConstructors(isConstructor: ctor, key: key))
    return (tree, root)
  }
  var (tree, a) = try parseMangledName(name, from: start + 5, to: name.count)
  let root = try tree.add(.globalConstructors(isConstructor: ctor, key: a))
  return (tree, root)
}

private func parseAllocToken(_ name: [UInt8], from start: Int)
  throws(DemangleError) -> (Tree, NodeID)
{
  var i = start
  if i < name.count, isDigit(Unicode.Scalar(name[i])) {
    while i < name.count, isDigit(Unicode.Scalar(name[i])) {
      i += 1
    }
    guard i < name.count, name[i] == UInt8(ascii: "_") else {
      throw .notMangledName
    }
    i += 1
  }
  guard name[i...].starts(with: "_Z".utf8) else {
    throw .notMangledName
  }
  var (tree, a) = try parseMangledName(name, from: i + 2, to: name.count)
  let root = try tree.add(.clone(base: a, suffix: ".alloc_token"))
  return (tree, root)
}

private func lastIndex(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
  guard haystack.count >= needle.count else {
    return nil
  }
  for i in stride(from: haystack.count - needle.count, through: 0, by: -1)
  where haystack[i..<(i + needle.count)].elementsEqual(needle) {
    return i
  }
  return nil
}

private func parseMangledName(_ name: [UInt8], from start: Int, to end: Int)
  throws(DemangleError) -> (Tree, NodeID)
{
  var parser = try Parser(name, from: start, to: end)
  let root = try parser.parseMangledName()
  return (parser.tree, root)
}
