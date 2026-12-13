// Copyright (c) 2014 - 2019 Apple Inc. and the Swift project authors; Apache License 2.0 with Runtime Library Exception (THIRD_PARTY_NOTICES.md).

extension Printer {
  mutating func printFieldOffset(_ node: Node, depth: Int) throws(Failure) {
    try print(node.childIfPresent(at: 0), depth: depth + 1)
    output.write("field offset for ")
    try print(node.childIfPresent(at: 1), depth: depth + 1)
  }

  mutating func printDirectness(_ node: Node) throws(Failure) {
    switch try Directness(rawValue: node.requiredIndex) {
    case .direct: output.write("direct")
    case .indirect: output.write("indirect")
    case nil: throw .malformed("a directness of no known value")
    }
    output.write(" ")
  }

  mutating func printValueWitness(_ witness: Node, depth: Int) throws(Failure) {
    guard let kind = try ValueWitnessKind(stored: witness.firstChild().requiredIndex) else {
      throw .malformed("a value witness of no known kind")
    }
    output.write(String(describing: kind))
    output.write(options.shortenValueWitness ? " for " : " value witness for ")
    try print(witness.childIfPresent(at: 1), depth: depth + 1)
  }

  mutating func printLazyWitnessTable(_ node: Node, named name: String, depth: Int) throws(Failure)
  {
    try print(name, then: node, depth: depth)
    output.write(" and conformance ")
    try print(node.childIfPresent(at: 1), depth: depth + 1)
  }

  mutating func printProtocolWitness(_ witness: Node, depth: Int) throws(Failure) {
    output.write("protocol witness for ")
    try print(witness.childIfPresent(at: 1), depth: depth + 1)
    output.write(" in conformance ")
    try print(witness.childIfPresent(at: 0), depth: depth + 1)
  }

  mutating func printAssociatedConformance(_ node: Node, named name: String, depth: Int)
    throws(Failure)
  {
    try print(name, then: node, depth: depth)
    output.write(".")
    try print(node.childIfPresent(at: 1), depth: depth + 1)
    output.write(": ")
    try print(node.childIfPresent(at: 2), depth: depth + 1)
  }

  mutating func printBaseConformanceDescriptor(_ node: Node, depth: Int) throws(Failure) {
    try print("base conformance descriptor for ", then: node, depth: depth)
    output.write(": ")
    try print(node.childIfPresent(at: 1), depth: depth + 1)
  }

  mutating func printAssociatedTypeMetadataAccessor(_ node: Node, depth: Int) throws(Failure) {
    output.write("associated type metadata accessor for ")
    try print(node.childIfPresent(at: 1), depth: depth + 1)
    output.write(" in ")
    try print(node.childIfPresent(at: 0), depth: depth + 1)
  }

  mutating func printAssociatedTypeWitnessTableAccessor(_ node: Node, depth: Int) throws(Failure) {
    output.write("associated type witness table accessor for ")
    try print(node.childIfPresent(at: 1), depth: depth + 1)
    output.write(" : ")
    try print(node.childIfPresent(at: 2), depth: depth + 1)
    output.write(" in ")
    try print(node.childIfPresent(at: 0), depth: depth + 1)
  }

  mutating func printBaseWitnessTableAccessor(_ node: Node, depth: Int) throws(Failure) {
    output.write("base witness table accessor for ")
    try print(node.childIfPresent(at: 1), depth: depth + 1)
    output.write(" in ")
    try print(node.childIfPresent(at: 0), depth: depth + 1)
  }

  /// Its first child, the context, does not print, but one without it is malformed.
  mutating func printGlobalVariableOnce(_ node: Node, named name: String, depth: Int)
    throws(Failure)
  {
    output.write(name)
    try check(node.hasChildren, "a global variable's once token or function with no context")
    try print(node.childIfPresent(at: 1), depth: depth + 1)
  }

  mutating func printGlobalVariableOnceDeclarations(_ list: Node, depth: Int) throws(Failure) {
    if list.children.count == 1 {
      try print(list.childIfPresent(at: 0), depth: depth + 1)
    } else {
      try printDelimited(list, opening: "(", closing: ")", depth: depth)
    }
  }

  /// Prints "type : protocol in module", or, for four children, a property behavior's storage.
  mutating func printProtocolConformance(_ conformance: Node, depth: Int) throws(Failure) {
    let type = conformance.childIfPresent(at: 0)
    let protocolType = conformance.childIfPresent(at: 1)
    let module = conformance.childIfPresent(at: 2)
    if conformance.children.count == 4 {
      output.write("property behavior storage of ")
      try print(module, depth: depth + 1)
      output.write(" in ")
      try print(type, depth: depth + 1)
      output.write(" : ")
      try print(protocolType, depth: depth + 1)
    } else {
      try print(type, depth: depth + 1)
      if options.displayProtocolConformances {
        output.write(" : ")
        try print(protocolType, depth: depth + 1)
        output.write(" in ")
        try print(module, depth: depth + 1)
      }
    }
  }

  mutating func printConformanceList(_ list: Node, depth: Int) throws(Failure) {
    if list.children.count > 0 {
      try printDelimited(list, opening: "(", closing: ")", depth: depth)
    }
  }

  mutating func printConcreteConformance(_ conformance: Node, depth: Int) throws(Failure) {
    output.write("concrete protocol conformance ")
    if let index = conformance.index {
      output.write("#")
      output.write(index)
      output.write(" ")
    }
    try print(conformance.childIfPresent(at: 0), depth: depth + 1)
    output.write(" to ")
    try print(conformance.childIfPresent(at: 1), depth: depth + 1)
    if conformance.children.count > 2, try conformance.child(at: 2).children.count > 0 {
      output.write(" with conditional requirements: ")
      try print(conformance.childIfPresent(at: 2), depth: depth + 1)
    }
  }

  /// Prints the conformance's index ("#2 ") when it has one, then "type to protocol".
  mutating func printDependentConformance(_ conformance: Node, named name: String, depth: Int)
    throws(Failure)
  {
    output.write(name)
    let index = try conformance.child(at: 2)
    try check(
      index.kind == .index || index.kind == .unknownIndex,
      "a conformance index that is a \(index.kind)")
    if let number = index.index {
      output.write("#")
      output.write(number)
      output.write(" ")
    }
    try print(conformance.childIfPresent(at: 0), depth: depth + 1)
    output.write(" to ")
    try print(conformance.childIfPresent(at: 1), depth: depth + 1)
  }

  mutating func printOpaqueConformance(_ conformance: Node, depth: Int) throws(Failure) {
    try print("opaque result conformance ", then: conformance, depth: depth)
    output.write(" of ")
    try print(conformance.childIfPresent(at: 1), depth: depth + 1)
  }

  mutating func printRetroactiveConformance(_ conformance: Node, depth: Int) throws(Failure) {
    if conformance.children.count != 2 {
      return
    }
    try print("retroactive @ ", then: conformance, depth: depth)
    try print(conformance.childIfPresent(at: 1), depth: depth + 1)
  }
}
