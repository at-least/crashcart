// Copyright (c) 2014 - 2017 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

// A port of swiftlang/swift's lib/Demangling: Demangler.cpp, NodePrinter.cpp, Punycode.cpp and Context.cpp. Not
// ported: OldDemangler.cpp (a name mangled before Swift 4, "_T" not "_T0", does not demangle) and Remangler.cpp (an
// opaque return type whose parent does not remangle still demangles). From getsentry/symbolic's
// symbolic-demangle/vendor/swift come the guards of 2-metatype-compat (a specialization mangled by Swift before 6.3
// demangles), 4-asserts (a C++ assert refuses the name), 5-recursion-guard, 6-printer-bounds, 7-const-prop-guard and
// 8-empty-children-guard; a move to another Swift tag keeps them.

// Not the runtime's swift_demangle: it ends the process on malformed names, six of testdata/swiftdemangle/names.txt's
// on Swift 6.4.3.
// Names past maxNameBytes and trees past maxTreeDepth are refused, since a Swift stack overflow ends the server.

public enum DemangleError: Error, Equatable, Sendable, CustomStringConvertible {
  case malformed(name: String, reason: String)
  case tooLong(name: String)
  case tooDeep(name: String)
  case printsTooLong(name: String)

  public var description: String {
    switch self {
    case .malformed(let name, let reason):
      "swiftdemangle: malformed mangling: \(name.debugDescription): \(reason)"
    case .tooLong(let name):
      "swiftdemangle: mangled name too long: \(name.utf8.count) bytes, past \(maxNameBytes)"
    case .tooDeep(let name):
      "swiftdemangle: mangled name nests too deep: \(name.prefix(200).debugDescription)"
    case .printsTooLong(let name):
      "swiftdemangle: demangled name too long: \(name.debugDescription) prints to \(maxOutputBytes) bytes or more"
    }
  }
}

/// The longest of the tests' names is 3,084 bytes, and what prints past maxOutputBytes is refused anyway.
let maxNameBytes = 8192

enum Failure: Error, Equatable {
  case malformed(String)
  case tooDeep
}

func demangleTree(_ mangledName: String) throws(Failure) -> Node {
  var demangler = try Demangler(mangledName)
  return try demangler.parseSymbol()
}

/// A name that does not demangle, or prints as nothing, throws malformed where swift-demangle prints it unchanged.
public func demangle(_ mangledName: String, options: DemangleOptions) throws(DemangleError)
  -> String
{
  if mangledName.utf8.count > maxNameBytes {
    throw .tooLong(name: mangledName)
  }
  let demangled: String
  do throws(Failure) {
    demangled = try printed(demangleTree(mangledName), options: options, depth: 0)
  } catch {
    switch error {
    case .malformed(let reason): throw .malformed(name: mangledName, reason: reason)
    case .tooDeep: throw .tooDeep(name: mangledName)
    }
  }
  if demangled.utf8.count >= maxOutputBytes {
    throw DemangleError.printsTooLong(name: mangledName)
  }
  if demangled.isEmpty {
    throw DemangleError.malformed(name: mangledName, reason: "it prints as nothing")
  }
  return demangled
}
